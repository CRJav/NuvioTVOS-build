import XCTest
import SportsCore

final class SportsLeagueTests: XCTestCase {
    func testLeaguesAreCompleteAndInOrder() {
        XCTAssertEqual(SportsLeague.all.count, 32)
        XCTAssertEqual(SportsLeague.all.first?.key, "football/nfl")
        XCTAssertEqual(SportsLeague.all.last?.key, "racing/f1")
    }

    func testKeysAreUnique() {
        XCTAssertEqual(Set(SportsLeague.all.map(\.key)).count, SportsLeague.all.count)
    }

    func testSportAndSlugSplitAtTheSlash() {
        let league = SportsLeague(key: "soccer/uefa.europa.conf", displayName: "Conference League", kind: .soccer)
        XCTAssertEqual(league.sport, "soccer")
        XCTAssertEqual(league.slug, "uefa.europa.conf")
    }

    func testLookupByKey() {
        XCTAssertEqual(SportsLeague.league(forKey: "soccer/eng.1")?.displayName, "Premier League")
        XCTAssertNil(SportsLeague.league(forKey: "soccer/unknown.1"))
    }

    func testKinds() {
        XCTAssertEqual(SportsLeague.all.filter { $0.kind == .racing }.map(\.key), ["racing/f1"])
        for league in SportsLeague.all {
            XCTAssertEqual(league.kind == .soccer, league.sport == "soccer", league.key)
        }
    }
}
