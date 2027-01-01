import Foundation
import SportsCore

/// The texts of the Sports tab. The keys without `tvos_` are Android's.
enum SportsWords {
    static var sports: String { L10n.string("nav_sports", fallback: "Sports") }
    static var onToday: String { L10n.string("sports_start_title", fallback: "On today") }
    static var myTeams: String { L10n.string("sports_my_teams", fallback: "My Teams") }
    static var refresh: String { L10n.string("sports_refresh", fallback: "Refresh") }
    static var liveTV: String { L10n.string("nav_live_tv", fallback: "Live TV") }
    static var settings: String { L10n.string("tvos_sports_settings", fallback: "Sports settings") }
    static var done: String { L10n.string("action_done", fallback: "Done") }
    static var noGamesToday: String { L10n.string("tvos_sports_no_games_today", fallback: "No games today") }
    static var findingChannel: String { L10n.string("sports_finding_channel", fallback: "Finding the channel…") }
    static var playbackError: String { L10n.string("sports_playback_error", fallback: "Couldn't start this channel.") }
    static var at: String { L10n.string("tvos_sports_at", fallback: "at") }
    static var chooserTitle: String { L10n.string("sports_chooser_title", fallback: "Choose Channel") }
    static var chooserNone: String {
        L10n.string("sports_chooser_none", fallback: "No channel in your Live TV lineup matches this game yet.")
    }
    static var noLiveTV: String {
        L10n.string("sports_no_live_tv", fallback: "Add a Live TV provider to watch games on your channels.")
    }

    /// Nil when there is nothing to say.
    static func text(for line: SportsStatusLine, now: Date) -> String? {
        switch line {
        case .none:
            return nil
        case .updating:
            return L10n.string("tvos_sports_updating", fallback: "Updating…")
        case .updated(let date):
            return L10n.format("tvos_sports_updated", fallback: "Updated %1$s", time(date, now: now))
        case .partial(let names, let more, let scoresAt):
            let missing = names.isEmpty
                ? L10n.string("tvos_sports_partial_unnamed", fallback: "Couldn't load everything.")
                : L10n.format("tvos_sports_partial", fallback: "Couldn't load %1$s.", list(names, more: more))
            guard let scoresAt else { return missing }
            let scores = L10n.format("tvos_sports_scores_from", fallback: "Scores from %1$s.", time(scoresAt, now: now))
            return missing + " " + scores
        case .failed(.schedule):
            return L10n.string(
                "sports_error",
                fallback: "Couldn't load the schedule. Check the internet connection, then press Refresh."
            )
        case .failed(.teams):
            return L10n.string("sports_picker_failed", fallback: "Couldn't load this league's teams.")
        }
    }

    /// "NFL, NBA and MLB", "NFL, NBA, MLB and 2 more".
    private static func list(_ names: [String], more: Int) -> String {
        if more > 0 {
            return L10n.format("tvos_sports_list_more", fallback: "%1$s and %2$d more", names.joined(separator: ", "), more)
        }
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        return L10n.format("tvos_sports_list_and", fallback: "%1$s and %2$s", names.dropLast().joined(separator: ", "), last)
    }

    /// The time of day; of another day than `now` with the weekday.
    private static func time(_ date: Date, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppLocaleManager.shared.locale
        if Calendar.current.isDate(date, inSameDayAs: now) {
            formatter.dateStyle = .none
            formatter.timeStyle = .short
        } else {
            formatter.setLocalizedDateFormatFromTemplate("EEEjmm")
        }
        return formatter.string(from: date)
    }
}

// MARK: - A game

extension SportsGame {
    /// The two sides, the one named first (away) first; nil for a race.
    var sides: (first: SportsCompetitor, second: SportsCompetitor)? {
        competitors.count == 2 ? (competitors[0], competitors[1]) : nil
    }
}

extension SportsWords {
    /// "Colorado at Cincinnati"; the title and session of a race.
    static func line(of game: SportsGame) -> String {
        guard let sides = game.sides else { return [game.title, session(of: game)].compactMap { $0 }.joined(separator: " · ") }
        return L10n.format("tvos_sports_game_line", fallback: "%1$s at %2$s", sides.first.name, sides.second.name)
    }

