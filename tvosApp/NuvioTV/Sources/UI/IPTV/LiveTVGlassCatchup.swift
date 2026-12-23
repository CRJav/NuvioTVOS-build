import SwiftUI

/// Catch-up of the glass Live TV screen (phase 2.2 T9; Android livetv-core LiveTvCatchup.kt:26-108): past
/// programmes inside their channel's archive stay undimmed, Left reaches back to the earliest archived start,
/// and Select on one opens "Play from start". Runs only with `LiveTVGlassSwitch` on (from `LiveTVGlassScreen`).

// MARK: - Archive bounds (plain numbers: seconds since 1970, run locally per cookbook C0007)

enum LiveTVGlassCatchup {
    /// Android's archive cap in days.
    static let maxDays = 30

    /// The channel's archive in days: none → 0, else clamped to 0...maxDays.
    static func archiveDays(_ coreDays: Int?) -> Int {
        guard let coreDays else { return 0 }
        return min(max(coreDays, 0), maxDays)
    }

    /// LiveTvCatchup.kt:92-93: ended, and started no earlier than `days` before now.
    static func isInArchive(start: Double, stop: Double, now: Double, days: Int) -> Bool {
        days > 0 && stop <= now && start >= now - Double(days) * 86_400
    }

    /// LiveTvCatchup.kt:102-108: the earliest guide cursor over the channels' archives (their earliest start
    /// or the archive's edge, whichever is later); `now` when no channel has an archive; never after `now`.
    static func earliestCursor(now: Double, channels: [(days: Int, earliestStart: Double?)]) -> Double {
        var earliest: Double?
        for entry in channels {
            guard entry.days > 0, let start = entry.earliestStart else { continue }
            let bound = max(now - Double(entry.days) * 86_400, start)
            earliest = min(earliest ?? bound, bound)
        }
        return min(earliest ?? now, now)
    }

    /// The Catch-up Offset setting applied to a time sent to the provider (2.2.1 T6; Android catchupStartEpochMs,
    /// LiveTvCatchup.kt:111, used for start and stop LiveTvRepository.kt:1168-1169).
    static func shifted(_ seconds: Double, offsetMinutes: Int) -> Double {
        seconds + Double(offsetMinutes) * 60
    }
}

// MARK: - Date wrappers

extension LiveTVGlassCatchup {
    static func archiveDays(_ channel: IPTVBaseChannel) -> Int {
        archiveDays(channel.catchupInfo?.days)
    }

    static func isInArchive(_ programme: IPTVProgramme, channel: IPTVBaseChannel, now: Date) -> Bool {
        isInArchive(
            start: programme.start.timeIntervalSince1970,
            stop: programme.end.timeIntervalSince1970,
            now: now.timeIntervalSince1970,
            days: archiveDays(channel)
        )
    }
}

// MARK: - Catch-up dialog

/// Android's catch-up choice for a past programme in the archive: title, "<channel> · <times>", then
/// "Play from start" and "Cancel" on T8's dialog shell. tvOS `IPTVProgramme` has no description (D73).
struct LiveTVGlassCatchupDialog: View {
    let channel: IPTVBaseChannel
    let programme: IPTVProgramme
    let onPlay: () -> Void
    let onClose: () -> Void

    @FocusState private var playRowFocused: Bool

    var body: some View {
        LiveTVGlassReminderDialogShell(
            title: programme.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? channel.name : programme.title,
            subtitle: channel.name + " · " + LiveTVGlassReminderTime.range(start: programme.start, end: programme.end, now: Date())
        ) {
            Button {
                onPlay()
            } label: {
                LiveTVGlassMenuRowLabel(
                    text: L10n.string("livetv_catchup_play_from_start", fallback: "Play from start"),
                    color: nil,
                    trailing: nil
                )
            }
            .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
            .focused($playRowFocused)
            Button {
                onClose()
            } label: {
                LiveTVGlassMenuRowLabel(
                    text: L10n.string("action_cancel", fallback: "Cancel"),
                    color: nil,
                    trailing: nil
                )
            }
            .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        }
        .onAppear { DispatchQueue.main.async { playRowFocused = true } }
        .onExitCommand { onClose() }
    }
}
