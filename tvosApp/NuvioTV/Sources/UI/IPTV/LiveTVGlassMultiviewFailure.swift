import Foundation

/// 2.4 T4: a Multiview tile's failure and rescue rules (Android `A/livetv/player/MultiviewTileStall.kt`,
/// `C/MultiviewTileFailure.kt`, `MultiviewController.kt:1263-1340`). The pure part runs locally per C0007; the words
/// at the end are the app's (`L10n`).

// MARK: - PURE BEGIN

/// Android `MultiviewController.TileLiveStatus`: the tile's own live reconnect, shown as a short line on the tile.
enum LiveTVGlassMultiviewTileLiveStatus: Equatable {
    /// Android NONE (not `.none`: that would compare against `Optional.none` on an optional tile).
    case normal
    /// The stream ended or failed and a try is under way ("Reconnecting…" over the video).
    case reconnecting
    /// The last try failed, or a final answer: the tile waits for the viewer.
    case ended
    /// Gave up and tries again in a minute (every 5 minutes after `retryRounds` rounds).
    case retryWait
}

enum LiveTVGlassMultiviewRescueRules {
    /// R2: an open (or reconnect try) with no new picture this long is a failed try.
    static let openTimeoutMs: Int64 = 20_000
    /// R3: the wait before a tile that gave up tries again, for the first `retryRounds` rounds.
    static let retryWaitMs: Int64 = 60_000
    static let retryRounds = 10
    /// Build 24 item 2: the wait between rounds once `retryRounds` one-minute rounds have run.
    static let slowRetryWaitMs: Int64 = 300_000
    /// No new frame this long is a frozen picture (the stall detector's 3 s).
    static let tileFrozenMs: Int64 = 3_000

    /// `openedAtMs`: when the tile's stream was last opened (0 = it drew a picture since, or none open).
    static func openTimedOut(openedAtMs: Int64, nowMs: Int64, timeoutMs: Int64 = openTimeoutMs) -> Bool {
        openedAtMs > 0 && nowMs - openedAtMs >= timeoutMs
    }

    /// Android `multiviewRetryLaterAllowed`: no round cap since build 24; a final answer waits for the viewer.
    static func retryLaterAllowed(finalAnswer: Bool) -> Bool {
        !finalAnswer
    }

    /// Android `multiviewRetryWaitMs`: 1 minute for the first `retryRounds` rounds, then 5 minutes.
    static func retryWaitMs(retryRound: Int) -> Int64 {
        retryRound < retryRounds ? retryWaitMs : slowRetryWaitMs
    }

    /// Android `multiviewRetryRoundLabel`: "round=3/10" up to round 10, then "round=11 every 5 min".
    static func retryRoundLabel(_ round: Int) -> String {
        round <= retryRounds ? "round=\(round)/\(retryRounds)" : "round=\(round) every 5 min"
    }

    /// Android `multiviewGiveUpStatus`: a scheduled retry shows the retry text; otherwise ENDED.
    static func giveUpStatus(retryScheduled: Bool) -> LiveTVGlassMultiviewTileLiveStatus {
        retryScheduled ? .retryWait : .ended
    }
}

/// Android `MultiviewTileRescue`: one tile's R2 (open timeout) and R3 (retry rounds) bookkeeping. The controller
/// calls `sample` once a second (not while away: `onAway`), `onOpened` at every load, `onGaveUp` at every give-up
/// and `onPlaying` at ready. No VPN gate (tvOS has none).
final class LiveTVGlassMultiviewTileRescue {
    /// When the stream was last opened; 0 = the open drew a playing picture since, or none is open.
    private(set) var openedAtMs: Int64
    private var framesAtOpen: Int64 = 0
    private(set) var retryRound = 0
    /// When the next retry round is due; 0 = none waiting.
    private(set) var retryAtMs: Int64 = 0
    private var goodSinceMs: Int64 = 0
    private(set) var lastFrames: Int64 = 0
    private(set) var lastFrameChangeAtMs: Int64
    private var lastPositionMs: Int64 = 0
    private(set) var soundMoving = false
    /// Sticky: a picture was drawn (a frame counter above 0) since this record began.
    private(set) var drewPicture = false

