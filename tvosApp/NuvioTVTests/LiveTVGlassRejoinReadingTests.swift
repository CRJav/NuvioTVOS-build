import XCTest
@testable import NuvioTV

/// 2.4 T87: "Rejoin after a cold start" never read the clients on live TV: its rule wants more than 15 s ahead and it was
/// given only the few seconds the system player holds. The watch, fed with all that is downloaded. The takeover's numbers
/// are device check 5's own.
final class LiveTVGlassRejoinReadingTests: XCTestCase {
    private typealias Rejoin = LiveTVGlassRejoin

    private func downloadedSec(player: Int64, position: Double, edge: Double?, target: Double? = 3) -> Int64 {
        LiveTVGlassTuneInRules.downloadedAheadMs(
            playerAheadMs: player, positionSec: position, liveEdgeSec: edge, targetDurationSec: target
        ) / 1_000
    }

    private func step(ahead: Int64, paused: Bool = false, wasLow: Bool = false) -> LiveTVGlassRejoinWatchStep {
        Rejoin.rejoinWatchStep(
            sinceTuneInMs: 5_000, bufferAheadSec: ahead, sinceLastPollMs: nil, pausedSinceOpen: paused, wasLow: wasLow
        )
    }

    private func decision(ahead: Int64, clients: Int?, enabled: Bool = true, done: Bool = false, limit: Int? = 5)
        -> LiveTVGlassRejoinDecision {
        Rejoin.rejoinDecision(
            enabled: enabled, alreadyRejoinedThisTune: done, bufferAheadSec: ahead, clientCount: clients,
            providerMaxConnections: limit
        )
    }

    /// The takeover of the check: 27 s downloaded, 5 s of it in the player.
    func testReadsTheClientsOnWhatIsDownloaded() {
        let ahead = downloadedSec(player: 5_000, position: 5.83, edge: 24.46)
        XCTAssertEqual(ahead, 27)
        XCTAssertEqual(step(ahead: ahead), .poll)
        XCTAssertEqual(step(ahead: 5), .bufferLow)
    }

    /// Another viewer is what the reopen needs; alone, or with a count that cannot be read, nothing is done.
    func testReopensOnlyBesideAnotherViewer() {
        XCTAssertEqual(decision(ahead: 27, clients: 2), .rejoin)
        XCTAssertEqual(decision(ahead: 27, clients: 1), .skipNoOtherClient)
        XCTAssertEqual(decision(ahead: 27, clients: nil), .skipClientsUnknown)
        XCTAssertEqual(decision(ahead: 27, clients: 2, limit: 1), .skipOneStreamProvider)
    }

    func testOffDoneOrPausedStops() {
        XCTAssertEqual(decision(ahead: 27, clients: 2, enabled: false), .skipSettingOff)
        XCTAssertEqual(decision(ahead: 27, clients: 2, done: true), .skipAlreadyDone)
        XCTAssertEqual(step(ahead: 27, paused: true), .pausedByUser)
    }

    /// Close to the live edge only 13 s are downloaded: under the rule, as before.
    func testStaysIdleAtFifteenSecondsOrLess() {
        XCTAssertEqual(step(ahead: downloadedSec(player: 4_700, position: 59.53, edge: 64.51)), .bufferLow)
        XCTAssertEqual(step(ahead: 15), .bufferLow)
        XCTAssertEqual(step(ahead: 16), .poll)
        XCTAssertEqual(step(ahead: 17, wasLow: true), .bufferLow)
    }

    /// With no live edge (the other routes) the player's own reading stands.
    func testKeepsThePlayersReadingWithoutALiveEdge() {
        XCTAssertEqual(step(ahead: downloadedSec(player: 5_000, position: 10, edge: nil)), .bufferLow)
    }
}
