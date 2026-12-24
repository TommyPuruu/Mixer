import Foundation
import os

/// Sends values to the audio hardware off the main thread. A device can take tens of milliseconds
/// to accept a volume, far longer than the time between two slider movements, so only the newest
/// value of each control is written.
final class HardwareWriter: Sendable {
    typealias Write = @Sendable () -> Void
    private let queue = DispatchQueue(label: "app.mixer.hardware", qos: .userInitiated)
    private let pending = OSAllocatedUnfairLock<[String: Write]>(initialState: [:])

    func submit(_ control: String, _ write: @escaping Write) {
        let queued = pending.withLock { $0.updateValue(write, forKey: control) != nil }
        guard !queued else { return }
        queue.async { [pending] in pending.withLock { $0.removeValue(forKey: control) }?() }
    }

    /// Waits for everything submitted so far.
    func flush() { queue.sync {} }
}
