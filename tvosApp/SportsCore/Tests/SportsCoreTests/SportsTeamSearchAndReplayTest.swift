import XCTest
@testable import SportsCore

final class SportsTeamSearchAndReplayTest: XCTestCase {
    // MARK: - Team search

    private func finds(_ query: String, _ name: String, short: String? = nil, abbreviation: String? = nil) -> Bool {
        SportsTeam(
            leagueKey: "football/college-football", id: "1", name: name, shortName: short ?? name,
            abbreviation: abbreviation, logoURL: nil
        ).matches(query: query)
    }

    func testBlankQueryMatchesEveryTeam() {
        XCTAssertTrue(finds("", "Lakeside Christian Herons"))
        XCTAssertTrue(finds("   ", "Lakeside Christian Herons"))
    }

    func testMatchesTheCollegeSchoolNameInTheFullTeamName() {
        XCTAssertTrue(finds("lakeside", "Lakeside Christian Herons", short: "Lakeside Chrstn"))
        XCTAssertTrue(finds("christian", "Lakeside Christian Herons", short: "Lakeside Chrstn"))
    }

    func testMatchesTheShortNameAndAbbreviation() {
        XCTAssertTrue(finds("otters", "Rivertown Otters", short: "Rivertown", abbreviation: "RVTN"))
        XCTAssertTrue(finds("rvtn", "Rivertown Otters", short: "Rivertown", abbreviation: "RVTN"))
    }

    func testAccentAndCaseFolded() {
        XCTAssertTrue(finds("QUÉBEC", "Quebec Comets"))
        XCTAssertTrue(finds("québec", "Quebec Comets"))
    }

    func testNoMatchForAnUnrelatedQuery() {
        XCTAssertFalse(finds("herons", "Rivertown Otters"))
    }

    // MARK: - League code

    func testLeagueCodeKnownForTheFourReplayLeagues() {
        XCTAssertEqual(SportsGameReplays.leagueCode(forLeagueKey: "football/nfl"), "NFL")
        XCTAssertEqual(SportsGameReplays.leagueCode(forLeagueKey: "basketball/nba"), "NBA")
        XCTAssertEqual(SportsGameReplays.leagueCode(forLeagueKey: "baseball/mlb"), "MLB")
        XCTAssertEqual(SportsGameReplays.leagueCode(forLeagueKey: "hockey/nhl"), "NHL")
    }

    func testNoReplayCategoryForCollegeFootballSoccerOrF1() {
        XCTAssertNil(SportsGameReplays.leagueCode(forLeagueKey: "racing/f1"))
        XCTAssertNil(SportsGameReplays.leagueCode(forLeagueKey: "football/college-football"))
        XCTAssertNil(SportsGameReplays.leagueCode(forLeagueKey: "soccer/eng.1"))
    }

    // MARK: - Titles with the date first

    private func day(_ year: Int, _ month: Int, _ day: Int) -> SportsDay {
        SportsDay(year: year, month: month, day: day)
    }

    private func nfl(_ day: SportsDay?, _ teamA: String, _ teamB: String, week: Int? = nil) -> SportsReplayTitle {
        SportsReplayTitle(league: "NFL", day: day, teamA: teamA, teamB: teamB, week: week)
    }

    func testParsesTheSampleTitles() {
        XCTAssertEqual(
            SportsReplayTitle("NFL 2026-11-02 Denver Broncos vs Atlanta Falcons"),
            nfl(day(2026, 11, 2), "Denver Broncos", "Atlanta Falcons")
        )
        XCTAssertEqual(
            SportsReplayTitle("NHL 2026-11-03 St. Louis Blues vs San Jose Sharks"),
            SportsReplayTitle(league: "NHL", day: day(2026, 11, 3), teamA: "St. Louis Blues", teamB: "San Jose Sharks")
        )
        XCTAssertEqual(
            SportsReplayTitle("NBA 2026-11-02 Denver Nuggets vs LA Clippers"),
            SportsReplayTitle(league: "NBA", day: day(2026, 11, 2), teamA: "Denver Nuggets", teamB: "LA Clippers")
        )
    }

