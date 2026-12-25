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

    /// Enough downloaded and room to the live edge, but the player itself holds under 3 s (6 s until 2.4 T109).
    func testNoStartWhileThePlayerHoldsLittle() {
        for (ahead, player) in [(18, 2_999), (18, 2_000), (13, 1_000)] as [(Int64, Int64)] {
            XCTAssertEqual(
                Rules.catchUpSpeedStartBlock(
                    bufferAheadSec: ahead, edgeDistanceSec: 9, playerAheadMs: player, sourceQuiet: false
                ),
                "player reserve low", "\(ahead) \(player)"
            )
        }
    }

    func testStartsWithEnoughInThePlayer() {
        func block(_ ahead: Int64, player: Int64 = 4_000, quiet: Bool = false) -> String? {
            Rules.catchUpSpeedStartBlock(bufferAheadSec: ahead, edgeDistanceSec: 9, playerAheadMs: player, sourceQuiet: quiet)
        }
        XCTAssertNil(block(18, player: 3_000))
        XCTAssertNil(block(24)) // device check 8, 22:53:21: refused then, only 4 s in the player
        XCTAssertEqual(block(7), "under target")
        XCTAssertEqual(block(18, quiet: true), "source quiet")
    }

    /// The normal 4 to 6 s between two pieces, and the 3.5 s seen on steady channels, do not end it; under 3 s does.
    func testEndsWhenThePlayersReserveFalls() {
        for player in [6_000, 4_000, 3_500, 3_000] as [Int64] {
            XCTAssertNil(Rules.catchUpSpeedStopReason(edgeDistanceSec: 9, playerAheadMs: player, sourceQuiet: false), "\(player)")
        }
        XCTAssertEqual(
            Rules.catchUpSpeedStopReason(edgeDistanceSec: 9, playerAheadMs: 2_999, sourceQuiet: false), "player reserve low"
        )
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
        XCTAssertEqual(Rules.catchUpSpeedStopReason(edgeDistanceSec: 9, playerAheadMs: 5_000, sourceQuiet: quiet), "source quiet")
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

    // MARK: Device check 8: 1.05x near the item's own live edge (2.4 T109)

    /// The readings of the checks as `ahead` less 3 target durations of 3 s: 9, 7 and 4 s start; those whose item ended
    /// early (at most 3 to 4, 2 to 3, 1 to 2 s at the start) and the run of check 6 (under 0 s) do not.
    func testStartsOnlyAwayFromTheLiveEdge() {
        func block(_ distance: Double?) -> String? {
            Rules.catchUpSpeedStartBlock(bufferAheadSec: 13, edgeDistanceSec: distance, playerAheadMs: 5_000, sourceQuiet: false)
        }
        for distance in [9, 7, 4] as [Double] { XCTAssertNil(block(distance), "\(distance)") }
        for distance in [3.99, 2.5, 1.5, 0, -0.5, -14] as [Double] { XCTAssertEqual(block(distance), "near live edge", "\(distance)") }
        XCTAssertEqual(block(nil), "live edge unknown")
    }

    func testTheDistanceIsReadOnOneClock() throws {
        XCTAssertEqual(try XCTUnwrap(Rules.edgeDistanceSec(positionSec: 4.47, liveEdgeSec: 14.47)), 10, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(Rules.edgeDistanceSec(positionSec: 18.37, liveEdgeSec: 14.47)), -3.9, accuracy: 0.001)
        XCTAssertNil(Rules.edgeDistanceSec(positionSec: 4, liveEdgeSec: nil))
        XCTAssertNil(Rules.edgeDistanceSec(positionSec: 4, liveEdgeSec: .nan))
        XCTAssertNil(Rules.edgeDistanceSec(positionSec: .infinity, liveEdgeSec: 14))
    }

    /// With an edge that stands still, 1.05x ends before 2 s are left, wherever between two looks it began.
    func testNeverPassesTheEndLimitBetweenTwoLooks() {
        let step = Double(Rules.CATCH_UP_SPEED) * Double(Rules.CATCH_UP_LOOK_MS) / 1_000
        for offset in 0..<27 {
            var distance = 4 + Double(offset) / 100
            while Rules.catchUpEdgeStop(edgeDistanceSec: distance) == nil { distance -= step }
            XCTAssertGreaterThanOrEqual(distance, Rules.CATCH_UP_END_EDGE_SEC - 0.000_001, "\(offset)")
            XCTAssertLessThan(distance, Rules.CATCH_UP_END_EDGE_SEC + step + 0.000_001, "\(offset)")
        }
    }

    func testAnUnknownEdgeEndsTheSpeed() {
        XCTAssertEqual(Rules.catchUpEdgeStop(edgeDistanceSec: nil), "live edge unknown")
        XCTAssertEqual(
            Rules.catchUpSpeedStopReason(edgeDistanceSec: nil, playerAheadMs: 5_000, sourceQuiet: false), "live edge unknown"
        )
        XCTAssertEqual(
            Rules.catchUpSpeedStopReason(edgeDistanceSec: 1, playerAheadMs: 5_000, sourceQuiet: false), "near live edge"
        )
    }

    // MARK: 2.4 T110: the Dolby jump

    private func jumpBlock(
        _ position: Double, _ edge: Double?, seekable: Bool = true, speed: Float = 1, quiet: Bool = false
    ) -> String? {
        Rules.jumpBlock(positionSec: position, liveEdgeSec: edge, seekable: seekable, viewerSpeed: speed, sourceQuiet: quiet)
    }

    func testTheJumpLandsBeforeTheLiveEdge() throws {
        XCTAssertEqual(try XCTUnwrap(Rules.jumpPlaceSec(positionSec: 10, liveEdgeSec: 24)), 19, accuracy: 0.001)
        XCTAssertNil(jumpBlock(10, 24))
        // Even when the next piece comes only after 3 s it stays out of the place where the faster speed ends.
        XCTAssertGreaterThanOrEqual(Rules.JUMP_EDGE_OFFSET_SEC - 3, Rules.CATCH_UP_END_EDGE_SEC)
    }

    /// Forward by 2 s or more, or not at all, wherever the playhead stands.
    func testTheJumpNeverGoesBackward() {
        for tenth in -300...300 {
            let position = 100.0, edge = position + Double(tenth) / 10
            if let place = Rules.jumpPlaceSec(positionSec: position, liveEdgeSec: edge) {
                XCTAssertGreaterThanOrEqual(place - position, 2 - 0.000_001, "\(tenth)")
                XCTAssertGreaterThanOrEqual(tenth, 70)
            } else {
                XCTAssertLessThan(tenth, 71, "\(tenth)")
                XCTAssertEqual(jumpBlock(position, edge), "under gain", "\(tenth)")
            }
        }
    }

    func testWhatStopsTheJump() {
        XCTAssertEqual(jumpBlock(10, nil), "live edge unknown")
        XCTAssertEqual(jumpBlock(10, .nan), "live edge unknown")
        XCTAssertEqual(jumpBlock(.nan, 24), "live edge unknown")
        XCTAssertEqual(jumpBlock(10, 24, seekable: false), "not seekable")
        XCTAssertEqual(jumpBlock(10, 24, speed: 1.25), "viewer speed")
        XCTAssertEqual(jumpBlock(10, 24, quiet: true), "source quiet")
    }

    func testAChangeBeforeTheSeekStopsTheJump() {
        func block(
            item: Bool = true, wanted: Bool = true, dolby: Bool = true, paused: Bool = false, playing: Bool = true,
            changing: Bool = false
        ) -> String? {
            Rules.jumpChangedBlock(
                sameItem: item, wanted: wanted, passthrough: dolby, paused: paused, playing: playing, changing: changing
            )
        }
        XCTAssertNil(block())
        XCTAssertEqual(block(item: false), "item changed")
        XCTAssertEqual(block(wanted: false), "setting turned off")
        XCTAssertEqual(block(dolby: false), "audio changed")
        XCTAssertEqual(block(paused: true), "paused")
        XCTAssertEqual(block(playing: false), "not playing")
        XCTAssertEqual(block(changing: true), "channel changing")
    }

    /// One jump per tune-in: a reconnect opens again but does not give a second one.
    func testOneJumpPerTuneIn() {
        let runtime = LiveTVGlassTuneInRuntime()
        runtime.jumped = true
        runtime.openedNow()
        XCTAssertTrue(runtime.jumped)
        runtime.resetFor(2)
        XCTAssertFalse(runtime.jumped)
    }

    func testTheOverrideChangesTheDecisionAndSaysSo() {
        XCTAssertEqual(Rules.decisionPath(.pcm, asDolby: false), .pcm)
        XCTAssertEqual(Rules.decisionPath(.pcm, asDolby: true), .passthrough)
        XCTAssertEqual(Rules.decisionPath(.passthrough, asDolby: false), .passthrough)
        XCTAssertEqual(Rules.dolbyWord(.pcm, asDolby: false), "no")
        XCTAssertEqual(Rules.dolbyWord(.pcm, asDolby: true), "test-mode")
        XCTAssertEqual(Rules.dolbyWord(.passthrough, asDolby: true), "yes")
    }

    func testTheJumpsLine() {
        func line(_ landed: (atSec: Double, edgeSec: Double?, tookMs: Int64)?) -> String {
            Rules.jumpLine(
                positionSec: 10, liveEdgeSec: 24, targetDurationSec: 3, askedSec: 19, landed: landed, why: "item changed"
            )
        }
        XCTAssertEqual(
            line((19.2, 27, 310)),
            "at=10.00s edge=24.00s td=3.00s asked=19.00s landed=19.20s edgeThen=27.00s leftThen=7.80s took=0.31s"
        )
        XCTAssertEqual(line(nil), "at=10.00s edge=24.00s td=3.00s asked=19.00s landed=- why=item changed")
    }

    func testPauseStillStopsAStart() {
        XCTAssertEqual(Rules.catchUpSampleStep(startsNow: true, sinceWindowStartMs: 0, pausedSinceOpen: true), .skipPaused)
    }
}
