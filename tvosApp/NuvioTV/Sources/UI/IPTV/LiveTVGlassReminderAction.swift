// "Reminders change the channel" (2.2.1 T7): Android LiveTvReminderChannelChange.kt:48-71 reminderActionFor,
// branch for branch. Pure logic, stdlib only (run locally per cookbook C0007).

/// What the app is playing, as the reminder centre sees it (fed by the root).
enum LiveTVGlassReminderPlayback: Equatable {
    /// Nothing full screen.
    case off
    /// A Live TV channel full screen; its base channel id.
    case live(channelID: String)
    /// Any other player (a movie, an episode, a recording) or Multi-View.
    case other
}

/// Android ReminderAction.
enum LiveTVGlassReminderAction: Equatable {
    case wait
    case nothing
    case showDialog
    case autoSwitch

    /// Android AUTO_SWITCH_WINDOW_MS: a start passed longer ago than this shows the dialog instead.
    static let autoSwitchWindowMs: Int64 = 30_000

    /// Android reminderActionFor, in its order: setting off, already on the channel, another player, not started,
    /// then auto-switch only in the foreground, once per key and start, for an app opened by the start and within
    /// the window. `reminderChannelID` nil never matches the live channel.
    static func reminderActionFor(
        key: String,
        startMs: Int64,
        reminderChannelID: String?,
        nowMs: Int64,
        changeChannel: Bool,
        playback: LiveTVGlassReminderPlayback,
        foreground: Bool,
        triedKeys: Set<String>,
        switchedStarts: Set<Int64>,
        appOpenedAtMs: Int64
    ) -> LiveTVGlassReminderAction {
        if !changeChannel { return .showDialog }
        if case .live(let channelID) = playback, let reminderChannelID, channelID == reminderChannelID {
            return .nothing
        }
        if playback == .other { return .showDialog }
        if nowMs < startMs { return .wait }
        if foreground,
           !triedKeys.contains(key),
           !switchedStarts.contains(startMs),
           appOpenedAtMs <= startMs,
           nowMs - startMs <= autoSwitchWindowMs {
            return .autoSwitch
        }
        return .showDialog
    }
}
