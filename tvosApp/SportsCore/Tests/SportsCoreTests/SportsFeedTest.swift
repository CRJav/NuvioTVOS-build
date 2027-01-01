import XCTest
@testable import SportsCore

final class SportsFeedTest: XCTestCase {
    private func schedule() -> [SportsGame] { SportsSamples.games(SportsSamples.schedule, "football/nfl") }
    private func live() -> SportsGame { SportsSamples.games(SportsSamples.liveScoreboard, "basketball/nba")[0] }
    private func soccer() -> [SportsGame] { SportsSamples.games(SportsSamples.soccerSchedule, "soccer/eng.1") }
    private func race() -> [SportsGame] { SportsSamples.games(SportsSamples.raceWeekend, "racing/f1") }

    private func game(_ games: [SportsGame], _ away: String, _ home: String) throws -> SportsGame {
        try XCTUnwrap(games.first { $0.competitors.map(\.abbreviation) == [away, home] })
    }

    // MARK: Reading

    func testDateAcceptsMinutePrecision() {
        XCTAssertEqual(ESPNSportsFeed.date(from: "2026-11-03T01:15Z"), Date(timeIntervalSince1970: 1_793_668_500))
        XCTAssertEqual(ESPNSportsFeed.date(from: "2026-11-03T01:15:30Z"), Date(timeIntervalSince1970: 1_793_668_530))
        XCTAssertNil(ESPNSportsFeed.date(from: "not a date"))
        XCTAssertNil(ESPNSportsFeed.date(from: nil))
    }

    func testTeamsAreSortedByNameWithTheDefaultLogoAndNeedAnID() throws {
        let teams = ESPNSportsFeed.teams(from: Data(SportsSamples.teams.utf8), leagueKey: "football/nfl")
        XCTAssertEqual(teams.map(\.id), ["22", "3"])
        XCTAssertEqual(teams[1], SportsTeam(
            leagueKey: "football/nfl", id: "3", name: "Rivertown Otters", shortName: "Otters",
            abbreviation: "RVO", logoURL: "https://example.com/otters.png"
        ))
        XCTAssertNil(teams[0].logoURL)
    }

    func testTeamScheduleShape() {
        let games = schedule()
        XCTAssertEqual(games.count, 2)
        let game = games[0]
        XCTAssertEqual(game.id, "9001")
        XCTAssertEqual(game.start, Date(timeIntervalSince1970: 1_793_668_500))
        XCTAssertEqual(game.state, .finished)
        XCTAssertEqual(game.statusDetail, "Final/OT")
        XCTAssertEqual(game.broadcasts, ["ESPN"])
        XCTAssertEqual(game.competitors.map(\.name), ["Rivertown Otters", "Lakeside Herons"])
        XCTAssertEqual(game.competitors.map(\.isHome), [false, true])
        XCTAssertEqual(game.competitors.map(\.score), ["23", "17"])
        XCTAssertEqual(game.competitors.map(\.winner), [true, false])
        XCTAssertEqual(game.competitors[0].logoURL, "https://example.com/otters.png")
        XCTAssertTrue(game.isTimeConfirmed)
    }

    func testUnconfirmedStartAndATeamWithoutAShortName() {
        let game = schedule()[1]
        XCTAssertFalse(game.isTimeConfirmed)
        XCTAssertEqual(game.state, .scheduled)
        XCTAssertEqual(game.competitors[1].shortName, "Hilltop Goats")
        XCTAssertNil(game.competitors[0].score)
    }

    func testScoreboardShape() {
        let game = live()
        XCTAssertEqual(game.state, .live)
        XCTAssertEqual(game.statusDetail, "2:07 - 3rd")
        XCTAssertEqual(game.period, 3)
        XCTAssertEqual(game.clockSeconds, 127)
        XCTAssertEqual(game.displayClock, "2:07")
        XCTAssertEqual(game.broadcasts, ["ESPN", "Regional One"])
        XCTAssertEqual(game.competitors[0].score, "48")
        XCTAssertEqual(game.competitors[0].shortName, "Comets")
        XCTAssertEqual(game.competitionName, "NBA")
        XCTAssertEqual(game.competitors[0].logoURL, "https://example.com/comets.png")
    }

