import XCTest
import SportsCore

final class SportsDayTests: XCTestCase {
    private let zone = TimeZone.winnipeg

    private func game(_ id: String, _ start: Date, _ state: SportsGameState = .scheduled) -> SportsGame {
        SportsGame(id: id, eventID: id, leagueKey: "football/nfl", title: id, start: start, state: state)
    }

    func testGroupsSplitAtLocalMidnight() {
        let midnight = SportsSamples.date(2026, 11, 22, in: zone)
        let games = [game("after", midnight), game("before", midnight.addingTimeInterval(-60)), game("noon", midnight.addingTimeInterval(43200))]
        let first = SportsDay(year: 2026, month: 11, day: 21), second = SportsDay(year: 2026, month: 11, day: 22)

        let days = games.groupedByDay(in: zone)
        XCTAssertEqual(days.map(\.day), [first, second])
        XCTAssertEqual(days.map { $0.games.map(\.id) }, [["before"], ["after", "noon"]])
        XCTAssertEqual(games.groupedByDay(in: zone, newestFirst: true).map(\.day), [second, first])
        // An hour further east both are on the same day.
        XCTAssertEqual(games.groupedByDay(in: .newYork).map(\.day), [second])
    }

    func testHeadingMovesAtLocalMidnight() {
        let midnight = SportsSamples.date(2026, 11, 22, in: zone)
        let days = (21...23).map { SportsDay(year: 2026, month: 11, day: $0) }
        func headings(_ now: Date) -> [SportsDayHeading] { days.map { SportsDayHeading(day: $0, now: now, zone: zone) } }
        XCTAssertEqual(headings(midnight.addingTimeInterval(-1)), [.today, .tomorrow, .other(days[2])])
        XCTAssertEqual(headings(midnight), [.other(days[0]), .today, .tomorrow])
    }

    func testFeedDaysAcrossAClockChange() {
        // Clocks go back on 1 November 2026 (a day of 25 hours) and forward on 14 March 2027 (23 hours).
        let autumn = SportsSamples.date(2026, 10, 31, 12, in: zone)
        XCTAssertEqual(SportsFixtureFilter.tomorrow.feedDays(now: autumn, zone: zone), ["20261101", "20261102"])
        XCTAssertEqual(SportsFixtureFilter.tomorrow.feedDays(now: autumn, zone: .newYork), ["20261101"])
        XCTAssertEqual(
            SportsFixtureFilter.thisWeek.feedDays(now: autumn, zone: .newYork),
            ["20261031", "20261101", "20261102", "20261103", "20261104", "20261105", "20261106"]
        )
        let spring = SportsSamples.date(2027, 3, 14, 23, 30, in: .newYork)
        XCTAssertEqual(SportsFixtureFilter.today.feedDays(now: spring, zone: .newYork), ["20270314"])
        XCTAssertEqual(SportsFixtureFilter.recent.feedDays(now: spring, zone: .newYork).count, 7)
    }

    func testLiveAlsoAsksForTheDayOfSixHoursAgo() {
        let early = SportsSamples.date(2026, 11, 21, 2, in: .newYork)
        XCTAssertEqual(SportsFixtureFilter.live.feedDays(now: early, zone: .newYork), ["20261120", "20261121"])
        XCTAssertEqual(SportsFixtureFilter.today.feedDays(now: early, zone: .newYork), ["20261121"])
    }

    func testMyTeamsWindowAndUpcoming() {
        let now = SportsSamples.date(2026, 10, 30, 15, in: zone)
        let window = SportsMyTeamsWindow.range(now: now, zone: zone)
        XCTAssertEqual(window.lowerBound, SportsSamples.date(2026, 10, 23, in: zone))
        // Local midnight also after the clocks went back.
        XCTAssertEqual(window.upperBound, SportsSamples.date(2026, 11, 7, in: zone))

        let today = SportsDay(now, in: zone).start(in: zone)
        let before = today.addingTimeInterval(-1)
        let games = [
            game("live", before, .live), game("stale", before), game("over", before, .finished),
            game("postponed", before, .postponed), game("first", today, .finished), game("later", now),
        ]
        XCTAssertEqual(games.upcoming(from: today).map(\.id), ["live", "first", "later"])
    }
}