    func testNilForATitleOfAnotherShape() {
        XCTAssertNil(SportsReplayTitle("Denver Broncos vs Atlanta Falcons"))
        XCTAssertNil(SportsReplayTitle("NFL 11-02-2026 Denver Broncos vs Atlanta Falcons"))
        XCTAssertNil(SportsReplayTitle("Some Unrelated Movie Title (2026)"))
    }

    // MARK: - Titles with the week, the day and the month

    private let week12 = "NFL W12 Denver Broncos vs Detroit Lions 29 11 1080p HDTV - 2026"
    private let week14 = "NFL W14 Denver Broncos vs Cleveland Browns 14 12 1080p HDTV - 2026"
    private let broncos = ["Denver Broncos", "Broncos"]
    private let lions = ["Detroit Lions", "Lions"]
    private let browns = ["Cleveland Browns", "Browns"]

    func testParsesTheWeekFormWithOneAndTwoDigitDayAndMonthAndTrailingTags() {
        XCTAssertEqual(SportsReplayTitle(week12), nfl(day(2026, 11, 29), "Denver Broncos", "Detroit Lions", week: 12))
        XCTAssertEqual(
            SportsReplayTitle("NFL W1 New England Patriots vs Las Vegas Raiders 7 9 720p WEB h264 [EN] - 2026"),
            nfl(day(2026, 9, 7), "New England Patriots", "Las Vegas Raiders", week: 1)
        )
        XCTAssertEqual(
            SportsReplayTitle("NFL W5 San Francisco 49ers vs Kansas City Chiefs 4 10 - 2026"),
            nfl(day(2026, 10, 4), "San Francisco 49ers", "Kansas City Chiefs", week: 5)
        )
    }

    func testTheWeekFormWithAnImpossibleDateGivesNil() {
        XCTAssertNil(SportsReplayTitle("NFL W12 Denver Broncos vs Detroit Lions 31 02 1080p HDTV - 2026"))
        XCTAssertNil(SportsReplayTitle("NFL W12 Denver Broncos vs Detroit Lions 29 13 1080p HDTV - 2026"))
        // Without a year it is the form without a date.
        XCTAssertEqual(
            SportsReplayTitle("NFL W12 Denver Broncos vs Detroit Lions 29 11 1080p HDTV"),
            nfl(nil, "Denver Broncos", "Detroit Lions", week: 12)
        )
    }

    private func matches(
        _ title: String,
        folder: String = "NFL Game Replays",
        league: String = "NFL",
        on gameDay: SportsDay,
        _ teamA: [String],
        _ teamB: [String],
        maxDaysOff: Int = 1,
        week: Int? = nil,
        seasonType: Int? = nil,
        isFinished: Bool = false
    ) -> Bool {
        SportsReplayTitle(title)?.matches(
            folderName: folder, leagueCode: league, gameDay: gameDay, teamA: teamA, teamB: teamB,
            maxDaysOff: maxDaysOff, week: week, seasonType: seasonType, isFinished: isFinished
        ) ?? false
    }

    func testMatchesTheWeekFormAgainstTheGameOnThatDateInEitherOrder() {
        XCTAssertTrue(matches(week12, on: day(2026, 11, 29), lions, broncos, maxDaysOff: 0, week: 12, isFinished: true))
    }

    func testNoMatchForTheWeekFormOnAWrongDate() {
        XCTAssertFalse(matches(week12, on: day(2026, 12, 6), broncos, lions))
    }

    func testNoMatchForTheWeekFormOnAWrongTeam() {
        XCTAssertFalse(matches(week12, on: day(2026, 11, 29), broncos, ["Atlanta Falcons"]))
    }

