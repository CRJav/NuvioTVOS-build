import XCTest
@testable import NuvioTV

/// 2.6 T9: the glass player's side of a channel Sports opened for a game: what the session keeps over a channel change, where
/// Back goes, which copies are left out, and when a give-up asks the game.
@MainActor
final class LiveTVGlassGameSessionTests: XCTestCase {
    private final class Game: SportsPlayerQuestion {
        var closedProviderIDs: Set<String> = []
        func next(afterFailureAt providerID: String, isInUse: Bool) async -> SportsPlayerStep { .giveUp }
    }

    private let session = LiveTVGlassPlayerSession()
    private let game = Game()

    private func context(_ id: String) -> LiveTVGlassPlayerContext {
        LiveTVGlassPlayerContext(
            channelID: id, channelName: id, logoURL: nil, providerID: UUID(), providerName: "Provider",
            channel: nil, programmes: [], channelList: []
        )
    }

    /// As Sports opens a channel.
    private func openFromSports() -> LiveTVGlassPlayerContext {
        let opened = context("one")
        session.begin(opened)
        session.setGame(game)
        session.setSourceCandidates { [] }
        session.setChannelLockCheck { _ in false }
        return opened
    }

    // MARK: - Session

    func testSetGameMarksTheOpenAsFromSports() {
        let opened = openFromSports()
        XCTAssertTrue(session.game === game)
        XCTAssertTrue(session.isFromSports)
        XCTAssertEqual(session.current, opened)
    }

    func testAnotherOpenerDropsTheGame() {
        _ = openFromSports()
        session.begin(context("two"))
        XCTAssertNil(session.game)
        XCTAssertFalse(session.isFromSports)
        XCTAssertNotNil(session.sourceCandidates)
        XCTAssertNotNil(session.channelLockCheck)
    }

    func testFullScreenOutOfAMultiviewFromSportsReturnsThereWithoutTheGame() {
        let opened = openFromSports()
        session.end(token: opened.token)
        session.begin(context("tile"), isFromSports: true)
        XCTAssertNil(session.game)
        XCTAssertTrue(session.isFromSports)
        XCTAssertEqual(returnTab(.sports, sports: session.isFromSports), .sports)
        session.begin(context("guide"))
        XCTAssertFalse(session.isFromSports)
    }

    func testTheViewersChangeEndsTheGameButStaysFromSports() {
        _ = openFromSports()
        let picked = context("two")
        session.moveOn(to: picked)
        XCTAssertEqual(session.current, picked)
        XCTAssertNil(session.game)
        XCTAssertTrue(session.isFromSports)
        XCTAssertNotNil(session.sourceCandidates)
    }

    func testThePlayersOwnChangeKeepsTheGame() {
        _ = openFromSports()
        session.moveOn(to: context("two"), keepsGame: true)
        XCTAssertTrue(session.game === game)
        XCTAssertTrue(session.isFromSports)
    }

    func testAChangeInAPlayerNotFromSportsStaysSo() {
        session.begin(context("one"))
        session.moveOn(to: context("two"), keepsGame: true)
        XCTAssertNil(session.game)
        XCTAssertFalse(session.isFromSports)
    }

    func testOnlyTheMatchingEndDropsTheGame() {
        let opened = openFromSports()
        session.end(token: UUID())
        XCTAssertTrue(session.game === game)
        XCTAssertTrue(session.isFromSports)
        session.end(token: opened.token)
        XCTAssertNil(session.current)
        XCTAssertNil(session.game)
        XCTAssertFalse(session.isFromSports)
    }

    func testClearDropsTheGame() {
        _ = openFromSports()
        session.clear()
        XCTAssertNil(session.current)
        XCTAssertNil(session.game)
        XCTAssertFalse(session.isFromSports)
    }

    // MARK: - The tab Back shows

    private func returnTab(
        _ selected: TVTab, on: Bool = true, sports: Bool = false, startLast: TVTab? = nil, liveTV: Bool = true
    ) -> TVTab {
        LiveTVPlayerReturnTab.tab(
            selected: selected, liveTVGlassOn: on, isFromSports: sports, startLastTab: startLast, liveTVEnabled: liveTV
        )
    }

    func testBackFromAGamesChannelReturnsToSports() {
        XCTAssertEqual(returnTab(.sports, sports: true), .sports)
        XCTAssertEqual(returnTab(.sports, sports: true, startLast: .search), .sports)
    }

    func testSportsNeedsTheSwitchTheTabAndTheSession() {
        XCTAssertEqual(returnTab(.sports), .liveTV)
        XCTAssertEqual(returnTab(.sports, on: false, sports: true), .liveTV)
        XCTAssertEqual(returnTab(.liveTV, sports: true), .liveTV)
    }

