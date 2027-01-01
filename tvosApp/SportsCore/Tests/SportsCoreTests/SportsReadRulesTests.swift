import Foundation
import XCTest
import SportsCore

final class SportsReadRulesTests: XCTestCase {
    private let now = ESPNSportsFeed.date(from: "2026-11-21T20:00Z")!

    private func game(_ state: SportsGameState, id: String = "1", startsIn seconds: TimeInterval = 0) -> SportsGame {
        SportsGame(id: id, eventID: id, leagueKey: "football/nfl", title: "A at B", start: now + seconds, state: state)
    }

    func testAGameIsActiveWhileItIsOnOrStartsAboutNow() {
        XCTAssertTrue(game(.live, startsIn: -20 * 3600).isActive(now: now))
        XCTAssertTrue(game(.scheduled, startsIn: 15 * 60).isActive(now: now))
        XCTAssertFalse(game(.scheduled, startsIn: 15 * 60 + 1).isActive(now: now))
        XCTAssertTrue(game(.scheduled, startsIn: -6 * 3600).isActive(now: now))
        XCTAssertFalse(game(.scheduled, startsIn: -6 * 3600 - 1).isActive(now: now))
        for state in [SportsGameState.finished, .postponed, .cancelled] { XCTAssertFalse(game(state).isActive(now: now)) }
    }

    func testTheNextGameIsTheOneOnElseTheEarliestToCome() {
        let late = game(.scheduled, id: "late", startsIn: 7200)
        let soon = game(.scheduled, id: "soon", startsIn: 3600)
        let over = game(.finished, id: "over", startsIn: -7200)
        let on = game(.live, id: "on", startsIn: -60)
        let alsoOn = game(.live, id: "also", startsIn: -3600)
        XCTAssertEqual([over, late, soon, on, alsoOn].nextGame, on)
        XCTAssertEqual([over, late, soon].nextGame, soon)
        XCTAssertNil([over, game(.postponed)].nextGame)
    }

    func testAnAgeEndsAtItsLimitAndWithAClockSetBack() {
        XCTAssertFalse(SportsReadRules.isDue(now - 54, age: 55, now: now))
        XCTAssertTrue(SportsReadRules.isDue(now - 55, age: 55, now: now))
        XCTAssertFalse(SportsReadRules.isDue(now, age: 55, now: now))
        XCTAssertTrue(SportsReadRules.isDue(now + 1, age: 55, now: now))
    }

    func testFeedDaysAreEasternDaysWithBothEnds() {
        // 04:00 UTC is still the evening before in New York.
        let first = ESPNSportsFeed.date(from: "2026-11-30T04:00Z")!
        let last = ESPNSportsFeed.date(from: "2026-12-02T12:00Z")!
        XCTAssertEqual(SportsReadRules.feedDays(from: first, through: last), ["20261129", "20261130", "20261201", "20261202"])
        XCTAssertEqual(SportsReadRules.feedDays(from: last, through: last), ["20261202"])
        XCTAssertEqual(SportsReadRules.feedDays(from: last, through: first), [])
        XCTAssertEqual(game(.live, startsIn: 9 * 3600).feedDay, "20261122")
        XCTAssertEqual(game(.live, startsIn: 8 * 3600).feedDay, "20261121")
    }

    func testOnlyBoxingAndWrestlingHaveAnEventLeague() {
        let leagues = SportsPoster.all.filter { SportsReadRules.eventLeague(forPosterKey: $0.key) != nil }.map(\.key)
        XCTAssertEqual(leagues, ["boxing", "wwe"])
        XCTAssertEqual(SportsReadRules.eventLeague(forPosterKey: "boxing"), .boxing)
        XCTAssertEqual(SportsReadRules.eventLeague(forPosterKey: "wwe"), .wrestling)
    }

    func testACardIsOverTwelveHoursAfterItsStart() {
        let card = FightCalendarEntry(leagueKey: "mma/ufc", name: "Card", start: now)
        XCTAssertFalse(card.isOver(now: now - 3600))
        XCTAssertFalse(card.isOver(now: now + 12 * 3600 - 1))
        XCTAssertTrue(card.isOver(now: now + 12 * 3600))
    }

    func testAFailedChannelIsSkippedForHalfAnHour() {
        var picks = SportsFailedPicks<String>()
        picks.mark("a", forGame: "1", profileID: "p", now: now)
        picks.mark("b", forGame: "1", profileID: "p", now: now + 60)
        XCTAssertEqual(picks.failed(forGame: "1", profileID: "p", now: now + 60), ["a", "b"])
        XCTAssertEqual(picks.failed(forGame: "1", profileID: "p", now: now + 30 * 60), ["b"])
        XCTAssertEqual(picks.failed(forGame: "1", profileID: "p", now: now - 1), [])
        XCTAssertEqual(picks.failed(forGame: "2", profileID: "p", now: now), [])
        XCTAssertEqual(picks.failed(forGame: "1", profileID: "q", now: now), [])
    }

    func testFailedChannelsAreForgivenClearedAndForgotten() {
        var picks = SportsFailedPicks<String>()
        for profile in ["p", "q"] {
            for game in ["1", "2"] {
                picks.mark("a", forGame: game, profileID: profile, now: now)
                picks.mark("b", forGame: game, profileID: profile, now: now)
            }
        }
        picks.forgive("a", forGame: "1", profileID: "p")
        XCTAssertEqual(picks.failed(forGame: "1", profileID: "p", now: now), ["b"])
        picks.clear(gameID: "1", profileID: "p")
        XCTAssertEqual(picks.failed(forGame: "1", profileID: "p", now: now), [])
        XCTAssertEqual(picks.failed(forGame: "2", profileID: "p", now: now), ["a", "b"])
        picks.forget(profileID: "p")
        XCTAssertEqual(picks.failed(forGame: "2", profileID: "p", now: now), [])
        XCTAssertEqual(picks.failed(forGame: "1", profileID: "q", now: now), ["a", "b"])
    }
}
