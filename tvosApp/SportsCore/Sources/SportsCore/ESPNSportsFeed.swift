import Foundation

/// ESPN's public sports feed: its addresses and how its answers are read.
/// Reading never fails: what is missing or unreadable is left out.
public enum ESPNSportsFeed {
    private static let base = "https://site.api.espn.com/apis/site/v2/sports"

    /// A league's teams. College football has over 700 and a page holds 50 unless asked for more.
    public static func teamsURL(league: SportsLeague) -> URL? {
        url("/\(league.key)/teams", query: [URLQueryItem(name: "limit", value: "1000")])
    }

    /// One team's games. Soccer asks across all competitions, so cup and continental games come along;
    /// there `upcoming` picks the games still to play instead of the results. Other leagues send the whole season.
    public static func teamScheduleURL(league: SportsLeague, teamID: String, upcoming: Bool = false) -> URL? {
        guard league.kind == .soccer else { return url("/\(league.key)/teams/\(teamID)/schedule") }
        return url(
            "/soccer/all/teams/\(teamID)/schedule",
            query: upcoming ? [URLQueryItem(name: "fixture", value: "true")] : []
        )
    }

    /// The games of one day, `yyyyMMdd` in US Eastern time (`SportsDay.feedText`). ESPN refuses a range of days.
    /// The league key `soccer/all` gives every soccer league in one answer, for `soccerGames(from:)`. It stops at
    /// 100 games unless asked for more, and a Saturday has over 200.
    public static func scoreboardURL(leagueKey: String, day: String) -> URL? {
        var query = [URLQueryItem(name: "dates", value: day)]
        if leagueKey == allSoccerKey { query.append(URLQueryItem(name: "limit", value: "1000")) }
        return url("/\(leagueKey)/scoreboard", query: query)
    }

    /// Stands in for a league key where every soccer league is asked for at once.
    public static let allSoccerKey = "soccer/all"

    /// The scoreboard without a day: the league's current day, week or race weekend.
    public static func currentScoreboardURL(leagueKey: String) -> URL? {
        url("/\(leagueKey)/scoreboard")
    }

    /// The fight calendar of `mma/ufc` or `mma/pfl`, for `fightCalendar(from:leagueKey:since:)`.
    public static func fightCalendarURL(leagueKey: String) -> URL? {
        currentScoreboardURL(leagueKey: leagueKey)
    }

    private static func url(_ path: String, query: [URLQueryItem] = []) -> URL? {
        var parts = URLComponents(string: base)
        parts?.path += path
        if !query.isEmpty { parts?.queryItems = query }
        return parts?.url
    }
}

// MARK: - Teams

extension ESPNSportsFeed {
    /// The teams of a league's team list, by name.
    public static func teams(from data: Data, leagueKey: String) -> [SportsTeam] {
        let league = SportsJSONObject(data: data)
            .flatMap { SportsJSONObject($0.array("sports")?.first) }
            .flatMap { SportsJSONObject($0.array("leagues")?.first) }
        let teams = (league?.objects("teams") ?? []).compactMap { row -> SportsTeam? in
            guard let team = row.object("team"), let id = team.text("id"),
                  let name = team.text("displayName") ?? team.text("name") else { return nil }
            return SportsTeam(
                leagueKey: leagueKey,
                id: id,
                name: name,
                shortName: team.text("shortDisplayName") ?? team.text("name") ?? name,
                abbreviation: team.text("abbreviation"),
                logoURL: logo(of: team)
            )
        }
        return teams.stablySorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// ESPN's "default" logo; the variants for dark backgrounds are in the same list.
    private static func logo(of team: SportsJSONObject) -> String? {
        if let logo = team.text("logo") { return logo }
        let logos = team.objects("logos")
        let preferred = logos.first { logo in
            (logo.array("rel") ?? []).contains { SportsJSONValue.text($0) == "default" }
        }
        return (preferred ?? logos.first)?.text("href")
    }
}

// MARK: - Games

extension ESPNSportsFeed {
    /// The games of a team schedule or a scoreboard. Games without a readable start are left out.
    ///
    /// `leagueKey` is the league that was asked for. A soccer schedule names the competition of each game,
    /// which is used instead when it is a league we have.
    public static func games(from data: Data, leagueKey: String) -> [SportsGame] {
        guard let root = SportsJSONObject(data: data) else { return [] }
        return root.objects("events").flatMap { games(of: $0, root: root, leagueKey: leagueKey) }
    }

