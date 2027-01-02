import Foundation
import XCTest
import SportsCore

/// 2.6 T10: which live game the large card of the start page shows.
final class SportsLiveCardRuleTests: XCTestCase {
    private let now = ESPNSportsFeed.date(from: "2026-11-21T20:00Z")!

    private func game(
        _ id: String, _ league: String, _ state: SportsGameState = .live, ago: TimeInterval = 3600, teams: [String] = []
    ) -> SportsGame {
        SportsGame(
            id: id, eventID: id, leagueKey: league, title: "Game \(id)", start: now - ago, state: state,
            competitors: teams.map { SportsCompetitor(teamID: $0, name: "Team \($0)", shortName: $0, isHome: false) }
        )
    }

    private func team(_ id: String, _ league: String) -> FollowedSportsTeam {
        FollowedSportsTeam(leagueKey: league, teamID: id, name: "Team \(id)", logoURL: nil)
    }

    private func ids(
        _ games: [String: [SportsGame]], followed: [FollowedSportsTeam] = [], sports: Set<String> = [], soccer: Set<String> = []
    ) -> [String] {
        SportsLiveCardRule.candidates(in: games, followed: followed, starredSports: sports, starredSoccer: soccer).map(\.id)
    }

    // MARK: The candidates

    func testOnlyGamesThatAreOnCountAndEachOnce() {
        let on = game("on", "football/nfl")
        let others = [SportsGameState.scheduled, .finished, .postponed, .cancelled].map { game("\($0)", "football/nfl", $0) }
        XCTAssertEqual(ids(["nfl": others + [on, on], "cfb": [on]]), ["on"])
        XCTAssertEqual(ids(["nfl": others]), [])
        XCTAssertEqual(ids([:]), [])
    }

    func testARacingSessionCountsAndAFightNever() {
        let games = [
            "f1": [game("race", "racing/f1")], "mma": [game("cage", "mma/ufc")], "boxing": [game("ring", "invented/ring")],
            "wwe": [game("show", "invented/show")], "unknown": [game("stray", "invented/stray")],
        ]
        XCTAssertEqual(ids(games), ["race"])
        XCTAssertEqual(ids(games, sports: ["mma", "boxing", "wwe"]), ["race"], "a star changes nothing")
    }

    func testAFollowedTeamComesFirst() {
        let games = ["futbol": [game("s", "soccer/eng.1")], "nhl": [game("h", "hockey/nhl", teams: ["4", "5"])]]
        XCTAssertEqual(ids(games), ["s", "h"])
        XCTAssertEqual(ids(games, followed: [team("5", "hockey/nhl")]), ["h", "s"])
        XCTAssertEqual(ids(games, followed: [team("5", "football/nfl")]), ["s", "h"], "the same id in another league")
        XCTAssertEqual(ids(games, followed: [team("5", "hockey/nhl")], sports: ["futbol"]), ["h", "s"], "before a star")
    }

    func testAStarredSportOrSoccerLeagueComesNext() {
        let games = [
            "futbol": [game("english", "soccer/eng.1"), game("spanish", "soccer/esp.1", ago: 60)],
            "nfl": [game("n", "football/nfl")], "nhl": [game("h", "hockey/nhl")],
        ]
        XCTAssertEqual(ids(games), ["english", "spanish", "n", "h"])
        XCTAssertEqual(ids(games, sports: ["nhl"]), ["h", "english", "spanish", "n"])
        XCTAssertEqual(ids(games, soccer: ["soccer/esp.1"]), ["spanish", "english", "n", "h"])
        // Both count the same: the order of the posters decides, where a starred one stands first.
        XCTAssertEqual(ids(games, sports: ["nhl"], soccer: ["soccer/esp.1"]), ["h", "spanish", "english", "n"])
        XCTAssertEqual(ids(games, sports: ["futbol"], soccer: ["soccer/esp.1"]), ["english", "spanish", "n", "h"])
    }

