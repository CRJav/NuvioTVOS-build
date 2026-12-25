import XCTest
@testable import NuvioTV

/// Device check 5 new fault 7: "Catch up after tune-in" never started, because it read only the few seconds the system
/// player holds and not the rest already downloaded. The numbers are the check's own.
final class LiveTVGlassCatchUpTests: XCTestCase {
    private typealias Rules = LiveTVGlassTuneInRules

    private func downloadedMs(player: Int64, position: Double, edge: Double?, target: Double? = 3) -> Int64 {
        Rules.downloadedAheadMs(playerAheadMs: player, positionSec: position, liveEdgeSec: edge, targetDurationSec: target)
    }

    /// First channel of the check, at the takeover: 27.6 s downloaded, about 5 s of it in the player.
    func testStartsOnWhatIsDownloaded() {
        let ahead = downloadedMs(player: 5_000, position: 5.83, edge: 24.46)
        XCTAssertEqual(ahead, 27_630)
        XCTAssertTrue(Rules.catchUpSpeedShouldStart(bufferAheadSec: ahead / 1_000))
        XCTAssertFalse(Rules.catchUpSpeedShouldStart(bufferAheadSec: 5))
    }

    /// Second channel: only 5 s behind the player's live edge, still 14 s downloaded.
    func testStartsCloseToThePlayersLiveEdge() {
        let ahead = downloadedMs(player: 4_700, position: 59.53, edge: 64.51)
        XCTAssertEqual(ahead, 13_980)
        XCTAssertTrue(Rules.catchUpSpeedShouldStart(bufferAheadSec: ahead / 1_000))
    }

    /// The end rule is unchanged and can be reached: past the live edge the reading falls under the target.
    func testEndsUnderTheTarget() {
        XCTAssertFalse(Rules.catchUpSpeedIsDone(bufferAheadSec: downloadedMs(player: 4_000, position: 100, edge: 99) / 1_000))
        XCTAssertTrue(Rules.catchUpSpeedIsDone(bufferAheadSec: downloadedMs(player: 4_000, position: 100, edge: 98.9) / 1_000))
    }

    func testKeepsThePlayersReadingWithoutALiveEdge() {
        XCTAssertEqual(downloadedMs(player: 12_000, position: 10, edge: nil), 12_000)
        XCTAssertEqual(downloadedMs(player: 12_000, position: 10, edge: 20, target: nil), 12_000)
        XCTAssertEqual(downloadedMs(player: 12_000, position: 10, edge: 20, target: 0), 12_000)
    }

    /// An edge reported late never lowers the reading below what the player holds.
    func testNeverBelowThePlayersReading() {
        XCTAssertEqual(downloadedMs(player: 4_000, position: 60, edge: 10), 4_000)
    }

    /// Device check 6, 106-6 (a), ESPN Deportes: AAC copied unchanged got Dolby's jump rule and never sped up.
    func testCopiedAudioTheSystemDecodesSpeedsUp() {
        for codec in ["aac", "AAC", "flac", "alac"] {
            let path = Rules.audioPath(copiedUnchanged: true, codec: codec)
            XCTAssertEqual(Rules.catchUpMethodFor(enabled: true, path: path), .speed, codec)
        }
    }

    /// Dolby sent as it is never changes speed, nor does a copied track whose codec is not known.
    func testCopiedDolbyNeverChangesSpeed() {
        for codec in ["ac3", "eac3", "EAC3", "", nil] {
            let path = Rules.audioPath(copiedUnchanged: true, codec: codec)
            XCTAssertEqual(Rules.catchUpMethodFor(enabled: true, path: path), .seek, codec ?? "nil")
        }
    }

    /// Dolby or MP2 that the engine decodes or re-encodes is unchanged: it speeds up, as ESPN8 did in the check.
    func testAudioThatIsNotCopiedStillSpeedsUp() {
        for codec in ["ac3", "mp2", nil] {
            XCTAssertEqual(Rules.audioPath(copiedUnchanged: false, codec: codec), .pcm)
        }
    }

    // MARK: Device check 7, fault E: 1.05x on a channel whose source delivers in bursts

    /// The starts of the check: enough downloaded, but the player itself held only 1 to 5 s.
    func testNoStartWhileThePlayerHoldsLittle() {
        for (ahead, player) in [(18, 5_999), (18, 4_000), (8, 2_000), (11, 1_000), (10, 4_000)] as [(Int64, Int64)] {
            XCTAssertEqual(
                Rules.catchUpSpeedStartBlock(bufferAheadSec: ahead, playerAheadMs: player, sourceQuiet: false),
                "player reserve low", "\(ahead) \(player)"
            )
        }
    }

