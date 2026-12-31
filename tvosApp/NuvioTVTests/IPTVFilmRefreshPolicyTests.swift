import XCTest
@testable import NuvioTV

/// 2.5 T6: when a film list is fetched again.
final class IPTVFilmRefreshPolicyTests: XCTestCase {
    private let now: Int64 = 1_800_000_000_000
    private let hour: Int64 = 3_600_000
    private let day = IPTVFilmLookInterval.day.rawValue
    private let week = IPTVFilmLookInterval.week.rawValue
    private let list = IPTVFilmRoute.list(folder: "https://films.example.com")

    private func reason(
        _ moment: IPTVFilmRefreshPolicy.Moment = .appStart,
        successAge: Int64? = 0,
        attemptAge: Int64? = nil,
        categoryAge: Int64? = nil,
        count: Int = 10,
        fileExists: Bool = true,
        route: IPTVFilmRoute = .serverList,
        hasCategories: Bool = true,
        interval: IPTVFilmLookInterval = .week
    ) -> IPTVFilmRefreshPolicy.Reason? {
        IPTVFilmRefreshPolicy.isDue(
            moment: moment,
            remembered: IPTVFilmRemembered(
                count: count,
                lastSuccessMs: successAge.map { now - $0 },
                lastAttemptMs: attemptAge.map { now - $0 },
                categoryAttemptMs: categoryAge.map { now - $0 }
            ),
            fileExists: fileExists, route: route, hasCategories: hasCategories, nowMs: now, interval: interval
        )
    }

    func testAppStartLooksWeekly() {
        XCTAssertEqual(IPTVFilmRefreshPolicy.atAppStart, .week)
        XCTAssertEqual(week, 7 * 24 * hour)
        XCTAssertEqual(day, 24 * hour)
    }

    func testNeverLoaded() {
        XCTAssertEqual(reason(successAge: nil), .neverLoaded)
        // A failed attempt does not count as loaded.
        XCTAssertEqual(reason(successAge: nil, attemptAge: 1), .neverLoaded)
    }

    func testBothIntervals() {
        XCTAssertNil(reason(successAge: week))
        XCTAssertEqual(reason(successAge: week + 1), .old)
        XCTAssertNil(reason(successAge: day, interval: .day))
        XCTAssertEqual(reason(successAge: day + 1, interval: .day), .old)
    }

    func testASuccessInTheFuture() {
        XCTAssertNil(reason(successAge: -day))
        XCTAssertEqual(reason(successAge: -day - 1), .old)
    }

    func testAClearedCache() {
        XCTAssertEqual(reason(fileExists: false), .cleared)
        XCTAssertNil(reason(count: 0, fileExists: false))
    }

    func testMissingCategoriesPauseForSixHours() {
        XCTAssertEqual(reason(route: list, hasCategories: false), .noCategories)
        XCTAssertNil(reason(categoryAge: 6 * hour, route: list, hasCategories: false))
        XCTAssertEqual(reason(categoryAge: 6 * hour + 1, route: list, hasCategories: false), .noCategories)
        XCTAssertNil(reason(route: list, hasCategories: true))
        // A server's own list never has any.
        XCTAssertNil(reason(route: .serverList, hasCategories: false))
        // The pause is for the categories only.
        XCTAssertEqual(reason(successAge: week + 1, categoryAge: 1, route: list, hasCategories: false), .old)
    }

    func testAProviderWithoutFilmsIsLookedAtOnce() {
        XCTAssertEqual(reason(successAge: nil, route: .none), .neverLoaded)
        XCTAssertNil(reason(successAge: 10 * week, fileExists: false, route: .none, hasCategories: false))
    }

    func testTheJobIsWeeklyWhateverTheInterval() {
        XCTAssertNil(reason(.job, successAge: week, interval: .day))
        XCTAssertEqual(reason(.job, successAge: week + 1, interval: .day), .old)
        XCTAssertEqual(reason(.job, successAge: nil), .neverLoaded)
        XCTAssertEqual(reason(.job, fileExists: false), .cleared)
    }

    func testTheJobWaitsSixHoursAfterAnAttempt() {
        XCTAssertNil(reason(.job, successAge: nil, attemptAge: 6 * hour - 1))
        XCTAssertEqual(reason(.job, successAge: nil, attemptAge: 6 * hour), .neverLoaded)
        XCTAssertNil(reason(.job, successAge: 2 * week, attemptAge: 1))
        // The app start does not wait.
        XCTAssertEqual(reason(successAge: 2 * week, attemptAge: 1), .old)
    }

    func testAFullDownloadUnlessEverythingIsThere() {
        for categories in [true, false] {
            for popularity in [true, false] {
                for origin in [true, false] {
                    XCTAssertEqual(
                        IPTVFilmRefreshPolicy.needsFullDownload(
                            hasCategories: categories, hasPopularity: popularity, originMatches: origin
                        ),
                        !(categories && popularity && origin)
                    )
                }
            }
        }
    }

    func testRememberedValuesSurviveSaving() throws {
        let value = IPTVFilmRemembered(count: 3, lastSuccessMs: 1, lastAttemptMs: 2, lastError: "x", categoryAttemptMs: 4)
        XCTAssertEqual(try JSONDecoder().decode(IPTVFilmRemembered.self, from: JSONEncoder().encode(value)), value)
    }
}
