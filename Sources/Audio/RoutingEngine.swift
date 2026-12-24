import AudioToolbox
import CoreAudio
import Foundation
import OSLog
import os

/// What has to be routed through Mixer for one output device. When `nil` nothing is tapped and
/// macOS plays audio exactly as usual (zero CPU cost).
struct RoutePlan: Equatable, Sendable {
    struct AppTap: Equatable, Sendable {
        let appID: String
        let processObjects: [AudioObjectID]
    }
    var outputUID: String
    var apps: [AppTap]         // apps with their own gain
    var global: Bool           // everything else (needed for master boost and device effects)
}

/// Values that change while the graph keeps running.
struct RouteSettings: Equatable, Sendable {
    var gains: [String: Float] = [:]
    var master: Float = 1
    var effects = DeviceEffects()
}

/// Main-thread face of the audio graph. Building or removing taps takes up to a few hundred
/// milliseconds, so it happens on a background queue; only the newest plan is ever built.
@MainActor
final class RoutingEngine {
    enum State: Equatable, Sendable { case idle, running, failed(String) }
    private(set) var plan: RoutePlan?
    var onStateChange: ((State) -> Void)?

    private let graph: RoutingGraph
    private let queue = DispatchQueue(label: "app.mixer.routing", qos: .userInitiated)
    private let latest = OSAllocatedUnfairLock(initialState: 0)
    private var settings: RouteSettings?

    /// `listenOnly`: meters only. Apps keep playing directly through macOS and nothing is sent to the output.
    init(listenOnly: Bool = false) { graph = RoutingGraph(listenOnly: listenOnly) }

    func apply(_ newPlan: RoutePlan?, settings newSettings: RouteSettings) {
        if newSettings != settings {
            settings = newSettings
            graph.update(newSettings)
        }
        guard newPlan != plan else { return }
        plan = newPlan
        rebuild(newPlan)
    }

    /// Stops routing: macOS plays every app directly again.
    func stop() {
        plan = nil
        rebuild(nil)
    }

    /// Same as `stop`, but returns only when the audio is back in macOS's hands (used when quitting).
    func stopAndWait() {
        plan = nil
        latest.withLock { $0 += 1 }
        queue.sync { graph.teardown() }
    }

    func peak(app: String) -> Float { graph.peak(app: app) }
    var outputPeak: Float { graph.outputPeak }

    private func rebuild(_ plan: RoutePlan?) {
        let ticket = latest.withLock { $0 += 1; return $0 }
        queue.async { [weak self, graph, latest] in
            guard latest.withLock({ $0 }) == ticket else { return }     // superseded while waiting
            let state = graph.rebuild(plan)
            Task { @MainActor in
                guard let self, latest.withLock({ $0 }) == ticket else { return }
                self.onStateChange?(state)
            }
        }
    }
}

/// Owns the process taps, the private aggregate device and the I/O callback.
/// Audio from tapped processes is muted at the source, processed by `MXEngine` and played on the output device.
/// Core Audio objects are touched only on the engine's queue; what the UI reads or changes sits behind `live`.
private final class RoutingGraph: @unchecked Sendable {
    private struct Live {
        var engine: OpaquePointer?
        var sourceIndex: [String: Int] = [:]
        var globalIndex: Int?
        var tapBufferCounts: [Int] = []
        var settings = RouteSettings()
    }

    private let live = OSAllocatedUnfairLock(uncheckedState: Live())
    private let listenOnly: Bool
    private var taps: [AudioObjectID] = []
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let log = Logger(subsystem: "app.mixer", category: "routing")

    init(listenOnly: Bool) { self.listenOnly = listenOnly }

    // MARK: - Any thread

    func update(_ settings: RouteSettings) {
        live.withLockUnchecked { live in
            live.settings = settings
            Self.push(live)
        }
    }

    func peak(app: String) -> Float {
        live.withLockUnchecked { live in
            guard let engine = live.engine, let i = live.sourceIndex[app] else { return 0 }
            return MXEngineReadPeak(engine, Int32(i))
        }
    }

    var outputPeak: Float { live.withLockUnchecked { $0.engine.map { MXEngineReadPeak($0, -1) } ?? 0 } }

    private static func push(_ live: Live) {
        guard let engine = live.engine else { return }
        var p = MXParams()
        MXParamsInitDefault(&p)
        p.sourceCount = Int32(live.tapBufferCounts.count)
        withUnsafeMutableBytes(of: &p.sourceBuffers) { raw in
            let b = raw.bindMemory(to: Int32.self)
            for (i, count) in live.tapBufferCounts.enumerated() where i < b.count { b[i] = Int32(count) }
        }
        for (app, i) in live.sourceIndex { p.setSourceGain(i, live.settings.gains[app] ?? 1) }
        if let global = live.globalIndex { p.setSourceGain(global, 1) }
        p.masterGain = live.settings.master
        live.settings.effects.write(into: &p)
        MXEngineSetParams(engine, &p)
    }

    // MARK: - Engine queue

