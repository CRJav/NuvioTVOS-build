import XCTest
// Not @testable: these tests see what the app sees.
import SportsCore

final class SportsScoreVisibilityTests: XCTestCase {
    func testNothingIsShownForAnySampleWithScoresOff() throws {
        let games = try SportsSamples.allGames()
        XCTAssertEqual(games.count, 21)
        XCTAssertEqual(Set(games.map(\.state)), [.scheduled, .live, .finished])
        for game in games {
            XCTAssertFalse(SportsScoreVisibility.none.showsScore(of: game), game.title)
            XCTAssertNil(game.result(.none), game.title)
            XCTAssertNil(game.finalScoreText(.none), game.title)
            XCTAssertNil(SportsChooserContent(game: game, options: ["a"], visibility: .none).finalScore, game.title)
            let expected: SportsGameStatus = switch game.state {
            case .live: .live
            case .finished: .ended
            default: .startTime(confirmed: game.isTimeConfirmed)
            }
            XCTAssertEqual(game.status(.none), expected, game.title)
        }
    }

    func testWhoDecidesPerState() {
        for state in SportsGameState.allCases {
            let game = SportsGame(
                id: "1", eventID: "2", leagueKey: "football/nfl", title: "A at B", start: Date(timeIntervalSince1970: 0), state: state
            )
            XCTAssertEqual(SportsScoreVisibility.all.showsScore(of: game), state == .live || state == .finished)
            XCTAssertEqual(SportsScoreVisibility.only("1").showsScore(of: game), state == .finished)
            // The event id names no game: a race weekend shares one.
            XCTAssertFalse(SportsScoreVisibility.only("2").showsScore(of: game))
        }
    }
}
