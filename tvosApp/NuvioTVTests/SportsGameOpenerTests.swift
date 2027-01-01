import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T9: pressing a game. Feeds, clock, channels and the app's side are stand-ins; held calls are released by the tests.
@MainActor
final class SportsGameOpenerTests: XCTestCase {
    /// One screen model with all around it.
    @MainActor private struct Stage {
        let feed = SportsFeedFake()
        let lineup = LineupFake()
        let memory = SportsSessionMemory()
        let host = SportsPlaybackHostFake()
        let model: SportsScreenModel

        init(profileID: String) {
            let feed = feed, lineup = lineup
            model = SportsScreenModel(
                data: SportsData(
                    profileID: profileID, reader: feed.makeReader(), memory: memory, now: { feed.now },
                    sleep: { try await feed.sleep($0) }, zone: { TimeZone(identifier: "America/New_York")! }
                ),
                channels: SportsChannels(
                    profileID: profileID, now: { feed.now }, sleep: { try await feed.sleep($0) }, makeLineup: { lineup }
                ),
                memory: memory, now: { feed.now }
            )
            model.opener.host = host
        }
    }

    private var profile: FilmTestProfile!
    private let alpha = LineupFake.source("Alpha"), beta = LineupFake.source("Beta")
    private let card = SportsFocusKey.item("1")
    private let nflPath = "football/nfl/scoreboard?dates=20261121"
    /// Two sure channels, the first one of Alpha, and one that is not sure.
    private let first = "NFL 01: Dallas Cowboys at Houston Texans", second = "NFL 02: Dallas Cowboys at Houston Texans"
    private let unsure = "ESPN"

    override func setUp() async throws { profile = FilmTestProfile() }
    override func tearDown() async throws { profile.remove() }

    /// A shown tab on My Teams without teams, which reads nothing by itself.
    private func makeStage(_ page: SportsPage = .myTeams) -> Stage {
        let stage = Stage(profileID: profile.id)
        setChannels(stage)
        stage.model.open(page)
        stage.model.setShown(true)
        _ = stage.model.takeFocusRequest()
        return stage
    }

    private func setChannels(_ stage: Stage) {
        stage.lineup.set([(alpha, [.init(first), .init(unsure)]), (beta, [.init(second)])], grouped: false)
    }

    private func game(_ id: String = "1", _ state: SportsGameState = .live, in seconds: TimeInterval = -3600) -> SportsGame {
        SportsGame(
            id: id, eventID: id, leagueKey: "football/nfl", title: "Dallas Cowboys at Houston Texans",
            start: SportsFeedFake().now + seconds, state: state,
            competitors: [
                SportsCompetitor(teamID: "6", name: "Dallas Cowboys", shortName: "Cowboys", isHome: false, location: "Dallas"),
                SportsCompetitor(teamID: "34", name: "Houston Texans", shortName: "Texans", isHome: true, location: "Houston"),
            ],
            broadcasts: ["ESPN"]
        )
    }

    private func key(_ source: IPTVSource, _ name: String) -> String {
        IPTVFavoritesStore.key(sourceID: source.id, channelID: LineupFake.id(source, name))
    }

    private func finished(_ stage: Stage, line: UInt = #line) async {
        await waitUntil("finished", line: line) { !stage.model.opener.isRunning }
    }

    private func press(_ game: SportsGame, _ stage: Stage, line: UInt = #line) async {
        stage.model.opener.press(game, key: card)
        await finished(stage, line: line)
    }

    private func chooser(_ stage: Stage, line: UInt = #line) throws -> SportsChooser {
        guard case .channels(let chooser) = stage.model.window else {
            XCTFail("no chooser", line: line)
            throw XCTSkip("no chooser")
        }
        return chooser
    }

    /// The calls of one channel that opens.
    private func calls(_ name: String) -> [String] {
        ["end \(name)", "resolve \(name)", "pip \(name.filter { $0.isLetter || $0.isNumber })", "wait", "open \(name)"]
    }

    // MARK: Press and hold

