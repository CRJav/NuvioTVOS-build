import XCTest
@testable import NuvioTV

/// 2.4 T92 (device check 6, new fault A): a player that stops by itself in a quiet live source was taken for the viewer's
/// pause; the control bar came up and Rejoin stood down. The order of events is the one in the check's exports.
final class LiveTVGlassEnginePauseTests: XCTestCase {
    private final class Item {}
    private typealias Rejoin = LiveTVGlassRejoin

    private let stops = LiveTVGlassEnginePause()
    private let item = Item()

    private func enginePause(_ item: Item?, wantsPlay: Bool = true, ready: Bool = true) -> Bool {
        stops.isEnginePause(enginePaused: true, appWantsPlay: wantsPlay, item: item, itemReady: ready)
    }

    private func watchStep(enginePause: Bool) -> LiveTVGlassRejoinWatchStep {
        Rejoin.rejoinWatchStep(
            sinceTuneInMs: 30_000, bufferAheadSec: 31, sinceLastPollMs: nil,
            pausedSinceOpen: LiveTVGlassEnginePause.viewerPaused(enginePaused: true, enginePause: enginePause)
        )
    }

    /// The export's order: stalled, the item ends, the engine plays it again, it ends again and stays stopped.
    func testTheEndOfAQuietSourceIsNotThePauseOfTheViewer() {
        stops.noteStall(of: item, nowMs: 1_000)
        stops.noteEnd(of: item)
        stops.noteRate(0, named: false, item: item, nowMs: 4_000)
        stops.noteRate(1, named: true, item: item, nowMs: 4_010)
        stops.noteEnd(of: item)
        stops.noteRate(0, named: false, item: item, nowMs: 60_000)
        XCTAssertTrue(enginePause(item))
        XCTAssertEqual(watchStep(enginePause: enginePause(item)), .poll)
    }

    func testAFreshItemIsNotAPause() {
        XCTAssertTrue(enginePause(item, ready: false))
        XCTAssertTrue(enginePause(nil, ready: false))
    }

    func testAStopWithoutAReasonRightAfterAStallIsNotAPause() {
        stops.noteStall(of: item, nowMs: 1_000)
        stops.noteRate(0, named: false, item: item, nowMs: 30_999)
        XCTAssertTrue(enginePause(item))
        stops.noteRate(0, named: false, item: item, nowMs: 31_000)
        XCTAssertFalse(enginePause(item))
    }

    /// The key, the button and a pause from Siri or Control Center are the app's command, also while the item is changed.
    func testTheAppsPauseAlwaysCounts() {
        stops.noteEnd(of: item)
        XCTAssertFalse(enginePause(item, wantsPlay: false))
        XCTAssertFalse(enginePause(Item(), wantsPlay: false, ready: false))
        XCTAssertEqual(watchStep(enginePause: enginePause(item, wantsPlay: false)), .pausedByUser)
    }

    /// An interruption, or a pause pressed in Picture in Picture, stops the player with a reason and no app command.
    func testAStopFromOutsideCounts() {
        stops.noteStall(of: item, nowMs: 1_000)
        stops.noteRate(0, named: true, item: item, nowMs: 2_000)
        XCTAssertFalse(enginePause(item))
        XCTAssertFalse(enginePause(item, ready: false))
        XCTAssertFalse(enginePause(Item()))
    }

    /// The end belongs to the old item: a pause on the one after the reload counts.
    func testTheItemAfterTheReloadStartsClean() {
        stops.noteEnd(of: item)
        stops.noteRate(1, named: true, item: item, nowMs: 5_000)
        let fresh = Item()
        XCTAssertFalse(enginePause(fresh))
    }

    // MARK: 2.4 T100 (device check 7, step 107-E.1)

    private func standsStill(_ item: Item?, enginePaused: Bool, wantsPlay: Bool = true, ready: Bool = true) -> Bool {
        stops.standsStillByItself(enginePaused: enginePaused, appWantsPlay: wantsPlay, item: item, itemReady: ready)
    }

    /// Export e4, 19:37:57 to 19:38:04: the item ends, a fresh one is mounted and gets ready, and the engine seeks back to
    /// the place it held for 3 s. No step of it is a pause, so no control bar.
    func testTheSeekAfterAnItemChangeIsNotAPause() {
        stops.noteStall(of: item, nowMs: 1_000)
        stops.noteEnd(of: item)
        stops.noteRate(0, named: false, item: item, nowMs: 1_010)
        XCTAssertTrue(standsStill(item, enginePaused: true))
        let fresh = Item()
        stops.noteRate(1, named: true, item: fresh, nowMs: 4_000)
        XCTAssertTrue(standsStill(fresh, enginePaused: true, ready: false))
        XCTAssertTrue(standsStill(fresh, enginePaused: false))
    }

    /// Play/Pause in the middle of that seek is the viewer's pause and brings the bar up.
    func testAPauseDuringTheSeekCounts() {
        stops.noteEnd(of: item)
        let fresh = Item()
        stops.noteRate(1, named: true, item: fresh, nowMs: 4_000)
        XCTAssertFalse(standsStill(fresh, enginePaused: false, wantsPlay: false))
        XCTAssertFalse(standsStill(fresh, enginePaused: true, wantsPlay: false))
    }

    /// Siri, or a pause pressed in Picture in Picture, during that seek.
    func testAStopFromOutsideDuringTheSeekCounts() {
        stops.noteRate(0, named: true, item: item, nowMs: 4_000)
        XCTAssertFalse(standsStill(item, enginePaused: false))
        XCTAssertFalse(standsStill(item, enginePaused: true))
    }

    /// A paused engine on a healthy item stays a pause.
    func testAPausedEngineWithoutAStallStaysAPause() {
        stops.noteRate(0, named: false, item: item, nowMs: 90_000)
        XCTAssertFalse(standsStill(item, enginePaused: true))
    }

    func testNothingIsAPauseWhileTheEnginePlays() {
        stops.noteEnd(of: item)
        XCTAssertFalse(stops.isEnginePause(enginePaused: false, appWantsPlay: true, item: item, itemReady: true))
        XCTAssertFalse(LiveTVGlassEnginePause.viewerPaused(enginePaused: false, enginePause: false))
    }
}