    func testSoccerScheduleFilesEachGameUnderItsOwnCompetition() {
        let games = soccer()
        XCTAssertEqual(games[0].leagueKey, "soccer/uefa.champions")
        XCTAssertEqual(games[0].competitionName, "UEFA Champions League")
        XCTAssertEqual(games[0].broadcasts, ["Paramount+"])
        XCTAssertEqual(games[0].competitors[0].teamID, "359")
        // A friendly is none of our leagues, so it stays under the league that was asked for.
        XCTAssertEqual(games[1].leagueKey, "soccer/eng.1")
        XCTAssertEqual(games[1].state, .finished)
        XCTAssertEqual(games[1].competitors[0].score, "2")
    }

    func testRaceWeekendIsOneGamePerSession() {
        let games = race()
        XCTAssertEqual(games.map(\.id), ["401839128", "401839132"])
        XCTAssertEqual(games.map(\.sessionCode), ["FP1", "Race"])
        XCTAssertTrue(games.allSatisfy(\.competitors.isEmpty))
        XCTAssertEqual(games[0].title, "São Paulo Grand Prix")
        XCTAssertEqual(games[1].broadcasts, ["Apple TV"])
    }

    func testUnreadableBodyIsAnEmptyList() {
        for body in ["<html>blocked</html>", "", "{}", "[]", "null", "{\"events\":{}}", "{\"events\":[{\"id\":\"1\"}]}"] {
            XCTAssertEqual(SportsSamples.games(body, "football/nfl"), [], body)
            XCTAssertEqual(ESPNSportsFeed.soccerGames(from: Data(body.utf8)), [], body)
            XCTAssertEqual(ESPNSportsFeed.teams(from: Data(body.utf8), leagueKey: "football/nfl"), [], body)
        }
    }

    // MARK: Lists

    func testMergeTakesTheFreshRowButKeepsKnownNetworks() {
        var scheduled = schedule()[0]
        scheduled.state = .scheduled
        var fresh = scheduled
        fresh.state = .live
        fresh.broadcasts = []
        let merged = [scheduled].merged(with: [fresh])
        XCTAssertEqual(merged.map(\.state), [.live])
        XCTAssertEqual(merged[0].broadcasts, ["ESPN"])
    }

    func testFollowedSoccerByIDOthersByLeagueAndIDRacingByLeague() {
        let arsenal = FollowedSportsTeam(leagueKey: "soccer/eng.1", teamID: "359", name: "Arsenal", logoURL: nil)
        XCTAssertTrue(soccer()[0].isFollowed(in: [arsenal]))

        // Another league uses the same id for another team.
        let otters = FollowedSportsTeam(leagueKey: "football/nfl", teamID: "3", name: "Rivertown Otters", logoURL: nil)
        var hockey = schedule()[0]
        hockey.leagueKey = "hockey/nhl"
        XCTAssertFalse(hockey.isFollowed(in: [otters]))
        XCTAssertTrue(schedule()[0].isFollowed(in: [otters]))

        let formula1 = FollowedSportsTeam(
            leagueKey: "racing/f1", teamID: SportsLeague.wholeLeagueTeamID, name: "Formula 1", logoURL: nil
        )
        XCTAssertTrue(race()[0].isFollowed(in: [formula1]))
        XCTAssertFalse(race()[0].isFollowed(in: [otters]))
    }

    func testWindowKeepsGamesStartingInItAndAnyStillLive() {
        let games = schedule()
        let start = games[0].start
        XCTAssertEqual(games.inWindow(start..<start.addingTimeInterval(0.001)).map(\.id), ["9001"])
        XCTAssertEqual(games.inWindow(start.addingTimeInterval(-1)..<start).map(\.id), [])
        var old = games[1]
        old.state = .live
        let longAgo = Date(timeIntervalSince1970: 0)
        XCTAssertEqual([old].inWindow(longAgo..<longAgo.addingTimeInterval(1)).map(\.id), ["9002"])
    }

