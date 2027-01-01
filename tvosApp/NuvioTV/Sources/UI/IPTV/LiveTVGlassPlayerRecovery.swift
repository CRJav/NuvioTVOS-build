import Foundation
import Network
import AVFoundation
import AetherEngine

// 2.3 T7: the glass live player's recovery (Android build 12-24 stall watch, stream end, give-up screens). The section
// between the PURE markers uses the Swift standard library only (Int64 ms, no Foundation), so the C0007 harness copies
// it by line range; the readers below it (network, frames) are the app glue. Switch-on only: nothing here runs unless
// `PlayerViewModel.isLiveTVGlassPlayer`.

// MARK: - PURE BEGIN

/// Android `P/LiveVideoStallDetector.kt:26-109`: picture frozen while the sound plays. Fed once a second with the
/// rendered-frame counter and the position (which follows the audio clock while audio plays).
///  - Starts by the first rendered frame while `playing`; the first `startGraceMs` after that never report a stall.
///    A counter that drops (a new decoder) or reads zero is a fresh start; `reset` forgets everything.
///  - Moving picture first: a stall counts only once the counter changed on `minAdvancingSamples` consecutive playing
///    samples since the start, a reset or the last reported stall.
///  - A sample that is not `playing` restarts the stall clock and the run of advancing samples.
///  - No counter change while the sound plays for `stallMs` returns the stalled time, once.
final class LiveTVGlassVideoStallDetector {
    static let STALL_MS: Int64 = 3_000
    static let START_GRACE_MS: Int64 = 5_000
    static let MIN_ADVANCING_SAMPLES = 3

    private let stallMs: Int64
    private let startGraceMs: Int64
    private let minAdvancingSamples: Int

    private var startedAtMs: Int64?
    private var lastFrames: Int64 = 0
    private var lastPositionMs: Int64?
    private var lastSampleAtMs: Int64?
    private var stalledSinceMs: Int64?
    private var advancingRun = 0
    private var moving = false

    init(
        stallMs: Int64 = LiveTVGlassVideoStallDetector.STALL_MS,
        startGraceMs: Int64 = LiveTVGlassVideoStallDetector.START_GRACE_MS,
        minAdvancingSamples: Int = LiveTVGlassVideoStallDetector.MIN_ADVANCING_SAMPLES
    ) {
        self.stallMs = stallMs
        self.startGraceMs = startGraceMs
        self.minAdvancingSamples = minAdvancingSamples
    }

    func reset() {
        startedAtMs = nil
        lastFrames = 0
        lastPositionMs = nil
        lastSampleAtMs = nil
        stalledSinceMs = nil
        advancingRun = 0
        moving = false
    }

    /// Returns how long the picture has been frozen with the sound playing, once that reaches `stallMs`; else nil.
    func sample(nowMs: Int64, renderedFrames: Int64, positionMs: Int64, playing: Bool) -> Int64? {
        let previousFrames = lastFrames
        let previousPositionMs = lastPositionMs
        let previousAtMs = lastSampleAtMs
        lastFrames = renderedFrames
        lastPositionMs = positionMs
        lastSampleAtMs = nowMs
        if renderedFrames <= 0 || renderedFrames < previousFrames {
            // No decoder output yet, or a new decoder: start again from its first frame.
            startedAtMs = nil
            stalledSinceMs = nil
            advancingRun = 0
            moving = false
        }
        guard let started = startedAtMs else {
            if renderedFrames > 0 && playing { startedAtMs = nowMs }
            return nil
        }
        guard playing, let previousPositionMs, let previousAtMs else {
            stalledSinceMs = nil
            advancingRun = 0
            return nil
        }
        if renderedFrames != previousFrames {
            stalledSinceMs = nil
            advancingRun += 1
            if advancingRun >= minAdvancingSamples { moving = true }
            return nil
        }
        advancingRun = 0
        if !moving { return nil }
        let elapsedMs = nowMs - previousAtMs
        let advancedMs = positionMs - previousPositionMs
        if !Self.isSoundAdvance(elapsedMs: elapsedMs, advancedMs: advancedMs) {
            stalledSinceMs = nil
            return nil
        }
        // The counter last moved at or before the previous sample.
        let since: Int64
        if let stalledSinceMs {
            since = stalledSinceMs
        } else {
            since = previousAtMs
            stalledSinceMs = previousAtMs
        }
        if nowMs - started < startGraceMs { return nil }
        let stalledMs = nowMs - since
        if stalledMs < stallMs { return nil }
        // Reported once: the next stall needs a moving picture again.
        stalledSinceMs = nil
        moving = false
        return stalledMs
    }

