import Foundation

/// 2.4 T92 (device check 6, new fault A): tells a pause the player made itself from one the viewer or the system made.
///
/// When a live source goes quiet, AVPlayer plays out what was downloaded, reaches the end of the item and stops; AetherEngine
/// starts it again three times and then publishes `.paused`, although the viewer still wants to play. The same reading comes
/// while a fresh item is mounted. Only these known cases count as the player's own; any other pause stays the viewer's: the
/// app's own pause command, a stop somebody asked the player for (Picture in Picture) and a system interruption (Siri).
/// Main thread only. Holds no item: the references are weak, so a new item never inherits an old one's end.
final class LiveTVGlassEnginePause {
    /// AetherEngine's `stallRecoveryWindowSeconds`: a stop without a reason this soon after a stall is the player's.
    static let STALL_WINDOW_MS: Int64 = 30_000

    private weak var endedItem: AnyObject?
    private weak var stalledItem: AnyObject?
    private var stalledAtMs: Int64 = 0
    /// The last stop was asked for by somebody else than the app's own command, or came from the system.
    private var stoppedFromOutside = false
    private var stoppedAfterStall = false

    /// The item played to its end, or failed to.
    func noteEnd(of item: AnyObject) {
        endedItem = item
    }

    func noteStall(of item: AnyObject, nowMs: Int64) {
        stalledItem = item
        stalledAtMs = nowMs
    }

    /// The player's rate changed. `named` = AVPlayer gave a reason (a rate write, an interruption, the background); a
    /// stop at the end of an item or in a stall has none.
    func noteRate(_ rate: Float, named: Bool, item: AnyObject?, nowMs: Int64) {
        stoppedFromOutside = rate == 0 && named
        stoppedAfterStall = rate == 0 && !named && item != nil && item === stalledItem
            && nowMs - stalledAtMs < Self.STALL_WINDOW_MS
    }

    /// `appWantsPlay`: the app's last command was play. `item` is the player's current one, nil while it has none.
    func isEnginePause(enginePaused: Bool, appWantsPlay: Bool, item: AnyObject?, itemReady: Bool) -> Bool {
        guard enginePaused, appWantsPlay, !stoppedFromOutside else { return false }
        guard let item, itemReady else { return true }
        return item === endedItem || stoppedAfterStall
    }

    /// 2.4 T100 (device check 7, step 107-E.1): the picture is not moving, and nobody asked for that. Wider than
    /// `isEnginePause`: after an item change the engine seeks back to the place it held and says `.seeking`, not
    /// `.paused`, for as long as the source needs to deliver that place. For the status and the Play/Pause key only.
    func standsStillByItself(enginePaused: Bool, appWantsPlay: Bool, item: AnyObject?, itemReady: Bool) -> Bool {
        guard appWantsPlay, !stoppedFromOutside else { return false }
        return !enginePaused
            || isEnginePause(enginePaused: enginePaused, appWantsPlay: appWantsPlay, item: item, itemReady: itemReady)
    }

    /// What the glass live player takes for the viewer's pause.
    static func viewerPaused(enginePaused: Bool, enginePause: Bool) -> Bool {
        enginePaused && !enginePause
    }
}
