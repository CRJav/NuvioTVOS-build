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
                    bufferAheadSec: ahead, edgeDistanceSec: 9, stepSec: 3, playerAheadMs: player, sourceQuiet: false
                ),
                "player reserve low", "\(ahead) \(player)"
            )
        }
    }

    func testStartsWithEnoughInThePlayer() {
        func block(_ ahead: Int64, player: Int64 = 4_000, quiet: Bool = false) -> String? {
            Rules.catchUpSpeedStartBlock(bufferAheadSec: ahead, edgeDistanceSec: 9, stepSec: 3, playerAheadMs: player, sourceQuiet: quiet)
        }
        XCTAssertNil(block(18, player: 3_000))
        XCTAssertNil(block(24)) // device check 8, 22:53:21: refused then, only 4 s in the player
        XCTAssertEqual(block(7), "under target")
        XCTAssertEqual(block(18, quiet: true), "source quiet")
    }

    /// The normal 4 to 6 s between two pieces and a late piece do not end it; under 1.5 s does (3 s until 2.4 T113).
    func testEndsWhenThePlayersReserveFalls() {
        for player in [6_000, 4_000, 3_000, 2_999, 1_501, 1_500] as [Int64] {
            XCTAssertNil(Rules.catchUpSpeedStopReason(edgeDistanceSec: 9, unknownLooks: 0, playerAheadMs: player, sourceQuiet: false), "\(player)")
        }
        for player in [1_499, 1_000, 0] as [Int64] {
            XCTAssertEqual(
                Rules.catchUpSpeedStopReason(edgeDistanceSec: 9, unknownLooks: 0, playerAheadMs: player, sourceQuiet: false),
                "player reserve low", "\(player)"
            )
        }
    }

    /// Device check 9: the five runs that ended by `player reserve low` with `left=` as here and `player=2s`, which is 2.0
    /// to 2.99 s. The two other limits still end a run with such a reserve.
    func testTheEarlyEndsOfDeviceCheck9GoOn() {
        for left in [8.03, 14.15, 14.87, 15.96, 11.14] {
            for player in [2_000, 2_990] as [Int64] {
                XCTAssertNil(
                    Rules.catchUpSpeedStopReason(edgeDistanceSec: left, unknownLooks: 0, playerAheadMs: player, sourceQuiet: false),
                    "\(left) \(player)"
                )
            }
        }
        XCTAssertEqual(Rules.catchUpSpeedStopReason(edgeDistanceSec: 2.07, unknownLooks: 0, playerAheadMs: 2_000, sourceQuiet: false), "near live edge")
        XCTAssertEqual(Rules.catchUpSpeedStopReason(edgeDistanceSec: 9, unknownLooks: 0, playerAheadMs: 2_000, sourceQuiet: true), "source quiet")
    }

    /// The start still wants 3 s in the player, so a run never starts next to its own end limit.
    func testAStartHasRoomToTheReserveLimit() {
        XCTAssertEqual(Rules.CATCH_UP_START_PLAYER_MS, 3_000)
        XCTAssertGreaterThanOrEqual(Rules.CATCH_UP_START_PLAYER_MS - Rules.CATCH_UP_STOP_PLAYER_MS, 1_500)
    }

    // MARK: The run's lowest reserve in the export (2.4 T113)

    func testTheLowestReserveOfARun() {
        var low = LiveTVGlassReserveLow()
        XCTAssertEqual(low.text, "lowest=-")
        for ms in [4_800, 2_040, 5_900] as [Int64] { low.note(playerAheadMs: ms) }
        XCTAssertEqual(low.lowestMs, 2_040)
        XCTAssertEqual(low.text, "lowest=2.0s")
    }

    /// Rounded down: an end under the limit must not read as the limit.
    func testTheLowestReserveIsRoundedDown() {
        for (ms, text) in [(1_499, "1.4s"), (1_500, "1.5s"), (2_999, "2.9s"), (12_050, "12.0s"), (40, "0.0s")] as [(Int64, String)] {
            var low = LiveTVGlassReserveLow()
            low.note(playerAheadMs: ms)
            XCTAssertEqual(low.text, "lowest=\(text)")
        }
    }

    /// The engine says 0 for an empty player and for one it cannot read: counted, never the lowest value.
    func testAnUnreadableReserveIsNotZero() {
        var low = LiveTVGlassReserveLow()
        low.note(playerAheadMs: 0)
        XCTAssertNil(low.lowestMs)
        XCTAssertEqual(low.text, "lowest=- unread=1")
        low.note(playerAheadMs: 3_100)
        low.note(playerAheadMs: 0)
        XCTAssertEqual(low.text, "lowest=3.1s unread=2")
    }

    func testTheLowestReserveStartsAnewWithEachRun() {
        let runtime = LiveTVGlassTuneInRuntime()
        runtime.fastStarted(aheadSec: 20, playerAheadMs: 4_200, loadGeneration: 7, nowMs: 1_000)
        XCTAssertTrue(runtime.fast)
        XCTAssertEqual(runtime.fastLoadGeneration, 7)
        XCTAssertEqual(runtime.fastStartAheadSec, 20)
        XCTAssertEqual(runtime.fastStartedAtMs, 1_000)
        XCTAssertEqual(runtime.reserveLow.text, "lowest=4.2s")
        runtime.reserveLow.note(playerAheadMs: 1_700)
        runtime.reserveLow.note(playerAheadMs: 0)
        XCTAssertEqual(runtime.reserveLow.text, "lowest=1.7s unread=1")
        runtime.fastStarted(aheadSec: 18, playerAheadMs: 5_300, loadGeneration: 8, nowMs: 60_000)
        XCTAssertEqual(runtime.reserveLow.text, "lowest=5.3s")
    }

    /// The player is still full from the engine's cache, but nothing new has come.
    func testEndsWhenTheSourceGoesQuiet() {
        var watch = LiveTVGlassEdgeWatch()
        XCTAssertNil(watch.quietMs(nowMs: 0))
        for second in 0...3 { watch.note(edgeSec: 100 + Double(second) * 2, nowMs: Int64(second) * 1_000) }
        for second in 4...7 {
            watch.note(edgeSec: 106, nowMs: Int64(second) * 1_000)
            XCTAssertFalse(Rules.catchUpSourceIsQuiet(quietMs: watch.quietMs(nowMs: Int64(second) * 1_000), targetDurationSec: 3, seenStepSec: nil))
        }
        watch.note(edgeSec: 106, nowMs: 8_000)
        let quiet = Rules.catchUpSourceIsQuiet(quietMs: watch.quietMs(nowMs: 8_000), targetDurationSec: 3, seenStepSec: nil)
        XCTAssertEqual(Rules.catchUpSpeedStopReason(edgeDistanceSec: 9, unknownLooks: 0, playerAheadMs: 5_000, sourceQuiet: quiet), "source quiet")
    }

    /// A channel with 6 s pieces grows its edge every 6 s: not quiet.
    func testLongPiecesAreNotAQuietSource() {
        XCTAssertFalse(Rules.catchUpSourceIsQuiet(quietMs: 7_000, targetDurationSec: 6, seenStepSec: nil))
        XCTAssertTrue(Rules.catchUpSourceIsQuiet(quietMs: 8_000, targetDurationSec: 6, seenStepSec: nil))
        XCTAssertFalse(Rules.catchUpSourceIsQuiet(quietMs: 60_000, targetDurationSec: nil, seenStepSec: nil))
        XCTAssertFalse(Rules.catchUpSourceIsQuiet(quietMs: nil, targetDurationSec: 3, seenStepSec: nil))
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

    /// The readings of the checks as `ahead` less 3 target durations of 3 s: 9 and 7 s start; those whose item ended
    /// early (at most 3 to 4, 2 to 3, 1 to 2 s at the start) and the run of check 6 (under 0 s) do not. 4 s started until
    /// 2.4 T111; with steps of 3 s such a run lasted under 3 s.
    func testStartsOnlyAwayFromTheLiveEdge() {
        func block(_ distance: Double?) -> String? {
            Rules.catchUpSpeedStartBlock(bufferAheadSec: 13, edgeDistanceSec: distance, stepSec: 3, playerAheadMs: 5_000, sourceQuiet: false)
        }
        for distance in [9, 7, 6.5] as [Double] { XCTAssertNil(block(distance), "\(distance)") }
        for distance in [6.49, 4, 2.5, 1.5, 0, -0.5, -14] as [Double] { XCTAssertEqual(block(distance), "near live edge", "\(distance)") }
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
            while Rules.catchUpEdgeStop(edgeDistanceSec: distance, unknownLooks: 0) == nil { distance -= step }
            XCTAssertGreaterThanOrEqual(distance, Rules.CATCH_UP_END_EDGE_SEC - 0.000_001, "\(offset)")
            XCTAssertLessThan(distance, Rules.CATCH_UP_END_EDGE_SEC + step + 0.000_001, "\(offset)")
        }
    }

    func testAnUnknownEdgeEndsTheSpeed() {
        // An item change: two looks without an edge are survived, the third ends it, 0.5 s after the first.
        for looks in 0...2 { XCTAssertNil(Rules.catchUpEdgeStop(edgeDistanceSec: nil, unknownLooks: looks), "\(looks)") }
        XCTAssertEqual(Rules.catchUpEdgeStop(edgeDistanceSec: nil, unknownLooks: 3), "live edge unknown")
        XCTAssertLessThanOrEqual(Int64(Rules.CATCH_UP_UNKNOWN_LOOKS) * Rules.CATCH_UP_LOOK_MS, 500)
        XCTAssertEqual(
            Rules.catchUpSpeedStopReason(edgeDistanceSec: nil, unknownLooks: 3, playerAheadMs: 5_000, sourceQuiet: false), "live edge unknown"
        )
        XCTAssertEqual(
            Rules.catchUpSpeedStopReason(edgeDistanceSec: 1, unknownLooks: 0, playerAheadMs: 5_000, sourceQuiet: false), "near live edge"
        )
    }

    // MARK: 2.4 T111: the edge moves in steps of one piece

    /// One run on a channel whose edge jumps by `step` every `step` seconds, as the app looks at it: the decision, the edge
    /// watch and the source once a second, the distance every 250 ms while 1.05x runs. `peak` is the distance right after a
    /// piece at 1.0x. nil = no start in the 30 s of the window.
    private func runSec(step: Double, targetDuration: Double, peak: Double, phase: Double) -> (sec: Double, reason: String)? {
        var watch = LiveTVGlassEdgeWatch()
        func edge(_ t: Double) -> Double { peak + step * ((t + phase) / step + 1e-9).rounded(.down) - phase }
        func quiet(_ nowMs: Int64) -> Bool {
            Rules.catchUpSourceIsQuiet(
                quietMs: watch.quietMs(nowMs: nowMs), targetDurationSec: targetDuration, seenStepSec: watch.stepSec(nowMs: nowMs)
            )
        }
        var start: Int?
        for second in 0...34 {
            let t = Double(second), nowMs = Int64(second) * 1_000
            watch.note(edgeSec: edge(t), nowMs: nowMs)
            let distance = edge(t) - t
            if Rules.catchUpSpeedStartBlock(
                bufferAheadSec: Int64(distance + 3 * targetDuration), edgeDistanceSec: distance,
                stepSec: Rules.edgeStepSec(targetDurationSec: targetDuration, seenSec: watch.stepSec(nowMs: nowMs)),
                playerAheadMs: 5_000, sourceQuiet: quiet(nowMs)
            ) == nil {
                start = second
                break
            }
        }
        guard let start else { return nil }
        var position = Double(start)
        for look in 1...2_400 {
            let t = Double(start) + Double(look) / 4, nowMs = Int64(start) * 1_000 + Int64(look) * 250
            position += Double(Rules.CATCH_UP_SPEED) / 4
            let distance = edge(t) - position
            XCTAssertGreaterThanOrEqual(distance, Rules.CATCH_UP_END_EDGE_SEC - 0.000_001)
            if let stop = Rules.catchUpEdgeStop(edgeDistanceSec: distance, unknownLooks: 0) { return (Double(look) / 4, stop) }
            if look % 4 == 0 {
                watch.note(edgeSec: edge(t), nowMs: nowMs)
                if quiet(nowMs) { return (Double(look) / 4, "source quiet") }
            }
        }
        return (600, "still running")
    }

    /// Every start is worth it, wherever between two pieces it comes. With the limit of 2.4 T109 (4 s) such runs lasted 2 to
    /// 3 s, with 2 s plus one step still 2.75 and 5 s, and with `source quiet` on the target duration alone 5 s.
    func testARunOnAnEdgeThatMovesInStepsIsLong() {
        for (step, targetDuration) in [(3, 3), (5.3, 3), (5.3, 6)] as [(Double, Double)] {
            var starts = 0
            for peakTenths in stride(from: 40, through: 140, by: 2) {
                for phase in stride(from: 0, to: step, by: 0.1) {
                    guard let run = runSec(
                        step: step, targetDuration: targetDuration, peak: Double(peakTenths) / 10, phase: phase
                    ) else { continue }
                    starts += 1
                    XCTAssertGreaterThanOrEqual(run.sec, 20, "\(step) \(targetDuration) \(peakTenths) \(phase)")
                    XCTAssertEqual(run.reason, "near live edge", "\(step) \(targetDuration) \(peakTenths) \(phase)")
                }
            }
            XCTAssertGreaterThan(starts, 0, "\(step)")
        }
    }

    func testTheLimitsFollowTheStep() {
        for (step, start, offset) in [(1, 4.5, 5), (0.4, 4, 5), (3, 6.5, 5), (5.3, 8.8, 7.3), (9, 12.5, 11)] as [(Double, Double, Double)] {
            XCTAssertEqual(Rules.catchUpStartEdgeSec(stepSec: step), start, accuracy: 0.001)
            XCTAssertEqual(Rules.jumpOffsetSec(stepSec: step), offset, accuracy: 0.001)
        }
    }

    /// The larger of the two. An unreadable target duration means no start and no jump.
    func testTheStepOfTheEdge() {
        XCTAssertEqual(Rules.edgeStepSec(targetDurationSec: 3, seenSec: 5.3), 5.3)
        XCTAssertEqual(Rules.edgeStepSec(targetDurationSec: 6, seenSec: 5.3), 6)
        XCTAssertEqual(Rules.edgeStepSec(targetDurationSec: 3, seenSec: 0), 3)
        for unreadable in [nil, 0, -1, .nan, .infinity] as [Double?] {
            XCTAssertNil(Rules.edgeStepSec(targetDurationSec: unreadable, seenSec: 5.3))
        }
        XCTAssertNil(Rules.edgeStepSec(targetDurationSec: 3, seenSec: nil))
        XCTAssertEqual(
            Rules.catchUpSpeedStartBlock(
                bufferAheadSec: 30, edgeDistanceSec: 20, stepSec: nil, playerAheadMs: 5_000, sourceQuiet: false
            ),
            "edge step unknown"
        )
        XCTAssertEqual(jumpBlock(10, 40, step: nil), "edge step unknown")
        XCTAssertNil(Rules.jumpPlaceSec(positionSec: 10, liveEdgeSec: 40, stepSec: nil))
    }

    /// 15 s sent at once as the channel opens is no step; the gap of 5.3 s after it is.
    func testTheWatchSeesTheStep() throws {
        var watch = LiveTVGlassEdgeWatch()
        for second in 0...20 {
            let steps = max(0, (Double(second) - 2) / 5.3).rounded(.down)
            watch.note(edgeSec: second == 0 ? 100 : 115 + steps * 5.3, nowMs: Int64(second) * 1_000)
            if second < 12 { XCTAssertNil(watch.stepSec(nowMs: Int64(second) * 1_000)) }
        }
        XCTAssertEqual(try XCTUnwrap(watch.stepSec(nowMs: 20_000)), 5.3, accuracy: 0.001)
    }

    // MARK: 2.4 T110: the Dolby jump

    private func jumpBlock(
        _ position: Double, _ edge: Double?, step: Double? = 3, seekable: Bool = true, speed: Float = 1, quiet: Bool = false
    ) -> String? {
        Rules.jumpBlock(positionSec: position, liveEdgeSec: edge, stepSec: step, seekable: seekable, viewerSpeed: speed, sourceQuiet: quiet)
    }

    func testTheJumpLandsBeforeTheLiveEdge() throws {
        for (step, place) in [(3, 25), (5.3, 22.7), (9, 19)] as [(Double, Double)] {
            let landed = try XCTUnwrap(Rules.jumpPlaceSec(positionSec: 10, liveEdgeSec: 30, stepSec: step))
            XCTAssertEqual(landed, place, accuracy: 0.001)
            XCTAssertNil(jumpBlock(10, 30, step: step))
            // Even when the next piece comes only after a whole step it stays out of the place where the faster speed ends.
            XCTAssertGreaterThanOrEqual(30 - (landed + step), Rules.CATCH_UP_END_EDGE_SEC - 0.000_001)
            // 2 s of gain on top, or no jump.
            let least = Rules.jumpOffsetSec(stepSec: step) + 2
            XCTAssertNil(jumpBlock(10, 10 + least + 0.01, step: step))
            XCTAssertEqual(jumpBlock(10, 10 + least - 0.01, step: step), "under gain")
        }
    }

    /// Forward by 2 s or more, or not at all, wherever the playhead stands.
    func testTheJumpNeverGoesBackward() {
        for tenth in -300...300 {
            let position = 100.0, edge = position + Double(tenth) / 10
            if let place = Rules.jumpPlaceSec(positionSec: position, liveEdgeSec: edge, stepSec: 3) {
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
                positionSec: 10, liveEdgeSec: 24, targetDurationSec: 3, stepSec: 3, askedSec: 19, landed: landed, why: "item changed"
            )
        }
        XCTAssertEqual(
            line((19.2, 27, 310)),
            "at=10.00s edge=24.00s td=3.00s step=3.00s asked=19.00s landed=19.20s edgeThen=27.00s leftThen=7.80s took=0.31s"
        )
        XCTAssertEqual(line(nil), "at=10.00s edge=24.00s td=3.00s step=3.00s asked=19.00s landed=- why=item changed")
    }

    func testPauseStillStopsAStart() {
        XCTAssertEqual(Rules.catchUpSampleStep(startsNow: true, sinceWindowStartMs: 0, pausedSinceOpen: true), .skipPaused)
    }
}