    /// The position moved like playing sound: at least a quarter of `elapsedMs`, at most twice it plus 1 s.
    static func isSoundAdvance(elapsedMs: Int64, advancedMs: Int64) -> Bool {
        elapsedMs > 0 && advancedMs >= elapsedMs / 4 && advancedMs <= elapsedMs * 2 + 1_000
    }
}

/// Android `P/LiveNoBytesDetector.kt:4-9` `LiveGiveUpCause`: the cause line under the give-up message.
enum LiveTVGlassGiveUpCause: String, Equatable {
    case offline = "offline"
    case noData = "no-data"
    case noPicture = "no-picture"
    case unknown = "unknown"

    var logName: String { rawValue }
}

/// Android `P/LiveNoBytesDetector.kt:36-104`: BUFFERING after the first frame with no network bytes for
/// `NO_BYTES_MS` is reopened (the 15 s path is too slow there).
///  - Byte clock: restarts when the byte total differs from the last sample, when the sample is not eligible, or
///    when the player is not loading. A nil total (the open is not counted) resets and never fires.
///  - Fires when `eligible && buffering` has held for `MIN_BUFFERING_MS` and no bytes came for `NO_BYTES_MS`; it
///    returns the silent time and restarts the byte clock, so it fires at most once per `NO_BYTES_MS`.
final class LiveTVGlassNoBytesDetector {
    static let NO_BYTES_MS: Int64 = 5_000
    static let MIN_BUFFERING_MS: Int64 = 1_000

    private var lastTotal: Int64?
    private var lastBytesAtMs: Int64 = 0
    private var bufferingSinceMs: Int64?
    private var arrivingNoted = false
    private var arrivingNoticeDue = false

    init() {}

    func reset() {
        lastTotal = nil
        lastBytesAtMs = 0
        bufferingSinceMs = nil
        arrivingNoted = false
        arrivingNoticeDue = false
    }

    /// Returns the silent time when a reopen is due, else nil.
    func sample(nowMs: Int64, totalBytes: Int64?, eligible: Bool, loading: Bool, buffering: Bool) -> Int64? {
        guard let totalBytes else {
            reset()
            return nil
        }
        let bytesMoved = lastTotal != nil && totalBytes != lastTotal
        if lastTotal == nil || bytesMoved || !eligible || !loading { lastBytesAtMs = nowMs }
        lastTotal = totalBytes

        let bufferingNow = eligible && buffering
        if !bufferingNow {
            bufferingSinceMs = nil
            arrivingNoted = false
            return nil
        }
        let since: Int64
        if let bufferingSinceMs {
            since = bufferingSinceMs
        } else {
            since = nowMs
            bufferingSinceMs = nowMs
        }
        if nowMs - since < Self.MIN_BUFFERING_MS { return nil }
        if bytesMoved && !arrivingNoted {
            arrivingNoted = true
            arrivingNoticeDue = true
        }
        let silentMs = nowMs - lastBytesAtMs
        if silentMs < Self.NO_BYTES_MS { return nil }
        lastBytesAtMs = nowMs
        return silentMs
    }

    /// Time since the last byte, or nil when the open is not counted.
    func silentForMs(nowMs: Int64) -> Int64? {
        guard lastTotal != nil else { return nil }
        return max(nowMs - lastBytesAtMs, 0)
    }

    /// True once per buffering episode in which bytes were seen arriving after `MIN_BUFFERING_MS` of buffering
    /// (for the "buffering, bytes arriving, no reopen" log line); clears itself.
    func takeBytesArrivingNotice() -> Bool {
        let due = arrivingNoticeDue
        arrivingNoticeDue = false
        return due
    }
}

/// Android `P/LiveStallPolicy.kt:23-185`: when a live channel that stopped drawing video is reconnected.
///  - Armed by the first rendered frame (or `armWithoutFrames`); `reset` disarms it.
///  - Only counts time while `eligible`; an ineligible sample restarts the stall clock.
///  - Any change of the counter is progress. No progress for `stallMs` (or `fastStall`) is one try.
///  - At most `maxTries` tries within any `windowMs`; the stall after that is one latched give-up, cleared by frames
///    flowing again or `reset`. Frames flowing for `healthyResetMs` clear the tries.
///  - Open wait: after a reconnect (or `noteOpenStarted`) the new connection has `openWaitMs` to complete; a timeout
///    is one try through the same tries and give-up. With `singleTry` the first timeout is the give-up.
final class LiveTVGlassStallPolicy {
    static let STALL_MS: Int64 = 15_000
    static let WINDOW_MS: Int64 = 120_000
    static let MAX_TRIES = 3
    /// Frames must flow this long after a reconnect before the try count is forgotten.
    static let HEALTHY_RESET_MS: Int64 = 60_000
    /// Time a reopen has to show a first frame or reach READY.
    static let OPEN_WAIT_MS: Int64 = 15_000