    func testAPressOpensTheBestChannelInOrder() async {
        let stage = makeStage()
        stage.model.opener.press(game(), key: card)
        XCTAssertEqual(stage.model.opener.findingGameID, "1")
        XCTAssertTrue(stage.model.canGoBack)
        await finished(stage)
        XCTAssertEqual(stage.host.calls, calls(first))
        XCTAssertNotNil(stage.host.game)
        XCTAssertNil(stage.model.window)
        XCTAssertFalse(stage.model.opener.hasPlaybackError)
        // The fresh read failed, which changes nothing.
        XCTAssertEqual(stage.feed.asked, [nflPath])
        stage.model.setShown(false)
    }

    func testAHeldPressShowsTheChannels() async throws {
        let stage = makeStage()
        stage.model.opener.hold(game(), key: card)
        await finished(stage)
        let chooser = try chooser(stage)
        XCTAssertEqual(chooser.options.map(\.channel.name), [first, second, unsure])
        XCTAssertEqual(chooser.openerKey, card)
        XCTAssertTrue(chooser.isComplete)
        XCTAssertEqual(stage.host.calls, [])
        XCTAssertTrue(stage.model.back())
        XCTAssertNil(stage.model.window)
        XCTAssertEqual(stage.model.takeFocusRequest(), card)
        stage.model.setShown(false)
    }

    func testTheSettingAsksBetweenSureChannels() async throws {
        let stage = makeStage()
        try XCTUnwrap(SportsSettingsStore(profileID: profile.id)).setChoosesChannelOnClick(true)
        await press(game(), stage)
        XCTAssertEqual(try chooser(stage).options.count, 3)
        stage.model.setShown(false)
    }

    func testALookupThatIsNotCompleteSaysSo() async throws {
        let stage = makeStage()
        stage.lineup.isFirstLoadRunning = true
        stage.model.opener.hold(game(), key: card)
        await finished(stage)
        XCTAssertFalse(try chooser(stage).isComplete)
        stage.model.setShown(false)
    }

    // MARK: The fresh read

    func testOnlyAGameThatMayPlayIsReadAgain() async throws {
        let stage = makeStage()
        await press(game("1", .scheduled, in: 7200), stage)
        XCTAssertEqual(try chooser(stage).options.count, 3, "asked, as the channels show something else now")
        XCTAssertEqual(stage.feed.asked, [])
        stage.model.closeWindow()

        stage.feed[nflPath] = SportsFeedText.games(SportsFeedText.game("1", .live, "2026-11-21T19:00Z"))
        stage.model.opener.hold(game(), key: card)
        await finished(stage)
        XCTAssertEqual(try chooser(stage).game.title, "Game 1", "the fresh one")
        XCTAssertEqual(stage.feed.asked, [nflPath])
        stage.model.setShown(false)
    }

    func testAFreshReadIsGivenUpAfterThreeSeconds() async {
        let stage = makeStage()
        stage.feed.holdsRequests = true
        stage.model.opener.press(game(), key: card)
        await waitUntil("the limit") { stage.feed.held.contains("wait 3") && stage.feed.held.contains(self.nflPath) }
        XCTAssertEqual(stage.host.calls, [])
        stage.feed.release("wait 3")
        await finished(stage)
        XCTAssertEqual(stage.host.opened, ["open \(first)"])
        stage.model.setShown(false)
    }

    func testAGameThatEndedMeanwhileOpensNothingAndReadsThePageAgain() async {
        for isHeld in [false, true] {
            let stage = makeStage(.sport(posterKey: "nfl"))
            await waitUntil("the page") { !stage.model.data.isLoading }
            stage.feed.takeAsked()
            stage.feed[nflPath] = SportsFeedText.games(SportsFeedText.game("1", .finished, "2026-11-21T19:00Z"))
            if isHeld { stage.model.opener.hold(game(), key: card) } else { stage.model.opener.press(game(), key: card) }
            await finished(stage)
            guard case .ended(let ended, let openerKey) = stage.model.window else { return XCTFail("no window") }
            XCTAssertEqual(ended.state, .finished)
            XCTAssertEqual(openerKey, card)
            XCTAssertEqual(stage.model.channels.searchCount, 0)
            XCTAssertEqual(stage.host.calls, [])
            await waitUntil("the page again") { stage.feed.asked.count > 1 && !stage.model.data.isLoading }
            stage.model.setShown(false)
            XCTAssertNil(stage.model.window, "the page was left")
        }
    }

    func testAGameKnownToBeOverReadsNothing() async {
        let stage = makeStage()
        await press(game("1", .finished), stage)
        guard case .ended = stage.model.window else { return XCTFail("no window") }
        XCTAssertEqual(stage.feed.asked, [])
        XCTAssertEqual(stage.model.channels.searchCount, 0)
        stage.model.setShown(false)
    }

