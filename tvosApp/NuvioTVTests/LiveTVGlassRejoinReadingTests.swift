import UIKit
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

    // MARK: 2.4 T93 (device check 6, 106-6a)

    private let own = "192.168.1.100"

    /// One read `age` seconds after this device's open at 1000 (and `laterOpen`, if any).
    private func read(age: Double, laterOpen: Double? = nil, connectedAt: [Double?], ips: [String?], minAhead: Int64 = 15)
        -> LiveTVGlassRejoinDecision {
        let opens = [1_000] + (laterOpen.map { [$0] } ?? [])
        return Rejoin.rejoinWatchDecision(
            enabled: true, alreadyRejoinedThisTune: false, bufferAheadSec: 18, connectedAtEpochSec: connectedAt,
            ownOpensEpochSec: opens, ownOpenAgesSec: opens.map { 1_000 + age - $0 }, providerMaxConnections: 12,
            limitMustBeKnown: true, ipAddresses: ips, ownAddresses: [own], minAheadSec: minAhead
        )
    }

    /// The try of 14:54: the other viewer came 2 s after this device's open. The reads at 6 and 17 s cannot tell the two
    /// apart; the next one, 10 s on, can. The full screen was left at 21 s, before it.
    func testTheNextReadTellsTheClientsApart() {
        let connected: [Double?] = [1_001, 1_002]
        let ips: [String?] = [own, "192.168.1.101"]
        XCTAssertEqual(read(age: 6, connectedAt: connected, ips: ips), .skipClientsUnknown)
        XCTAssertEqual(read(age: 17, connectedAt: connected, ips: ips), .skipClientsUnknown)
        XCTAssertEqual(
            Rejoin.rejoinWatchStep(sinceTuneInMs: 27_000, bufferAheadSec: 18, sinceLastPollMs: 10_000), .poll
        )
        XCTAssertEqual(read(age: 27, connectedAt: connected, ips: ips), .rejoin)
    }

    /// This device's reconnect is listed twice for a moment: on its own address, or on another one right at the open.
    func testTheOwnReconnectIsNeverAnotherViewer() {
        let connected: [Double?] = [1_001, 1_026]
        XCTAssertEqual(read(age: 27, laterOpen: 1_025, connectedAt: connected, ips: [own, own]), .skipNoOtherClient)
        XCTAssertEqual(
            read(age: 27, laterOpen: 1_025, connectedAt: connected, ips: [own, "192.168.1.102"]), .skipClientsUnknown
        )
    }

    /// Review 14, 1: with a long target duration a stream near live already reads over 15 s, and a reopen gains nothing.
    func testReopensOnlyWithSomethingToGain() {
        XCTAssertEqual([nil, 2, 3, 5, 6].map { Rejoin.rejoinMinAheadSec(targetDurationSec: $0) }, [15, 15, 15, 21, 24])
        // 5 s target duration: held back 15 s and up to 6 s delivered in one lump.
        let nearLive = Rejoin.rejoinMinAheadSec(targetDurationSec: 5)
        for ahead: Int64 in [16, 18, 21] {
            XCTAssertEqual(
                Rejoin.rejoinWatchStep(
                    sinceTuneInMs: 5_000, bufferAheadSec: ahead, sinceLastPollMs: nil, minAheadSec: nearLive
                ),
                .bufferLow
            )
        }
        XCTAssertEqual(read(age: 27, connectedAt: [1_001, 1_010], ips: [own, "192.168.1.101"], minAhead: nearLive), .skipBufferSmall)
        // Check 5's channel with 6 s target duration: 28 s ahead, 10 s to gain.
        XCTAssertEqual(
            Rejoin.rejoinDecision(
                enabled: true, alreadyRejoinedThisTune: false, bufferAheadSec: 28, clientCount: 2,
                providerMaxConnections: 12, minAheadSec: Rejoin.rejoinMinAheadSec(targetDurationSec: 6)
            ),
            .rejoin
        )
    }

    /// The export's lines: the newest of each kind, for the last tune-in that had one.
    func testKeepsTheLastTuneInsLines() {
        let last = LiveTVGlassRejoinLast()
        let first = UUID()
        let second = UUID()
        XCTAssertTrue(last.exportLines().isEmpty)
        last.note(.reopened(.refused), tuneIn: first)
        last.note(.idle(aheadSec: 14, needSec: 15), tuneIn: second)
        last.note(.idle(aheadSec: 13, needSec: 15), tuneIn: second)
        last.note(
            .decision(.skipClientsUnknown, rule: nil, aheadSec: 17, needSec: 15, clients: 2, own: nil, other: nil),
            tuneIn: second
        )
        XCTAssertEqual(last.exportLines().map(\.text), [
            "watch=idle ahead=13s need=over 15s",
            "decision=SKIP_CLIENTS_UNKNOWN rule=unknown ahead=17s need=over 15s clients=2 ownClients=unreadable otherClients=unreadable"
        ])
        last.note(.decision(.rejoin, rule: .ip, aheadSec: 18, needSec: 15, clients: 2, own: 1, other: 1), tuneIn: second)
        last.note(.reopening(retry: false), tuneIn: second)
        last.note(.reopened(.picture), tuneIn: second)
        XCTAssertEqual(last.exportLines().map(\.text).suffix(2), [
            "decision=REJOIN rule=ip ahead=18s need=over 15s clients=2 ownClients=1 otherClients=1",
            "reopen=done outcome=PICTURE"
        ])
    }

    /// Control Center in the 2 s break: the app is inactive, not left, so the reopen goes on.
    @MainActor
    func testControlCenterIsNotTheBackground() {
        XCTAssertFalse(PlayerViewModel.liveTVGlassRejoinInBackground(.active))
        XCTAssertFalse(PlayerViewModel.liveTVGlassRejoinInBackground(.inactive))
        XCTAssertTrue(PlayerViewModel.liveTVGlassRejoinInBackground(.background))
    }
}