    init(nowMs: Int64) {
        openedAtMs = nowMs
        lastFrameChangeAtMs = nowMs
    }

    var retryWaiting: Bool { retryAtMs > 0 }

    func onOpened(nowMs: Int64) {
        openedAtMs = nowMs
        framesAtOpen = lastFrames
        lastFrameChangeAtMs = nowMs
    }

    /// Time away (full screen, background) counts toward neither the open timeout nor a frozen picture.
    func onAway(nowMs: Int64) {
        if openedAtMs > 0 { openedAtMs = nowMs }
        lastFrameChangeAtMs = nowMs
        goodSinceMs = 0
    }

    /// One poll sample. 60 s of frames without a 3 s gap give back the retry rounds. The open is done only when a
    /// new frame was drawn AND the player is ready (or ready with no video).
    func sample(nowMs: Int64, frames: Int64, positionMs: Int64, ready: Bool, hasVideo: Bool) {
        if frames > 0 && frames != lastFrames { lastFrameChangeAtMs = nowMs }
        if frames > 0 { drewPicture = true }
        lastFrames = frames
        soundMoving = positionMs != lastPositionMs
        lastPositionMs = positionMs
        if nowMs - lastFrameChangeAtMs >= LiveTVGlassMultiviewRescueRules.tileFrozenMs {
            goodSinceMs = 0
        } else if frames > 0 {
            if goodSinceMs == 0 { goodSinceMs = nowMs }
            if nowMs - goodSinceMs >= LiveTVGlassMultiviewRescueRules.retryWaitMs { retryRound = 0 }
        }
        if openedAtMs > 0 && ready && ((frames > 0 && frames != framesAtOpen) || !hasVideo) {
            openedAtMs = 0
        }
    }

    func openTimedOut(nowMs: Int64) -> Bool {
        LiveTVGlassMultiviewRescueRules.openTimedOut(openedAtMs: openedAtMs, nowMs: nowMs)
    }

    /// The timed-out open is being counted as a failed try.
    func clearOpen() {
        openedAtMs = 0
    }

    func retryDue(nowMs: Int64) -> Bool {
        retryAtMs > 0 && nowMs >= retryAtMs
    }

    /// Starts the due round; returns its number (1, 2, ...; no cap).
    func startRetryRound() -> Int {
        retryRound += 1
        retryAtMs = 0
        return retryRound
    }

    /// A give-up: true when a retry round is scheduled, false on a final answer (the tile waits for the viewer).
    func onGaveUp(nowMs: Int64, finalAnswer: Bool) -> Bool {
        openedAtMs = 0
        if LiveTVGlassMultiviewRescueRules.retryLaterAllowed(finalAnswer: finalAnswer) {
            retryAtMs = nowMs + LiveTVGlassMultiviewRescueRules.retryWaitMs(retryRound: retryRound)
            return true
        }
        retryAtMs = 0
        return false
    }

    func onPlaying() {
        retryAtMs = 0
    }
}

/// Android `multiviewTileStatusTextRes` (`MultiviewTileStall.kt:255-271`): the text keys of a status.
enum LiveTVGlassMultiviewTileStatusText: Equatable {
    case retryWait
    case retryWaitSlow
    case noVideoRetryWait
    case noVideoRetryWaitSlow
    case streamEnded
    case noVideoEnded

    /// nil for the statuses with no text of their own. ENDED ignores `slowRetry`.
    static func of(
        status: LiveTVGlassMultiviewTileLiveStatus,
        drewPicture: Bool,
        slowRetry: Bool
    ) -> LiveTVGlassMultiviewTileStatusText? {
        switch status {
        case .retryWait:
            if drewPicture && slowRetry { return .retryWaitSlow }
            if drewPicture { return .retryWait }
            if slowRetry { return .noVideoRetryWaitSlow }
            return .noVideoRetryWait
        case .ended:
            return drewPicture ? .streamEnded : .noVideoEnded
        case .normal, .reconnecting:
            return nil
        }
    }
}

/// What a tile shows instead of its video (Android `MultiviewScreen.kt:878-903`, first match wins); nil = the video.
enum LiveTVGlassMultiviewTileText: Equatable {
    case unreachable
    case status(LiveTVGlassMultiviewTileStatusText)
    case http(Int)
    case noDecoder

