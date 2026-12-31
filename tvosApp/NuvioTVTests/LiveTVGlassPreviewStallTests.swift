import XCTest
@testable import NuvioTV

/// 2.5 T4: when the guide preview opens a frozen picture again (D190), and the one late try after a refusal (D191).
final class LiveTVGlassPreviewStallTests: XCTestCase {
    private typealias Action = LiveTVGlassStallWatch.Action

    /// A preview on a clock of its own: one step is one second.
    private final class Preview {
        let stall: LiveTVGlassPreviewStall
        var nowMs: Int64 = 1_000_000
        var positionMs: Int64 = 0
        var frames: Int64 = 0

        init(enabled: Bool = true, unknownGapsMs: Int64 = 0) {
            stall = LiveTVGlassPreviewStall(enabled: enabled)
            stall.reset(unknownGapsMs: unknownGapsMs)
        }

        func second(
            picture: Bool, clock: Bool, gap: Bool = false, seeking: Bool = false, shown: Bool = true, video: Bool = true
        ) -> Action {
            nowMs += 1_000
            if clock { positionMs += 1_000 }
            if picture { frames += 50 }
            return stall.sample(nowMs: nowMs, .init(
                renderedFrames: frames, positionMs: positionMs, eligible: shown, playing: clock && !seeking,
                hasVideo: video, insideGap: gap, seeking: seeking
            ))
        }

        /// The first second in 1...count with an action, and the action.
        func run(
            _ count: Int, picture: Bool, clock: Bool, gap: Bool = false, seeking: Bool = false, shown: Bool = true,
            video: Bool = true
        ) -> (at: Int, action: Action)? {
            for at in 1...count {
                let action = second(picture: picture, clock: clock, gap: gap, seeking: seeking, shown: shown, video: video)
                if action != .none { return (at, action) }
            }
            return nil
        }

        func plays(_ seconds: Int = 20, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertNil(run(seconds, picture: true, clock: true), file: file, line: line)
        }

        /// What the preview does on `.reopen`: a new session, its frames and clock from zero.
        func reopened() {
            stall.noteReopened()
            frames = 0
            positionMs = 0
        }
    }

    private func isReopen(_ action: Action?, tryNumber: Int, frozenWithSound: Bool) -> Bool {
        guard case .reopen(let stalledMs, tryNumber, nil, nil)? = action else { return false }
        return (stalledMs != nil) == frozenWithSound
    }

    // MARK: - D190, without a lost stretch

    func testAFrozenPictureWithSoundReopensAfterThreeSeconds() {
        let preview = Preview()
        preview.plays()
        let result = preview.run(10, picture: false, clock: true)
        XCTAssertEqual(result?.at, 3)
        XCTAssertTrue(isReopen(result?.action, tryNumber: 1, frozenWithSound: true))
    }

    func testNoPicturesAndNoClockReopenAfterFifteenSeconds() {
        let preview = Preview()
        preview.plays()
        let result = preview.run(30, picture: false, clock: false)
        XCTAssertEqual(result?.at, 15)
        XCTAssertTrue(isReopen(result?.action, tryNumber: 1, frozenWithSound: false))
    }

    func testThreeReopensThenTheEnd() {
        let preview = Preview()
        for tryNumber in 1...3 {
            preview.plays(6)
            let result = preview.run(10, picture: false, clock: true)
            XCTAssertTrue(isReopen(result?.action, tryNumber: tryNumber, frozenWithSound: true), "\(tryNumber)")
            preview.reopened()
            XCTAssertNil(preview.run(3, picture: false, clock: false, shown: false)) // opening
        }
        preview.plays(6)
        guard case .giveUp? = preview.run(10, picture: false, clock: true)?.action else {
            return XCTFail("a fourth reopen")
        }
    }

    func testNothingCountsBeforeTheFirstPictureOrWithoutAVideoTrack() {
        XCTAssertNil(Preview().run(60, picture: false, clock: true, shown: false))
        XCTAssertNil(Preview().run(60, picture: false, clock: true, video: false))
    }

