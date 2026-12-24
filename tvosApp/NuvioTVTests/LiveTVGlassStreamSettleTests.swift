import XCTest
@testable import NuvioTV

/// Device check 5 new fault 5: Replace opened the new channel 18-30 ms after the old one's stop, before the server had
/// seen the old connection close.
final class LiveTVGlassStreamSettleTests: XCTestCase {
    private typealias Settle = LiveTVGlassStreamSettle

    private func tileStep(_ elapsed: TimeInterval, pending: Int = 0) -> Settle.Step {
        Settle.step(elapsed: elapsed, pending: pending, minimumSeconds: Settle.serverCloseSeconds)
    }

    /// The two Replaces of the check: closed in the app after 30 ms and 18 ms.
    func testTileOpenStillWaitsWhenTheAppHasJustClosed() {
        XCTAssertEqual(tileStep(0.018), .wait(Settle.pollSeconds))
        XCTAssertEqual(tileStep(0.030), .wait(Settle.pollSeconds))
    }

    func testTileOpenGoesOutOnceTheMinimumPassed() {
        XCTAssertEqual(tileStep(Settle.serverCloseSeconds), .closed)
        XCTAssertEqual(tileStep(1.5), .closed)
    }

    func testLastWaitEndsAtTheMinimum() {
        guard case .wait(let seconds) = tileStep(Settle.serverCloseSeconds - 0.01) else {
            return XCTFail("the minimum has not passed yet")
        }
        XCTAssertEqual(seconds, 0.01, accuracy: 0.000_1)
    }

    func testPendingCloseHoldsPastTheMinimumUpToTheCap() {
        XCTAssertEqual(tileStep(1.5, pending: 1), .wait(Settle.pollSeconds))
        XCTAssertEqual(tileStep(Settle.capSeconds, pending: 1), .capped)
    }

    /// A stop long ago (an Add with nothing stopped before it) costs nothing.
    func testOldStopDoesNotDelayAnOpen() {
        XCTAssertEqual(tileStep(60), .capped)
    }

    /// Every other glass open keeps its rule: it waits for the app's own close only.
    func testOpenWithoutAMinimumWaitsOnlyForTheAppsClose() {
        XCTAssertEqual(Settle.step(elapsed: 0.018, pending: 0, minimumSeconds: 0), .closed)
        XCTAssertEqual(Settle.step(elapsed: 0.018, pending: 1, minimumSeconds: 0), .wait(Settle.pollSeconds))
    }

    /// A second Replace, Menu or leaving cancels the open's task: the wait ends at once, not after the minimum.
    func testCancelledWaitReturnsEarly() async {
        let start = Settle.nowUptime
        let task = Task {
            await Settle.waitRemainder(since: start, minimumSeconds: Settle.serverCloseSeconds)
            return Task.isCancelled
        }
        task.cancel()
        let cancelled = await task.value
        XCTAssertTrue(cancelled)
        XCTAssertLessThan(Settle.nowUptime - start, Settle.serverCloseSeconds)
    }
}
