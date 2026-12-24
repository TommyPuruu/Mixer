import AppKit
import CoreAudio

/// One application (with all its helper processes) known to Core Audio.
struct AudioApp: Identifiable, Equatable {
    let id: String                     // bundle identifier of the user-facing app
    let name: String
    let pid: pid_t
    let processObjects: [AudioObjectID] // every Core Audio process object belonging to it
    let isPlaying: Bool

    /// The macOS service that plays alerts: it has neither a readable name nor an icon.
    var isSystemSounds: Bool { id.hasSuffix("systemsoundserverd") }
}

/// Reads Core Audio's process list and groups helper processes (e.g. browser renderers) under their app.
enum AudioProcesses {
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsible: ResponsibleFn? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFn.self)
    }()

    static func objectList() -> [AudioObjectID] {
        CA.array(CA.system, CA.address(kAudioHardwarePropertyProcessObjectList), as: AudioObjectID.self)
    }

    static func ownProcessObject() -> AudioObjectID? {
        var pid = getpid()
        var address = CA.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(CA.system, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    @MainActor
    static func apps() -> [AudioApp] {
        let me = getpid()
        var groups: [String: (name: String, pid: pid_t, objects: [AudioObjectID], playing: Bool)] = [:]
        for object in objectList() {
            guard let pid = CA.get(object, CA.address(kAudioProcessPropertyPID), as: pid_t.self), pid > 0, pid != me else { continue }
            let playing = (CA.get(object, CA.address(kAudioProcessPropertyIsRunningOutput), as: UInt32.self) ?? 0) != 0
            guard let owner = owningApp(pid: pid, fallbackBundleID: CA.string(object, CA.address(kAudioProcessPropertyBundleID))) else { continue }
            var group = groups[owner.id] ?? (owner.name, owner.pid, [], false)
            group.objects.append(object)
            group.playing = group.playing || playing
            groups[owner.id] = group
        }
        return groups.map { AudioApp(id: $0.key, name: $0.value.name, pid: $0.value.pid, processObjects: $0.value.objects.sorted(), isPlaying: $0.value.playing) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @MainActor
    private static func owningApp(pid: pid_t, fallbackBundleID: String?) -> (id: String, name: String, pid: pid_t)? {
        var candidates = [pid]
        if let responsible, case let owner = responsible(pid), owner > 0, owner != pid { candidates.insert(owner, at: 0) }
        for candidate in candidates {
            if let app = NSRunningApplication(processIdentifier: candidate), app.activationPolicy == .regular,
               let id = app.bundleIdentifier {
                return (id, app.localizedName ?? id, candidate)
            }
        }
        // Helper processes such as "com.google.Chrome.helper": attach them to the regular app with the longest prefix.
        if let bundle = fallbackBundleID, !bundle.isEmpty {
            let regular = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            if let parent = regular.filter({ app in app.bundleIdentifier.map { bundle.hasPrefix($0 + ".") } ?? false })
                .max(by: { ($0.bundleIdentifier?.count ?? 0) < ($1.bundleIdentifier?.count ?? 0) }),
               let id = parent.bundleIdentifier {
                return (id, parent.localizedName ?? id, parent.processIdentifier)
            }
            if bundle.hasSuffix("systemsoundserverd") { return (bundle, "Avvisi di sistema", pid) }
            let app = NSRunningApplication(processIdentifier: pid)
            return (bundle, app?.localizedName ?? bundle.components(separatedBy: ".").last ?? bundle, pid)
        }
        if let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName {
            return ("pid.\(pid)", name, pid)
        }
        return nil
    }
}
