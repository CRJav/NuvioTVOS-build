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
    static var showScoreSpoilers: String { L10n.string("sports_show_score_spoilers", fallback: "Show Score Spoilers") }
    static var showScoreSpoilersHint: String {
        L10n.string(
            "sports_show_score_spoilers_subtitle",
            fallback: "Show scores, winners and game clocks. Off shows only Live or Ended."
        )
    }
    static var chooseChannelOnClick: String {
        L10n.string("sports_choose_channel_on_click", fallback: "Choose Channel on Click")
    }
    static var chooseChannelOnClickHint: String {
        L10n.string(
            "sports_choose_channel_on_click_subtitle",
            fallback: "On: a game plays its channel, or lists the channels when several show it. Off: plays the best match. Hold Select for the list either way."
        )
    }
    static var providerOrder: String { L10n.string("tvos_sports_provider_order", fallback: "Preferred provider order") }
    static var providerOrderHint: String {
        L10n.string(
            "tvos_sports_provider_order_hint",
            fallback: "For the channels and replays of games only. Your provider list stays as it is."
        )
    }
    static var noProviders: String { L10n.string("tvos_sports_no_providers", fallback: "No Live TV provider yet.") }
    static var moveUp: String { L10n.string("livetv_cards_move_up", fallback: "Move Up") }
    static var moveDown: String { L10n.string("livetv_cards_move_down", fallback: "Move Down") }
    static var homeCity: String { L10n.string("tvos_sports_home_city", fallback: "Home city") }
    static var homeCityHint: String {
        L10n.string(
            "tvos_sports_home_city_hint",
            fallback: "Used to prefer your local stations when a game is on several. Stays on this Apple TV."
        )
    }
    static var homeCityField: String { L10n.string("tvos_sports_home_city_field", fallback: "City") }
    static var on: String { L10n.string("tvos_common_on", fallback: "On") }
    static var off: String { L10n.string("tvos_common_off", fallback: "Off") }
    static var done: String { L10n.string("action_done", fallback: "Done") }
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
            return teamsFailed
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
        return line(sides.first, sides.second)
    }

    private static func line(_ first: SportsCompetitor, _ second: SportsCompetitor) -> String {
        L10n.format("tvos_sports_game_line", fallback: "%1$s at %2$s", first.name, second.name)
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
        case .live: return liveMark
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
    static func start(of game: SportsGame, now: Date) -> String {
        guard !game.isTimeConfirmed else { return time(game.start, now: now) }
        return L10n.format("sports_time_tbc", fallback: "%1$s · time TBC", day(game.start, now: now))
    }

    private static func day(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now) ? today : weekdayAndDate(date)
    }

    private static func weekdayAndDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppLocaleManager.shared.locale
        formatter.setLocalizedDateFormatFromTemplate("EEEdMMM")
        return formatter.string(from: date)
    }

    /// The badge of a card on the page of a sport: how far away the game is, until it starts.
    static func cardBadge(of game: SportsGame, visibility: SportsScoreVisibility, now: Date) -> String {
        if game.state == .live { return liveMark }
        guard game.state == .scheduled, game.start > now else { return badge(of: game, visibility: visibility, now: now) }
        return text(for: SportsRelativeBadge(start: game.start, now: now, zone: .current, dayOnly: !game.isTimeConfirmed))
    }

    private static func text(for badge: SportsRelativeBadge) -> String {
        switch badge {
        case .minutes(let minutes): return L10n.format("sports_badge_in_minutes", fallback: "in %1$d min", minutes)
        case .today: return today
        case .tomorrow: return tomorrow
        case .days(let days): return L10n.format("sports_badge_in_days", fallback: "in %1$d days", days)
        }
    }

    /// Before the teams of a soccer game: its day and time until it starts, then the badge.
    static func rowStatus(of game: SportsGame, visibility: SportsScoreVisibility, now: Date) -> String {
        guard game.state == .scheduled else { return cardBadge(of: game, visibility: visibility, now: now) }
        return game.isTimeConfirmed ? dayAndTime(game.start) : start(of: game, now: now)
    }

    /// "NFL · ESPN": the competition and its first network.
    static func competition(of game: SportsGame) -> String {
        [league(of: game), game.broadcasts.first ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// All its networks: "ESPN · ABC".
    static func networks(of game: SportsGame) -> String { game.broadcasts.joined(separator: " · ") }

    /// What VoiceOver says of a card: all that it shows, and no more, with the full names of the teams.
    static func spoken(
        _ game: SportsGame, form: SportsGameCardForm, visibility: SportsScoreVisibility, isFinding: Bool, now: Date
    ) -> String {
        let shown: [String?]
        switch form {
        case .live(let headline):
            shown = [
                badge(of: game, visibility: visibility, now: now),
                headline.channel ?? startBesideBadge(of: game, visibility: visibility, now: now), headline.league,
            ]
        case .card:
            let badge = cardBadge(of: game, visibility: visibility, now: now), start = start(of: game, now: now)
            shown = [badge, badge == start ? nil : start, competition(of: game)]
        case .row:
            shown = [rowStatus(of: game, visibility: visibility, now: now)]
        case .list:
            shown = [
                badge(of: game, visibility: visibility, now: now), startBesideBadge(of: game, visibility: visibility, now: now),
                league(of: game), networks(of: game),
            ]
        }
        let parts = [line(of: game), score(of: game, visibility: visibility)] + shown + [isFinding ? findingChannel : nil]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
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

// MARK: - "Record this game"

extension SportsWords {
    static var recordThisGame: String { L10n.string("sports_record_this_game", fallback: "Record this game") }
    static var recordSearching: String { L10n.string("sports_record_searching", fallback: "Finding the channel…") }
    static var recordNoGuide: String {
        L10n.string("sports_record_no_guide", fallback: "No guide listing found for this game yet.")
    }
    static var recordChooseChannel: String {
        L10n.string(
            "sports_record_choose_channel", fallback: "More than one channel may carry this game — pick one to record."
        )
    }
    static var recordScheduling: String {
        L10n.string("livetv_record_scheduling", fallback: "Scheduling on Dispatcharr…")
    }
    static var cancel: String { L10n.string("action_cancel", fallback: "Cancel") }

    static func text(for notice: SportsRecordingNotice, channelName: (IPTVBaseChannel) -> String, now: Date) -> String {
        let nowEpochMs = Int64(now.timeIntervalSince1970 * 1000)
        return L10n.format(
            "sports_record_toast", fallback: "Recording scheduled · %1$s · %2$s – %3$s",
            channelName(notice.channel),
            LiveTVGlassDvr.formatTime(epochMs: notice.startEpochMs, nowEpochMs: nowEpochMs),
            LiveTVGlassDvr.formatTime(epochMs: notice.endEpochMs, nowEpochMs: nowEpochMs)
        )
    }
}

// MARK: - The window of a finished game

extension SportsWords {
    static var watch: String { L10n.string("sports_recent_chooser_title", fallback: "Watch") }
    static var lookingForReplay: String {
        L10n.string("sports_recent_looking", fallback: "Looking for a recording or replay…")
    }
    static var nothingToWatch: String {
        L10n.string("sports_recent_none", fallback: "No recording, replay or catch-up was found for this game.")
    }
    static var showFinalScore: String { L10n.string("tvos_sports_show_final_score", fallback: "Show final score") }

    static func text(for choice: SportsEndedChoice, channelName: (IPTVBaseChannel) -> String) -> String {
        switch choice {
        case .recording: return L10n.string("sports_recent_watch_recording", fallback: "Watch recording")
        case .replay: return watchReplay
        case .playFromStart(let found):
            return L10n.format("sports_recent_play_from_start", fallback: "Play from start (%1$s)", channelName(found.channel))
        }
    }

    /// With the year: a recording can be old.
    static func date(of game: SportsGame) -> String { dateWithYear(game.start) }

    private static func dateWithYear(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppLocaleManager.shared.locale
        formatter.setLocalizedDateFormatFromTemplate("EEEdMMMyyyy")
        return formatter.string(from: date)
    }

    /// The name in the player of whatever is played of a finished game: the name it has elsewhere can give the score away.
    static func filmTitle(of game: SportsGame) -> String { line(of: game) + " · " + date(of: game) }
}

// MARK: - The start page

/// All that a poster shows below its head.
struct SportsPosterFace: Hashable {
    struct Teams: Hashable {
        let first: SportsCompetitor
        let second: SportsCompetitor
    }

    var teams: Teams?
    /// A race, fight card or show: what has no two sides.
    var event: String?
    /// Of the game; the badge of Fútbol shows its logo.
    var leagueKey: String?
    /// Of soccer only.
    var competition: String?
    var isLive = false
    /// Nil while it must not be seen.
    var score: String?
    /// The start, or that there is no game.
    var when: String?
    /// Nil without a game: then the poster has its own.
    var colors: SportsCardColors?
}

extension SportsWords {
    static var starHint: String { L10n.string("sports_start_hint", fallback: "Hold OK to star it") }
    static var starred: String { L10n.string("sports_starred", fallback: "Starred") }
    static var liveMark: String {
        L10n.string("sports_status_live", fallback: "Live").uppercased(with: AppLocaleManager.shared.locale)
    }

    static func title(of poster: SportsPoster) -> String {
        L10n.string("sports_poster_title_" + poster.key, fallback: poster.title)
    }

    /// The small word beside the title of a sport's page.
    static func group(of poster: SportsPoster) -> String {
        let english: String
        switch poster.key {
        case "futbol": english = "26 LEAGUES"
        case "nfl", "cfb": english = "FOOTBALL"
        case "nba": english = "BASKETBALL"
        case "mlb": english = "BASEBALL"
        case "nhl": english = "HOCKEY"
        case "f1": english = "RACING"
        case "boxing": english = "FIGHTING"
        case "mma": english = "UFC · PFL · ONE · BKFC"
        case "wwe": english = "WRESTLING"
        default: english = ""
        }
        return L10n.string("sports_poster_group_" + poster.key, fallback: english)
    }

    /// `visibility` is asked here and nowhere else: what is drawn and spoken of a poster comes from its face.
    static func face(of line: SportsPosterLine, visibility: SportsScoreVisibility, now: Date) -> SportsPosterFace {
        switch line {
        case .empty:
            return SportsPosterFace()
        case .noGames:
            return SportsPosterFace(when: L10n.string("sports_next_none", fallback: "No games this week"))
        case .live(let game):
            var shown = face(of: game)
            shown.isLive = true
            shown.score = score(of: game, visibility: visibility)
            return shown
        case .game(let game):
            var shown = face(of: game)
            shown.when = game.isTimeConfirmed ? nearDayAndTime(game.start, now: now) : start(of: game, now: now)
            return shown
        case .event(let title, let start, let isTimeKnown):
            let when = start.map { isTimeKnown ? nearDayAndTime($0, now: now) : day(localDay(ofUnknownTime: $0), now: now) }
            return SportsPosterFace(event: title, when: when)
        }
    }

    /// What does not depend on its state.
    private static func face(of game: SportsGame) -> SportsPosterFace {
        let competition = game.leagueKey.hasPrefix("soccer/") ? league(of: game) : ""
        return SportsPosterFace(
            teams: game.sides.map { SportsPosterFace.Teams(first: $0.first, second: $0.second) },
            event: game.sides == nil ? game.title : nil,
            leagueKey: game.leagueKey,
            competition: competition.isEmpty ? nil : competition,
            colors: SportsCardColors(game: game)
        )
    }

    /// "Today 3:30 PM", "Tomorrow 3:30 PM"; any other day with its date.
    private static func nearDayAndTime(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = today
        } else if let next = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: next) {
            day = tomorrow
        } else {
            return dayAndTime(date)
        }
        // `now: date` leaves the weekday out.
        return L10n.format("tvos_sports_day_time", fallback: "%1$s %2$s", day, time(date, now: date))
    }

    /// Always with the date, as on Android: a fight can be weeks away.
    private static func dayAndTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppLocaleManager.shared.locale
        formatter.setLocalizedDateFormatFromTemplate("EEEdMMMjmm")
        return formatter.string(from: date)
    }

    /// The competition as the feed names it, else the league.
    static func league(of game: SportsGame) -> String {
        game.competitionName ?? SportsLeague.league(forKey: game.leagueKey)?.displayName ?? ""
    }

    /// What VoiceOver says of a poster: all that it shows, and no more, with the full names of the teams.
    static func spoken(_ poster: SportsPoster, face: SportsPosterFace, isStarred: Bool) -> String {
        let parts = [
            title(of: poster), face.isLive ? liveMark : nil, face.teams.map { line($0.first, $0.second) } ?? face.event,
            face.score, face.competition, face.when, isStarred ? starred : nil,
        ]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: - The page of a sport

extension SportsWords {
    static var allSports: String { L10n.string("sports_all_sports", fallback: "All sports") }
    static var fixtures: String { L10n.string("sports_tab_fixtures", fallback: "Fixtures") }
    static var teams: String { L10n.string("sports_tab_teams", fallback: "Teams") }
    static var today: String { L10n.string("sports_today", fallback: "Today") }
    static var tomorrow: String { L10n.string("sports_tomorrow", fallback: "Tomorrow") }
    static var allLeagues: String { L10n.string("sports_futbol_all_leagues", fallback: "All leagues") }
    static var futbolHint: String {
        L10n.string(
            "sports_futbol_hint",
            fallback: "Starred leagues (★, yellow border) come first. Hold OK on a league to star or unstar it."
        )
    }
    static var chooseLeagueForTeams: String {
        L10n.string("sports_choose_league_for_teams", fallback: "Choose a league to see its teams")
    }
    static var loadingGames: String { L10n.string("sports_loading", fallback: "Loading games…") }
    static var noFixtures: String { L10n.string("sports_no_fixtures", fallback: "No games for this filter.") }
    static var loadingTeams: String { L10n.string("sports_picker_loading", fallback: "Loading teams…") }
    static var noTeams: String { L10n.string("sports_teams_empty", fallback: "No teams found.") }
    static var following: String { L10n.string("sports_following", fallback: "Following") }

    static func name(of filter: SportsFixtureFilter) -> String {
        switch filter {
        case .all: return L10n.string("sports_filter_all", fallback: "All")
        case .live: return L10n.string("sports_status_live", fallback: "Live")
        case .today: return today
        case .tomorrow: return tomorrow
        case .thisWeek: return L10n.string("sports_filter_this_week", fallback: "This Week")
        case .recent: return L10n.string("sports_filter_recent", fallback: "Recent results")
        }
    }

    /// The heading above the games of a day.
    static func text(for heading: SportsDayHeading) -> String {
        switch heading {
        case .today: return uppercased(today)
        case .tomorrow: return uppercased(tomorrow)
        case .other(let day):
            let formatter = DateFormatter()
            formatter.locale = AppLocaleManager.shared.locale
            formatter.setLocalizedDateFormatFromTemplate("EEEEdMMM")
            return uppercased(formatter.string(from: day.start(in: .current)))
        }
    }

    static func uppercased(_ text: String) -> String { text.uppercased(with: AppLocaleManager.shared.locale) }
}

// MARK: - A fight page

extension SportsWords {
    static var allFights: String { L10n.string("sports_fight_all", fallback: "All") }
    static var upcomingFights: String { L10n.string("sports_fight_upcoming", fallback: "UPCOMING") }
    static var recentFights: String { L10n.string("sports_fight_recent", fallback: "RECENT RESULTS AND REPLAYS") }
    static var noUpcomingFights: String { L10n.string("sports_fight_no_upcoming", fallback: "No upcoming events listed.") }
    static var noFightReplays: String {
        L10n.string(
            "sports_fight_no_replays",
            fallback: "No replays found. Replays come from Live TV providers that have Sports replays on."
        )
    }
    static var fightCard: String { L10n.string("sports_fight_card_title", fallback: "Fight card") }
    static var versus: String { L10n.string("sports_fight_vs", fallback: "vs") }
    static var watchReplay: String { L10n.string("sports_replay_watch", fallback: "Watch replay") }
    static var noReplayYet: String { L10n.string("sports_replay_none_yet", fallback: "No replay yet") }
    static var openingReplay: String { L10n.string("sports_replay_looking_up", fallback: "Looking up a replay…") }

    /// Prelims that begin less before the main card are not worth a line of their own.
    private static let prelimsLead: TimeInterval = 30 * 60

    static func name(of category: FightCategory) -> String {
        switch category {
        case .ufc: return L10n.string("sports_fight_cat_ufc", fallback: "UFC")
        case .ufcPPV: return L10n.string("sports_fight_cat_ufc_ppv", fallback: "UFC PPV")
        case .pflBellator: return L10n.string("sports_fight_cat_pfl_bellator", fallback: "PFL / Bellator")
        case .oneFC: return L10n.string("sports_fight_cat_one_fc", fallback: "ONE FC")
        case .oneFridayFights: return L10n.string("sports_fight_cat_one_friday", fallback: "ONE Friday Fights")
        case .bkfc: return L10n.string("sports_fight_cat_bkfc", fallback: "BKFC")
        case .boxing: return L10n.string("sports_fight_cat_boxing", fallback: "Boxing")
        case .wwe: return L10n.string("sports_fight_cat_wwe", fallback: "WWE")
        }
    }

    static func organisation(of card: FightCard) -> String {
        name(of: card.leagueKey == "mma/pfl" ? .pflBellator : .ufc)
    }

    /// "Stone vs Marsh".
    static func fighters(_ red: String, _ blue: String) -> String {
        L10n.format("tvos_sports_fight_fighters", fallback: "%1$s vs %2$s", red, blue)
    }

    /// The day, and the time when it is known, with that of prelims that begin well before; nil without a start.
    static func start(ofFight start: Date?, prelims: Date?, isTimeKnown: Bool, now: Date) -> String? {
        guard let start else { return nil }
        guard isTimeKnown else { return day(localDay(ofUnknownTime: start), now: now) }
        guard let prelims, start.timeIntervalSince(prelims) > prelimsLead else { return dayAndTime(start) }
        // `now: prelims` leaves the weekday out.
        return L10n.format(
            "sports_fight_when_prelims", fallback: "%1$s · Prelims %2$s", dayAndTime(start), time(prelims, now: prelims)
        )
    }

    /// Nil once the fight has started.
    static func badge(ofFight start: Date?, isTimeKnown: Bool, now: Date) -> String? {
        guard var start else { return nil }
        if !isTimeKnown { start = localDay(ofUnknownTime: start) }
        guard start > now else { return nil }
        return text(for: SportsRelativeBadge(start: start, now: now, zone: .current, dayOnly: !isTimeKnown))
    }

    /// A day without a time is sent as midnight UTC, which west of it is still the evening before.
    private static func localDay(ofUnknownTime start: Date) -> Date { SportsDay(start, in: .gmt).start(in: .current) }

    /// The only name a replay has on screen, for VoiceOver and in the player: the provider's title can give the result away.
    /// `cards`: those it can be of.
    static func title(of replay: SportsFightReplay, showsAllScores: Bool, cards: [FightCard]) -> String {
        text(for: replay.label(showsAllScores: showsAllScores, cards: cards, zone: .current))
    }

    /// "UFC 289: Stone vs Marsh · Prelims".
    static func text(for label: FightReplayLabel) -> String {
        switch label {
        case .title(let title):
            return title
        case .named(let event, let fighters, let parts, let date):
            let names = fighters.map { Self.fighters($0.red, $0.blue) }
            let name: String
            if let event, let names {
                name = L10n.format("tvos_sports_fight_event_fighters", fallback: "%1$s: %2$s", event, names)
            } else {
                name = event ?? names ?? ""
            }
            return joined(name, parts: parts, date: date)
        case .category(let category, let parts, let date):
            return joined(name(of: category), parts: parts, date: date)
        }
    }

    private static func joined(_ name: String, parts: [FightReplayPart], date: SportsDay?) -> String {
        let day = date.map { dateWithYear($0.start(in: .current)) }
        let words: [String] = [name] + parts.map { text(for: $0) } + (day.map { [$0] } ?? [])
        return words.joined(separator: " · ")
    }

    private static func text(for part: FightReplayPart) -> String {
        switch part {
        case .earlyPrelims: return L10n.string("tvos_sports_fight_early_prelims", fallback: "Early Prelims")
        case .prelims: return L10n.string("tvos_sports_fight_prelims", fallback: "Prelims")
        case .mainCard: return L10n.string("tvos_sports_fight_main_card", fallback: "Main Card")
        case .part(let number): return L10n.format("tvos_sports_fight_part", fallback: "Part %1$d", number)
        case .night(let number): return L10n.format("tvos_sports_fight_night", fallback: "Night %1$d", number)
        }
    }

    /// The small line of a replay: its category and where it comes from.
    static func source(of replay: SportsFightReplay) -> String {
        L10n.format("sports_fight_replay_org", fallback: "%1$s · %2$s", name(of: replay.category), replay.id.sourceLabel)
    }

    /// The small line of a card without a replay: its organisation and day.
    static func source(of card: FightCard) -> String {
        L10n.format("sports_fight_date_org", fallback: "%1$s · %2$s", organisation(of: card), weekdayAndDate(card.start))
    }

    /// What VoiceOver says of a card of the page: what it shows, its two pictures by name.
    static func spoken(
        fight title: String, organisation: String, mainEvent: FightBout?, badge: String?, start: String?
    ) -> String {
        [title, mainEvent.map { fighters($0.red.name, $0.blue.name) }, organisation, badge, start]
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// The same of a row under the recent ones.
    static func spoken(recentFight title: String, source: String, status: String) -> String {
        [title, source, status].joined(separator: ", ")
    }

    static func spoken(_ bout: FightBout) -> String {
        [bout.weightClass, fighters(bout.red.name, bout.blue.name)].compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: - My Teams

extension SportsWords {
    static var noFollowedTeams: String { L10n.string("sports_no_teams_title", fallback: "Follow your teams") }
    static var howToFollow: String {
        L10n.string(
            "sports_no_teams_body", fallback: "Press My Teams, pick a league, then press the teams you want to follow."
        )
    }
    static var noGamesOfTeams: String { L10n.string("sports_no_games_title", fallback: "No games this week") }
    static var noGamesOfTeamsHint: String {
        L10n.string("sports_no_games_body", fallback: "None of your teams play in the next 7 days.")
    }
    /// The title above the results of the last days.
    static var recent: String { L10n.string("sports_recent_title", fallback: "Recent") }

    static var pickerTitle: String { L10n.string("sports_picker_title", fallback: "My Teams") }
    static var pickerSubtitle: String {
        L10n.string(
            "sports_picker_subtitle", fallback: "Pick a league on the left, then press a team to follow or unfollow it."
        )
    }
    static var searchTeams: String { L10n.string("sports_picker_search_placeholder", fallback: "Search teams") }
    static var noTeamFound: String { L10n.string("sports_picker_search_empty", fallback: "No team matches that search.") }
    static var teamsFailed: String { L10n.string("sports_picker_failed", fallback: "Couldn't load this league's teams.") }
}

// MARK: - A channel

extension SportsWords {
    /// The line under a channel of the chooser: its provider, and why it is there.
    static func text(for reason: SportsChannelReason, provider: String) -> String {
        [provider, text(for: reason)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func text(for reason: SportsChannelReason) -> String {
        switch reason {
        case .unclear:
            return L10n.string("tvos_sports_reason_unclear", fallback: "May be another game")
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
