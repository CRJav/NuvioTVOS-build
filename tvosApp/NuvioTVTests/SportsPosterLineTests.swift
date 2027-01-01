import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T10: what a poster of the start page says under its title, and its logo. All teams are made up.
final class SportsPosterLineTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_795_000_000)

    private func game(_ state: SportsGameState) -> SportsGame {
        SportsGame(id: "1", eventID: "1", leagueKey: "football/nfl", title: "Otters at Herons", start: date, state: state)
    }

    private func mark(failed: Bool, read: Bool) -> SportsReadMark {
        SportsReadMark(source: .league("football/nfl"), readAt: read ? date : nil, failed: failed, holdsActiveGames: false)
    }

    private func line(_ marks: [SportsReadMark]) -> SportsPosterLine { SportsPosterLine(SportsPosterNext(marks: marks)) }

    func testAGameAndAnEvent() {
        XCTAssertEqual(SportsPosterLine(SportsPosterNext(next: .game(game(.live)))), .live(game(.live)))
        XCTAssertEqual(SportsPosterLine(SportsPosterNext(next: .game(game(.scheduled)))), .game(game(.scheduled)))
        XCTAssertEqual(
            SportsPosterLine(SportsPosterNext(next: .event(title: "Card", start: date, isTimeKnown: false))),
            .event(title: "Card", start: date, isTimeKnown: false)
        )
    }

    func testNoGamesOnlyAfterAnAnswer() {
        XCTAssertEqual(SportsPosterLine(nil), .empty)
        XCTAssertEqual(line([]), .empty)
        XCTAssertEqual(line([mark(failed: false, read: false)]), .empty, "cancelled")
        XCTAssertEqual(line([mark(failed: true, read: false), mark(failed: true, read: true)]), .empty)
        XCTAssertEqual(line([mark(failed: true, read: false), mark(failed: false, read: true)]), .empty)
        XCTAssertEqual(line([mark(failed: false, read: true), mark(failed: false, read: true)]), .noGames)
    }

    func testLogos() {
        let pictures = SportsPoster.all.compactMap { poster in
            SportsPosterPicture(posterKey: poster.key).map { (key: poster.key, picture: $0) }
        }
        XCTAssertEqual(pictures.map(\.key), ["futbol", "nfl", "cfb", "nba", "mlb", "nhl", "f1"])
        XCTAssertEqual(pictures.filter(\.picture.hasPlate).map(\.key), ["futbol", "f1"])
        XCTAssertEqual(
            SportsPosterPicture(posterKey: "nhl")?.url.absoluteString,
            "https://a.espncdn.com/i/teamlogos/leagues/500/nhl.png"
        )
    }

    /// The poster's "26 LEAGUES" is a fixed text.
    func testTheNumberOfSoccerLeagues() {
        XCTAssertEqual(SportsPoster.poster(forKey: "futbol")?.leagueKeys.count, 26)
    }
}