    enum Decision: Equatable {
        case none
        /// Reconnect to the live edge; `tryNumber` counts the tries inside the current window.
        case reconnect(tryNumber: Int)
        case giveUp
    }

    private let stallMs: Int64
    private let windowMs: Int64
    private let maxTries: Int
    private let healthyResetMs: Int64
    private let openWaitMs: Int64

    private var armed = false
    private var lastFrames: Int64 = 0
    private var lastProgressAtMs: Int64 = 0
    private var flowingSinceMs: Int64?
    private var gaveUp = false
    private var tryTimes: [Int64] = []

    // When the pending open wait (re)started; nil = no reopen waiting to complete.
    private var openWaitSinceMs: Int64?
    private var openSingleTry = false
    // The pending wait is the screen's first open (see `openWaitForFirstOpen`).
    private var openFirstOpen = false

    init(
        stallMs: Int64 = LiveTVGlassStallPolicy.STALL_MS,
        windowMs: Int64 = LiveTVGlassStallPolicy.WINDOW_MS,
        maxTries: Int = LiveTVGlassStallPolicy.MAX_TRIES,
        healthyResetMs: Int64 = LiveTVGlassStallPolicy.HEALTHY_RESET_MS,
        openWaitMs: Int64 = LiveTVGlassStallPolicy.OPEN_WAIT_MS
    ) {
        self.stallMs = stallMs
        self.windowMs = windowMs
        self.maxTries = maxTries
        self.healthyResetMs = healthyResetMs
        self.openWaitMs = openWaitMs
    }

    /// A different channel (or a fresh player): forget everything.
    func reset() {
        armed = false
        lastFrames = 0
        lastProgressAtMs = 0
        flowingSinceMs = nil
        gaveUp = false
        tryTimes.removeAll()
        clearOpenWait()
    }

    /// The last reconnect was not carried out: it does not count toward `maxTries`, and its open wait is withdrawn.
    func withdrawLastTry() {
        if !tryTimes.isEmpty { tryTimes.removeLast() }
        clearOpenWait()
    }

    /// True while a reopen waits for its connection to complete.
    var openWaitPending: Bool { openWaitSinceMs != nil }

    /// True while the pending wait is the screen's first open (its completion needs no open-sequence check).
    var openWaitForFirstOpen: Bool { openWaitSinceMs != nil && openFirstOpen }

    /// An open was asked for outside `sample` (Retry, a channel change, the first open). With `singleTry` the first
    /// `openWaitMs` without completion is the give-up.
    func noteOpenStarted(nowMs: Int64, singleTry: Bool, firstOpen: Bool = false) {
        openWaitSinceMs = nowMs
        openSingleTry = singleTry
        openFirstOpen = firstOpen
    }

    /// One second's step of the open wait. `completed` = the asked-for open started and has a first frame or is
    /// READY; ineligible restarts the wait from zero.
    func sampleOpen(nowMs: Int64, completed: Bool, eligible: Bool) -> Decision {
        guard let since = openWaitSinceMs else { return .none }
        if completed {
            clearOpenWait()
            return .none
        }
        if !eligible {
            openWaitSinceMs = nowMs
            return .none
        }
        if nowMs - since < openWaitMs { return .none }
        if openSingleTry {
            clearOpenWait()
            gaveUp = true
            return .giveUp
        }
        return countTry(nowMs: nowMs)
    }

    private func clearOpenWait() {
        openWaitSinceMs = nil
        openSingleTry = false
        openFirstOpen = false
    }

    /// `armWithoutFrames`: arm even with no rendered frame yet (the open plays with a video track), so sound with no
    /// picture at open is reopened after `stallMs` like a frozen picture.
    func sample(
        nowMs: Int64,
        renderedFrames: Int64,
        eligible: Bool,
        fastStall: Bool = false,
        armWithoutFrames: Bool = false
    ) -> Decision {
        let progressed = renderedFrames != lastFrames
        lastFrames = renderedFrames
        if !armed {
            if renderedFrames > 0 || armWithoutFrames {
                armed = true
                lastProgressAtMs = nowMs
                flowingSinceMs = nowMs
            }
            return .none
        }
        if !eligible {
            lastProgressAtMs = nowMs
            flowingSinceMs = nil
            return .none
        }
        if progressed {
            lastProgressAtMs = nowMs
            gaveUp = false
            let since: Int64
            if let flowingSinceMs {
                since = flowingSinceMs
            } else {
                since = nowMs
                flowingSinceMs = nowMs
            }
            if nowMs - since >= healthyResetMs { tryTimes.removeAll() }
            return .none
        }
        if !fastStall && nowMs - lastProgressAtMs < stallMs { return .none }
        flowingSinceMs = nil
        return countTry(nowMs: nowMs)
    }