    // MARK: Channels that fail

    func testAChannelThatDoesNotResolveIsMarked() async throws {
        for answer in [SportsPlaybackHostFake.Answer.empty, .failure] {
            let stage = makeStage()
            stage.host.answers[first] = answer
            await press(game(), stage)
            XCTAssertEqual(stage.host.calls, ["end \(first)", "resolve \(first)"])
            XCTAssertTrue(stage.model.opener.hasPlaybackError)
            XCTAssertEqual(
                stage.memory.failedChannels(gameID: "1", profileID: profile.id, now: stage.feed.now), [key(alpha, first)]
            )
            XCTAssertEqual(stage.model.channels.searchCount, 1)
            // The next press searches again, clears the error and takes the other one.
            stage.model.opener.press(game(), key: card)
            XCTAssertFalse(stage.model.opener.hasPlaybackError)
            await finished(stage)
            XCTAssertEqual(stage.host.opened, ["open \(second)"])
            XCTAssertEqual(stage.model.channels.searchCount, 2)
            stage.model.setShown(false)
        }
    }

    func testTheErrorGoesWithThePageAndTheTab() async {
        let stage = makeStage()
        stage.host.answers = [first: .empty, second: .empty]
        await press(game(), stage)
        XCTAssertTrue(stage.model.opener.hasPlaybackError)
        stage.model.open(.start)
        XCTAssertFalse(stage.model.opener.hasPlaybackError)
        await press(game(), stage)
        XCTAssertTrue(stage.model.opener.hasPlaybackError)
        stage.model.setShown(false)
        XCTAssertFalse(stage.model.opener.hasPlaybackError)
    }

    func testAFailedChannelIsAskedAboutForHalfAnHourUnlessChosen() async throws {
        let stage = makeStage()
        stage.lineup.set([(alpha, [.init(first), .init(unsure)])], grouped: false)
        stage.memory.markFailed(key(alpha, first), gameID: "1", profileID: profile.id, now: stage.feed.now)
        await press(game(), stage)
        let asked = try chooser(stage)
        XCTAssertEqual(asked.options.map(\.channel.name), [first, unsure])

        // Picked by hand it is forgiven, and played by the next press.
        stage.feed.takeAsked()
        stage.model.opener.choose(asked.options[0], in: asked)
        XCTAssertNil(stage.model.window)
        XCTAssertEqual(stage.model.takeFocusRequest(), card)
        await finished(stage)
        XCTAssertEqual(stage.host.calls, calls(first))
        XCTAssertEqual(stage.feed.asked, [], "no second read of the game")
        await press(game(), stage)
        XCTAssertEqual(stage.host.opened.count, 2)

        // Half an hour later it is tried again without that.
        stage.memory.markFailed(key(alpha, first), gameID: "1", profileID: profile.id, now: stage.feed.now)
        stage.feed.now += 1801
        await press(game(), stage)
        XCTAssertEqual(stage.host.opened.count, 3)
        stage.model.setShown(false)
    }

    func testTheChosenChannelPlaysThoughItIsNotSure() async throws {
        let stage = makeStage()
        try XCTUnwrap(SportsSettingsStore(profileID: profile.id)).setChoosesChannelOnClick(true)
        stage.memory.chooseChannel(key(alpha, unsure), gameID: "1", profileID: profile.id)
        await press(game(), stage)
        XCTAssertEqual(stage.host.opened, ["open \(unsure)"])
        stage.model.setShown(false)
    }

    // MARK: One operation

    func testTheSameGameAgainChangesNothingAndAnotherTakesOver() async {
        let stage = makeStage()
        stage.host.held = ["resolve"]
        stage.model.opener.press(game(), key: card)
        await waitUntil("resolving") { stage.host.isHolding }
        stage.model.opener.press(game(), key: card)
        stage.model.opener.hold(game(), key: card)
        await settle()
        XCTAssertEqual(stage.host.calls.count, 2)

        stage.model.opener.press(game("2"), key: .item("2"))
        XCTAssertEqual(stage.model.opener.findingGameID, "2")
        await waitUntil("resolving the second") { stage.host.calls.count == 4 }
        stage.host.release()
        await finished(stage)
        XCTAssertEqual(stage.host.opened.count, 1)
        XCTAssertNil(stage.model.window)
        stage.model.setShown(false)
    }

