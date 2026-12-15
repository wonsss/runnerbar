import Foundation

/// Runs blocking work (shell commands) away from the main actor. A dispatch queue is used
/// because commands can take minutes, which would starve Swift's own thread pool.
func inBackground<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
    }
}
