import AudioToolbox
import CoreAudio
import Foundation
import OSLog

/// What has to be routed through Mixer for one output device. When `nil` nothing is tapped and
/// macOS plays audio exactly as usual (zero CPU cost).
struct RoutePlan: Equatable {
    struct AppTap: Equatable {
        let appID: String
        let processObjects: [AudioObjectID]
    }
    var outputUID: String
    var apps: [AppTap]         // apps with their own gain
    var global: Bool           // everything else (needed for master boost and device effects)
}

/// Owns the process taps, the private aggregate device and the I/O callback.
/// Audio from tapped processes is muted at the source, processed by `MXEngine` and played on the output device.
@MainActor
final class RoutingEngine {
    enum State: Equatable { case idle, running, needsPermission, failed(String) }
    private(set) var state: State = .idle
    private(set) var plan: RoutePlan?

    /// Meters only: apps keep playing directly through macOS, and nothing is sent to the output.
    private let listenOnly: Bool
    init(listenOnly: Bool = false) { self.listenOnly = listenOnly }

    private var taps: [AudioObjectID] = []
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var engine: OpaquePointer?
    private var sourceIndex: [String: Int] = [:]
    private var globalIndex: Int?
    private let log = Logger(subsystem: "app.mixer", category: "routing")

    /// Applies `plan`, rebuilding the graph only when its shape changes.
    func apply(_ newPlan: RoutePlan?, params: (inout MXParams, _ sourceIndex: [String: Int], _ globalIndex: Int?) -> Void) {
        if newPlan != plan {
            teardown()
            plan = newPlan
            if let newPlan { build(newPlan) }
        }
        updateParams(params)
    }

    func updateParams(_ fill: (inout MXParams, [String: Int], Int?) -> Void) {
        guard let engine else { return }
        var p = MXParams()
        MXParamsInitDefault(&p)
        p.sourceCount = Int32(taps.count)
        withUnsafeMutableBytes(of: &p.sourceBuffers) { raw in
            let b = raw.bindMemory(to: Int32.self)
            for (i, count) in tapBufferCounts.enumerated() where i < b.count { b[i] = Int32(count) }
        }
        fill(&p, sourceIndex, globalIndex)
        MXEngineSetParams(engine, &p)
    }

    func peak(app: String) -> Float {
        guard let engine, let i = sourceIndex[app] else { return 0 }
        return MXEngineReadPeak(engine, Int32(i))
    }
    var outputPeak: Float { engine.map { MXEngineReadPeak($0, -1) } ?? 0 }

    // MARK: - Build / teardown

    private var tapBufferCounts: [Int] = []

    private func build(_ plan: RoutePlan) {
        guard let output = AudioDevice.all().first(where: { $0.uid == plan.outputUID }) else {
            state = .failed("Dispositivo di uscita non disponibile"); return
        }
        var descriptions: [(CATapDescription, String?)] = []
        for app in plan.apps.prefix(Int(MX_MAX_SOURCES) - 1) where !app.processObjects.isEmpty {
            let d = CATapDescription(stereoMixdownOfProcesses: app.processObjects)
            descriptions.append((d, app.appID))
        }
        if plan.global {
            guard let me = AudioProcesses.ownProcessObject() else {
                state = .failed("Impossibile identificare il processo di Mixer"); return
            }
            let excluded = [me] + plan.apps.flatMap(\.processObjects)
            descriptions.append((CATapDescription(stereoGlobalTapButExcludeProcesses: excluded), nil))
        }
        guard !descriptions.isEmpty else { state = .idle; return }

        var tapUIDs: [String] = []
        for (index, (description, appID)) in descriptions.enumerated() {
            description.uuid = UUID()
            description.name = "Mixer \(appID ?? "sistema")"
            description.isPrivate = true
            description.muteBehavior = listenOnly ? .unmuted : .mutedWhenTapped
            description.deviceUID = output.uid
            var tap = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateProcessTap(description, &tap)
            guard status == noErr, tap != kAudioObjectUnknown else {
                log.error("Process tap failed: \(status)")
                teardown()
                state = .failed("macOS non ha consentito di acquisire l'audio (errore \(status)). Controlla Privacy e sicurezza › Registrazione audio.")
                return
            }
            taps.append(tap)
            tapUIDs.append(description.uuid.uuidString)
            let format = CA.get(tap, CA.address(kAudioTapPropertyFormat), as: AudioStreamBasicDescription.self)
            let nonInterleaved = (format?.mFormatFlags ?? 0) & kAudioFormatFlagIsNonInterleaved != 0
            tapBufferCounts.append(nonInterleaved ? Int(format?.mChannelsPerFrame ?? 2) : 1)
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
        guard status == noErr else { fail("Creazione del dispositivo aggregato non riuscita (\(status))"); return }

        let rate = CA.get(aggregate, CA.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self) ?? 48000
        guard let engine = MXEngineCreate(rate) else { fail("Memoria insufficiente"); return }
        self.engine = engine
        updateParams { _, _, _ in }

        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, nil,
                                                   listenOnly ? Self.meterBlock(engine) : Self.renderBlock(engine))
        guard status == noErr else { fail("Callback audio non disponibile (\(status))"); return }
        status = AudioDeviceStart(aggregate, procID)
        guard status == noErr else { fail("Avvio audio non riuscito (\(status))"); return }
        state = .running
        log.info("Routing \(descriptions.count) tap(s) to \(output.name, privacy: .public) at \(rate) Hz")
    }

    /// Built outside the main actor: the block runs on Core Audio's real-time thread and must not
    /// carry actor isolation checks (or any allocation / locking).
    nonisolated private static func renderBlock(_ engine: OpaquePointer) -> AudioDeviceIOBlock {
        { _, input, _, output, _ in MXEngineRender(engine, input, output) }
    }

    /// Reads the levels and leaves the output silent.
    nonisolated private static func meterBlock(_ engine: OpaquePointer) -> AudioDeviceIOBlock {
        { _, input, _, output, _ in
            MXEngineRender(engine, input, output)
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
        }
    }

    private func fail(_ message: String) {
        teardown()
        state = .failed(message)
    }

    /// Stops routing: macOS plays every app directly again.
    func stop() {
        teardown()
        plan = nil
    }

    private func teardown() {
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
        tapBufferCounts = []
        sourceIndex = [:]
        globalIndex = nil
        if let engine { MXEngineDestroy(engine) }   // the I/O proc is stopped, so nothing renders any more
        engine = nil
        state = .idle
    }
}
