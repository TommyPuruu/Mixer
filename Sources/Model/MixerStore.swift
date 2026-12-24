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
    /// Volume and mute of every device side, so views never have to ask the hardware.
    private(set) var controls: [ControlKey: ControlState] = [:]
    /// Bumped when a format, clock or source changes: the detail pages re-read those settings.
    private(set) var formatRevision = 0
    /// Bumped when a level changes outside Mixer: the per-channel sliders re-read theirs.
    private(set) var levelRevision = 0

    // Mixer
    enum Routing: Equatable { case idle, running, needsPermission, failed(String) }

    private(set) var apps: [AudioApp] = []
    /// Apps shown in the mixer: those playing now, plus any with a custom level that are still open.
    private(set) var visibleApps: [AudioApp] = []
    private(set) var master: Double = 1
    private(set) var masterMuted = false
    private(set) var appVolumes: [String: Double]
    private(set) var mutedApps: Set<String>
    private(set) var effects: [String: DeviceEffects]
    private(set) var unlocked: Set<String>
    /// Levels the hardware cannot hold: above 100 %, or any level of a device without a volume control.
    private(set) var outputLevels: [String: Double]
    private(set) var routingState: Routing = .idle
    private(set) var metersNeedPermission = false

    var outputDevices: [AudioDevice] { devices.filter(\.hasOutput) }
    var inputDevices: [AudioDevice] { devices.filter(\.hasInput) }
    var defaultOutput: AudioDevice? { devices.first { $0.id == defaultOutputID } }
    var isRouting: Bool { routingState == .running }

    @ObservationIgnored private let engine = RoutingEngine()
    @ObservationIgnored private let monitor = RoutingEngine(listenOnly: true)
    @ObservationIgnored private let hardware = HardwareWriter()
    @ObservationIgnored private var visibleMeters: Set<UUID> = []
    @ObservationIgnored private var systemListeners: [PropertyListener] = []
    @ObservationIgnored private var deviceListeners: [PropertyListener] = []
    @ObservationIgnored private var processListeners: [AudioObjectID: PropertyListener] = [:]
    @ObservationIgnored private var pendingDevices: Task<Void, Never>?
    @ObservationIgnored private var pendingApps: Task<Void, Never>?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var pendingRelease: Task<Void, Never>?
    /// When each control was last moved from Mixer, and the read planned for when it stops.
    @ObservationIgnored private var edits: [ControlKey: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var settling: [ControlKey: Task<Void, Never>] = [:]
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
        engine.onStateChange = { [weak self] state in
            switch state {
            case .idle: self?.setRouting(.idle)
            case .running: self?.setRouting(.running)
            case .failed(let message): self?.setRouting(.failed(message))
            }
        }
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

    private var masterKey: ControlKey { ControlKey(id: defaultOutputID, direction: .output) }
    var masterControl: ControlState { controls[masterKey] ?? ControlState() }
    var masterLimit: Double { defaultOutput.map { limit(.output($0.uid)) } ?? 1 }

    /// Gain Mixer adds on top of the hardware volume; silences devices that have no mute of their own.
    private var masterSoftwareGain: Double {
        if master == 0, !masterControl.hasMute { return 0 }
        return VolumeMath.split(master: master, deviceHasVolume: masterControl.hasVolume).software
    }

    func setMaster(_ value: Double) {
        master = VolumeMath.clamp(value, boostUnlocked: masterLimit > 1)
        if masterControl.hasVolume {
            writeVolume(VolumeMath.split(master: master, deviceHasVolume: true).hardware, masterKey)
            // At its minimum a device still plays faintly (EarPods stop at -60 dB): 0 % also mutes it.
            if masterMuted != (master == 0) { setMasterMuted(master == 0) }
        }
        if let output = defaultOutput { saveLevel(master, for: output, hasVolume: masterControl.hasVolume) }
        updateRouting()
    }

    func setMasterMuted(_ muted: Bool) {
        masterMuted = muted
        writeMute(muted, masterKey)
    }

    // MARK: - Devices

    func control(_ device: AudioDevice, _ direction: AudioDirection) -> ControlState {
        controls[ControlKey(id: device.id, direction: direction)] ?? ControlState()
    }

    /// Level of any output: the current one is the master, the others apply their boost once selected.
    func outputLevel(_ device: AudioDevice) -> Double {
        if device.id == defaultOutputID { return master }
        let state = control(device, .output)
        return restoredLevel(device, hardware: state.hasVolume ? state.volume : nil)
    }

    func setOutputLevel(_ value: Double, for device: AudioDevice) {
        if device.id == defaultOutputID { setMaster(value); return }
        let level = VolumeMath.clamp(value, boostUnlocked: isUnlocked(.output(device.uid)))
        let key = ControlKey(id: device.id, direction: .output)
        let hasVolume = controls[key]?.hasVolume ?? false
        if hasVolume {
            writeVolume(VolumeMath.split(master: level, deviceHasVolume: true).hardware, key)
            writeMute(level == 0, key)
        }
        saveLevel(level, for: device, hasVolume: hasVolume)
    }

    func setInputLevel(_ value: Double, for device: AudioDevice) {
        writeVolume(min(max(value, 0), 1), ControlKey(id: device.id, direction: .input))
    }

    func setMuted(_ muted: Bool, for device: AudioDevice, _ direction: AudioDirection) {
        if direction == .output, device.id == defaultOutputID { setMasterMuted(muted); return }
        writeMute(muted, ControlKey(id: device.id, direction: direction))
    }

    /// Runs a write to the device in the background, dropping older values of the same control.
    func write(_ control: String, to device: DeviceControls, _ change: @escaping @Sendable (DeviceControls) -> Void) {
        edits[ControlKey(id: device.id, direction: device.direction)] = .now
        hardware.submit("\(device.id).\(device.direction).\(control)") { change(device) }
    }

    /// For settings chosen from a menu: applied at once, then shown as the device reports them.
    func changeFormat(_ change: () -> Void) {
        change()
        formatRevision &+= 1
    }

    private func writeVolume(_ value: Double, _ key: ControlKey) {
        guard var state = controls[key], state.hasVolume, abs(state.volume - value) > 0.0005 else { return }
        state.volume = value
        controls[key] = state
        write("volume", to: DeviceControls(id: key.id, direction: key.direction)) { $0.volume = Float(value) }
    }

    private func writeMute(_ muted: Bool, _ key: ControlKey) {
        guard var state = controls[key], state.hasMute, state.muted != muted else { return }
        state.muted = muted
        controls[key] = state
        write("mute", to: DeviceControls(id: key.id, direction: key.direction)) { $0.isMuted = muted }
    }

    private func saveLevel(_ level: Double, for device: AudioDevice, hasVolume: Bool) {
        let saved: Double? = level > 1 || (!hasVolume && level < 1) ? level : nil
        guard outputLevels[device.uid] != saved else { return }
        outputLevels[device.uid] = saved
        scheduleSave()
    }

    /// `hardware` is nil for devices without a volume control.
    private func restoredLevel(_ device: AudioDevice, hardware: Double?) -> Double {
        if let hardware, hardware < 0.999 { return hardware }
        return min(outputLevels[device.uid] ?? hardware ?? 1, limit(.output(device.uid)))
    }

    // MARK: - Applications

    func volume(for app: String) -> Double { appVolumes[app] ?? 1 }
    func isMuted(_ app: String) -> Bool { mutedApps.contains(app) }
    func effectiveGain(for app: String) -> Double { isMuted(app) ? 0 : volume(for: app) }

    func setVolume(_ value: Double, for app: String) {
        let v = VolumeMath.clamp(value, boostUnlocked: isUnlocked(.app(app)))
        let saved: Double? = abs(v - 1) < 0.005 ? nil : v
        guard appVolumes[app] != saved else { return }
        appVolumes[app] = saved
        appsEdited()
    }

    func setMuted(_ muted: Bool, for app: String) {
        if muted { mutedApps.insert(app) } else { mutedApps.remove(app) }
        appsEdited()
    }

    func resetApp(_ app: String) {
        appVolumes[app] = nil
        mutedApps.remove(app)
        appsEdited()
    }

    private func appsEdited() {
        refreshVisibleApps(keepingShown: true)
        scheduleSave()
        updateRouting()
    }

    /// While a fader is moving nothing leaves the list: a paused app dragged to 100 % goes only afterwards.
    private func refreshVisibleApps(keepingShown: Bool) {
        let shown = keepingShown ? Set(visibleApps.map(\.id)) : []
        let next = apps.filter { $0.isPlaying || appVolumes[$0.id] != nil || mutedApps.contains($0.id) || shown.contains($0.id) }
        if next != visibleApps { visibleApps = next }
    }

    /// Routed apps are measured after their fader, the others as they play.
    func peak(app: String) -> Float {
        engine.plan?.apps.contains { $0.appID == app } ?? false ? engine.peak(app: app) : monitor.peak(app: app)
    }

    /// Loudest signal reaching the output.
    var outputPeak: Float {
        visibleApps.filter(\.isPlaying).reduce(engine.outputPeak) { max($0, peak(app: $1.id)) }
    }

    // MARK: - Boost locks

    func isUnlocked(_ target: BoostTarget) -> Bool { unlocked.contains(target.key) }
    func limit(_ target: BoostTarget) -> Double { VolumeMath.limit(boostUnlocked: isUnlocked(target)) }

    /// Locking brings the item back to 100 % when it was above.
    func setUnlocked(_ open: Bool, _ target: BoostTarget) {
        if open { unlocked.insert(target.key) } else { unlocked.remove(target.key) }
        scheduleSave()
        guard !open else { return }
        switch target {
        case .app(let id):
            if volume(for: id) > 1 { setVolume(1, for: id) }
        case .output(let uid):
            if defaultOutput?.uid == uid, master > 1 { setMaster(1) }
            if let level = outputLevels[uid], level > 1 {
                outputLevels[uid] = nil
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

    /// Listens to every playing app, routed or not, so moving a fader never restarts the meters.
    private func updateMonitor() {
        let heard = visibleMeters.isEmpty ? [] : apps.filter(\.isPlaying)
        var plan: RoutePlan?
        if let output = defaultOutput, !heard.isEmpty {
            plan = RoutePlan(outputUID: output.uid, apps: heard.map { .init(appID: $0.id, processObjects: $0.processObjects) }, global: false)
        }
        let blocked = plan != nil && plan != monitor.plan && AudioCapturePermission.status != .authorized
        if metersNeedPermission != blocked { metersNeedPermission = blocked }
        if blocked { requestPermissionOnce() }
        monitor.apply(blocked ? nil : plan, settings: RouteSettings())
    }

    // MARK: - Device effects

    func effects(for device: AudioDevice) -> DeviceEffects { effects[device.uid] ?? DeviceEffects() }

    func updateEffects(for device: AudioDevice, _ change: (inout DeviceEffects) -> Void) {
        var fx = effects(for: device)
        change(&fx)
        guard fx != effects(for: device) else { return }
        effects[device.uid] = fx
        scheduleSave()
        updateRouting()
    }

    // MARK: - Default devices

    func makeDefault(_ device: AudioDevice, _ which: DefaultDevice) {
        which.set(device.id)
        reloadDefaults()
    }

    // MARK: - Routing

    /// What needs processing at this moment.
    private struct Need: Equatable {
        var apps: Set<String> = []
        var global = false
    }

    /// Building taps interrupts the sound for an instant, so whatever was needed stays routed until
    /// the controls have been still for a while. Crossing 100 % back and forth costs nothing.
    @ObservationIgnored private var held = Need()

    private var need: Need {
        guard let output = defaultOutput else { return Need() }
        return Need(apps: Set(apps.filter { abs(effectiveGain(for: $0.id) - 1) > 0.001 }.map(\.id)),
                    global: abs(masterSoftwareGain - 1) > 0.001 || !effects(for: output).isNeutral)
    }

    private func plan(for need: Need) -> RoutePlan? {
        guard let output = defaultOutput else { return nil }
        let tapped = apps.filter { need.apps.contains($0.id) }
        guard !tapped.isEmpty || need.global else { return nil }
        return RoutePlan(outputUID: output.uid,
                         apps: tapped.map { .init(appID: $0.id, processObjects: $0.processObjects) },
                         global: need.global)
    }

    /// What must be routed right now, or `nil` when macOS can play everything untouched.
    func desiredPlan() -> RoutePlan? { plan(for: need) }

    func updateRouting() {
        let need = need
        held.apps.formUnion(need.apps)
        held.global = held.global || need.global
        if held == need { pendingRelease?.cancel() } else { scheduleRelease() }

        let plan = plan(for: held)
        if plan != nil, plan != engine.plan, AudioCapturePermission.status != .authorized {
            engine.stop()                                  // never mute apps we could not hear
            monitor.stop()
            setRouting(.needsPermission)
            requestPermissionOnce()
            return
        }
        if plan == nil { setRouting(.idle) }
        engine.apply(plan, settings: RouteSettings(
            gains: Dictionary(uniqueKeysWithValues: apps.map { ($0.id, Float(effectiveGain(for: $0.id))) }),
            master: Float(masterSoftwareGain),
            effects: defaultOutput.map(effects(for:)) ?? DeviceEffects()))
        updateMonitor()
    }

    private func setRouting(_ state: Routing) {
        if routingState != state { routingState = state }
    }

    private func scheduleRelease() {
        pendingRelease?.cancel()
        pendingRelease = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            held = need
            refreshVisibleApps(keepingShown: false)
            updateRouting()
        }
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
        held = need
        engine.stop()
        monitor.stop()
        updateRouting()
    }

    func shutdown() {
        saveNow()
        hardware.flush()
        engine.stopAndWait()
        monitor.stopAndWait()
    }

    // MARK: - Core Audio notifications

    private func startListening() {
        let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice]
        systemListeners = selectors.compactMap { selector in
            PropertyListener(CA.system, CA.address(selector)) { [weak self] in self?.scheduleDeviceRefresh() }
        }
        if let l = PropertyListener(CA.system, CA.address(kAudioHardwarePropertyProcessObjectList), handler: { [weak self] in self?.scheduleAppRefresh() }) {
            systemListeners.append(l)
        }
    }

    /// Routing itself adds and removes a private device: several notifications become one refresh.
    private func scheduleDeviceRefresh() {
        pendingDevices?.cancel()
        pendingDevices = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            self?.reloadDevices()
        }
    }

    private func reloadDevices() {
        let list = AudioDevice.all()
        if list != devices {
            devices = list
            controls = Dictionary(uniqueKeysWithValues: list.flatMap(Self.keys).map { ($0, ControlState(reading: $0)) })
            deviceListeners = list.flatMap(listeners)
            formatRevision &+= 1
        }
        reloadDefaults()
    }

    private static func keys(_ device: AudioDevice) -> [ControlKey] {
        (device.hasOutput ? [ControlKey(id: device.id, direction: .output)] : [])
            + (device.hasInput ? [ControlKey(id: device.id, direction: .input)] : [])
    }

    private func listeners(_ device: AudioDevice) -> [PropertyListener] {
        var result = [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyBufferFrameSize]
            .map { CA.address($0) }
            .compactMap { PropertyListener(device.id, $0) { [weak self] in self?.formatRevision &+= 1 } }
        for key in Self.keys(device) {
            result += [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute]
                .compactMap { PropertyListener(device.id, CA.address($0, key.direction.scope)) { [weak self] in self?.levelChanged(key) } }
            if let source = PropertyListener(device.id, CA.address(kAudioDevicePropertyDataSource, key.direction.scope), handler: { [weak self] in
                self?.formatRevision &+= 1
                self?.levelChanged(key)
            }) { result.append(source) }
        }
        return result
    }

    private func reloadDefaults() {
        let output = DefaultDevice.output.id, input = DefaultDevice.input.id, system = DefaultDevice.systemOutput.id
        if output != defaultOutputID { defaultOutputID = output; syncMaster(initial: true) }
        if input != defaultInputID { defaultInputID = input }
        if system != systemOutputID { systemOutputID = system }
        updateRouting()
    }

    /// The hardware reports our own writes too, late and one by one: following them would pull the
    /// slider back under the pointer. During a drag it is read only once, when the control is still.
    private func levelChanged(_ key: ControlKey) {
        guard let edited = edits[key], edited.duration(to: .now) < Self.settleTime else { readLevel(key); return }
        guard settling[key] == nil else { return }
        settling[key] = Task { [weak self] in
            while let self, let edited = edits[key], edited.duration(to: .now) < Self.settleTime {
                try? await Task.sleep(for: Self.settleTime)
            }
            self?.settling[key] = nil
            self?.readLevel(key)
        }
    }

    private static let settleTime = Duration.milliseconds(500)

    private func readLevel(_ key: ControlKey) {
        guard controls[key] != nil else { return }
        let state = ControlState(reading: key)
        if controls[key] != state { controls[key] = state }
        levelRevision &+= 1
        guard key.direction == .output else { return }
        if key.id == defaultOutputID {
            syncMaster(initial: false)
        } else if let device = outputDevices.first(where: { $0.id == key.id }), outputLevels[device.uid] != nil,
                  state.hasVolume, state.volume < 0.999 {
            saveLevel(state.volume, for: device, hasVolume: true)
        }
    }

    private func syncMaster(initial: Bool) {
        guard let output = defaultOutput else { return }
        let state = masterControl
        if state.muted != masterMuted { masterMuted = state.muted }
        guard state.hasVolume else {
            if initial { master = restoredLevel(output, hardware: nil) }
            updateRouting()
            return
        }
        let next = initial ? restoredLevel(output, hardware: state.volume)
                           : VolumeMath.masterAfterExternalChange(hardware: state.volume, currentMaster: master)
        if abs(next - master) > 0.004 {
            master = next
            saveLevel(next, for: output, hasVolume: true)
            updateRouting()
        }
    }

    private func scheduleAppRefresh() {
        pendingApps?.cancel()
        pendingApps = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))   // coalesce bursts (browsers spawn many helpers)
            guard !Task.isCancelled else { return }
            self?.reloadApps()
        }
    }

    private func reloadApps() {
        let list = AudioProcesses.apps()
        if list != apps { apps = list }
        let objects = Set(list.flatMap(\.processObjects))
        processListeners = processListeners.filter { objects.contains($0.key) }
        for object in objects where processListeners[object] == nil {
            processListeners[object] = PropertyListener(object, CA.address(kAudioProcessPropertyIsRunningOutput)) { [weak self] in self?.scheduleAppRefresh() }
        }
        refreshVisibleApps(keepingShown: false)
        updateRouting()
    }

    // MARK: - Saving

    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        pendingSave?.cancel()
        defaults.set(Array(unlocked), forKey: Keys.unlocked)
        defaults.set(Array(mutedApps), forKey: Keys.mutedApps)
        defaults.set(outputLevels, forKey: Keys.outputLevels)
        if let data = try? JSONEncoder().encode(appVolumes) { defaults.set(data, forKey: Keys.appVolumes) }
        if let data = try? JSONEncoder().encode(effects) { defaults.set(data, forKey: Keys.effects) }
    }
}