    /// One try: reconnect (and start the open wait), or the single latched give-up when the tries are used.
    private func countTry(nowMs: Int64) -> Decision {
        if gaveUp {
            clearOpenWait()
            return .none
        }
        while let first = tryTimes.first, nowMs - first >= windowMs { tryTimes.removeFirst() }
        if tryTimes.count >= maxTries {
            gaveUp = true
            clearOpenWait()
            return .giveUp
        }
        tryTimes.append(nowMs)
        lastProgressAtMs = nowMs
        openWaitSinceMs = nowMs // the new connection has openWaitMs to complete
        openSingleTry = false
        openFirstOpen = false // a reopen is never the first open
        return .reconnect(tryNumber: tryTimes.count)
    }
}

/// Android `P/LiveStallWatch.kt:10-53` and `P/LiveNoBytesDetector.kt:20-30`: the watch's inputs and the give-up cause.
enum LiveTVGlassStallRules {
    /// `liveStallEligible`: the channel is meant to be playing and nothing else owns its recovery.
    static func stallEligible(
        userPaused: Bool,
        playWhenReady: Bool,
        hasError: Bool,
        locked: Bool,
        endPending: Bool,
        connectionWait: Bool,
        zapInFlight: Bool
    ) -> Bool {
        !userPaused && playWhenReady && !hasError && !locked && !endPending && !connectionWait && !zapInFlight
    }

    /// `liveOpenWaitEligible`: `stallEligible`'s inputs without `playWhenReady`, plus an error shown for this open
    /// and an open Sources panel, which hold the wait.
    static func openWaitEligible(
        userPaused: Bool,
        hasError: Bool,
        locked: Bool,
        endPending: Bool,
        connectionWait: Bool,
        zapInFlight: Bool,
        errorShownThisOpen: Bool,
        sourcesPanelOpen: Bool
    ) -> Bool {
        !userPaused && !hasError && !locked && !endPending && !connectionWait && !zapInFlight &&
            !errorShownThisOpen && !sourcesPanelOpen
    }

    /// `liveOpenWaitCompleted`: the asked-for open started (a first open skips that check) and shows a first frame
    /// or is READY.
    static func openWaitCompleted(
        firstOpen: Bool,
        openStartedSinceRequest: Bool,
        hasPlayer: Bool,
        firstFrame: Bool,
        ready: Bool
    ) -> Bool {
        (firstOpen || openStartedSinceRequest) && hasPlayer && (firstFrame || ready)
    }

    /// `liveGiveUpCause`: `counted` = the open's bytes are counted; `silentMs` = time since the last byte; `online` =
    /// the device has a network; `openNeverCompleted` = the give-up came from the open wait (offline gives OFFLINE,
    /// anything else NO_DATA).
    static func giveUpCause(
        counted: Bool,
        silentMs: Int64?,
        online: Bool,
        openNeverCompleted: Bool = false
    ) -> LiveTVGlassGiveUpCause {
        if !online { return .offline }
        if openNeverCompleted { return .noData }
        if counted, let silentMs, silentMs >= LiveTVGlassNoBytesDetector.NO_BYTES_MS { return .noData }
        if counted, silentMs != nil { return .noPicture }
        return .unknown
    }
}

/// Android `P/LiveStallWatch.kt:87-210` without the VPN gate (the app has no "Require VPN to play"; `vpnBlocked` is
/// always false, so `VpnBlocked` and `withdrawLastTry` are never reached): the 3 s detector feeds the 15 s policy.
///  - `reopen`: reopen the channel; the detector starts again and needs a moving picture.
///  - `giveUp`: the 3 tries in 2 minutes are used; latched until the picture moves again.
///  - `sampleOpen` watches a reopen that never connects; its actions carry `openWaitMs`.
final class LiveTVGlassStallWatch {
    enum Action: Equatable {
        case none
        /// `stalledMs`: the 3 s check fired; `noBytesMs`: the no-bytes check fired; `openWaitMs`: the open wait fired;
        /// all nil = the 15 s path.
        case reopen(stalledMs: Int64?, tryNumber: Int, noBytesMs: Int64?, openWaitMs: Int64?)
        case giveUp(stalledMs: Int64?, noBytesMs: Int64?, openWaitMs: Int64?)
    }