    func testStartsWithEnoughInThePlayer() {
        XCTAssertNil(Rules.catchUpSpeedStartBlock(bufferAheadSec: 18, playerAheadMs: 6_000, sourceQuiet: false))
        XCTAssertEqual(Rules.catchUpSpeedStartBlock(bufferAheadSec: 7, playerAheadMs: 6_000, sourceQuiet: false), "under target")
        XCTAssertEqual(Rules.catchUpSpeedStartBlock(bufferAheadSec: 18, playerAheadMs: 6_000, sourceQuiet: true), "source quiet")
    }

    /// The normal 4 to 6 s between two pieces, and the 3.5 s seen on steady channels, do not end it; under 3 s does.
    func testEndsWhenThePlayersReserveFalls() {
        for player in [6_000, 4_000, 3_500, 3_000] as [Int64] {
            XCTAssertNil(Rules.catchUpSpeedStopReason(playerAheadMs: player, sourceQuiet: false), "\(player)")
        }
        XCTAssertEqual(Rules.catchUpSpeedStopReason(playerAheadMs: 2_999, sourceQuiet: false), "player reserve low")
    }

    /// The player is still full from the engine's cache, but nothing new has come.
    func testEndsWhenTheSourceGoesQuiet() {
        var watch = LiveTVGlassEdgeWatch()
        XCTAssertNil(watch.quietMs(nowMs: 0))
        for second in 0...3 { watch.note(edgeSec: 100 + Double(second) * 2, nowMs: Int64(second) * 1_000) }
        for second in 4...7 {
            watch.note(edgeSec: 106, nowMs: Int64(second) * 1_000)
            XCTAssertFalse(Rules.catchUpSourceIsQuiet(quietMs: watch.quietMs(nowMs: Int64(second) * 1_000), targetDurationSec: 3))
        }
        watch.note(edgeSec: 106, nowMs: 8_000)
        let quiet = Rules.catchUpSourceIsQuiet(quietMs: watch.quietMs(nowMs: 8_000), targetDurationSec: 3)
        XCTAssertEqual(Rules.catchUpSpeedStopReason(playerAheadMs: 5_000, sourceQuiet: quiet), "source quiet")
    }

    /// A channel with 6 s pieces grows its edge every 6 s: not quiet.
    func testLongPiecesAreNotAQuietSource() {
        XCTAssertFalse(Rules.catchUpSourceIsQuiet(quietMs: 7_000, targetDurationSec: 6))
        XCTAssertTrue(Rules.catchUpSourceIsQuiet(quietMs: 8_000, targetDurationSec: 6))
        XCTAssertFalse(Rules.catchUpSourceIsQuiet(quietMs: 60_000, targetDurationSec: nil))
        XCTAssertFalse(Rules.catchUpSourceIsQuiet(quietMs: nil, targetDurationSec: 3))
    }

    /// A fresh item that reports an earlier edge has delivered nothing; growth from there counts again.
    func testAnEarlierEdgeIsNotGrowth() {
        var watch = LiveTVGlassEdgeWatch()
        watch.note(edgeSec: 100, nowMs: 0)
        watch.note(edgeSec: 94, nowMs: 3_000)
        XCTAssertEqual(watch.quietMs(nowMs: 4_000), 4_000)
        watch.note(edgeSec: 96, nowMs: 5_000)
        XCTAssertEqual(watch.quietMs(nowMs: 5_000), 0)
    }

    /// After such an end 1.05x stays off through a reconnect, until the next tune-in.
    func testStaysOffForTheTuneIn() {
        let runtime = LiveTVGlassTuneInRuntime()
        runtime.catchUpSpeedOff = true
        runtime.edgeWatch.note(edgeSec: 100, nowMs: 0)
        runtime.openedNow()
        XCTAssertTrue(runtime.catchUpSpeedOff)
        XCTAssertNil(runtime.edgeWatch.quietMs(nowMs: 9_000))
        runtime.resetFor(2)
        XCTAssertFalse(runtime.catchUpSpeedOff)
    }

    func testPauseStillStopsAStart() {
        XCTAssertEqual(Rules.catchUpSampleStep(startsNow: true, sinceWindowStartMs: 0, pausedSinceOpen: true), .skipPaused)
    }
}