    func testRecentFinishedIsNewestFirstAndOnlyInsideTheWindow() {
        let today = Date(timeIntervalSince1970: 1_000_000_000)
        let day: TimeInterval = 24 * 60 * 60
        let since = today.addingTimeInterval(-7 * day)
        func copy(_ game: SportsGame, _ id: String, _ start: Date) -> SportsGame {
            var game = game
            game.id = id
            game.start = start
            return game
        }
        let finished = schedule()[0], scheduled = schedule()[1]
        let games = [
            copy(finished, "older", today.addingTimeInterval(-2 * day)),
            copy(finished, "in", today.addingTimeInterval(-1)),
            copy(finished, "old", since.addingTimeInterval(-1)),
            copy(finished, "today", today),
            copy(scheduled, "sched", today.addingTimeInterval(-1)),
        ]
        XCTAssertEqual(games.recentFinished(since: since, before: today).map(\.id), ["in", "older"])
    }

    // MARK: Hidden scores

    func testScoresOffHidesScoreWinnerClockAndFinalText() {
        XCTAssertEqual(live().status(.none), .live)
        XCTAssertNil(live().result(.none))
        XCTAssertEqual(schedule()[0].status(.none), .ended)
        XCTAssertNil(schedule()[0].result(.none))
    }

    func testScoresOffShowsOnlyAFinishedGameThatIsNamed() {
        let final = schedule()[0]
        XCTAssertNil(final.result(.none))
        XCTAssertNil(final.result(.only("9002")))
        XCTAssertEqual(final.result(.only("9001"))?.sides.map(\.score), ["23", "17"])
        XCTAssertEqual(final.result(.only("9001"))?.sides.map(\.isWinner), [true, false])
        XCTAssertEqual(final.status(.only("9001")), .detail("Final/OT"))

        XCTAssertNil(live().result(.only("9101")))
        XCTAssertEqual(live().status(.only("9101")), .live)
    }

    func testScoresOnShowsStatusTextScoresAndTheWinnerOnceOver() {
        var live = live()
        live.competitors[0].winner = true
        XCTAssertEqual(live.status(.all), .detail("2:07 - 3rd"))
        XCTAssertEqual(live.result(.all), SportsGameResult(
            statusText: "2:07 - 3rd", period: 3, clockSeconds: 127, displayClock: "2:07",
            sides: [
                .init(teamID: "20", score: "48", isWinner: false),
                .init(teamID: "8", score: "52", isWinner: false),
            ]
        ))

        XCTAssertEqual(schedule()[0].status(.all), .detail("Final/OT"))
        XCTAssertEqual(schedule()[0].result(.all)?.sides.map(\.isWinner), [true, false])

        var scheduled = schedule()[1]
        scheduled.competitors[0].score = "0"
        XCTAssertEqual(scheduled.status(.all), .startTime(confirmed: false))
        XCTAssertNil(scheduled.result(.all))
    }

    // MARK: My Teams

    func testStoredTeamsRoundTripAndSkipBadOrDoubleRows() {
        let teams = [
            FollowedSportsTeam(
                leagueKey: "football/nfl", teamID: "3", name: "Rivertown \"Otters\"", logoURL: "https://example.com/otters.png"
            ),
            FollowedSportsTeam(
                leagueKey: "racing/f1", teamID: SportsLeague.wholeLeagueTeamID, name: "Formula 1", logoURL: nil
            ),
        ]
        XCTAssertEqual([FollowedSportsTeam](storedText: teams.storedText), teams)
        XCTAssertEqual([FollowedSportsTeam](storedText: [FollowedSportsTeam]().storedText), [])
        XCTAssertEqual([FollowedSportsTeam](storedText: "not json"), [])
        XCTAssertEqual([FollowedSportsTeam](storedText: nil), [])
        let rows = """
            [{"league":"football/nfl","id":"3","name":"A"},{"league":"football/nfl","id":"3","name":"B"},{"id":"9"},7]
            """
        XCTAssertEqual([FollowedSportsTeam](storedText: rows).map(\.name), ["A"])
    }

