import Foundation

/// "System Audio Recording" permission (Privacy & Security). Process taps deliver silence without it,
/// so Mixer never routes audio until it is granted: otherwise tapped apps would simply go quiet.
enum AudioCapturePermission {
    enum Status { case authorized, denied, undetermined }

    nonisolated(unsafe) private static let service = "kTCCServiceAudioCapture" as CFString
    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    nonisolated(unsafe) private static let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let preflight: PreflightFn? = library.flatMap { dlsym($0, "TCCAccessPreflight") }.map { unsafeBitCast($0, to: PreflightFn.self) }
    private static let requestAccess: RequestFn? = library.flatMap { dlsym($0, "TCCAccessRequest") }.map { unsafeBitCast($0, to: RequestFn.self) }

    static var status: Status {
        guard let preflight else { return .authorized }      // cannot check: let macOS decide
        switch preflight(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .undetermined
        }
    }

    /// Shows the system prompt (only while undetermined) and reports the answer on the main queue.
    @MainActor
    static func request(_ completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard let requestAccess else { completion(true); return }
        requestAccess(service, nil) { granted in
            Task { @MainActor in completion(granted) }
        }
    }
}