    // MARK: - Titles with a week need the finished regular season game of that week

    private func weekMatches(
        _ title: String,
        on gameDay: SportsDay,
        week: Int?,
        isFinished: Bool = true,
        seasonType: Int? = 2,
        _ teamA: [String]? = nil,
        _ teamB: [String]? = nil
    ) -> Bool {
        matches(
            title, on: gameDay, teamA ?? broncos, teamB ?? lions, week: week, seasonType: seasonType, isFinished: isFinished
        )
    }

    func testDatedWeekTitleMatchesItsFinishedGameOfTheSameWeekAndDate() {
        XCTAssertTrue(weekMatches(week12, on: day(2026, 11, 29), week: 12))
    }

    func testDatedWeekTitleDoesNotMatchThePairingsFinishedGameOfAnotherWeek() {
        XCTAssertFalse(weekMatches(week12, on: day(2026, 9, 28), week: 3))
    }

    func testDatedWeekTitleDoesNotMatchASameWeekGameMoreThanADayFromItsDate() {
        XCTAssertFalse(weekMatches(week12, on: day(2026, 12, 2), week: 12))
    }

    func testWeekTitleIsNotOfferedForAScheduledGameOfItsWeek() {
        XCTAssertFalse(weekMatches(week14, on: day(2026, 12, 14), week: 14, isFinished: false, broncos, browns))
    }

    func testWeekTitleIsNotOfferedForALiveGameOfItsWeek() {
        XCTAssertFalse(weekMatches(week14, on: day(2026, 12, 13), week: 14, isFinished: false, broncos, browns))
    }

    func testWeekTitleGivesNoMatchForAPostseasonGame() {
        XCTAssertFalse(weekMatches(week12, on: day(2026, 11, 29), week: 12, seasonType: 3))
    }

    func testWeekTitleGivesNoMatchForAGameWhoseWeekIsUnknown() {
        XCTAssertFalse(weekMatches(week12, on: day(2026, 11, 29), week: nil))
    }

    func testDatelessWeekTitleParsesWithTrailingTags() {
        XCTAssertEqual(
            SportsReplayTitle("NFL W14 Denver Broncos vs Cleveland Browns 1080p HDTV [EN]"),
            nfl(nil, "Denver Broncos", "Cleveland Browns", week: 14)
        )
    }

    func testDatelessWeekTitleMatchesTheFinishedGameOfItsWeekOnAnyDate() {
        let title = "NFL W14 Denver Broncos vs Cleveland Browns 1080p HDTV [EN]"
        XCTAssertTrue(weekMatches(title, on: day(2026, 12, 20), week: 14, browns, broncos))
    }

    func testDatelessWeekTitleReadsSanFrancisco49ersWhole() {
        XCTAssertEqual(
            SportsReplayTitle("NFL W5 San Francisco 49ers vs Kansas City Chiefs"),
            nfl(nil, "San Francisco 49ers", "Kansas City Chiefs", week: 5)
        )
    }

    // MARK: - The game of a title

    private let dated = "NFL 2026-11-02 Denver Broncos vs Atlanta Falcons"
    private let nflFolder = "Replays · NFL · Alpha TV"
    private let nhlTitle = "NHL 2026-11-03 St. Louis Blues vs San Jose Sharks"
    private let nbaTitle = "NBA 2026-11-02 Denver Nuggets vs LA Clippers"

    private func nhlMatches(_ title: String, on gameDay: SportsDay, _ teamA: [String], _ teamB: [String]) -> Bool {
        matches(title, folder: "Replays · NHL · Alpha TV", league: "NHL", on: gameDay, teamA, teamB)
    }

    private func nbaMatches(_ title: String, _ teamB: [String]) -> Bool {
        matches(
            title, folder: "Replays · NBA · Alpha TV", league: "NBA", on: day(2026, 11, 2), ["Denver Nuggets", "Nuggets"], teamB
        )
    }

