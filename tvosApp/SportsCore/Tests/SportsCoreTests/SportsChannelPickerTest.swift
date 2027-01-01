import SportsCore
import XCTest

/// The rules in Android's `SportsChannelPickerTest`. Its cases about the player and about waiting are the app's.
final class SportsChannelPickerTest: XCTestCase {
    private typealias Samples = SportsChannelSamples

    private let now = Date(timeIntervalSince1970: 1_793_668_500)

    private func game(id: String = "g1", start: Date? = nil, state: SportsGameState = .live) -> SportsGame {
        SportsGame(
            id: id, eventID: id, leagueKey: "football/nfl", title: "Dallas Cowboys at Houston Texans", start: start ?? now, state: state,
            competitors: [Samples.pro("Dallas", "Cowboys"), Samples.pro("Houston", "Texans")], broadcasts: ["FOX"]
        )
    }

    private func matches(_ candidates: [SportsChannelCandidate<String>]) -> [SportsChannelMatch<String>] {
        game().rankedChannels(among: candidates, providerOrder: ["alpha"], homeCity: nil)
    }

    private func named(_ count: Int) -> [SportsChannelCandidate<String>] {
        (0..<count).map { Samples.channel("n\($0)", "NFL \($0 + 10): Dallas Cowboys vs. Houston Texans") }
    }

    private func stations(_ count: Int) -> [SportsChannelCandidate<String>] {
        (0..<count).map { Samples.channel("s\($0)", "FOX \($0 + 10)") }
    }

    func testEverySureMatchIsOfferedPastTheLimit() {
        XCTAssertEqual(matches(named(45)).offeredMatches().count, 45)
        XCTAssertEqual(matches(stations(40) + named(45)).offeredMatches().sureKeys.count, 45)
        XCTAssertEqual(matches(stations(40) + named(45)).offeredMatches().count, 45)
        XCTAssertEqual(matches(stations(40) + named(2)).offeredMatches().count, 30)
        XCTAssertEqual(matches(stations(3)).offeredMatches().count, 3)
    }

    func testAnAnswerIsKeptFor30SecondsAndDroppedAfterAFailure() {
        var lookups = SportsKeptLookups<Int, String>()
        func answer(_ seconds: TimeInterval, _ gameID: String = "g1") -> String? {
            lookups.answer(forGame: gameID, profileID: "1", revision: 0, now: now.addingTimeInterval(seconds))
        }
        XCTAssertNil(answer(0))
        lookups.keep("first", forGame: "g1", profileID: "1", revision: 0, now: now)
        lookups.keep("other", forGame: "g2", profileID: "1", revision: 0, now: now)
        XCTAssertEqual(answer(29.9), "first")
        XCTAssertNil(answer(30))
        XCTAssertNil(answer(-1))
        lookups.forget(gameID: "g1")
        XCTAssertNil(answer(0))
        XCTAssertEqual(answer(0, "g2"), "other")
    }

    func testAnswersAreKeptPerProfile() {
        var lookups = SportsKeptLookups<Int, String>()
        func answer(_ profileID: String) -> String? { lookups.answer(forGame: "g1", profileID: profileID, revision: 0, now: now) }
        lookups.keep("first", forGame: "g1", profileID: "1", revision: 0, now: now)
        XCTAssertNil(answer("2"))
        lookups.keep("second", forGame: "g1", profileID: "2", revision: 0, now: now)
        XCTAssertEqual(answer("1"), "first")
        XCTAssertEqual(answer("2"), "second")
    }

    func testAnAnswerFromBeforeAReloadIsOutOfDate() {
        var lookups = SportsKeptLookups<Int, String>()
        lookups.keep("old", forGame: "g1", profileID: "1", revision: 0, now: now)
        XCTAssertNil(lookups.answer(forGame: "g1", profileID: "1", revision: 1, now: now))
    }

    func testOnlyAGameThatMayPlayNowReloadsTheChannels() {
        func starts(_ game: SportsGame) -> Bool {
            var pauses = SportsReloadPauses()
            return pauses.startsReload(for: game, now: now)
        }
        XCTAssertTrue(starts(game()))
        XCTAssertTrue(starts(game(start: now.addingTimeInterval(SportsGame.playLead), state: .scheduled)))
        XCTAssertFalse(starts(game(start: now.addingTimeInterval(5 * 3600), state: .scheduled)))
        for state in [SportsGameState.finished, .postponed, .cancelled] { XCTAssertFalse(starts(game(state: state))) }
    }

    func testAReloadThatHelpedLeavesOnlyThePauseForAllGames() {
        var pauses = SportsReloadPauses()
        XCTAssertTrue(pauses.startsReload(for: game(), now: now))
        pauses.finishedReload(forGame: "g1", foundSure: true, now: now)
        XCTAssertFalse(pauses.startsReload(for: game(), now: now.addingTimeInterval(119)))
        XCTAssertTrue(pauses.startsReload(for: game(), now: now.addingTimeInterval(120)))
    }

    /// Also when no provider was due for a load: Android's two cases are one here.
    func testAReloadThatDidNotHelpIsNotRepeatedForTheGameFor20Minutes() {
        var pauses = SportsReloadPauses()
        XCTAssertTrue(pauses.startsReload(for: game(), now: now))
        pauses.finishedReload(forGame: "g1", foundSure: false, now: now)
        XCTAssertFalse(pauses.startsReload(for: game(), now: now.addingTimeInterval(20 * 60 - 1)))
        XCTAssertTrue(pauses.startsReload(for: game(id: "g2"), now: now.addingTimeInterval(120)))
        XCTAssertTrue(pauses.startsReload(for: game(), now: now.addingTimeInterval(20 * 60)))
    }

    func testReloadsAreLimitedForAllGamesTogether() {
        var pauses = SportsReloadPauses()
        XCTAssertEqual((1...5).filter { pauses.startsReload(for: game(id: "g\($0)"), now: now) }, [1])
    }
}