    private let detector = LiveTVGlassVideoStallDetector()
    private let policy = LiveTVGlassStallPolicy()
    /// Latched by `noteOpenErrorShown`; cleared by the next open, a reconnect or `reset`.
    private var openErrorShown = false

    init() {}

    /// Another channel, or the player was rebuilt: forget everything, the try count included.
    func reset() {
        detector.reset()
        policy.reset()
        openErrorShown = false
    }

    /// A fatal error was shown while the open wait was pending; ignored otherwise.
    func noteOpenErrorShown() {
        if policy.openWaitPending { openErrorShown = true }
    }

    /// `openWaitEligible`'s `errorShownThisOpen` for the pending wait.
    var openErrorShownThisOpen: Bool { openErrorShown && policy.openWaitPending }

    /// `eligible`: the 15 s path's condition. `playing`: `eligible` plus playing with a video track, not buffering or
    /// seeking (the 3 s path). `armAtOpen`: arm the 15 s path before the first frame.
    func sample(
        nowMs: Int64,
        renderedFrames: Int64,
        positionMs: Int64,
        eligible: Bool,
        playing: Bool,
        armAtOpen: Bool = false,
        noBytesMs: Int64? = nil
    ) -> Action {
        let stalledMs = detector.sample(
            nowMs: nowMs, renderedFrames: renderedFrames, positionMs: positionMs, playing: playing
        )
        // No network bytes while buffering counts now, like the 3 s check; same tries and give-up.
        let fastStall = stalledMs != nil || noBytesMs != nil
        switch policy.sample(
            nowMs: nowMs, renderedFrames: renderedFrames, eligible: eligible,
            fastStall: fastStall, armWithoutFrames: armAtOpen
        ) {
        case .none:
            return .none
        case .reconnect(let tryNumber):
            detector.reset()
            openErrorShown = false // the reopen's wait (countTry re-arms it) starts with no error shown
            return .reopen(stalledMs: stalledMs, tryNumber: tryNumber, noBytesMs: noBytesMs, openWaitMs: nil)
        case .giveUp:
            return .giveUp(stalledMs: stalledMs, noBytesMs: noBytesMs, openWaitMs: nil)
        }
    }

    /// Retry, a channel change or the first open asked for an open; `singleTry` = one `OPEN_WAIT_MS` attempt.
    func noteOpenStarted(nowMs: Int64, singleTry: Bool, firstOpen: Bool = false) {
        openErrorShown = false // a new open starts with no error shown
        policy.noteOpenStarted(nowMs: nowMs, singleTry: singleTry, firstOpen: firstOpen)
    }

    /// True while a reopen waits for its connection to complete.
    var openWaitPending: Bool { policy.openWaitPending }

    /// The pending wait is the screen's first open.
    var openWaitForFirstOpen: Bool { policy.openWaitForFirstOpen }

    /// One second's step of the open wait. `completed` = `openWaitCompleted`; `eligible` = `openWaitEligible`.
    func sampleOpen(nowMs: Int64, completed: Bool, eligible: Bool) -> Action {
        switch policy.sampleOpen(nowMs: nowMs, completed: completed, eligible: eligible) {
        case .none:
            // The wait ended (completed); a later stall reopen's wait starts clean.
            if !policy.openWaitPending { openErrorShown = false }
            return .none
        case .reconnect(let tryNumber):
            detector.reset()
            openErrorShown = false
            return .reopen(
                stalledMs: nil, tryNumber: tryNumber, noBytesMs: nil, openWaitMs: LiveTVGlassStallPolicy.OPEN_WAIT_MS
            )
        case .giveUp:
            return .giveUp(stalledMs: nil, noBytesMs: nil, openWaitMs: LiveTVGlassStallPolicy.OPEN_WAIT_MS)
        }
    }
}

