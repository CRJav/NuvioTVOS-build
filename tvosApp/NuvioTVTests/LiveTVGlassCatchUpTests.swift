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

    func testPauseStillStopsAStart() {
        XCTAssertEqual(Rules.catchUpSampleStep(startsNow: true, sinceWindowStartMs: 0, pausedSinceOpen: true), .skipPaused)
    }
}
