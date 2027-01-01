import XCTest
import SportsCore

final class SportsFixturesTest: XCTestCase {
    private let zone = TimeZone.winnipeg
    private let now = SportsSamples.date(2026, 11, 21, 12, in: .winnipeg)

    private func game(_ id: String, day: Int, hour: Int, _ state: SportsGameState) -> SportsGame {
        let start = SportsSamples.date(2026, 11, day, hour, in: zone)
        return SportsGame(id: id, eventID: id, leagueKey: "football/nfl", title: id, start: start, state: state)
    }

    private var yesterday: SportsGame { game("y", day: 20, hour: 20, .finished) }

    func testEachFilterKeepsItsOwnGames() {
        let games = [
            game("p8", day: 29, hour: 12, .scheduled), game("p6", day: 27, hour: 12, .scheduled),
            game("tom", day: 22, hour: 12, .scheduled), game("eve", day: 21, hour: 19, .scheduled),
            game("live", day: 21, hour: 13, .live), yesterday,
        ]
        let expected: [SportsFixtureFilter: [String]] = [
            .live: ["live"], .today: ["live", "eve"], .tomorrow: ["tom"],
            .thisWeek: ["live", "eve", "tom", "p6"], .all: ["live", "eve", "tom", "p6"], .recent: ["y"],
        ]
        for filter in SportsFixtureFilter.allCases {
            XCTAssertEqual(games.filtered(by: filter, now: now, zone: zone).map(\.id), expected[filter], "\(filter)")
        }
    }

    func testRecentIsNewestFirst() {
        let games = [game("old", day: 18, hour: 20, .finished), yesterday]
        XCTAssertEqual(games.filtered(by: .recent, now: now, zone: zone).map(\.id), ["y", "old"])
    }

    func testFeedDaysCoverEveryEasternDayOfTheWindow() {
        func days(_ filter: SportsFixtureFilter) -> [String] { filter.feedDays(now: now, zone: zone) }
        XCTAssertEqual(days(.today), ["20261121", "20261122"])
        XCTAssertEqual(days(.live), ["20261121", "20261122"])
        XCTAssertEqual(days(.tomorrow), ["20261122", "20261123"])
        XCTAssertEqual(days(.thisWeek).count, 8)
        XCTAssertEqual(days(.all).last, "20261128")
        XCTAssertEqual(days(.recent).first, "20261114")
        XCTAssertEqual(days(.recent).last, "20261121")
    }

    func testFirstAnswerStopsAtTheFirstDayWithOne() async {
        let days = SportsFixtureFilter.all.feedDays(now: now, zone: zone)
        var asked: [String] = []
        let hit = await SportsFixtureFilter.firstAnswer(over: days) { day -> String? in
            asked.append(day)
            return day == "20261123" ? "game on \(day)" : nil
        }
        XCTAssertEqual(hit, "game on 20261123")
        XCTAssertEqual(asked, ["20261121", "20261122", "20261123"])
        let none = await SportsFixtureFilter.firstAnswer(over: days) { _ -> String? in nil }
        XCTAssertNil(none)
    }

    func testLateEveningStillAsksForBothEasternDays() {
        // 23:30 Central is already the 22nd in the East.
        let late = SportsSamples.date(2026, 11, 21, 23, 30, in: zone)
        XCTAssertEqual(SportsFixtureFilter.today.feedDays(now: late, zone: zone), ["20261121", "20261122"])
        XCTAssertTrue(SportsFixtureFilter.live.feedDays(now: late, zone: zone).contains("20261121"))
    }

    private func soccerEvent(_ uid: String, id: String) -> String {
        SportsSamples.event(id: id, start: "2026-11-21T20:00Z", extra: "\"uid\":\"\(uid)\",")
    }

    func testSoccerScoreboardKeepsOnlyOurLeagues() throws {
        let body = "{\"events\":[\(soccerEvent("s:600~l:700~e:1", id: "1")),\(soccerEvent("s:600~l:3915~e:2", id: "2"))]}"
        XCTAssertEqual(ESPNSportsFeed.soccerGames(from: Data(body.utf8)).map(\.leagueKey), ["soccer/eng.1"])

        // The real answer also has a women's league, which is not one of ours.
        let games = ESPNSportsFeed.soccerGames(from: try SportsSamples.file(SportsSamples.soccerScoreboardFile))
        XCTAssertEqual(games.map(\.leagueKey), ["soccer/eng.1", "soccer/esp.1", "soccer/usa.1"])
        XCTAssertEqual(games.map(\.id), ["401879232", "401882806", "401933739"])
    }

    func testSoccerGroupsPutStarredLeaguesFirstAndDropEmptyOnes() {
        let events = ["700", "770", "740"].map { soccerEvent("s:600~l:\($0)~e:1", id: $0) }
        let body = "{\"events\":[\(events.joined(separator: ","))]}"
        let groups = ESPNSportsFeed.soccerGames(from: Data(body.utf8)).groupedBySoccerLeague(starred: ["soccer/esp.1"])
        XCTAssertEqual(groups.map(\.league.key), ["soccer/esp.1", "soccer/usa.1", "soccer/eng.1"])
        XCTAssertEqual(groups.map(\.isStarred), [true, false, false])
    }
}