    func testTheOtherWaysBackAreUnchanged() {
        XCTAssertEqual(returnTab(.liveTV, startLast: .search), .search)
        XCTAssertEqual(returnTab(.home, startLast: .search), .search)
        XCTAssertEqual(returnTab(.home), .home)
        XCTAssertEqual(returnTab(.liveTV), .liveTV)
        XCTAssertEqual(returnTab(.search), .liveTV)
        XCTAssertEqual(returnTab(.search, liveTV: false), .home)
        XCTAssertEqual(returnTab(.home, on: false), .liveTV)
        XCTAssertEqual(returnTab(.liveTV, on: false, startLast: .search), .liveTV)
        XCTAssertEqual(returnTab(.liveTV, on: false, liveTV: false), .home)
    }

    // MARK: - Stops only Sports waits for

    func testAStopForSportsLeavesTheGuidesClock() {
        typealias Settle = LiveTVGlassStreamSettle
        let before = (Settle.lastStopUptime, Settle.lastOwnStopUptime, Settle.lastHeldStopUptime)
        defer { (Settle.lastStopUptime, Settle.lastOwnStopUptime, Settle.lastHeldStopUptime) = before }
        (Settle.lastStopUptime, Settle.lastOwnStopUptime, Settle.lastHeldStopUptime) = (1, 2, 3)
        let stops = SportsStreamStops(now: { 50 })
        stops.note()
        XCTAssertEqual(stops.lastStop, 50)
        XCTAssertEqual(Settle.lastStopUptime, 1)
        XCTAssertEqual(Settle.lastOwnStopUptime, 2)
        XCTAssertEqual(Settle.lastHeldStopUptime, 3)
    }

    // MARK: - Giving up

    func testOnlyAGameIsAskedAndOncePerLoad() {
        XCTAssertEqual(LiveTVGlassGiveUpStep.of(hasGame: false, askedLoad: nil, load: 4), .showError)
        XCTAssertEqual(LiveTVGlassGiveUpStep.of(hasGame: false, askedLoad: 4, load: 4), .showError)
        XCTAssertEqual(LiveTVGlassGiveUpStep.of(hasGame: true, askedLoad: nil, load: 4), .askGame)
        XCTAssertEqual(LiveTVGlassGiveUpStep.of(hasGame: true, askedLoad: 4, load: 4), .wait)
        XCTAssertEqual(LiveTVGlassGiveUpStep.of(hasGame: true, askedLoad: 3, load: 4), .askGame)
    }

    func testCopiesOfAClosedProviderAreLeftOut() {
        let first = UUID(), second = UUID(), third = UUID()
        func channel(_ id: String, _ source: UUID, backups: [IPTVChannelBackup] = []) -> IPTVBaseChannel {
            IPTVBaseChannel(
                id: id, sourceID: source, sourceName: "Provider", rawChannelID: id, name: id, logoURL: nil, group: "",
                category: "", guideID: nil, brandColorIndex: 0, logoText: id, streamURL: nil, backups: backups
            )
        }
        let copy = IPTVChannelBackup(
            id: "b", sourceID: second, sourceName: "Provider", rawChannelID: "b", name: "b", streamURL: nil, guideID: nil,
            logoURL: nil
        )
        let current = channel("a", first, backups: [copy])
        let pool = LiveTVGlassBackupPool(
            current: current, channels: [current, channel("c", second), channel("d", third)]
        ) { $0.id == "d" }

        XCTAssertEqual(pool.excludedKeys(closedProviderIDs: []), pool.excluded)
        XCTAssertEqual(pool.excludedKeys(closedProviderIDs: [second.uuidString]), [
            LiveTVGlassBackupKey(providerID: second.uuidString, streamID: "b"),
            LiveTVGlassBackupKey(providerID: second.uuidString, streamID: "c"),
            LiveTVGlassBackupKey(providerID: third.uuidString, streamID: "d")
        ])
    }

    // MARK: - The ended screen

    func testEndedScreenNamesTheScoreOnlyWhenThereIsOne() {
        let scored = LiveTVGlassErrorScreenState.gameEnded(finalScore: "3-1")
        XCTAssertEqual(scored.diagnostic.title, L10n.string("sports_player_game_ended_title", fallback: "Game ended"))
        XCTAssertTrue(scored.diagnostic.message.contains("3-1"))
        XCTAssertFalse(scored.diagnostic.message.contains("%"))
        XCTAssertEqual(scored.diagnostic.badgeText, "GAME ENDED", "not that the stream stopped")

        let plain = LiveTVGlassErrorScreenState.gameEnded(finalScore: nil)
        XCTAssertEqual(plain.diagnostic.title, scored.diagnostic.title)
        XCTAssertEqual(
            plain.diagnostic.message,
            L10n.string("sports_player_game_ended_no_score", fallback: "This game has ended")
        )
        XCTAssertTrue(LiveTVGlassErrorScreenPolicy.stopsPlayer(plain.screen))
        XCTAssertTrue(LiveTVGlassErrorScreenPolicy.retryShown(plain.screen))
    }
}