    /// The games of a `soccer/all` scoreboard that belong to one of our leagues, each under its own league.
    public static func soccerGames(from data: Data) -> [SportsGame] {
        guard let root = SportsJSONObject(data: data) else { return [] }
        return root.objects("events").flatMap { event -> [SportsGame] in
            guard let id = event.text("uid").flatMap(leagueID(inUID:)),
                  let key = SportsLeague.soccerLeagueKey(forESPNID: id) else { return [] }
            return games(of: event, root: root, leagueKey: key).map { game in
                var game = game
                game.leagueKey = key
                return game
            }
        }
    }

    /// The league id in an event's `uid`, for example `700` in `s:600~l:700~e:1`.
    private static func leagueID(inUID uid: String) -> String? {
        uid.split(separator: "~").first { $0.hasPrefix("l:") }.map { String($0.dropFirst(2)) }
    }

    /// One game for a team sport, one per session for racing.
    private static func games(of event: SportsJSONObject, root: SportsJSONObject, leagueKey: String) -> [SportsGame] {
        guard let title = event.text("name") ?? event.text("shortName") else { return [] }
        let games = event.objects("competitions").lazy.compactMap { competition in
            game(competition, event: event, root: root, title: title, leagueKey: leagueKey)
        }
        return isRacing(leagueKey) ? Array(games) : Array(games.prefix(1))
    }

    private static func isRacing(_ leagueKey: String) -> Bool {
        SportsLeague.league(forKey: leagueKey)?.kind == .racing
    }

    private static func game(
        _ competition: SportsJSONObject,
        event: SportsJSONObject,
        root: SportsJSONObject,
        title: String,
        leagueKey: String
    ) -> SportsGame? {
        guard let id = competition.text("id") ?? event.text("id"),
              let start = date(from: competition.text("date") ?? event.text("date")) else { return nil }
        let isRacing = isRacing(leagueKey)
        let sides = isRacing ? [] : competition.objects("competitors").compactMap(competitor)
        guard isRacing || sides.count >= 2 else { return nil }

        let status = competition.object("status") ?? event.object("status")
        let statusType = status?.object("type")
        let league = event.object("league")
        let rootLeague = SportsJSONObject(root.array("leagues")?.first)
        let ownKey = league?.text("slug").map { "\(leagueKey.prefix { $0 != "/" })/\($0)" }
        // The week of a scoreboard is that of its games; the week of a team schedule is the current one.
        let rootWeek = root.contains("team") ? nil : root.object("week")?.int("number")

        return SportsGame(
            id: id,
            eventID: event.text("id") ?? id,
            leagueKey: ownKey.flatMap(SportsLeague.league(forKey:))?.key ?? leagueKey,
            competitionName: league.flatMap { $0.text("shortName") ?? $0.text("name") ?? $0.text("abbreviation") }
                ?? rootLeague.flatMap { $0.text("abbreviation") ?? $0.text("name") },
            title: title,
            start: start,
            isTimeConfirmed: competition.bool("timeValid") ?? event.bool("timeValid") ?? true,
            state: state(of: statusType),
            statusDetail: statusType.flatMap { $0.text("shortDetail") ?? $0.text("detail") },
            competitors: sides.filter { !$0.isHome } + sides.filter(\.isHome),
            broadcasts: broadcasts(of: competition),
            sessionCode: isRacing ? competition.object("type")?.text("abbreviation") : nil,
            period: status?.int("period"),
            clockSeconds: status?.int("clock") ?? clockSeconds(from: status?.text("displayClock")),
            displayClock: status?.text("displayClock"),
            // Scoreboards carry the type in `season`, team schedules in `seasonType`.
            seasonType: event.object("season")?.int("type") ?? event.object("seasonType")?.int("type"),
            week: event.object("week")?.int("number") ?? rootWeek
        )
    }