    /// An engine handed back standing still: it has shown its picture, so the wait ends too.
    func testAnEngineThatComesBackStandingStillReopens() {
        let result = Preview().run(30, picture: false, clock: false)
        XCTAssertEqual(result?.at, 16)
        XCTAssertTrue(isReopen(result?.action, tryNumber: 1, frozenWithSound: false))
    }

    // MARK: - D190, a stretch the source lost

    func testAJumpDoesNotReopen() {
        let preview = Preview()
        preview.plays()
        XCTAssertNil(preview.run(1, picture: false, clock: true, gap: true))
        XCTAssertNil(preview.run(3, picture: false, clock: false, gap: true, seeking: true))
        preview.positionMs += 8_000
        preview.plays(60)
    }

    func testARefusedJumpStandsAndDoesNotReopen() {
        let preview = Preview()
        preview.plays()
        XCTAssertNil(preview.run(8, picture: false, clock: true, gap: true))
        XCTAssertNil(preview.run(2, picture: false, clock: true)) // the count starts from zero after it
        preview.plays(60)
    }

    func testAStretchLongerThanFifteenSecondsDoesNotReopenWhileTheClockMoves() {
        let preview = Preview()
        preview.plays()
        XCTAssertNil(preview.run(60, picture: false, clock: true, gap: true))
        preview.plays()
    }

    func testAStandingClockInsideAStretchCountsFromThatMoment() {
        let preview = Preview()
        preview.plays()
        XCTAssertNil(preview.run(10, picture: false, clock: true, gap: true))
        let result = preview.run(30, picture: false, clock: false, gap: true)
        XCTAssertEqual(result?.at, 15)
        XCTAssertTrue(isReopen(result?.action, tryNumber: 1, frozenWithSound: false))
    }

    func testARealFreezeRightAfterAJumpReopens() {
        let preview = Preview()
        preview.plays()
        XCTAssertNil(preview.run(1, picture: false, clock: true, gap: true))
        XCTAssertNil(preview.run(2, picture: false, clock: false, gap: true, seeking: true))
        preview.positionMs += 8_000
        let result = preview.run(10, picture: false, clock: true)
        XCTAssertEqual(result?.at, 4) // the landing second is no running clock yet
        XCTAssertTrue(isReopen(result?.action, tryNumber: 1, frozenWithSound: true))
    }

    func testASeekThatNeverEndsReopens() {
        let preview = Preview()
        preview.plays()
        let result = preview.run(40, picture: false, clock: false, seeking: true)
        XCTAssertEqual(result?.at, 20) // 5 s held, then 15 s
        XCTAssertTrue(isReopen(result?.action, tryNumber: 1, frozenWithSound: false))
    }

    /// The engine seeks to wake a standing clock; those seeks do not start the count again.
    func testSeeksOfAStandingClockDoNotPutTheEndOff() {
        let preview = Preview()
        preview.plays()
        for at in 1...14 {
            XCTAssertEqual(preview.second(picture: false, clock: false, seeking: at % 4 == 0), .none, "\(at)")
        }
        XCTAssertTrue(isReopen(preview.second(picture: false, clock: false), tryNumber: 1, frozenWithSound: false))
    }

    // MARK: - D190, an engine from Multiview

    func testAfterMultiviewAFrozenPictureCountsOnlyAfterThirtySeconds() {
        let preview = Preview(unknownGapsMs: LiveTVGlassPreviewStall.UNKNOWN_AFTER_MULTIVIEW_MS)
        preview.plays(8)
        XCTAssertNil(preview.run(20, picture: false, clock: true)) // a stretch nobody knows, longer than 15 s
        preview.plays(8)
        XCTAssertEqual(preview.run(10, picture: false, clock: true)?.at, 3)
    }

