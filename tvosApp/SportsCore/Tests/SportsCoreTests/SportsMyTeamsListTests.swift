import XCTest
import SportsCore

/// The one list of My Teams.
final class SportsMyTeamsListTests: XCTestCase {
    private let zone = TimeZone.newYork

    /// On a day of November 2026 in New York.
    private func date(_ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        SportsSamples.date(2026, 11, day, hour, minute, in: zone)
    }

    private func game(_ id: String, _ state: SportsGameState, _ start: Date) -> SportsGame {
        SportsGame(id: id, eventID: id, leagueKey: "football/nfl", title: id, start: start, state: state)
    }

    /// A day as its number, the title as "Recent", a game as its id.
    private func texts(_ games: [SportsGame], now: Date) -> [String] {
        games.myTeamsRows(now: now, zone: zone).map { row in
            switch row.content {
            case .day(let day): return "\(day.day)"
            case .recentTitle: return "Recent"
            case .game(let game): return game.id
            }
        }
    }

    func testUpcomingByDayThenTheResultsNewestFirst() {
        let games = [
            game("next week", .scheduled, date(27)), game("tonight", .scheduled, date(21, 20)),
            game("old", .finished, date(18)), game("yesterday noon", .finished, date(20, 12)),
            game("yesterday night", .finished, date(20, 21)), game("this noon", .finished, date(21, 12)),
        ]
        XCTAssertEqual(texts(games, now: date(21, 15)), [
            "21", "this noon", "tonight", "27", "next week",
            "Recent", "20", "yesterday night", "yesterday noon", "18", "old",
        ])
    }

    func testAGameStillOnFromYesterdayIsNotRecent() {
        let games = [
            game("late", .live, date(20, 23)), game("over", .finished, date(20, 19)), game("today", .scheduled, date(21, 13)),
        ]
        let rows = games.myTeamsRows(now: date(21, 1), zone: zone)
        XCTAssertEqual(texts(games, now: date(21, 1)), ["20", "late", "21", "today", "Recent", "20", "over"])
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "the 20th has two headings")
    }

    func testAnOldGameThatWasNotPlayedIsNowhere() {
        let games = [
            game("postponed", .postponed, date(19)), game("cancelled", .cancelled, date(20)), game("stale", .scheduled, date(20)),
        ]
        XCTAssertEqual(texts(games, now: date(21)), [])
        XCTAssertEqual(texts(games, now: date(20)), ["20", "cancelled", "stale"], "one of today is shown")
    }

    func testNoTitleWithoutResults() {
        XCTAssertEqual(texts([game("today", .finished, date(21, 9))], now: date(21)), ["21", "today"])
        XCTAssertEqual(texts([game("old", .finished, date(20))], now: date(21)), ["Recent", "20", "old"])
        XCTAssertEqual(texts([], now: date(21)), [])
    }

    func testHowFarTheResultsReachBack() {
        let games = [game("in", .finished, date(14, 0)), game("out", .finished, date(13, 23, 59))]
        XCTAssertEqual(texts(games, now: date(21, 23)), ["Recent", "14", "in"])
    }

    func testAGameKeepsItsRowWhenMidnightMovesIt() {
        let games = [game("7", .finished, date(21, 19)), game("8", .scheduled, date(22, 19))]
        let before = date(21, 23, 59), after = date(22, 0)
        XCTAssertEqual(texts(games, now: before), ["21", "7", "22", "8"])
        XCTAssertEqual(texts(games, now: after), ["22", "8", "Recent", "21", "7"])
        func ids(_ now: Date) -> [String] {
            games.myTeamsRows(now: now, zone: zone).compactMap { row in
                if case .game = row.content { return row.id }
                return nil
            }
        }
        XCTAssertEqual(ids(before), ["7", "8"])
        XCTAssertEqual(Set(ids(after)), ["7", "8"])
    }
}