    func testThenThePostersTheStartAndTheId() {
        let games = [
            "nba": [game("b", "basketball/nba", ago: 9000)],
            "nfl": [game("z", "football/nfl", ago: 60), game("y", "football/nfl", ago: 600), game("x", "football/nfl", ago: 60)],
        ]
        XCTAssertEqual(ids(games), ["y", "x", "z", "b"])
    }

    func testAllStepsTogether() {
        let games = [
            "futbol": [game("league", "soccer/esp.1", ago: 60), game("plain", "soccer/eng.1")],
            "nfl": [game("late", "football/nfl", ago: 60), game("early", "football/nfl"), game("mine", "football/nfl", teams: ["1"])],
            "nhl": [game("star", "hockey/nhl", ago: 60), game("both", "hockey/nhl", ago: 30, teams: ["2"])],
        ]
        XCTAssertEqual(
            ids(games, followed: [team("1", "football/nfl"), team("2", "hockey/nhl")], sports: ["nhl"], soccer: ["soccer/esp.1"]),
            ["both", "mine", "star", "league", "plain", "early", "late"]
        )
    }

    // MARK: The star

    func testAFollowedTeamAStarredSportOrAStarredSoccerLeagueEarnsTheStar() {
        func hasStar(
            _ game: SportsGame, followed: [FollowedSportsTeam] = [], sports: Set<String> = [], soccer: Set<String> = []
        ) -> Bool {
            SportsLiveCardRule.hasStar(game, followed: followed, starredSports: sports, starredSoccer: soccer)
        }
        let hockey = game("h", "hockey/nhl", teams: ["4", "5"]), spanish = game("s", "soccer/esp.1", teams: ["6", "7"])
        XCTAssertFalse(hasStar(hockey))
        XCTAssertTrue(hasStar(hockey, followed: [team("5", "hockey/nhl")]))
        XCTAssertTrue(hasStar(hockey, sports: ["nhl"]))
        XCTAssertFalse(hasStar(hockey, followed: [team("5", "football/nfl")], sports: ["nfl", "futbol"], soccer: ["soccer/esp.1"]))
        XCTAssertTrue(hasStar(spanish, sports: ["futbol"]))
        XCTAssertTrue(hasStar(spanish, soccer: ["soccer/esp.1"]))
        XCTAssertFalse(hasStar(spanish, soccer: ["soccer/eng.1"]))
        XCTAssertFalse(hasStar(game("x", "invented/stray"), sports: ["nhl"]))
    }

    // MARK: The choice

    /// What is chosen of `count` games when those of `sure` have a sure channel, and which were asked.
    private func choice(of count: Int, sure: Set<Int>) async -> (id: String?, asked: [String]) {
        var asked: [String] = []
        let games = (0..<count).map { game("\($0 + 1)", "football/nfl") }
        let chosen = await SportsLiveCardRule.choice(among: games) { game in
            asked.append(game.id)
            return sure.contains { "\($0)" == game.id }
        }
        return (chosen?.id, asked)
    }

    func testTheFirstGameWithASureChannelIsChosenAndNoneAfterItAsked() async {
        let first = await choice(of: 7, sure: [1, 2])
        XCTAssertEqual(first.id, "1")
        XCTAssertEqual(first.asked, ["1"])
        let third = await choice(of: 7, sure: [3, 4])
        XCTAssertEqual(third.id, "3")
        XCTAssertEqual(third.asked, ["1", "2", "3"])
        let fifth = await choice(of: 7, sure: [5])
        XCTAssertEqual(fifth.id, "5")
    }

    func testWithoutASureChannelAmongFiveTheFirstGameIsChosen() async {
        let sixth = await choice(of: 7, sure: [6])
        XCTAssertEqual(sixth.id, "1")
        XCTAssertEqual(sixth.asked, ["1", "2", "3", "4", "5"])
        let none = await choice(of: 2, sure: [])
        XCTAssertEqual(none.id, "1")
        XCTAssertEqual(none.asked, ["1", "2"])
        let empty = await choice(of: 0, sure: [1])
        XCTAssertNil(empty.id)
        XCTAssertEqual(empty.asked, [])
    }
}