    func testTogglingAddsThenRemoves() {
        let otters = FollowedSportsTeam(leagueKey: "football/nfl", teamID: "3", name: "Otters", logoURL: nil)
        let renamed = FollowedSportsTeam(leagueKey: "football/nfl", teamID: "3", name: "renamed", logoURL: nil)
        let added = [FollowedSportsTeam]().toggling(otters)
        XCTAssertEqual(added, [otters])
        XCTAssertEqual(added.toggling(renamed), [])
    }

    // MARK: Addresses

    func testAddresses() throws {
        let base = "https://site.api.espn.com/apis/site/v2/sports"
        let soccer = try XCTUnwrap(SportsLeague.league(forKey: "soccer/eng.1"))
        let nfl = try XCTUnwrap(SportsLeague.league(forKey: "football/nfl"))
        let pairs: [(URL?, String)] = [
            (ESPNSportsFeed.teamScheduleURL(league: soccer, teamID: "359", upcoming: true), "/soccer/all/teams/359/schedule?fixture=true"),
            (ESPNSportsFeed.teamScheduleURL(league: soccer, teamID: "359"), "/soccer/all/teams/359/schedule"),
            (ESPNSportsFeed.teamScheduleURL(league: nfl, teamID: "3", upcoming: true), "/football/nfl/teams/3/schedule"),
            (ESPNSportsFeed.teamsURL(league: nfl), "/football/nfl/teams?limit=1000"),
            (ESPNSportsFeed.scoreboardURL(leagueKey: "racing/f1", day: "20261108"), "/racing/f1/scoreboard?dates=20261108"),
            (ESPNSportsFeed.scoreboardURL(leagueKey: "soccer/all", day: "20261121"), "/soccer/all/scoreboard?dates=20261121&limit=1000"),
            (ESPNSportsFeed.scoreboardURL(leagueKey: "soccer/eng.1", day: "20261121"), "/soccer/eng.1/scoreboard?dates=20261121"),
            (ESPNSportsFeed.currentScoreboardURL(leagueKey: "racing/f1"), "/racing/f1/scoreboard"),
            (ESPNSportsFeed.fightCalendarURL(leagueKey: "mma/ufc"), "/mma/ufc/scoreboard"),
        ]
        for (url, path) in pairs { XCTAssertEqual(url?.absoluteString, base + path) }
    }

    // MARK: Colours, week, season, record

    func testTeamColoursAreReadAsHex() {
        let body = """
            {"events":[{"id":"1","date":"2026-11-21T20:00Z","name":"A at B","competitions":[{"id":"1","competitors":[
            {"homeAway":"home","team":{"id":"2","displayName":"B","color":"99C5EA","alternateColor":"000000"}},
            {"homeAway":"away","team":{"id":"3","displayName":"A","color":"red"}}]}]}]}
            """
        let sides = SportsSamples.games(body, "soccer/eng.1")[0].competitors
        XCTAssertEqual(sides.map(\.color), [nil, "#99c5ea"])
        XCTAssertEqual(sides.map(\.alternateColor), [nil, "#000000"])
    }

    func testColourValueReadsSixHexDigitsOnly() {
        XCTAssertEqual(SportsCompetitor.colorValue(hex: "#99c5ea"), 0xFF99_C5EA)
        XCTAssertEqual(SportsCompetitor.colorValue(hex: "99c5ea"), 0xFF99_C5EA)
        for hex in ["zz", "", "#", "+9c5ea", "#99c5eaff", nil] { XCTAssertNil(SportsCompetitor.colorValue(hex: hex)) }
    }