    private static func state(of type: SportsJSONObject?) -> SportsGameState {
        let name = type?.text("name") ?? ""
        if name.contains("POSTPONED") { return .postponed }
        if name.contains("CANCELED") || name.contains("CANCELLED") { return .cancelled }
        switch type?.text("state") {
        case "in": return .live
        case "post": return .finished
        default: return .scheduled
        }
    }

    private static func competitor(_ row: SportsJSONObject) -> SportsCompetitor? {
        guard let team = row.object("team"), let id = team.text("id") ?? row.text("id"),
              let name = team.text("displayName") else { return nil }
        let score = row.object("score")
        return SportsCompetitor(
            teamID: id,
            name: name,
            shortName: team.text("shortDisplayName") ?? team.text("name") ?? name,
            abbreviation: team.text("abbreviation"),
            logoURL: logo(of: team),
            isHome: row.text("homeAway") == "home",
            // A scoreboard sends the score itself, a team schedule an object.
            score: row.text("score") ?? score?.text("displayValue") ?? score?.text("value"),
            winner: row.bool("winner"),
            location: team.text("location"),
            color: hexColor(team.text("color")),
            alternateColor: hexColor(team.text("alternateColor")),
            // ESPN sends 99 for a team without a rank.
            rank: row.object("curatedRank")?.int("current").flatMap { (1...25).contains($0) ? $0 : nil },
            record: row.objects("records").first { $0.text("type") == "total" }?.text("summary")
        )
    }

    private static func hexColor(_ text: String?) -> String? {
        guard let text, !text.hasPrefix("#"), SportsCompetitor.colorValue(hex: text) != nil else { return nil }
        return "#" + text.lowercased()
    }

    private static func broadcasts(of competition: SportsJSONObject) -> [String] {
        let listed = competition.objects("broadcasts").flatMap { row in
            [row.object("media")?.text("shortName")] + (row.array("names") ?? []).map { SportsJSONValue.text($0) }
        }
        let regional = competition.objects("geoBroadcasts").map { $0.object("media")?.text("shortName") }
        var seen = Set<String>()
        return (listed + regional).compactMap { $0 }.filter { seen.insert($0).inserted }
    }
}

// MARK: - Times

extension ESPNSportsFeed {
    /// `2026-11-03T01:15Z`: ESPN leaves out the seconds. With seconds, decimals or an offset (`-05:00`) it reads too.
    public static func date(from text: String?) -> Date? {
        guard let text else { return nil }
        let pattern = #/(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?(?:Z|([+-])(\d{2}):(\d{2}))/#
            .asciiOnlyDigits()
            .ignoresCase()
        guard let match = text.wholeMatch(of: pattern)?.output else { return nil }
        func number(_ part: Substring?) -> Int { part.flatMap { Int($0) } ?? 0 }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let day = SportsDay(year: number(match.1), month: number(match.2), day: number(match.3))
        let hour = number(match.4), minute = number(match.5), second = number(match.6)
        let offset = number(match.9) * 3600 + number(match.10) * 60
        guard hour < 24, minute < 60, second < 60, number(match.10) < 60, offset <= 18 * 3600,
              let midnight = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day)),
              // February 30 would read as March 2.
              SportsDay(midnight, in: .gmt) == day else { return nil }
        let milliseconds = number(((match.7 ?? "") + "000").prefix(3))
        let seconds = hour * 3600 + minute * 60 + second - (match.8 == "-" ? -offset : offset)
        return midnight.addingTimeInterval(Double(seconds) + Double(milliseconds) / 1000)
    }

    /// `4:32` is 272 seconds, `45.3` is 45; nil for anything else, also for a number too large to count.
    static func clockSeconds(from text: String?) -> Int? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        guard let colon = text.firstIndex(of: ":") else {
            return Double(text).flatMap(SportsJSONValue.int)
        }
        guard let minutes = Int(text[..<colon]),
              let seconds = Double(text[text.index(after: colon)...]).flatMap(SportsJSONValue.int) else { return nil }
        let (whole, tooManyMinutes) = minutes.multipliedReportingOverflow(by: 60)
        let (total, tooManySeconds) = whole.addingReportingOverflow(seconds)
        return tooManyMinutes || tooManySeconds ? nil : total
    }
}