/// Android `P/LiveStreamEndPolicy.kt:14-86`: what a live channel's end means. One instance per player; `onEnded` for
/// each end, `reset` when the channel changes.
///  - Not live: `natural`. App in the background, or the viewer left: `ignore`.
///  - Otherwise up to `BACKOFF_MS.count` tries, each after its own wait; an end `HEALTHY_RESET_MS` or more after the
///    last try started, or after a reconnect that played `PLAYED_WELL_MS`, starts the tries over; after the last try,
///    one `giveUp`. The `MAX_CLOSES_IN_WINDOW`+1st close inside `CLOSE_WINDOW_MS` gives up too.
final class LiveTVGlassStreamEndPolicy {
    /// Wait before try 1, 2, 3.
    static let BACKOFF_MS: [Int64] = [2_000, 5_000, 10_000]
    /// A stream that stayed up this long after a try was a good connection; its end is a new close.
    static let HEALTHY_RESET_MS: Int64 = 60_000
    /// Playback after a reconnect's first frame that makes it a good one.
    static let PLAYED_WELL_MS: Int64 = 30_000
    /// Provider closes of one channel inside `CLOSE_WINDOW_MS` that still reconnect; the next one gives up.
    static let MAX_CLOSES_IN_WINDOW = 3
    static let CLOSE_WINDOW_MS: Int64 = 10 * 60_000

    enum Decision: Equatable {
        case natural
        case ignore
        case reconnect(tryNumber: Int, delayMs: Int64)
        case giveUp
    }

    /// False switches the close-bound give-up off (Android's Multiview tiles; the glass player passes true).
    private let closeBoundEnabled: Bool
    private var tries = 0
    private var lastTryAtMs: Int64 = 0
    /// When each provider close of this channel came; only the last `CLOSE_WINDOW_MS` are kept.
    private var closeTimes: [Int64] = []

    init(closeBoundEnabled: Bool = true) {
        self.closeBoundEnabled = closeBoundEnabled
    }

    func reset() {
        tries = 0
        lastTryAtMs = 0
        closeTimes.removeAll()
    }

    /// `firstFrameAtMs`: when the latest first frame was rendered (0 = none). `countsAsClose` false is a failed
    /// reconnect try: it uses up a try but is not a new provider close for the close bound.
    func onEnded(
        nowMs: Int64,
        isLive: Bool,
        inBackground: Bool,
        viewerLeft: Bool,
        firstFrameAtMs: Int64 = 0,
        countsAsClose: Bool = true
    ) -> Decision {
        if !isLive { return .natural }
        if inBackground || viewerLeft { return .ignore }
        // Separate bound, not cleared by the resets below: a channel that dies every 35-59 s would be "try 1" forever.
        if closeBoundEnabled && countsAsClose {
            while let first = closeTimes.first, nowMs - first >= Self.CLOSE_WINDOW_MS { closeTimes.removeFirst() }
            closeTimes.append(nowMs)
            if closeTimes.count > Self.MAX_CLOSES_IN_WINDOW {
                closeTimes.removeAll()
                tries = 0
                lastTryAtMs = 0
                return .giveUp
            }
        }
        if tries > 0 && nowMs - lastTryAtMs >= Self.HEALTHY_RESET_MS { tries = 0 }
        if tries > 0 && firstFrameAtMs > lastTryAtMs && nowMs - firstFrameAtMs >= Self.PLAYED_WELL_MS { tries = 0 }
        if tries >= Self.BACKOFF_MS.count { return .giveUp }
        let delayMs = Self.BACKOFF_MS[tries]
        tries += 1
        lastTryAtMs = nowMs
        return .reconnect(tryNumber: tries, delayMs: delayMs)
    }
}

/// Android `P/LiveErrorScreenPolicy.kt:15-26`: what each live error screen does. Retry shows on all four; only the
/// give-up stops the player; Retry reopens as a restore.
enum LiveTVGlassErrorScreenPolicy {
    enum Screen: Equatable { case gaveUp, streamEnded, playerError, noPicture }

    /// Passed as `mustRestore` by the Retry button's reopen.
    static let RETRY_MUST_RESTORE = true

    static func retryShown(_ screen: Screen) -> Bool {
        switch screen {
        case .gaveUp, .streamEnded, .playerError, .noPicture: return true
        }
    }

    static func stopsPlayer(_ screen: Screen) -> Bool { screen == .gaveUp }
}

/// 2.6 T9: what the player does where it would show its error, after its own retries and copies.
enum LiveTVGlassGiveUpStep: Equatable {
    case showError
    /// Opened by Sports for a game: ask it for another channel first.
    case askGame
    /// This load already asked; the answer decides.
    case wait

    /// `askedLoad`: the load a question is running for.
    static func of(hasGame: Bool, askedLoad: UInt64?, load: UInt64) -> LiveTVGlassGiveUpStep {
        guard hasGame else { return .showError }
        return askedLoad == load ? .wait : .askGame
    }
}