    func testTeamScheduleGamesCarryTheirOwnWeek() throws {
        let games = try SportsSamples.games(file: SportsSamples.nflScheduleFile, "football/nfl")
        let played = try game(games, "DAL", "SEA")
        XCTAssertEqual(played.week, 13)
        XCTAssertEqual(played.state, .finished)
        let toPlay = try game(games, "SEA", "CAR")
        XCTAssertEqual(toPlay.week, 17)
        XCTAssertEqual(toPlay.state, .scheduled)
    }

    func testDayScoreboardGamesAreWeek13FinishedRegularSeason() throws {
        let games = try SportsSamples.games(file: SportsSamples.nflScoreboardFile, "football/nfl")
        XCTAssertEqual(games.count, 3)
        for game in games {
            XCTAssertEqual(game.week, 13)
            XCTAssertEqual(game.state, .finished)
            XCTAssertEqual(game.seasonType, 2)
        }
    }

    func testScoreboardWeekAppliesToAnEventWithoutOne() {
        let body = "{\"week\":{\"number\":13},\"events\":[\(SportsSamples.plainEvent)]}"
        XCTAssertEqual(SportsSamples.games(body, "football/nfl").map(\.week), [13])
    }

    func testTeamScheduleTopWeekIsNeverUsed() {
        let body = "{\"team\":{},\"week\":{\"number\":13},\"events\":[\(SportsSamples.plainEvent)]}"
        XCTAssertEqual(SportsSamples.games(body, "football/nfl").map(\.week), [nil])
    }

    func testTeamScheduleGamesReadTheRegularSeasonType() throws {
        let games = try SportsSamples.games(file: SportsSamples.nflScheduleFile, "football/nfl")
        XCTAssertEqual(games.map(\.seasonType), [2, 2, 2, 2])
    }

    func testPostseasonScheduleGamesReadType3() throws {
        let games = try SportsSamples.games(file: SportsSamples.nflPostseasonFile, "football/nfl")
        XCTAssertEqual(games.map(\.seasonType), Array(repeating: SportsGame.postseasonType, count: 4))
        XCTAssertEqual(games.map(\.week), [1, 2, 3, 5])
    }

    func testSeasonTypeWinsOverTheScheduleKey() {
        let event = SportsSamples.event(
            id: "1", start: "2026-12-06T18:00Z",
            extra: "\"season\":{\"year\":2026,\"type\":2},\"seasonType\":{\"id\":\"3\",\"type\":3},"
        )
        XCTAssertEqual(SportsSamples.games("{\"events\":[\(event)]}", "football/nfl").map(\.seasonType), [2])
    }

    func testScoreboardSidesCarryTheirOverallRecord() throws {
        let games = try SportsSamples.games(file: SportsSamples.nflScoreboardFile, "football/nfl")
        XCTAssertEqual(try game(games, "WSH", "TEN").competitors.map(\.record), ["5-6-1", "2-10"])
        XCTAssertEqual(try game(games, "HOU", "PIT").competitors.map(\.record), ["5-7", "8-4"])
    }

    func testSideWithoutRecordsHasNone() {
        let games = SportsSamples.games("{\"events\":[\(SportsSamples.plainEvent)]}", "football/nfl")
        XCTAssertEqual(games.first?.competitors.map(\.record), [nil, nil])
    }

    func testWinPercentageReadsWinsLossesAndTies() throws {
        XCTAssertEqual(try XCTUnwrap(SportsCompetitor.winPercentage(record: "10-2")), 10.0 / 12, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(SportsCompetitor.winPercentage(record: "5-6-1")), 5.5 / 12, accuracy: 1e-9)
        for record in ["0-0", "", " ", nil, "ten-two", "1-2-3-4", "-1-2", "99999999999999999999-1"] {
            XCTAssertNil(SportsCompetitor.winPercentage(record: record), record ?? "nil")
        }
    }
}
