import XCTest
@testable import SportsCore

/// Values that crash Swift or read differently on Apple platforms, and the order of equal games.
final class SportsFeedGuardTests: XCTestCase {
    private func game(status: String = "{}", awayScore: String = "null", awayExtra: String = "") throws -> SportsGame {
        let body = """
            {"events":[{"id":1,"date":"2026-11-21T20:00Z","name":"A at B","competitions":[{"id":2,"status":\(status),"competitors":[
            {"homeAway":"home","team":{"id":20,"displayName":"B"}},
            {"homeAway":"away",\(awayExtra)"score":\(awayScore),"team":{"id":30,"displayName":"A"}}]}]}]}
            """
        return try XCTUnwrap(SportsSamples.games(body, "football/nfl").first)
    }

    func testClockTextsThatDoNotFitAreNil() {
        XCTAssertEqual(ESPNSportsFeed.clockSeconds(from: "4:32"), 272)
        XCTAssertEqual(ESPNSportsFeed.clockSeconds(from: " 45.3 "), 45)
        let bad = [
            nil, "", ":", "4:", "52'", "nan", "inf", "-inf", "1e999", "1e30", "0:nan", "0:inf", "1:1e30",
            "99999999999999999999:00", "9223372036854775807:00", "153722867280912930:59",
        ]
        for text in bad { XCTAssertNil(ESPNSportsFeed.clockSeconds(from: text), text ?? "nil") }
    }

    func testNumbersThatDoNotFitAreNil() throws {
        let game = try game(
            status: "{\"clock\":1e300,\"period\":-1e40,\"type\":{\"state\":\"in\"}}",
            awayExtra: "\"curatedRank\":{\"current\":1e25},"
        )
        XCTAssertNil(game.clockSeconds)
        XCTAssertNil(game.period)
        XCTAssertNil(game.competitors[0].rank)
        XCTAssertNil(SportsJSONValue.int(.nan))
        XCTAssertNil(SportsJSONValue.int(.infinity))
        XCTAssertNil(SportsJSONValue.int(9_223_372_036_854_775_808))
        XCTAssertEqual(SportsJSONValue.int(-2.9), -2)
    }

    func testRankIsOnlyOneTo25() throws {
        for (current, rank) in [("1", 1), ("25", 25), ("99", nil), ("0", nil)] as [(String, Int?)] {
            XCTAssertEqual(try game(awayExtra: "\"curatedRank\":{\"current\":\(current)},").competitors[0].rank, rank)
        }
    }

    func testScoreAsTextNumberOrObject() throws {
        let scores: [(String, String?)] = [
            ("\"17\"", "17"), ("17", "17"), ("17.0", "17"), ("1", "1"), ("0", "0"), ("17.5", "17.5"),
            ("{\"value\":17.0}", "17"), ("{\"value\":17,\"displayValue\":\"17 (4)\"}", "17 (4)"),
            ("true", nil), ("\" \"", nil), ("null", nil), ("[]", nil), ("{}", nil),
        ]
        for (json, score) in scores { XCTAssertEqual(try game(awayScore: json).competitors[0].score, score, json) }
    }

    func testOnlyTrueIsTrue() throws {
        let winners: [(String, Bool?)] = [
            ("true", true), ("false", false), ("1", nil), ("0", nil), ("1.0", nil), ("\"true\"", true), ("null", nil),
        ]
        for (json, winner) in winners {
            XCTAssertEqual(try game(awayExtra: "\"winner\":\(json),").competitors[0].winner, winner, json)
        }
    }

    func testIDsWrittenAsNumbers() throws {
        let game = try game()
        XCTAssertEqual([game.id, game.eventID], ["2", "1"])
        XCTAssertEqual(game.competitors.map(\.teamID), ["30", "20"])
    }

    func testDateFormsAndImpossibleDates() {
        let date = Date(timeIntervalSince1970: 1_793_668_500)
        XCTAssertEqual(ESPNSportsFeed.date(from: "2026-11-02T20:15-05:00"), date)
        XCTAssertEqual(ESPNSportsFeed.date(from: "2026-11-03T06:45:00+05:30"), date)
        XCTAssertEqual(ESPNSportsFeed.date(from: "2026-11-03T01:15:00.250Z"), date.addingTimeInterval(0.25))
        let bad = [
            "", "2026-11-03", "2026-02-30T01:15Z", "2026-13-01T01:15Z", "2026-11-03T24:00Z", "2026-11-03T01:60Z",
            "2026-11-03T01:15", "2026-11-03T01:15+99:00", "99999-11-03T01:15Z", "٢٠٢٦-11-03T01:15Z",
        ]
        for text in bad { XCTAssertNil(ESPNSportsFeed.date(from: text), text) }
    }

    func testPostponedAndCancelledByName() throws {
        for (name, state) in [
            ("STATUS_POSTPONED", .postponed), ("STATUS_CANCELED", .cancelled), ("STATUS_CANCELLED", .cancelled),
        ] as [(String, SportsGameState)] {
            let game = try game(status: "{\"type\":{\"name\":\"\(name)\",\"state\":\"post\"}}")
            XCTAssertEqual(game.state, state)
            XCTAssertNil(game.result(.all))
            XCTAssertEqual(game.status(.all), state == .postponed ? .postponed : .cancelled)
        }
    }

    func testBothIDsAreKept() throws {
        let team = SportsSamples.games(SportsSamples.schedule, "football/nfl")[0]
        XCTAssertEqual([team.id, team.eventID], ["9001", "9001"])
        let race = SportsSamples.games(SportsSamples.raceWeekend, "racing/f1")
        XCTAssertEqual(race.map(\.id), ["401839128", "401839132"])
        XCTAssertEqual(race.map(\.eventID), ["600057448", "600057448"])

        let sides = "\"competitors\":[{\"team\":{\"id\":\"1\",\"displayName\":\"A\"}},{\"team\":{\"id\":\"2\",\"displayName\":\"B\"}}]"
        let start = "\"date\":\"2026-11-21T20:00Z\",\"name\":\"A at B\""
        let noEventID = "{\"events\":[{\(start),\"competitions\":[{\"id\":\"7\",\(sides)}]}]}"
        let noCompetitionID = "{\"events\":[{\"id\":\"8\",\(start),\"competitions\":[{\(sides)}]}]}"
        XCTAssertEqual(SportsSamples.games(noEventID, "football/nfl").map { [$0.id, $0.eventID] }, [["7", "7"]])
        XCTAssertEqual(SportsSamples.games(noCompetitionID, "football/nfl").map { [$0.id, $0.eventID] }, [["8", "8"]])
    }

    func testSameStartAndTitleKeepTheInputOrder() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let ids = (0..<50).map { String($0) }
        let games = ids.map {
            SportsGame(id: $0, eventID: $0, leagueKey: "soccer/eng.1", title: "A at B", start: start, state: .finished)
        }
        let window = start..<start.addingTimeInterval(1)
        XCTAssertEqual(games.inWindow(window).map(\.id), ids)
        XCTAssertEqual(games.merged(with: games.reversed()).map(\.id), ids)
        XCTAssertEqual(games.recentFinished(since: start, before: window.upperBound).map(\.id), ids)
        XCTAssertEqual(games.groupedBySoccerLeague(starred: []).first?.games.map(\.id), ids)
    }
}