/// 2.3 T10, Android `P/LiveBackgroundPolicy.kt:7-31`: Home on a live channel releases the stream for the background,
/// and the way back opens exactly one stream.
enum LiveTVGlassBackgroundPolicy {
    enum ResumeAction: Equatable {
        /// Nothing was released for the background, or the channel is not live: the VOD paths run as before.
        case none
        /// The live-edge reconnect opens the one stream; no rebuild before it.
        case leaveToReconnect
        /// No reconnect follows (no channel to resolve): rebuild the current stream once, playing.
        case rebuildPlaying
    }

    /// A live channel releases on background (Android `releasesOnBackground`).
    static func releasesOnBackground(isLiveChannel: Bool) -> Bool { isLiveChannel }

    static func resumeAction(
        isLiveChannel: Bool,
        releasedForBackground: Bool,
        crashRecoveryPending: Bool,
        reconnectFollows: Bool
    ) -> ResumeAction {
        if !isLiveChannel || !(releasedForBackground || crashRecoveryPending) { return .none }
        return reconnectFollows ? .leaveToReconnect : .rebuildPlaying
    }
}

// MARK: - PURE END

/// The glass live error screen (Android `uiState.error` with `liveRetryAvailable`), shown by the player's error
/// overlay through `PlayerViewModel.currentErrorDiagnostic`: the headline is the title, the cause line the message.
struct LiveTVGlassErrorScreenState: Equatable {
    let screen: LiveTVGlassErrorScreenPolicy.Screen
    let diagnostic: PlaybackErrorDiagnostic

    /// `live_stream_ended_error` (Android `showLiveStreamEndedError`).
    static func streamEnded() -> LiveTVGlassErrorScreenState {
        LiveTVGlassErrorScreenState(screen: .streamEnded, diagnostic: diagnostic(
            title: L10n.string(
                "live_stream_ended_error",
                fallback: "The channel stopped streaming. Try Sources for another copy, or go Back."
            ),
            message: "",
            offline: false
        ))
    }

    /// 2.6 T9: the game Sports opened the channel for is over. `.gaveUp`'s rules: the engine stops under it, Retry reopens.
    static func gameEnded(finalScore: String?) -> LiveTVGlassErrorScreenState {
        let message = finalScore.map {
            L10n.format("sports_player_game_ended", fallback: "This game has ended (%1$s)", $0)
        } ?? L10n.string("sports_player_game_ended_no_score", fallback: "This game has ended")
        // Its own badge: nothing went wrong with the stream.
        return LiveTVGlassErrorScreenState(screen: .gaveUp, diagnostic: PlaybackErrorDiagnostic(
            origin: .playerEngine,
            badgeText: "GAME ENDED",
            badgeIconName: "flag.checkered",
            title: L10n.string("sports_player_game_ended_title", fallback: "Game ended"),
            message: message,
            suggestedAction: "",
            technicalDetails: nil,
            host: nil
        ))
    }

    /// 2.3 T8: a live open or play error with Android's live words (`live_tv_error_*`, Android `showFatalError`
    /// with `liveRetryAvailable`); the player is not stopped.
    static func playerError(_ message: String) -> LiveTVGlassErrorScreenState {
        LiveTVGlassErrorScreenState(screen: .playerError, diagnostic: diagnostic(title: message, message: "", offline: false))
    }

    /// 2.3 T8: a live error Android has no live words for keeps today's diagnostic text; origin `.playerEngine`
    /// unless `.network`, so the film "Other Sources" button never shows.
    static func playerError(diagnostic d: PlaybackErrorDiagnostic) -> LiveTVGlassErrorScreenState {
        let origin: PlaybackErrorOrigin = d.origin == .network ? .network : .playerEngine
        return LiveTVGlassErrorScreenState(screen: .playerError, diagnostic: PlaybackErrorDiagnostic(
            origin: origin,
            badgeText: d.badgeText,
            badgeIconName: d.badgeIconName,
            title: d.title,
            message: d.message,
            suggestedAction: d.suggestedAction,
            technicalDetails: d.technicalDetails,
            host: d.host,
            httpStatusCode: d.httpStatusCode
        ))
    }

    /// 2.3 T8: the no-picture text (Android `showLiveNoPictureError`, `LiveTVGlassLiveErrorWords.noPictureText`);
    /// the player is not stopped.
    static func noPicture(_ message: String) -> LiveTVGlassErrorScreenState {
        LiveTVGlassErrorScreenState(screen: .noPicture, diagnostic: diagnostic(title: message, message: "", offline: false))
    }

