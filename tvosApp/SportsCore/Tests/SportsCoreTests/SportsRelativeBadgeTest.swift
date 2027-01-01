import XCTest
import SportsCore

final class SportsRelativeBadgeTest: XCTestCase {
    private func at(_ hour: Int, _ minute: Int, day: Int = 14) -> Date {
        SportsSamples.date(2026, 12, day, hour, minute, in: .newYork)
    }

    /// The badge of a game, by default the one at 20:15.
    private func badge(now: Date, start: Date? = nil, dayOnly: Bool = false) -> SportsRelativeBadge {
        SportsRelativeBadge(start: start ?? at(20, 15), now: now, zone: .newYork, dayOnly: dayOnly)
    }

    func testOneMinuteLaterIsOneMinuteLess() {
        XCTAssertEqual(badge(now: at(19, 45)), .minutes(30))
        XCTAssertEqual(badge(now: at(19, 46)), .minutes(29))
    }

    func testMinutesRoundDown() {
        XCTAssertEqual(badge(now: at(19, 45).addingTimeInterval(30)), .minutes(29))
    }

    func testAnHourAwayIsToday() {
        XCTAssertEqual(badge(now: at(19, 16)), .minutes(59))
        XCTAssertEqual(badge(now: at(19, 15)), .today)
    }

    func testDayOnlyNeverShowsMinutes() {
        XCTAssertEqual(badge(now: at(19, 45), dayOnly: true), .today)
    }

    func testAStartInThePastIsZeroMinutes() {
        XCTAssertEqual(badge(now: at(20, 20)), .minutes(0))
    }

    func testTomorrowBecomesTodayAtLocalMidnight() {
        let start = at(19, 0, day: 15)
        XCTAssertEqual(badge(now: at(23, 59), start: start), .tomorrow)
        XCTAssertEqual(badge(now: at(0, 0, day: 15), start: start), .today)
    }

    func testTwoOrMoreDaysAway() {
        XCTAssertEqual(badge(now: at(23, 59), start: at(12, 0, day: 17)), .days(3))
    }
}
