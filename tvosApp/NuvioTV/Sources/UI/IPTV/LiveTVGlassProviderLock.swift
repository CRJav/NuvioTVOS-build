import Foundation

/// 2.5 T6: one provider is refreshed by one job at a time, its channels and guide or its films (Android
/// `LiveTvProviderRefreshLock`): many accounts allow a single connection. Lives as long as the process.
@MainActor final class LiveTVGlassProviderLock {
    typealias Key = LiveTVGlassReloader.Key

    static let shared = LiveTVGlassProviderLock()

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private var held: Set<Key> = []
    /// First come, first served.
    private var waiters: [Key: [Waiter]] = [:]

    /// Returns once the caller holds the provider; it must `release` it. Throws `CancellationError` when the task is
    /// cancelled before that, and then holds nothing.
    func acquire(_ key: Key) async throws {
        try Task.checkCancellation()
        guard held.contains(key) else {
            held.insert(key)
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters[key, default: []].append(Waiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { @MainActor in self.stopWaiting(id, for: key) }
        }
        // Cancelled right after its turn came.
        guard !Task.isCancelled else {
            release(key)
            throw CancellationError()
        }
    }

    /// Hands the provider to the next one waiting.
    func release(_ key: Key) {
        guard var waiting = waiters[key], !waiting.isEmpty else {
            held.remove(key)
            return
        }
        let next = waiting.removeFirst()
        waiters[key] = waiting.isEmpty ? nil : waiting
        next.continuation.resume()
    }

    func isHeld(_ key: Key) -> Bool { held.contains(key) }

    private func stopWaiting(_ id: UUID, for key: Key) {
        guard var waiting = waiters[key], let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiting.remove(at: index)
        waiters[key] = waiting.isEmpty ? nil : waiting
        waiter.continuation.resume(throwing: CancellationError())
    }
}
