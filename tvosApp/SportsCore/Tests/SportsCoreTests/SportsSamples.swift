import Foundation
import XCTest
import SportsCore

/// ESPN answers for the tests. The files in Fixtures are real public answers, cut down to a few games and to
/// the keys the package reads plus a few it does not. The texts here have the same shape with invented teams.
enum SportsSamples {
    /// A team schedule: scores are objects, networks are under `media`. One game over, one without a confirmed time.
    static let schedule = """
        {"events":[
        {"id":"9001","date":"2026-11-03T01:15Z","name":"Rivertown Otters at Lakeside Herons","timeValid":true,"competitions":[{"id":"9001","date":"2026-11-03T01:15Z","timeValid":true,
         "status":{"clock":0,"displayClock":"0:00","period":5,"type":{"name":"STATUS_FINAL","state":"post","shortDetail":"Final/OT"}},
         "broadcasts":[{"market":{"id":"1","type":"National"},"media":{"shortName":"ESPN"},"lang":"en"}],
         "competitors":[
          {"id":"26","homeAway":"home","winner":false,"score":{"value":17,"displayValue":"17"},"team":{"id":"26","abbreviation":"LKH","displayName":"Lakeside Herons","shortDisplayName":"Herons"}},
          {"id":"3","homeAway":"away","winner":true,"score":{"value":23,"displayValue":"23"},"team":{"id":"3","abbreviation":"RVO","displayName":"Rivertown Otters","shortDisplayName":"Otters","logos":[{"href":"https://example.com/otters.png","rel":["full","default"]}]}}]}]},
        {"id":"9002","date":"2027-01-10T05:00Z","name":"Rivertown Otters at Hilltop Goats","timeValid":false,"competitions":[{"id":"9002","date":"2027-01-10T05:00Z","timeValid":false,
         "status":{"type":{"name":"STATUS_SCHEDULED","state":"pre","shortDetail":"TBD"}},"broadcasts":[],
         "competitors":[
          {"id":"16","homeAway":"home","score":null,"team":{"id":"16","abbreviation":null,"displayName":"Hilltop Goats","logos":[]}},
          {"id":"3","homeAway":"away","score":null,"team":{"id":"3","displayName":"Rivertown Otters","shortDisplayName":"Otters"}}]}]}]}
        """

    /// A scoreboard: scores are texts, networks are under `names` and `geoBroadcasts`. One game on now.
    static let liveScoreboard = """
        {"leagues":[{"abbreviation":"NBA","name":"National Basketball Association"}],"events":[
        {"id":"9101","date":"2026-11-05T00:00Z","name":"Bayview Comets at Stonebridge Rams","competitions":[{"id":"9101","date":"2026-11-05T00:00Z","timeValid":true,
         "status":{"clock":127.0,"displayClock":"2:07","period":3,"type":{"name":"STATUS_IN_PROGRESS","state":"in","shortDetail":"2:07 - 3rd"}},
         "broadcasts":[{"market":"national","names":["ESPN"]}],"geoBroadcasts":[{"media":{"shortName":"ESPN"}},{"media":{"shortName":"Regional One"}}],
         "competitors":[
          {"id":"8","homeAway":"home","score":"52","team":{"id":"8","abbreviation":"STB","displayName":"Stonebridge Rams","shortDisplayName":"Rams"}},
          {"id":"20","homeAway":"away","score":"48","team":{"id":"20","abbreviation":"BAY","displayName":"Bayview Comets","shortDisplayName":"Comets","logo":"https://example.com/comets.png"}}]}]}]}
        """

    /// A soccer schedule across competitions: one we have and a friendly, which is none of ours.
    static let soccerSchedule = """
        {"events":[
        {"id":"9201","date":"2026-11-04T20:00Z","name":"Arsenal at Slavia Prague","timeValid":true,"league":{"slug":"uefa.champions","shortName":"UEFA Champions League"},"competitions":[{"id":"9201","date":"2026-11-04T20:00Z",
         "status":{"type":{"name":"STATUS_SCHEDULED","state":"pre"}},"broadcasts":[{"media":{"shortName":"Paramount+"}}],
         "competitors":[{"homeAway":"home","score":null,"team":{"id":"494","displayName":"Slavia Prague"}},{"homeAway":"away","score":null,"team":{"id":"359","displayName":"Arsenal"}}]}]},
        {"id":"9202","date":"2026-08-01T18:00Z","name":"Arsenal at Villarreal","timeValid":true,"league":{"slug":"club.friendly","shortName":"Club Friendly"},"competitions":[{"id":"9202","date":"2026-08-01T18:00Z",
         "status":{"type":{"name":"STATUS_FULL_TIME","state":"post","shortDetail":"FT"}},
         "competitors":[{"homeAway":"home","score":{"value":1,"displayValue":"1"},"team":{"id":"102","displayName":"Villarreal"}},{"homeAway":"away","score":{"value":2,"displayValue":"2"},"team":{"id":"359","displayName":"Arsenal"}}]}]}]}
        """

