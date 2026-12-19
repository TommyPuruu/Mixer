import AppKit
import AudioToolbox
import CoreAudio
import Observation

/// Something with its own padlock: locked stops at 100 %, unlocked reaches 200 %.
enum BoostTarget: Hashable {
    case app(String)        // bundle identifier
    case output(String)     // device UID

    var key: String {
        switch self {
        case .app(let id): "app:" + id
        case .output(let uid): "output:" + uid
        }
    }
}

/// Single source of truth for the UI. Reacts to Core Audio notifications (no polling) and
/// starts the routing engine only while something actually needs processing.
@MainActor
@Observable
final class MixerStore {
    // Devices
    private(set) var devices: [AudioDevice] = []
    private(set) var defaultOutputID: AudioObjectID = 0
    private(set) var defaultInputID: AudioObjectID = 0
    private(set) var systemOutputID: AudioObjectID = 0
    /// Bumped whenever a device property changes, so detail views re-read their controls.
    private(set) var deviceRevision = 0

    // Mixer
    private(set) var apps: [AudioApp] = []
    private(set) var master: Double = 1
    private(set) var masterMuted = false
    private(set) var appVolumes: [String: Double]
    private(set) var mutedApps: Set<String>
    private(set) var effects: [String: DeviceEffects]
    private(set) var unlocked: Set<String>
    /// Levels the hardware cannot hold: above 100 %, or any level of a device without a volume control.
    private(set) var outputLevels: [String: Double]
    private(set) var routingState: RoutingEngine.State = .idle
    private(set) var metersNeedPermission = false

    var outputDevices: [AudioDevice] { devices.filter(\.hasOutput) }
    var inputDevices: [AudioDevice] { devices.filter(\.hasInput) }
    var defaultOutput: AudioDevice? { devices.first { $0.id == defaultOutputID } }
    var isRouting: Bool { routingState == .running }

