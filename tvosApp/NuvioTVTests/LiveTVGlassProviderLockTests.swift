import XCTest
@testable import NuvioTV

/// 2.5 T6: one job at a time per provider.
@MainActor final class LiveTVGlassProviderLockTests: XCTestCase {
    private let key = LiveTVGlassProviderLock.Key(profileID: "p", sourceID: UUID())

    func testFirstComeFirstServed() async throws {
        let lock = LiveTVGlassProviderLock()
        var order: [Int] = []
        try await lock.acquire(key)
        var tasks: [Task<Void, Error>] = []
        for number in 1...3 {
            tasks.append(Task {
                try await lock.acquire(key)
                order.append(number)
                await Task.yield()
                lock.release(key)
            })
            await settle()
        }
        XCTAssertEqual(order, [])
        lock.release(key)
        for task in tasks { try await task.value }
        XCTAssertEqual(order, [1, 2, 3])
        try await lock.acquire(key)
        lock.release(key)
    }

    func testAnotherProviderDoesNotWait() async throws {
        let lock = LiveTVGlassProviderLock()
        try await lock.acquire(key)
        try await lock.acquire(.init(profileID: "p", sourceID: UUID()))
        try await lock.acquire(.init(profileID: "q", sourceID: key.sourceID))
    }

    func testCancelledWhileWaitingLeavesTheOthersInTheQueue() async throws {
        let lock = LiveTVGlassProviderLock()
        var order: [String] = []
        try await lock.acquire(key)
        let first = Task { try await lock.acquire(key); order.append("first"); lock.release(key) }
        await settle()
        let second = Task { try await lock.acquire(key); order.append("second"); lock.release(key) }
        await settle()
        first.cancel()
        let result = await first.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(order, [])
        lock.release(key)
        try await second.value
        XCTAssertEqual(order, ["second"])
    }

    func testCancelledBeforeOrJustAfterItsTurnHoldsNothing() async throws {
        let lock = LiveTVGlassProviderLock()
        let before = Task { try await lock.acquire(key) }
        before.cancel()
        _ = await before.result
        try await lock.acquire(key)
        let after = Task { try await lock.acquire(key) }
        await settle()
        lock.release(key)
        after.cancel()
        _ = await after.result
        let next = Task { try await lock.acquire(key) }
        try await next.value
    }
}