    /// Nil for a game, and for a session ESPN has a new code for.
    static func session(of game: SportsGame) -> String? {
        switch game.sessionCode?.lowercased() {
        case "fp1": return L10n.string("sports_f1_fp1", fallback: "Practice 1")
        case "fp2": return L10n.string("sports_f1_fp2", fallback: "Practice 2")
        case "fp3": return L10n.string("sports_f1_fp3", fallback: "Practice 3")
        case "qual": return L10n.string("sports_f1_qualifying", fallback: "Qualifying")
        case "ss": return L10n.string("sports_f1_sprint_qualifying", fallback: "Sprint Qualifying")
        case "sr": return L10n.string("sports_f1_sprint", fallback: "Sprint")
        case "race": return L10n.string("sports_f1_race", fallback: "Race")
        default: return nil
        }
    }

    /// "17 – 24", in the order of the sides; nil when there is none to show.
    static func score(of game: SportsGame, visibility: SportsScoreVisibility) -> String? {
        guard game.sides != nil, let sides = game.result(visibility)?.sides,
              let first = sides.first?.score, let second = sides.last?.score else { return nil }
        return "\(first) – \(second)"
    }

    static func badge(of game: SportsGame, visibility: SportsScoreVisibility, now: Date) -> String {
        switch game.status(visibility) {
        case .startTime: return start(of: game, now: now)
        case .live:
            return L10n.string("sports_status_live", fallback: "Live").uppercased(with: AppLocaleManager.shared.locale)
        case .ended: return L10n.string("sports_status_ended", fallback: "Ended")
        case .postponed: return L10n.string("sports_status_postponed", fallback: "Postponed")
        case .cancelled: return L10n.string("sports_status_cancelled", fallback: "Cancelled")
        case .detail(let text): return text
        }
    }

    /// The start, unless the badge is that already.
    static func startBesideBadge(of game: SportsGame, visibility: SportsScoreVisibility, now: Date) -> String? {
        if case .startTime = game.status(visibility) { return nil }
        return start(of: game, now: now)
    }

    /// Of a time that is not confirmed only the day: the hour ESPN gives with it is made up.
    private static func start(of game: SportsGame, now: Date) -> String {
        guard !game.isTimeConfirmed else { return time(game.start, now: now) }
        return L10n.format("sports_time_tbc", fallback: "%1$s · time TBC", day(game.start, now: now))
    }

    private static func day(_ date: Date, now: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) { return L10n.string("sports_today", fallback: "Today") }
        let formatter = DateFormatter()
        formatter.locale = AppLocaleManager.shared.locale
        formatter.setLocalizedDateFormatFromTemplate("EEEdMMM")
        return formatter.string(from: date)
    }

    /// What VoiceOver says of a card: all that it shows, and no more.
    static func spoken(_ game: SportsGame, visibility: SportsScoreVisibility, isFinding: Bool, now: Date) -> String {
        [
            line(of: game), score(of: game, visibility: visibility), badge(of: game, visibility: visibility, now: now),
            startBesideBadge(of: game, visibility: visibility, now: now), isFinding ? findingChannel : nil,
        ].compactMap { $0 }.joined(separator: ", ")
    }

    static func ended(_ game: SportsGame, visibility: SportsScoreVisibility) -> String {
        guard let sides = game.sides else {
            return L10n.format("tvos_sports_race_ended", fallback: "%1$s has ended", line(of: game))
        }
        let first = sides.first.name, second = sides.second.name
        if let score = game.finalScoreText(visibility) {
            return L10n.format("sports_chooser_ended", fallback: "%1$s at %2$s has ended — %3$s", first, second, score)
        }
        return L10n.format("sports_chooser_ended_no_score", fallback: "%1$s at %2$s has ended", first, second)
    }
}

// MARK: - A channel

extension SportsWords {
    /// The line under a channel of the chooser: its provider, and why it is there.
    static func text(for reason: SportsChannelReason, provider: String) -> String {
        [provider, text(for: reason)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func text(for reason: SportsChannelReason) -> String {
        switch reason {
        case .guide:
            return L10n.string("sports_reason_guide", fallback: "Guide lists this game")
        case .channelName:
            return L10n.string("sports_reason_channel_name", fallback: "Channel named for this game")
        case .providerNetwork(let network?):
            return L10n.format("sports_reason_provider_network", fallback: "Plays this game's network (%1$s)", network)
        case .providerNetwork(nil):
            return L10n.string("sports_reason_provider_network_plain", fallback: "Plays this game's network")
        case .network(let network?):
            return L10n.format("sports_reason_network", fallback: "Network match only (%1$s)", network)
        case .network(nil):
            return L10n.string("sports_reason_network_plain", fallback: "Network match only")
        }
    }
}