    /// `urlMissing`: no URL on return (unresolved); `failed`: a failure with no HTTP status (Android
    /// `playbackErrorCode != null`).
    static func choose(
        urlMissing: Bool,
        liveStatus: LiveTVGlassMultiviewTileLiveStatus,
        drewPicture: Bool,
        slowRetry: Bool,
        httpStatus: Int?,
        decoderError: Bool,
        failed: Bool
    ) -> LiveTVGlassMultiviewTileText? {
        if urlMissing { return .unreachable }
        if liveStatus == .retryWait,
           let text = LiveTVGlassMultiviewTileStatusText.of(status: liveStatus, drewPicture: drewPicture, slowRetry: slowRetry) {
            return .status(text)
        }
        if let httpStatus { return .http(httpStatus) }
        if decoderError { return .noDecoder }
        if failed { return .unreachable }
        if liveStatus == .ended,
           let text = LiveTVGlassMultiviewTileStatusText.of(status: liveStatus, drewPicture: drewPicture, slowRetry: slowRetry) {
            return .status(text)
        }
        return nil
    }
}

/// Android `MultiviewTileFailureAction` (`C/MultiviewTileFailure.kt`).
enum LiveTVGlassMultiviewFailureAction: Equatable {
    /// Reopen the tile at the live edge (tries and waits from the end policy).
    case reconnect
    /// Show the failure on the tile and stay put.
    case showError
}

enum LiveTVGlassMultiviewFailureRules {
    /// Android `multiviewTileFailureAction`: reconnects only when the tile played since its last open or a try awaits
    /// its outcome. A decoder error or a final answer never retries; connections busy is final on a first open, a
    /// failed try while a try awaits (the provider may still count the closed stream's slot).
    static func action(
        playedSinceOpen: Bool,
        awaitingReconnect: Bool,
        finalResponse: Bool,
        connectionsBusy: Bool,
        decoderError: Bool
    ) -> LiveTVGlassMultiviewFailureAction {
        if decoderError || finalResponse { return .showError }
        if connectionsBusy { return awaitingReconnect ? .reconnect : .showError }
        if playedSinceOpen || awaitingReconnect { return .reconnect }
        return .showError
    }

    /// Android `multiviewPendingTryMayOpen`: the tile still exists with the same live record, and nothing is away.
    static func pendingTryMayOpen(tileStillThere: Bool, samePlayer: Bool, suspended: Bool, inBackground: Bool) -> Bool {
        tileStillThere && samePlayer && !suspended && !inBackground
    }

    /// Android `isMultiviewNoRetryResponse` (`MultiviewController.kt:1276`): login refused, no such channel, or busy.
    static func isNoRetryResponse(httpStatus: Int?, responseBody: String?) -> Bool {
        guard let httpStatus else { return false }
        if httpStatus == 401 || httpStatus == 403 || httpStatus == 404 || httpStatus == 410 { return true }
        return isConnectionsBusyResponse(httpStatus: httpStatus, responseBody: responseBody)
    }

    /// Android `isMultiviewConnectionsBusyResponse` (`:1332`): a 503/429 classified as connections in use or the
    /// login's stream cap.
    static func isConnectionsBusyResponse(httpStatus: Int?, responseBody: String?) -> Bool {
        guard httpStatus == 503 || httpStatus == 429 else { return false }
        switch LiveTVGlassDispatcharrError.classify(httpStatusCode: httpStatus, responseBody: responseBody) {
        case .connectionsInUse, .userStreamLimit: return true
        default: return false
        }
    }