    func testAPickTakesOverTheRunningOperation() async throws {
        let stage = makeStage()
        stage.model.opener.hold(game(), key: card)
        await finished(stage)
        let list = try chooser(stage)
        stage.host.held = ["resolve"]
        stage.model.opener.press(game("2"), key: .item("2"))
        await waitUntil("resolving") { stage.host.isHolding }
        stage.model.opener.choose(list.options[1], in: list)
        XCTAssertEqual(stage.model.opener.findingGameID, "1")
        await waitUntil("resolving the pick") { stage.host.calls.contains("resolve \(self.second)") }
        stage.host.release()
        await finished(stage)
        XCTAssertEqual(stage.host.opened, ["open \(second)"])
        stage.model.setShown(false)
    }

    func testNothingOpensWithoutAHostOrPermission() async {
        let stage = makeStage()
        stage.host.mayOpen = false
        stage.model.opener.press(game(), key: card)
        XCTAssertFalse(stage.model.opener.isRunning)
        stage.host.mayOpen = true
        stage.model.opener.host = nil
        stage.model.opener.press(game(), key: card)
        XCTAssertFalse(stage.model.opener.isRunning)
        stage.model.setShown(false)
    }

    // MARK: Interruptions

    private enum Moment: CaseIterable { case freshRead, lookup, resolve, wait }

    /// Presses the game and comes back while it waits at `moment`.
    private func pressUntil(_ moment: Moment, _ stage: Stage) async {
        switch moment {
        case .freshRead: stage.feed.holdsRequests = true
        case .lookup:
            stage.lineup.set([])
            stage.lineup.isFirstLoadRunning = true
        case .resolve: stage.host.held = ["resolve"]
        case .wait: stage.host.held = ["wait"]
        }
        stage.model.opener.press(game(), key: card)
        await waitUntil("\(moment)") {
            switch moment {
            case .freshRead: return stage.feed.held.contains(self.nflPath)
            case .lookup: return stage.feed.held.contains("wait 1")
            case .resolve, .wait: return stage.host.isHolding
            }
        }
    }

    private func letGoOn(_ stage: Stage) {
        stage.feed.holdsRequests = false
        stage.feed.release()
        setChannels(stage)
        stage.lineup.isFirstLoadRunning = false
        stage.feed.release("wait 1")
        stage.host.release()
    }

    func testAnInterruptedPressOpensNothingLate() async {
        let interruptions: [(String, @MainActor (Stage) -> Void)] = [
            ("stop", { $0.model.opener.stop() }),
            ("Back", { XCTAssertTrue($0.model.back()) }),
            ("another tab", { $0.model.setShown(false) }),
            ("a player", { $0.model.setCovered(true) }),
            ("background", { $0.model.setInFront(false) }),
            ("another page", { $0.model.open(.start) }),
            ("the settings", { $0.model.show(.settings) }),
            ("another profile", { stage in
                let models = SportsModels()
                _ = models.model(for: "a") { stage.model }
                models.keepOnly("b")
            }),
            ("not allowed", { $0.host.mayOpen = false }),
        ]
        for moment in Moment.allCases {
            for (what, interrupt) in interruptions {
                let stage = makeStage()
                let name = "\(what) during \(moment)"
                await pressUntil(moment, stage)
                // What comes late is a failure for half of them: that must not show either.
                if what == "stop" || what == "not allowed" { stage.host.answers[first] = SportsPlaybackHostFake.Answer.empty }
                interrupt(stage)
                if what != "not allowed" { XCTAssertFalse(stage.model.opener.isRunning, name) }
                if what == "Back" { XCTAssertEqual(stage.model.page, .myTeams, name) }
                let before = stage.host.calls
                letGoOn(stage)
                await finished(stage)
                await settle()
                XCTAssertEqual(stage.host.calls, before, name)
                XCTAssertEqual(stage.model.window, what == "the settings" ? .settings : nil, name)
                XCTAssertFalse(stage.model.opener.hasPlaybackError, name)
                XCTAssertEqual(stage.memory.failedChannels(gameID: "1", profileID: profile.id, now: stage.feed.now), [], name)
                stage.model.setShown(false)
            }
        }
    }
}