    func rebuild(_ plan: RoutePlan?) -> RoutingEngine.State {
        teardown()
        guard let plan else { return .idle }
        do {
            return try build(plan) ? .running : .idle
        } catch {
            teardown()
            log.error("Routing failed: \(error.message, privacy: .public)")
            return .failed(error.message)
        }
    }

    private struct Failure: Error { let message: String }

    /// False when the plan has nothing to tap.
    private func build(_ plan: RoutePlan) throws(Failure) -> Bool {
        guard let output = AudioDevice.all().first(where: { $0.uid == plan.outputUID }) else {
            throw Failure(message: "Dispositivo di uscita non disponibile")
        }
        var descriptions: [(CATapDescription, String?)] = []
        for app in plan.apps.prefix(Int(MX_MAX_SOURCES) - 1) where !app.processObjects.isEmpty {
            descriptions.append((CATapDescription(stereoMixdownOfProcesses: app.processObjects), app.appID))
        }
        if plan.global {
            guard let me = AudioProcesses.ownProcessObject() else {
                throw Failure(message: "Impossibile identificare il processo di Mixer")
            }
            let excluded = [me] + plan.apps.flatMap(\.processObjects)
            descriptions.append((CATapDescription(stereoGlobalTapButExcludeProcesses: excluded), nil))
        }
        guard !descriptions.isEmpty else { return false }

        var tapUIDs: [String] = [], bufferCounts: [Int] = [], sourceIndex: [String: Int] = [:], globalIndex: Int?
        for (index, (description, appID)) in descriptions.enumerated() {
            description.uuid = UUID()
            description.name = "Mixer \(appID ?? "sistema")"
            description.isPrivate = true
            description.muteBehavior = listenOnly ? .unmuted : .mutedWhenTapped
            description.deviceUID = output.uid
            var tap = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateProcessTap(description, &tap)
            guard status == noErr, tap != kAudioObjectUnknown else {
                throw Failure(message: "macOS non ha consentito di acquisire l'audio (errore \(status)). Controlla Privacy e sicurezza › Registrazione audio.")
            }
            taps.append(tap)
            tapUIDs.append(description.uuid.uuidString)
            let format = CA.get(tap, CA.address(kAudioTapPropertyFormat), as: AudioStreamBasicDescription.self)
            let nonInterleaved = (format?.mFormatFlags ?? 0) & kAudioFormatFlagIsNonInterleaved != 0
            bufferCounts.append(nonInterleaved ? Int(format?.mChannelsPerFrame ?? 2) : 1)
            if let appID { sourceIndex[appID] = index } else { globalIndex = index }
        }

        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Mixer",
            kAudioAggregateDeviceUIDKey: AudioDevice.privateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: output.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid]],
            kAudioAggregateDeviceTapListKey: tapUIDs.map { [kAudioSubTapUIDKey: $0, kAudioSubTapDriftCompensationKey: true] },
        ]
        var status = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate)
        guard status == noErr else { throw Failure(message: "Creazione del dispositivo aggregato non riuscita (\(status))") }

        let rate = CA.get(aggregate, CA.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self) ?? 48000
        guard let engine = MXEngineCreate(rate) else { throw Failure(message: "Memoria insufficiente") }
        live.withLockUnchecked { live in
            live.engine = engine
            live.sourceIndex = sourceIndex
            live.globalIndex = globalIndex
            live.tapBufferCounts = bufferCounts
            Self.push(live)                               // start at the current levels, not at 100 %
        }

        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, nil,
                                                   listenOnly ? Self.meterBlock(engine) : Self.renderBlock(engine))
        guard status == noErr else { throw Failure(message: "Callback audio non disponibile (\(status))") }
        status = AudioDeviceStart(aggregate, procID)
        guard status == noErr else { throw Failure(message: "Avvio audio non riuscito (\(status))") }
        log.info("Routing \(descriptions.count) tap(s) to \(output.name, privacy: .public) at \(rate) Hz")
        return true
    }

    /// The block runs on Core Audio's real-time thread: no allocation, no locking.
    private static func renderBlock(_ engine: OpaquePointer) -> AudioDeviceIOBlock {
        { _, input, _, output, _ in MXEngineRender(engine, input, output) }
    }

    /// Reads the levels and leaves the output silent.
    private static func meterBlock(_ engine: OpaquePointer) -> AudioDeviceIOBlock {
        { _, input, _, output, _ in
            MXEngineRender(engine, input, output)
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
        }
    }

    func teardown() {
        if aggregate != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregate, procID)
                AudioDeviceDestroyIOProcID(aggregate, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregate)
        }
        procID = nil
        aggregate = AudioObjectID(kAudioObjectUnknown)
        for tap in taps { AudioHardwareDestroyProcessTap(tap) }
        taps = []
        let engine = live.withLockUnchecked { live in
            let engine = live.engine
            live = Live(settings: live.settings)
            return engine
        }
        if let engine { MXEngineDestroy(engine) }   // the I/O proc is stopped and the UI can no longer reach it
    }
}
