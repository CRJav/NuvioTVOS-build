import XCTest
import SportsCore

final class SportsBrowseStateTest: XCTestCase {
    private let visible = ["soccer/eng.1", "soccer/eng.2", "soccer/esp.1", "soccer/ger.1"]
    private let allLeagues = SoccerLeagueRow.allLeaguesKey

    private func returnKey(_ lastFocused: String?, _ selected: String?, _ visibleKeys: [String]) -> String? {
        SoccerLeagueRow.returnKey(lastFocused: lastFocused, selected: selected, visibleKeys: visibleKeys)
    }

    func testStartShowsTenPostersInOrder() {
        XCTAssertEqual(
            SportsPoster.all.map(\.key),
            ["futbol", "nfl", "cfb", "nba", "mlb", "nhl", "f1", "boxing", "mma", "wwe"]
        )
    }

    func testStarringWWEMovesItFirst() {
        XCTAssertEqual(SportsPoster.ordered(starred: ["wwe"]).prefix(2).map(\.key), ["wwe", "futbol"])
    }

    func testTodayNeedsOneOrTwoFeedDays() {
        for hour in 0..<24 {
            for zone in [.winnipeg, .newYork, .gmt] as [TimeZone] {
                let now = SportsSamples.date(2026, 11, 21, hour, in: zone)
                XCTAssertTrue((1...2).contains(SportsFixtureFilter.today.feedDays(now: now, zone: zone).count))
            }
        }
    }

    func testStarredMLSIsFirst() {
        let games = ["soccer/eng.1", "soccer/usa.1"].map {
            SportsGame(id: $0, eventID: $0, leagueKey: $0, title: $0, start: Date(timeIntervalSince1970: 0), state: .scheduled)
        }
        let groups = games.groupedBySoccerLeague(starred: ["soccer/usa.1"])
        XCTAssertEqual(groups.map(\.league.key), ["soccer/usa.1", "soccer/eng.1"])
        XCTAssertEqual(groups.map(\.isStarred), [true, false])
    }

    func testTeamsLeaguePrefersTheLastHighlightedOne() {
        XCTAssertNil(SoccerLeagueRow.teamsLeague(lastHighlighted: nil, selected: nil))
        XCTAssertEqual(SoccerLeagueRow.teamsLeague(lastHighlighted: "soccer/eng.1", selected: nil), "soccer/eng.1")
        XCTAssertEqual(SoccerLeagueRow.teamsLeague(lastHighlighted: nil, selected: "soccer/esp.1"), "soccer/esp.1")
        XCTAssertEqual(SoccerLeagueRow.teamsLeague(lastHighlighted: "soccer/eng.1", selected: "soccer/esp.1"), "soccer/eng.1")
    }

    func testReturnKeyIsTheLastFocusedPillWhenVisible() {
        XCTAssertEqual(returnKey("soccer/ger.1", "soccer/esp.1", visible), "soccer/ger.1")
        XCTAssertEqual(returnKey(allLeagues, "soccer/esp.1", [allLeagues] + visible), allLeagues)
    }

    func testReturnKeyIsTheLeftMostPillWhenTheLastFocusedIsScrolledOut() {
        XCTAssertEqual(returnKey("soccer/mex.1", "soccer/esp.1", visible), "soccer/eng.1")
        XCTAssertEqual(returnKey(allLeagues, nil, visible), "soccer/eng.1")
    }

    func testReturnKeyIsTheSelectedLeagueBeforeAnyFocus() {
        XCTAssertEqual(returnKey(nil, "soccer/esp.1", visible), "soccer/esp.1")
        XCTAssertEqual(returnKey(nil, "soccer/mex.1", visible), "soccer/eng.1")
    }

    func testReturnKeyIsAllLeaguesWithoutFocusAndSelection() {
        XCTAssertEqual(returnKey(nil, nil, [allLeagues] + visible), allLeagues)
    }

    func testReturnKeyIsNilWhileTheRowIsEmpty() {
        XCTAssertNil(returnKey(nil, nil, []))
        XCTAssertNil(returnKey("soccer/eng.1", "soccer/esp.1", []))
    }

    func testTheMMAPageCategoryUFCKeepsOnlyUFCReplays() {
        let order = SportsReplayOrder(providerNames: [])
        let replays = ["UFC 333", "BKFC 70", "UFC Fight Night 293"].compactMap {
            FightReplay(id: $0, title: $0, added: nil, folderName: "Fighting Replays - All Time", order: order)
        }
        let page = FightCategory.categories(forPosterKey: "mma")
        XCTAssertEqual(page, [.ufc, .ufcPPV, .pflBellator, .oneFC, .oneFridayFights, .bkfc])
        XCTAssertEqual(FightReplay.list(replays, categories: page).count, 3)
        XCTAssertEqual(FightReplay.list(replays, categories: [.ufc]).map(\.title), ["UFC 333", "UFC Fight Night 293"])
        XCTAssertEqual(FightCategory.categories(forPosterKey: "boxing"), [.boxing])
    }
}