    /// `live_stall_gave_up_error` with its cause line (Android `showLiveGaveUpError`); `.unknown` has none.
    static func gaveUp(cause: LiveTVGlassGiveUpCause) -> LiveTVGlassErrorScreenState {
        let causeLine: String
        switch cause {
        case .noData:
            causeLine = L10n.string(
                "live_stall_cause_no_data",
                fallback: "No data from the stream host. This points at the stream host, not your connection."
            )
        case .noPicture:
            causeLine = L10n.string(
                "live_stall_cause_no_picture",
                fallback: "Data is arriving but the picture does not move. This points at the stream, not your connection."
            )
        case .offline:
            causeLine = L10n.string("live_stall_cause_offline", fallback: "This device has no network connection.")
        case .unknown:
            causeLine = ""
        }
        return LiveTVGlassErrorScreenState(screen: .gaveUp, diagnostic: diagnostic(
            title: L10n.string("live_stall_gave_up_error", fallback: "The channel stopped and could not be reopened."),
            message: causeLine,
            offline: cause == .offline
        ))
    }

    /// Origin `.playerEngine` (not `.hostingProvider`), so the overlay's generic "Other Sources" button, which opens
    /// the film Sources panel, never shows here; `.network` only for the offline cause.
    private static func diagnostic(title: String, message: String, offline: Bool) -> PlaybackErrorDiagnostic {
        PlaybackErrorDiagnostic(
            origin: offline ? .network : .playerEngine,
            badgeText: offline ? "NO INTERNET CONNECTION" : "LIVE STREAM STOPPED",
            badgeIconName: offline ? "wifi.slash" : "antenna.radiowaves.left.and.right.slash",
            title: title,
            message: message,
            suggestedAction: "",
            technicalDetails: nil,
            host: nil
        )
    }
}

/// The stall watch loop's own state (Android `startLiveStallWatch`'s locals): the watch, the no-bytes detector, the
/// frame counter and the channel watched.
@MainActor
final class LiveTVGlassWatchLoopState {
    let watch = LiveTVGlassStallWatch()
    let noBytes = LiveTVGlassNoBytesDetector()
    let frames = LiveTVGlassFrameCounter()
    var still = LiveTVGlassStillWatch() // 2.4 T95: trace lines only
    var watchedKey: String?

    func reset() {
        watch.reset()
        noBytes.reset()
        frames.reset()
        still = LiveTVGlassStillWatch()
        watchedKey = nil
    }
}

/// Android `liveDeviceOnline` (`P/PlayerViewModelLiveOverlay.kt:1164-1168`): the device has a usable network path.
/// Unreadable (no update yet) counts as online, as Android.
final class LiveTVGlassNetworkReader: @unchecked Sendable {
    static let shared = LiveTVGlassNetworkReader()

    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var satisfied: Bool?

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock()
            self.satisfied = path.status == .satisfied
            self.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "nuvio.livetv.glass.network"))
    }

    var isOnline: Bool {
        lock.lock()
        defer { lock.unlock() }
        return satisfied ?? true
    }
}

/// The glass stall watch's frame counter (Android `renderedOutputBufferCount`), per AetherEngine route:
///  - `.software`: `softwareHostFramesEnqueued` (restarts at 0 on a new load).
///  - `.loopback`, `.remoteBypass`: AVPlayer's measured `currentVideoFrameRate` (0 while paused or frozen) times the
///    seconds since the last sample, accumulated (as `AetherEngine.swift:9193-9196` reads it).
///  - `.audio`, `.none`: no frames (0).
/// Restarts at 0 when the load generation changes.
final class LiveTVGlassFrameCounter {
    private var generation: UInt64?
    private var accumulated: Double = 0
    private var lastSampleAtMs: Int64?

    func reset() {
        generation = nil
        accumulated = 0
        lastSampleAtMs = nil
    }

    @MainActor
    func sample(engine: AetherEngine, loadGeneration: UInt64, nowMs: Int64) -> Int64 {
        if generation != loadGeneration {
            generation = loadGeneration
            accumulated = 0
            lastSampleAtMs = nil
        }
        let previousAtMs = lastSampleAtMs
        lastSampleAtMs = nowMs
        switch engine.videoRoute {
        case .software:
            return Int64(engine.softwareHostFramesEnqueued)
        case .loopback, .remoteBypass:
            let rate = engine.currentAVPlayer?.currentItem?.tracks
                .lazy.map(\.currentVideoFrameRate).first { $0 > 0 } ?? 0
            if let previousAtMs, nowMs > previousAtMs {
                accumulated += Double(rate) * Double(nowMs - previousAtMs) / 1_000
            }
            return Int64(accumulated)
        case .audio, .none:
            return 0
        }
    }
}