    func testMatchesAFinishedNFLGameOnTheExactDateInThePublishedOrder() {
        XCTAssertTrue(matches(dated, folder: nflFolder, on: day(2026, 11, 2), ["Denver Broncos"], ["Atlanta Falcons"]))
    }

    func testMatchesWhenTheGamesHomeAwayOrderIsSwappedFromTheTitles() {
        XCTAssertTrue(matches(dated, folder: nflFolder, on: day(2026, 11, 2), ["Atlanta Falcons"], ["Denver Broncos"]))
    }

    func testMatchesTheESPNShortDisplayNameAgainstTheFullReplayTitle() {
        XCTAssertTrue(nbaMatches(nbaTitle, ["Los Angeles Clippers", "LA Clippers"]))
    }

    func testDateOneDayOffEitherSideStillMatches() {
        XCTAssertTrue(nhlMatches(nhlTitle, on: day(2026, 11, 4), ["St. Louis Blues"], ["San Jose Sharks"]))
        XCTAssertTrue(nhlMatches(nhlTitle, on: day(2026, 11, 2), ["St. Louis Blues"], ["San Jose Sharks"]))
    }

    func testDateMoreThanOneDayOffDoesNotMatch() {
        XCTAssertFalse(nhlMatches(nhlTitle, on: day(2026, 11, 6), ["St. Louis Blues"], ["San Jose Sharks"]))
    }

    func testCategoryWithoutTheWordReplayNeverMatches() {
        XCTAssertFalse(matches(dated, folder: "Films · Action", on: day(2026, 11, 2), ["Denver Broncos"], ["Atlanta Falcons"]))
    }

    func testWrongLeagueNeverMatchesEvenWithTheSameTeamsAndDate() {
        XCTAssertFalse(
            matches(dated, folder: nflFolder, league: "NBA", on: day(2026, 11, 2), ["Denver Broncos"], ["Atlanta Falcons"])
        )
    }

    func testDifferentTeamsNeverMatch() {
        XCTAssertFalse(matches(dated, folder: nflFolder, on: day(2026, 11, 2), ["Detroit Lions"], ["Atlanta Falcons"]))
    }

    func testMLBSeriesOnConsecutiveDaysMatchesTheExactDateWithNoDayOffNotTheAdjacentDay() {
        func isReplay(_ title: String, maxDaysOff: Int) -> Bool {
            matches(
                title, folder: "Replays · MLB · Alpha TV", league: "MLB", on: day(2026, 10, 14),
                ["San Diego Padres"], ["Colorado Rockies"], maxDaysOff: maxDaysOff
            )
        }
        let sameDay = "MLB 2026-10-14 San Diego Padres vs Colorado Rockies"
        let nextDay = "MLB 2026-10-15 San Diego Padres vs Colorado Rockies"
        XCTAssertTrue(isReplay(sameDay, maxDaysOff: 0))
        XCTAssertFalse(isReplay(nextDay, maxDaysOff: 0))
        XCTAssertTrue(isReplay(nextDay, maxDaysOff: 1))
    }

    // MARK: - Teams that share a nickname

    func testRedSoxAndWhiteSoxDoNotCollideOnTheSharedNickname() {
        XCTAssertFalse(matches(
            "MLB 2026-10-14 Boston Red Sox vs Colorado Rockies", folder: "Replays · MLB · Alpha TV", league: "MLB",
            on: day(2026, 10, 14), ["Lakeside White Sox", "White Sox"], ["Colorado Rockies", "Rockies"]
        ))
    }

    func testSameCityDifferentNicknameTeamsDoNotMatch() {
        let title = "NHL 2026-11-03 New York Rangers vs San Jose Sharks"
        XCTAssertFalse(
            nhlMatches(title, on: day(2026, 11, 3), ["New York Islanders", "Islanders"], ["San Jose Sharks", "Sharks"])
        )
    }