    func testAfterMultiviewAStandingClockCountsAtOnce() {
        let preview = Preview(unknownGapsMs: LiveTVGlassPreviewStall.UNKNOWN_AFTER_MULTIVIEW_MS)
        preview.plays(8)
        XCTAssertEqual(preview.run(30, picture: false, clock: false)?.at, 15)
    }

    /// What was ready is not played while the clock stands.
    func testAStandingClockDoesNotUseUpTheThirtySeconds() {
        let preview = Preview(unknownGapsMs: LiveTVGlassPreviewStall.UNKNOWN_AFTER_MULTIVIEW_MS)
        preview.plays(16)
        XCTAssertNil(preview.run(14, picture: false, clock: false))
        XCTAssertNil(preview.run(12, picture: false, clock: true))
    }

    func testAReopenEndsTheThirtySeconds() {
        let preview = Preview(unknownGapsMs: LiveTVGlassPreviewStall.UNKNOWN_AFTER_MULTIVIEW_MS)
        preview.reopened()
        preview.plays(8)
        XCTAssertEqual(preview.run(10, picture: false, clock: true)?.at, 3)
    }

    /// Straight from Multiview, by way of the full-screen player, and never there.
    func testHowLongTheStretchesAreUnknown() {
        typealias Jump = LiveTVGlassGapJump
        XCTAssertEqual(Jump.unknownGapsMs(switchedOnUptime: 100, nowUptime: 100), 30_000)
        XCTAssertEqual(Jump.unknownGapsMs(switchedOnUptime: 100, nowUptime: 112), 18_000)
        XCTAssertEqual(Jump.unknownGapsMs(switchedOnUptime: 100, nowUptime: 131), 0)
        XCTAssertEqual(Jump.unknownGapsMs(switchedOnUptime: nil, nowUptime: 100), 0)
    }

    // MARK: - D190, the constant off

    func testWithoutTheJumpNothingReopens() {
        let preview = Preview(enabled: false)
        preview.plays()
        XCTAssertNil(preview.run(60, picture: false, clock: true))
        XCTAssertNil(preview.run(60, picture: false, clock: false))
    }

    // MARK: - D191

    private func late(_ status: Int?, asked: Bool = false, stop: TimeInterval?, now: TimeInterval) -> TimeInterval? {
        LiveTVGlassRefusalRetry.lateDelay(status: status, alreadyAsked: asked, lastHeldStopUptime: stop, nowUptime: now)
    }

    func testARefusalSoonAfterOurStopIsAskedOnceMoreAtSeventeenSeconds() {
        for status in [503, 429] {
            XCTAssertEqual(late(status, stop: 100, now: 100), 17)
            XCTAssertEqual(late(status, stop: 100, now: 109), 8)
            XCTAssertEqual(late(status, stop: 100, now: 116.5), 0.5)
            XCTAssertNil(late(status, stop: 100, now: 117))
            XCTAssertNil(late(status, asked: true, stop: 100, now: 109))
        }
    }

    func testOtherAnswersAndNoStopOfOursShowTheWordsAtOnce() {
        XCTAssertNil(late(503, stop: nil, now: 100))
        XCTAssertNil(late(503, stop: 100, now: 900))
        for status in [401, 403, 404, 500, nil] { XCTAssertNil(late(status, stop: 100, now: 105)) }
    }

    /// The cases the present retries leave: an open 5 to 17 s after the stop, and a refusal that outlasts the 5 tries.
    func testTheLateTryStartsWhereThePresentRetriesEnd() {
        XCTAssertNotNil(LiveTVGlassRefusalRetry.noRetryReason(
            status: 503, triesSoFar: 0, chainOpenUptime: 108, lastStopUptime: 100
        ))
        XCTAssertEqual(late(503, stop: 100, now: 108.5), 8.5)
        XCTAssertNotNil(LiveTVGlassRefusalRetry.noRetryReason(
            status: 503, triesSoFar: LiveTVGlassRefusalRetry.maxTries, chainOpenUptime: 101, lastStopUptime: 100
        ))
        XCTAssertEqual(late(503, stop: 100, now: 109), 8)
    }
}