    @ObservationIgnored private let engine = RoutingEngine()
    @ObservationIgnored private let monitor = RoutingEngine(listenOnly: true)
    @ObservationIgnored private var visibleMeters: Set<UUID> = []
    @ObservationIgnored private var systemListeners: [PropertyListener] = []
    @ObservationIgnored private var deviceListeners: [PropertyListener] = []
    @ObservationIgnored private var processListeners: [PropertyListener] = []
    @ObservationIgnored private var pendingRefresh: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, startMonitoring: Bool = true) {
        self.defaults = defaults
        unlocked = Set(defaults.stringArray(forKey: Keys.unlocked) ?? [])
        outputLevels = (defaults.dictionary(forKey: Keys.outputLevels) as? [String: Double]) ?? [:]
        appVolumes = (try? JSONDecoder().decode([String: Double].self, from: defaults.data(forKey: Keys.appVolumes) ?? Data())) ?? [:]
        mutedApps = Set(defaults.stringArray(forKey: Keys.mutedApps) ?? [])
        effects = (try? JSONDecoder().decode([String: DeviceEffects].self, from: defaults.data(forKey: Keys.effects) ?? Data())) ?? [:]
        for (app, v) in appVolumes where v > limit(.app(app)) { appVolumes[app] = nil }
        guard startMonitoring else { return }
        startListening()
        reloadDevices()
        reloadApps()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartRouting() }
        }
    }

    private enum Keys {
        static let unlocked = "unlockedItems", appVolumes = "appVolumes", mutedApps = "mutedApps"
        static let effects = "deviceEffects", outputLevels = "outputLevels"
    }

    // MARK: - Master

    var outputControls: DeviceControls? { defaultOutputID == 0 ? nil : DeviceControls(id: defaultOutputID, direction: .output) }

    func setMaster(_ value: Double) {
        master = VolumeMath.clamp(value, boostUnlocked: masterLimit > 1)
        if let controls = outputControls, controls.hasVolume {
            let hardware = VolumeMath.split(master: master, deviceHasVolume: true).hardware
            if abs(Double(controls.volume) - hardware) > 0.001 { controls.volume = Float(hardware) }
            if masterMuted && master > 0 { setMasterMuted(false) }
        }
        if let output = defaultOutput { saveLevel(master, for: output, hasVolume: outputControls?.hasVolume ?? false) }
        updateRouting()
    }

    var masterLimit: Double { defaultOutput.map { limit(.output($0.uid)) } ?? 1 }

    /// Level of any output: the current one is the master, the others apply their boost once selected.
    func outputLevel(_ device: AudioDevice) -> Double {
        if device.id == defaultOutputID { return master }
        let controls = DeviceControls(id: device.id, direction: .output)
        return restoredLevel(device, hardware: controls.hasVolume ? Double(controls.volume) : nil)
    }

    func setOutputLevel(_ value: Double, for device: AudioDevice) {
        if device.id == defaultOutputID { setMaster(value); return }
        let level = VolumeMath.clamp(value, boostUnlocked: isUnlocked(.output(device.uid)))
        let controls = DeviceControls(id: device.id, direction: .output)
        if controls.hasVolume { controls.volume = Float(VolumeMath.split(master: level, deviceHasVolume: true).hardware) }
        saveLevel(level, for: device, hasVolume: controls.hasVolume)
        deviceRevision &+= 1
    }

    private func saveLevel(_ level: Double, for device: AudioDevice, hasVolume: Bool) {
        let saved: Double? = level > 1 || (!hasVolume && level < 1) ? level : nil
        guard outputLevels[device.uid] != saved else { return }
        outputLevels[device.uid] = saved
        defaults.set(outputLevels, forKey: Keys.outputLevels)
    }

    /// `hardware` is nil for devices without a volume control.
    private func restoredLevel(_ device: AudioDevice, hardware: Double?) -> Double {
        if let hardware, hardware < 0.999 { return hardware }
        return min(outputLevels[device.uid] ?? hardware ?? 1, limit(.output(device.uid)))
    }

    func setMasterMuted(_ muted: Bool) {
        masterMuted = muted
        if let controls = outputControls, controls.hasMute { controls.isMuted = muted }
        updateRouting()
    }

    // MARK: - Applications

    func volume(for app: String) -> Double { appVolumes[app] ?? 1 }
    func isMuted(_ app: String) -> Bool { mutedApps.contains(app) }
    func effectiveGain(for app: String) -> Double { isMuted(app) ? 0 : volume(for: app) }

    func setVolume(_ value: Double, for app: String) {
        let v = VolumeMath.clamp(value, boostUnlocked: isUnlocked(.app(app)))
        if abs(v - 1) < 0.005 { appVolumes[app] = nil } else { appVolumes[app] = v }
        saveAppVolumes()
        updateRouting()
    }

    func setMuted(_ muted: Bool, for app: String) {
        if muted { mutedApps.insert(app) } else { mutedApps.remove(app) }
        defaults.set(Array(mutedApps), forKey: Keys.mutedApps)
        updateRouting()
    }

    func resetApp(_ app: String) {
        appVolumes[app] = nil
        mutedApps.remove(app)
        saveAppVolumes()
        defaults.set(Array(mutedApps), forKey: Keys.mutedApps)
        updateRouting()
    }

    func peak(app: String) -> Float { max(engine.peak(app: app), monitor.peak(app: app)) }
    var outputPeak: Float { engine.outputPeak }

    // MARK: - Boost locks

    func isUnlocked(_ target: BoostTarget) -> Bool { unlocked.contains(target.key) }
    func limit(_ target: BoostTarget) -> Double { VolumeMath.limit(boostUnlocked: isUnlocked(target)) }

    /// Locking brings the item back to 100 % when it was above.
    func setUnlocked(_ open: Bool, _ target: BoostTarget) {
        if open { unlocked.insert(target.key) } else { unlocked.remove(target.key) }
        defaults.set(Array(unlocked), forKey: Keys.unlocked)
        guard !open else { return }
        switch target {
        case .app(let id):
            if volume(for: id) > 1 { setVolume(1, for: id) }
        case .output(let uid):
            if defaultOutput?.uid == uid, master > 1 { setMaster(1) }
            if let level = outputLevels[uid], level > 1 {
                outputLevels[uid] = nil
                defaults.set(outputLevels, forKey: Keys.outputLevels)
            }
        }
    }

    // MARK: - Meters

    /// Views report when their meters can be seen: apps are listened to only meanwhile.
    func setMeters(_ view: UUID, visible: Bool) {
        let wasVisible = !visibleMeters.isEmpty
        if visible { visibleMeters.insert(view) } else { visibleMeters.remove(view) }
        if wasVisible == visibleMeters.isEmpty { updateRouting() }
    }

    /// Listens to the playing apps that are not already routed (those are metered by the engine).
    private func updateMonitor() {
        let routed = Set(engine.plan?.apps.map(\.appID) ?? [])
        let heard = visibleMeters.isEmpty ? [] : apps.filter { $0.isPlaying && !routed.contains($0.id) }
        var plan: RoutePlan?
        if let output = defaultOutput, !heard.isEmpty {
            plan = RoutePlan(outputUID: output.uid, apps: heard.map { .init(appID: $0.id, processObjects: $0.processObjects) }, global: false)
        }
        let blocked = plan != nil && AudioCapturePermission.status != .authorized
        if metersNeedPermission != blocked { metersNeedPermission = blocked }
        if blocked { requestPermissionOnce() }
        monitor.apply(blocked ? nil : plan) { _, _, _ in }
    }

    // MARK: - Device effects

    func effects(for device: AudioDevice) -> DeviceEffects { effects[device.uid] ?? DeviceEffects() }

    func updateEffects(for device: AudioDevice, _ change: (inout DeviceEffects) -> Void) {
        var fx = effects(for: device)
        change(&fx)
        effects[device.uid] = fx
        if let data = try? JSONEncoder().encode(effects) { defaults.set(data, forKey: Keys.effects) }
        updateRouting()
    }

    // MARK: - Default devices

    func makeDefault(_ device: AudioDevice, _ which: DefaultDevice) {
        which.set(device.id)
        reloadDefaults()
    }

    // MARK: - Routing

    /// What must be routed right now, or `nil` when macOS can play everything untouched.
    func desiredPlan() -> RoutePlan? {
        guard let output = defaultOutput else { return nil }
        let split = VolumeMath.split(master: master, deviceHasVolume: outputControls?.hasVolume ?? false)
        let tapped = apps.filter { abs(effectiveGain(for: $0.id) - 1) > 0.001 }
        let needsGlobal = abs(split.software - 1) > 0.001 || !effects(for: output).isNeutral
        guard !tapped.isEmpty || needsGlobal else { return nil }
        return RoutePlan(outputUID: output.uid,
                         apps: tapped.map { .init(appID: $0.id, processObjects: $0.processObjects) },
                         global: needsGlobal)
    }

    func updateRouting() {
        var plan = desiredPlan()
        if plan != nil, AudioCapturePermission.status != .authorized {
            plan = nil                                     // never mute apps we could not hear
            engine.stop()
            monitor.stop()
            routingState = .needsPermission
            requestPermissionOnce()
            return
        }
        let fx = defaultOutput.map(effects(for:)) ?? DeviceEffects()
        let software = Float(VolumeMath.split(master: master, deviceHasVolume: outputControls?.hasVolume ?? false).software)
        let gains = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, Float(effectiveGain(for: $0.id))) })
        engine.apply(plan) { p, index, global in
            for (app, i) in index { p.setSourceGain(i, gains[app] ?? 1) }
            if let global { p.setSourceGain(global, 1) }
            p.masterGain = software
            fx.write(into: &p)
        }
        let state: RoutingEngine.State = engine.state
        if routingState != state { routingState = state }
        updateMonitor()
    }

    @ObservationIgnored private var permissionRequested = false

    private func requestPermissionOnce() {
        guard !permissionRequested else { return }
        permissionRequested = true
        AudioCapturePermission.request { [weak self] granted in
            if granted { self?.updateRouting() }
        }
    }

    func restartRouting() {
        permissionRequested = false
        engine.stop()
        monitor.stop()
        updateRouting()
    }

    func shutdown() {
        engine.stop()
        monitor.stop()
    }

    // MARK: - Core Audio notifications

    private func startListening() {
        let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice]
        systemListeners = selectors.compactMap { selector in
            PropertyListener(CA.system, CA.address(selector)) { [weak self] in self?.reloadDevices() }
        }
        if let l = PropertyListener(CA.system, CA.address(kAudioHardwarePropertyProcessObjectList), handler: { [weak self] in self?.scheduleAppRefresh() }) {
            systemListeners.append(l)
        }
    }

    private func reloadDevices() {
        let list = AudioDevice.all()
        if list != devices { devices = list }
        reloadDefaults()
        deviceListeners = list.flatMap { device -> [PropertyListener] in
            var addresses = [CA.address(kAudioDevicePropertyNominalSampleRate), CA.address(kAudioDevicePropertyStreamConfiguration)]
            for direction in [AudioDirection.output, .input] where direction == .output ? device.hasOutput : device.hasInput {
                addresses += [CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, direction.scope),
                              CA.address(kAudioDevicePropertyMute, direction.scope),
                              CA.address(kAudioDevicePropertyDataSource, direction.scope)]
            }
            return addresses.compactMap { address in
                PropertyListener(device.id, address) { [weak self] in self?.deviceChanged(device.id) }
            }
        }
        deviceRevision &+= 1
    }

    private func reloadDefaults() {
        let output = DefaultDevice.output.id, input = DefaultDevice.input.id, system = DefaultDevice.systemOutput.id
        if output != defaultOutputID { defaultOutputID = output; syncMasterFromDevice(initial: true) }
        if input != defaultInputID { defaultInputID = input }
        if system != systemOutputID { systemOutputID = system }
        updateRouting()
    }

    private func deviceChanged(_ id: AudioObjectID) {
        deviceRevision &+= 1
        if id == defaultOutputID {
            syncMasterFromDevice(initial: false)
        } else if let device = outputDevices.first(where: { $0.id == id }), outputLevels[device.uid] != nil {
            let controls = DeviceControls(id: id, direction: .output)
            if controls.hasVolume, controls.volume < 0.999 { saveLevel(Double(controls.volume), for: device, hasVolume: true) }
        }
    }

    private func syncMasterFromDevice(initial: Bool) {
        guard let controls = outputControls, let output = defaultOutput else { return }
        let muted = controls.hasMute && controls.isMuted
        if muted != masterMuted { masterMuted = muted }
        guard controls.hasVolume else {
            if initial { master = restoredLevel(output, hardware: nil) }
            updateRouting()
            return
        }
        let hardware = Double(controls.volume)
        let next = initial ? restoredLevel(output, hardware: hardware)
                           : VolumeMath.masterAfterExternalChange(hardware: hardware, currentMaster: master)
        if abs(next - master) > 0.004 {
            master = next
            saveLevel(next, for: output, hasVolume: true)
            updateRouting()
        }
    }

    private func scheduleAppRefresh() {
        pendingRefresh?.cancel()
        pendingRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))   // coalesce bursts (browsers spawn many helpers)
            guard !Task.isCancelled else { return }
            self?.reloadApps()
        }
    }

    private func reloadApps() {
        let list = AudioProcesses.apps()
        if list != apps { apps = list }
        processListeners = list.flatMap(\.processObjects).compactMap { object in
            PropertyListener(object, CA.address(kAudioProcessPropertyIsRunningOutput)) { [weak self] in self?.scheduleAppRefresh() }
        }
        updateRouting()
    }

    private func saveAppVolumes() {
        if let data = try? JSONEncoder().encode(appVolumes) { defaults.set(data, forKey: Keys.appVolumes) }
    }

    /// Apps shown in the mixer: those playing now, plus any with a custom level that are still open.
    var visibleApps: [AudioApp] {
        apps.filter { $0.isPlaying || appVolumes[$0.id] != nil || mutedApps.contains($0.id) }
    }
}
