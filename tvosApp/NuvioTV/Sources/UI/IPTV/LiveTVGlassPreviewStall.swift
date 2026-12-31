/// 2.5 T4 (D190): when the guide preview's frozen picture counts, in front of `LiveTVGlassStallWatch` (3 s frozen with
/// sound or 15 s without pictures, 3 tries, then the give-up). Android `LiveTvScreen.kt:3676-3775`,
/// `LiveGuidePreviewStall.kt`. Pure: the clock and the readings are passed in once a second.
///
/// A stretch the source lost looks the same as a frozen picture: the clock runs, the picture stands. It must never cause a
/// reopen, so nothing counts while the engine says the clock runs through one, nor during the short seek of a jump. A
/// clock that stands still is an ordinary stall, in such a stretch or not, and counts on the 15 s path.
final class LiveTVGlassPreviewStall {
    /// The stretches of a time in Multiview are not known afterwards. What was ready then (at most 22 s in the exports) is
    /// played after this much of the clock; until then a running clock counts as inside one.
    static let UNKNOWN_AFTER_MULTIVIEW_MS: Int64 = 30_000
    /// A jump's seek is short. One that takes longer counts like any stall, so the wait always ends.
    static let SEEK_HOLD_MS: Int64 = 5_000

    struct Reading {
        var renderedFrames: Int64
        var positionMs: Int64
        /// The open has shown a picture, no error stands, the stream has not ended and the screen is active.
        var eligible: Bool
        var playing: Bool
        var hasVideo: Bool
        /// `AetherEngine.isInsideLiveSourceGap`.
        var insideGap: Bool
        var seeking: Bool
    }

    private let enabled: Bool
    private let watch = LiveTVGlassStallWatch()
    private var last: (nowMs: Int64, positionMs: Int64)?
    private var seekingSinceMs: Int64?
    /// A jump starts from a running clock. The engine also seeks to wake a standing one: that must not restart the count.
    private var clockMoved = false
    private var unknownLeftMs: Int64 = 0

    /// `enabled`: the jump is on. Without it nobody can tell a lost stretch from a frozen picture: no reopen at all.
    init(enabled: Bool) {
        self.enabled = enabled
    }

    /// Another channel, or an engine taken over; `unknownGapsMs` as `LiveTVGlassGapJump.unknownGapsMs`.
    func reset(unknownGapsMs: Int64 = 0) {
        watch.reset()
        noteReopened()
        unknownLeftMs = unknownGapsMs
    }

    /// The same channel opened anew: every stretch of the new session is known; the tries stay.
    func noteReopened() {
        last = nil
        seekingSinceMs = nil
        clockMoved = false
        unknownLeftMs = 0
    }

    func sample(nowMs: Int64, _ reading: Reading) -> LiveTVGlassStallWatch.Action {
        guard enabled else { return .none }
        let elapsedMs = last.map { nowMs - $0.nowMs } ?? 0
        let advancedMs = last.map { reading.positionMs - $0.positionMs } ?? 0
        last = (nowMs, reading.positionMs)
        // As `LiveTVGlassVideoStallDetector.isSoundAdvance`, without its upper limit.
        let clockMoves = elapsedMs > 0 && advancedMs >= max(1, elapsedMs / 4)

        var held = false
        if reading.eligible, reading.seeking {
            let since = seekingSinceMs ?? nowMs
            seekingSinceMs = since
            held = clockMoved && nowMs - since < Self.SEEK_HOLD_MS
        } else {
            seekingSinceMs = nil
            let maybeInside = reading.insideGap || unknownLeftMs > 0
            held = maybeInside && clockMoves
            clockMoved = clockMoves
            if clockMoves, unknownLeftMs > 0 { unknownLeftMs = max(0, unknownLeftMs - min(elapsedMs, advancedMs)) }
        }
        let eligible = reading.eligible && !held
        return watch.sample(
            nowMs: nowMs,
            renderedFrames: reading.renderedFrames,
            positionMs: reading.positionMs,
            eligible: eligible,
            playing: eligible && reading.playing && reading.hasVideo,
            // An eligible preview has shown its picture already, also one that comes back standing still.
            armAtOpen: reading.eligible && reading.hasVideo
        )
    }
}