    /// Android `isMultiviewDecoderError` (DECODER_INIT_FAILED / DECODER_QUERY_FAILED): no free video decoder.
    /// AVErrorDecoderTemporarilyUnavailable (-11839) or kVTVideoDecoderNotAvailableNowErr (-12913); not a decode
    /// failure (-11821, -12911: Android excludes those). AetherEngine exposes only the top-level NSError (R2.4-012),
    /// so a -12913 under a -11839 is unreachable here. 2.4 T30 (F6): the engine reports (NSOSStatusErrorDomain,
    /// -12913) on top when the pane opts in (`LoadOptions.reportsDecoderUnavailable`, glass Multiview only): -12913
    /// or -12911 for >= 2 s and >= 10 errors with no frame; a -12911 is reported as -12913 only under that rule.
    /// Callers ask only when there is no HTTP status.
    static func isDecoderError(domain: String?, code: Int?) -> Bool {
        guard let domain, let code else { return false }
        return (domain == "AVFoundationErrorDomain" && code == -11839)
            || (domain == "NSOSStatusErrorDomain" && code == -12913)
    }

    /// 2.4 T41 (G5), T46 (C10-1), T77: a tile with no picture 20 s after its open is read as "out of decoders" without
    /// an engine error only when this is its first open (`reconnectAwaited`, `drewBefore` false), another tile draws,
    /// and the engine has read a video track from this stream (`sourceHasVideo`). With no video track the server has
    /// sent nothing to decode: a counted failed try, which ends in the channel's own "not sending video" words.
    static func infersDecoderLimit(
        reconnectAwaited: Bool,
        drewBefore: Bool,
        sourceHasVideo: Bool,
        otherTileDraws: Bool
    ) -> Bool {
        !reconnectAwaited && !drewBefore && sourceHasVideo && otherTileDraws
    }

    /// The log line's `class=`: the Dispatcharr class of an HTTP answer, else `decoder` or `unreachable`.
    static func failureClass(httpStatus: Int?, decoderError: Bool) -> String {
        guard let httpStatus else { return decoderError ? "decoder" : "unreachable" }
        switch LiveTVGlassDispatcharrError.classify(httpStatusCode: httpStatus, responseBody: nil) {
        case .connectionsInUse: return "connectionsInUse"
        case .userStreamLimit: return "userStreamLimit"
        case .authFailed: return "authFailed"
        case .streamNotFound: return "streamNotFound"
        case .unreachable: return "unreachable"
        case .noPicture: return "noPicture"
        case .other: return "other"
        }
    }
}

// MARK: - PURE END

extension LiveTVGlassMultiviewTileStatusText {
    /// Android `strings.xml:4007-4017` (`multiview_tile_*`), English as the fallback.
    var words: String {
        switch self {
        case .retryWait:
            return L10n.string(
                "multiview_tile_retry_wait",
                fallback: "The channel stopped streaming. Trying again every minute."
            )
        case .retryWaitSlow:
            return L10n.string(
                "multiview_tile_retry_wait_slow",
                fallback: "The channel stopped streaming. Trying again every 5 minutes."
            )
        case .noVideoRetryWait:
            return L10n.string(
                "multiview_tile_no_video_retry_wait",
                fallback: "This channel is not sending video yet. Trying again every minute."
            )
        case .noVideoRetryWaitSlow:
            return L10n.string(
                "multiview_tile_no_video_retry_wait_slow",
                fallback: "This channel is not sending video yet. Trying again every 5 minutes."
            )
        case .streamEnded:
            return L10n.string(
                "multiview_tile_stream_ended",
                fallback: "The channel stopped streaming. Remove this tile, or replace it with another channel."
            )
        case .noVideoEnded:
            return L10n.string(
                "multiview_tile_no_video_ended",
                fallback: "This channel is not sending video. Remove this tile, or replace it with another channel."
            )
        }
    }
}

extension LiveTVGlassMultiviewTileText {
    /// The tile's words; `providerName` is the tile's source name, "Live TV" when blank (Android
    /// `MultiviewViewModel.kt:253`). The response body is never available: a 503 reads as connections in use.
    func words(providerName: String) -> String {
        switch self {
        case .unreachable:
            return L10n.format(
                "live_tv_error_unreachable",
                fallback: "Could not reach %1$s. Check the network connection and try again.",
                providerName
            )
        case .status(let text):
            return text.words
        case .http(let status):
            return LiveTVGlassLiveErrorWords.httpErrorMessage(status: status, providerName: providerName)
        case .noDecoder:
            return L10n.string(
                "multiview_tile_no_decoder",
                fallback: "This TV can't play another channel at once. Remove a tile."
            )
        }
    }
}