    func testLAAbbreviationMatchesTheSpelledOutCityForTheSameNickname() {
        XCTAssertTrue(nbaMatches(nbaTitle, ["Los Angeles Clippers", "Clippers"]))
        XCTAssertTrue(nbaMatches("NBA 2026-11-02 Denver Nuggets vs Los Angeles Clippers", ["LA Clippers", "Clippers"]))
    }

    func testDifferentLATeamsDoNotMatchOnNicknameAlone() {
        XCTAssertFalse(nbaMatches(nbaTitle, ["Los Angeles Lakers", "Lakers"]))
    }

    // MARK: - Full titles, one- and two-word cities

    private func assertTitle(_ teamA: String, _ teamB: String, _ text: String, _ date: SportsDay, line: UInt = #line) {
        let title = "NFL \(text) \(teamA) vs \(teamB)"
        XCTAssertEqual(SportsReplayTitle(title), nfl(date, teamA, teamB), line: line)
        XCTAssertTrue(matches(title, on: date, [teamA], [teamB]), line: line)
        XCTAssertTrue(matches(title, on: date, [teamB], [teamA]), line: line)
    }

    func testTitleFalconsVsBroncosParsesAndMatches() {
        assertTitle("Atlanta Falcons", "Denver Broncos", "2026-12-13", day(2026, 12, 13))
    }

    func testTitleRaidersVs49ersWithTwoWordCitiesParsesAndMatches() {
        assertTitle("Las Vegas Raiders", "San Francisco 49ers", "2026-12-13", day(2026, 12, 13))
    }

    func testTitleChiefsVsJetsWithTwoWordCitiesParsesAndMatches() {
        assertTitle("Kansas City Chiefs", "New York Jets", "2026-12-13", day(2026, 12, 13))
    }

    func testTitleCardinalsVsLionsParsesAndMatches() {
        assertTitle("Arizona Cardinals", "Detroit Lions", "2026-12-13", day(2026, 12, 13))
    }

    func testTitleBrownsVsRaidersParsesAndMatches() {
        assertTitle("Cleveland Browns", "Las Vegas Raiders", "2026-11-23", day(2026, 11, 23))
    }

    func testTitleRavensVsColtsParsesAndMatches() {
        assertTitle("Baltimore Ravens", "Indianapolis Colts", "2026-12-13", day(2026, 12, 13))
    }

    func testTitleBengalsVsGiantsParsesAndMatches() {
        assertTitle("Cincinnati Bengals", "New York Giants", "2026-12-13", day(2026, 12, 13))
    }

    // MARK: - A playoff game read from ESPN

    private func wildCardMatches(seasonType: Int, in data: Data) throws -> Bool {
        let games = ESPNSportsFeed.games(from: data, leagueKey: "football/nfl").filter { $0.week == 1 }
        XCTAssertEqual(games.count, 1)
        let game = try XCTUnwrap(games.first)
        XCTAssertEqual(game.seasonType, seasonType)
        return matches(
            "NFL W1 Green Bay Packers vs Philadelphia Eagles 12 01 1080p HDTV - 2025", on: day(2025, 1, 12),
            ["Green Bay Packers", "Packers"], ["Philadelphia Eagles", "Eagles"],
            week: game.week, seasonType: game.seasonType, isFinished: game.state == .finished
        )
    }

    func testAParsedPlayoffGameGivesNoWeekFormReplayButItsRegularSeasonTwinDoes() throws {
        let playoffs = try SportsSamples.file(SportsSamples.nflPostseasonFile)
        XCTAssertFalse(try wildCardMatches(seasonType: 3, in: playoffs))
        let twin = String(decoding: playoffs, as: UTF8.self)
            .replacing(#/"id":\s*"3",\s*"type":\s*3,/#, with: #""id":"2","type":2,"#)
        XCTAssertTrue(try wildCardMatches(seasonType: 2, in: Data(twin.utf8)))
    }
}
