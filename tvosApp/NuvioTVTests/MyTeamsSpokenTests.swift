import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T12: what VoiceOver says of a game in My Teams. Not named `Sports…`: `scripts/sports-app-test` builds every file of that
/// name, and it has no `SportsWords`.
final class MyTeamsSpokenTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_795_291_200)

    private func game(_ state: SportsGameState, detail: String? = nil) -> SportsGame {
        SportsGame(
            id: "1", eventID: "1", leagueKey: "football/nfl", title: "Otters at Herons", start: start, state: state,
            statusDetail: detail,
            competitors: [
                SportsCompetitor(teamID: "3", name: "Rivertown Otters", shortName: "Otters", isHome: false, score: "23", winner: true),
                SportsCompetitor(teamID: "26", name: "Lakeside Herons", shortName: "Herons", isHome: true, score: "17", winner: false),
            ],
            broadcasts: ["ESPN", "ABC"]
        )
    }

    private func spoken(_ game: SportsGame, showsScores: Bool, isFinding: Bool = false) -> String {
        SportsWords.spoken(
            game, form: .list, visibility: SportsScoreVisibility(showsAllScores: showsScores), isFinding: isFinding, now: start
        )
    }

    private var time: String { SportsWords.start(of: game(.scheduled), now: start) }

    func testAFinishedGameGivesNothingAwayWithScoresHidden() {
        XCTAssertEqual(
            spoken(game(.finished, detail: "Final/OT"), showsScores: false),
            "Rivertown Otters at Lakeside Herons, Ended, \(time), NFL, ESPN · ABC"
        )
    }

    func testAFinishedGameWithScores() {
        XCTAssertEqual(
            spoken(game(.finished, detail: "Final/OT"), showsScores: true),
            "Rivertown Otters at Lakeside Herons, 23 – 17, Final/OT, \(time), NFL, ESPN · ABC"
        )
    }

    func testAScheduledGameSaysItsStartOnce() {
        XCTAssertEqual(
            spoken(game(.scheduled), showsScores: true, isFinding: true),
            "Rivertown Otters at Lakeside Herons, \(time), NFL, ESPN · ABC, \(SportsWords.findingChannel)"
        )
    }
}
