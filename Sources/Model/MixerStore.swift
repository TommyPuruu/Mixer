import AppKit
import AudioToolbox
import CoreAudio
import Observation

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
    private(set) var boostUnlocked: Bool
    private(set) var routingState: RoutingEngine.State = .idle

    var outputDevices: [AudioDevice] { devices.filter(\.hasOutput) }
    var inputDevices: [AudioDevice] { devices.filter(\.hasInput) }
    var defaultOutput: AudioDevice? { devices.first { $0.id == defaultOutputID } }
    var isRouting: Bool { routingState == .running }

    @ObservationIgnored private let engine = RoutingEngine()
    @ObservationIgnored private var systemListeners: [PropertyListener] = []
    @ObservationIgnored private var deviceListeners: [PropertyListener] = []
    @ObservationIgnored private var processListeners: [PropertyListener] = []
    @ObservationIgnored private var pendingRefresh: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, startMonitoring: Bool = true) {
        self.defaults = defaults
        boostUnlocked = defaults.bool(forKey: Keys.boost)
        appVolumes = (try? JSONDecoder().decode([String: Double].self, from: defaults.data(forKey: Keys.appVolumes) ?? Data())) ?? [:]
        mutedApps = Set(defaults.stringArray(forKey: Keys.mutedApps) ?? [])
        effects = (try? JSONDecoder().decode([String: DeviceEffects].self, from: defaults.data(forKey: Keys.effects) ?? Data())) ?? [:]
        guard startMonitoring else { return }
        startListening()
        reloadDevices()
        reloadApps()
        let savedMaster = defaults.double(forKey: Keys.master)
        if boostUnlocked, savedMaster > 1, master >= 0.999 { master = min(savedMaster, 2) }
        updateRouting()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartRouting() }
        }
    }

    private enum Keys {
        static let boost = "boostUnlocked", appVolumes = "appVolumes", mutedApps = "mutedApps"
        static let effects = "deviceEffects", master = "masterLevel"
    }

    // MARK: - Master

    var outputControls: DeviceControls? { defaultOutputID == 0 ? nil : DeviceControls(id: defaultOutputID, direction: .output) }

    func setMaster(_ value: Double) {
        master = VolumeMath.clamp(value, boostUnlocked: boostUnlocked)
        if let controls = outputControls, controls.hasVolume {
            let hardware = VolumeMath.split(master: master, deviceHasVolume: true).hardware
            if abs(Double(controls.volume) - hardware) > 0.001 { controls.volume = Float(hardware) }
            if masterMuted && master > 0 { setMasterMuted(false) }
        }
        defaults.set(master, forKey: Keys.master)
        updateRouting()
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
        let v = VolumeMath.clamp(value, boostUnlocked: boostUnlocked)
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

    func peak(app: String) -> Float { engine.peak(app: app) }
    var outputPeak: Float { engine.outputPeak }

    // MARK: - Boost lock

    func setBoostUnlocked(_ unlocked: Bool) {
        boostUnlocked = unlocked
        defaults.set(unlocked, forKey: Keys.boost)
        guard !unlocked else { return }
        if master > 1 { master = 1 }
        for (app, v) in appVolumes where v > 1 { appVolumes[app] = nil }
        saveAppVolumes()
        defaults.set(master, forKey: Keys.master)
        updateRouting()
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
        updateRouting()
    }

    func shutdown() { engine.stop() }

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
        if id == defaultOutputID { syncMasterFromDevice(initial: false) }
    }

    private func syncMasterFromDevice(initial: Bool) {
        guard let controls = outputControls else { return }
        let muted = controls.hasMute && controls.isMuted
        if muted != masterMuted { masterMuted = muted }
        guard controls.hasVolume else {
            if initial && master < 1 { master = 1 }   // software-only devices start at unity gain
            updateRouting()
            return
        }
        let hardware = Double(controls.volume)
        let next = initial ? (master > 1 && hardware >= 0.999 ? master : hardware)
                           : VolumeMath.masterAfterExternalChange(hardware: hardware, currentMaster: master)
        if abs(next - master) > 0.004 {
            master = next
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