    /// A race weekend: one event, a competition per session, no competitors. The first session is over.
    static let raceWeekend = """
        {"events":[{"id":"600057448","date":"2026-11-06T15:30Z","name":"São Paulo Grand Prix","competitions":[
         {"id":"401839128","date":"2026-11-06T15:30Z","type":{"abbreviation":"FP1"},"status":{"type":{"name":"STATUS_FINAL","state":"post","shortDetail":"Final"}},"broadcasts":[{"market":"national","names":["Apple TV"]}]},
         {"id":"401839132","date":"2026-11-08T17:00Z","type":{"abbreviation":"Race"},"status":{"type":{"name":"STATUS_SCHEDULED","state":"pre"}},"broadcasts":[{"market":"national","names":["Apple TV"]}]}]}]}
        """

    static let teams = """
        {"sports":[{"leagues":[{"teams":[
        {"team":{"id":"3","abbreviation":"RVO","displayName":"Rivertown Otters","shortDisplayName":"Otters","logos":[{"href":"https://example.com/otters-dark.png","rel":["full","dark"]},{"href":"https://example.com/otters.png","rel":["full","default"]}]}},
        {"team":{"id":"22","abbreviation":"ASH","displayName":"ashford Owls","shortDisplayName":"Owls","logos":[]}},
        {"team":{"abbreviation":"XXX"}}
        ]}]}]}
        """

    /// An event without a week, a season type, records or colours.
    static let plainEvent = event(id: "1", start: "2026-12-06T18:00Z")

    /// A game of B (home) and A. `extra` goes into the event, `competition` into its competition.
    static func event(id: String, start: String, extra: String = "", competition: String = "") -> String {
        """
        {\(extra)"id":"\(id)","date":"\(start)","name":"A at B","competitions":[{\(competition)"id":"\(id)","date":"\(start)","competitors":[\
        {"id":"2","homeAway":"home","team":{"id":"2","displayName":"B"}},{"id":"3","homeAway":"away","team":{"id":"3","displayName":"A"}}]}]}
        """
    }

    static let nflScoreboardFile = "espn-nfl-scoreboard-2026-12-06.json"
    static let nflScheduleFile = "espn-nfl-team-schedule-26.json"
    static let nflPostseasonFile = "espn-nfl-team-schedule-21-2024-post.json"
    static let soccerScoreboardFile = "espn-soccer-all-scoreboard-2026-11-21.json"

    static func file(_ name: String) throws -> Data {
        let folder = try XCTUnwrap(Bundle.module.resourceURL)
        return try Data(contentsOf: folder.appendingPathComponent("Fixtures/\(name)"))
    }

    static func games(_ text: String, _ leagueKey: String) -> [SportsGame] {
        ESPNSportsFeed.games(from: Data(text.utf8), leagueKey: leagueKey)
    }

    static func games(file name: String, _ leagueKey: String) throws -> [SportsGame] {
        ESPNSportsFeed.games(from: try file(name), leagueKey: leagueKey)
    }

    /// Every game of every sample.
    static func allGames() throws -> [SportsGame] {
        try games(schedule, "football/nfl")
            + games(liveScoreboard, "basketball/nba")
            + games(soccerSchedule, "soccer/eng.1")
            + games(raceWeekend, "racing/f1")
            + games(file: nflScoreboardFile, "football/nfl")
            + games(file: nflScheduleFile, "football/nfl")
            + games(file: nflPostseasonFile, "football/nfl")
            + ESPNSportsFeed.soccerGames(from: file(soccerScoreboardFile))
    }

    static func date(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, in zone: TimeZone
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
}

extension TimeZone {
    static let winnipeg = TimeZone(identifier: "America/Winnipeg")!
    static let newYork = TimeZone(identifier: "America/New_York")!
}

extension SportsScoreVisibility {
    static let all = SportsScoreVisibility(showsAllScores: true)
    static let none = SportsScoreVisibility(showsAllScores: false)
    static func only(_ ids: String...) -> SportsScoreVisibility {
        SportsScoreVisibility(showsAllScores: false, shownGameIDs: Set(ids))
    }
}
