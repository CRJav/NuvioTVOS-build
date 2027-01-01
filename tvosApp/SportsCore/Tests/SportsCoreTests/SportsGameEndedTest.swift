import XCTest
import SportsCore

final class SportsGameEndedTest: XCTestCase {
    private func game(
        _ state: SportsGameState, away: String? = "17", home: String? = "24", start: Date = Date(timeIntervalSince1970: 0)
    ) -> SportsGame {
        SportsGame(
            id: "77", eventID: "77", leagueKey: "football/college-football", title: "Colorado Buffaloes at Cincinnati Bearcats",
            start: start, state: state,
            competitors: [
                SportsCompetitor(teamID: "1", name: "Colorado Buffaloes", shortName: "Colorado", isHome: false, score: away),
                SportsCompetitor(teamID: "2", name: "Cincinnati Bearcats", shortName: "Cincinnati", isHome: true, score: home),
            ]
        )
    }

    private let finalScore = "Colorado 17 – Cincinnati 24"

    func testFinishedGameListsNoChannelsAndItsScoreOnlyWhenItMayBeSeen() {
        for (visibility, text) in [(.none, nil), (.only("77"), finalScore), (.all, finalScore)] as [(SportsScoreVisibility, String?)] {
            let content = SportsChooserContent(game: game(.finished), options: ["Channel A", "Channel B"], visibility: visibility)
            XCTAssertTrue(content.hasEnded)
            XCTAssertEqual(content.options, [])
            XCTAssertEqual(content.finalScore, text)
        }
    }

    func testLiveOrUpcomingGameKeepsItsChannels() {
        for state in [.live, .scheduled, .postponed] as [SportsGameState] {
            let content = SportsChooserContent(game: game(state), options: ["a", "b"], visibility: .all)
            XCTAssertFalse(content.hasEnded)
            XCTAssertEqual(content.options, ["a", "b"])
            XCTAssertNil(content.finalScore)
        }
    }

    func testFinalScoreNeedsBothScoresAndPermission() {
        XCTAssertNil(game(.finished).finalScoreText(.none))
        XCTAssertNil(game(.finished).finalScoreText(.only("78")))
        XCTAssertEqual(game(.finished).finalScoreText(.only("77")), finalScore)
        XCTAssertEqual(game(.finished).finalScoreText(.all), finalScore)
        XCTAssertNil(game(.finished, away: nil).finalScoreText(.all))
        XCTAssertNil(game(.finished, home: nil).finalScoreText(.all))
        XCTAssertNil(game(.live).finalScoreText(.all))
    }

    func testFreshReadDecidesAndTheKnownGameStandsWhenItFailed() {
        let live = game(.live), over = game(.finished)
        XCTAssertEqual(live.afterFreshRead(over), over)
        XCTAssertEqual(live.afterFreshRead(nil), live)
        XCTAssertEqual(over.afterFreshRead(nil).state, .finished)
    }

    func testFailedChannelMovesToTheNextSureOneAtMostTwice() {
        let matches = [(1, true), (2, true), (3, false), (4, true), (5, true)].map { key, isSure in
            SportsChannelMatch(key: key, providerID: "alpha", channelName: "\(key)", reasons: [isSure ? .guide : .network], score: 0)
        }
        var retry = SportsAutoRetry<Int>()
        XCTAssertEqual(retry.next(in: matches, after: matches[0], because: .other)?.key, 2)
        XCTAssertEqual(retry.next(in: matches, after: matches[1], because: .other)?.key, 4)
        XCTAssertNil(retry.next(in: matches, after: matches[3], because: .other))
        XCTAssertEqual(SportsAutoRetry<Int>.maxChannels, 3)
        var last = SportsAutoRetry(failedEarlier: [1, 2, 4])
        XCTAssertNil(last.next(in: matches, after: matches[4], because: .other))
    }

    func testOnlyAGameOnNowOrAboutToStartNeedsAFreshStatus() {
        let now = Date(timeIntervalSince1970: 1_793_668_500.123)
        let limit = now.addingTimeInterval(SportsGame.playLead)
        XCTAssertTrue(game(.live).needsFreshStatus(now: now))
        XCTAssertTrue(game(.scheduled, start: limit).needsFreshStatus(now: now))
        XCTAssertFalse(game(.scheduled, start: limit.addingTimeInterval(0.001)).needsFreshStatus(now: now))
        XCTAssertFalse(game(.finished).needsFreshStatus(now: now))
    }
}
