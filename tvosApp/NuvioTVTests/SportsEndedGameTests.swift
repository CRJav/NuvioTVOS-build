import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T13: what the window of a finished game looks for, when it stops, and how what it finds is opened. All around it is a
/// stand-in; held calls are released by the tests.
@MainActor
final class SportsEndedGameTests: XCTestCase {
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
                recorder: SportsRecorderFake(), memory: memory, now: { feed.now }
            )
            model.opener.host = host
        }
    }

    private var profile: FilmTestProfile!
    /// The stand-in's archive has a day per letter.
    private let alpha = LineupFake.source("Alpha"), beta = LineupFake.source("Beta")
    private let card = SportsFocusKey.item("1")
    private let first = "NFL 01: Dallas Cowboys at Houston Texans", second = "NFL 02: Dallas Cowboys at Houston Texans"
    /// On the network of the game.
    private let network = "ESPN"
    private let replay = SportsReplay(sourceID: UUID(), streamID: "9", containerExtension: "mkv")
    private let words = "Cowboys at Texans · Sat, Nov 21"

    override func setUp() async throws { profile = FilmTestProfile() }
    override func tearDown() async throws { profile.remove() }

    private func makeStage() -> Stage {
        let stage = Stage(profileID: profile.id)
        stage.lineup.set([(alpha, [.init(first), .init(network)]), (beta, [.init(second)])], grouped: false)
        stage.model.open(.myTeams)
        stage.model.setShown(true)
        _ = stage.model.takeFocusRequest()
        return stage
    }

    private func game(hoursAgo: Double = 5, broadcasts: [String] = ["ESPN"], scores: [String?] = ["17", "24"]) -> SportsGame {
        SportsGame(
            id: "1", eventID: "1", leagueKey: "football/nfl", title: "Dallas Cowboys at Houston Texans",
            start: SportsFeedFake().now - hoursAgo * 3600, state: .finished,
            competitors: [
                SportsCompetitor(
                    teamID: "6", name: "Dallas Cowboys", shortName: "Cowboys", isHome: false, score: scores[0], location: "Dallas"
                ),
                SportsCompetitor(
                    teamID: "34", name: "Houston Texans", shortName: "Texans", isHome: true, score: scores[1], location: "Houston"
                ),
            ],
            broadcasts: broadcasts
        )
    }

    /// Of a game that began five hours ago, from a quarter of an hour before it.
    private func recording(
        _ id: Int64 = 1, channel: Int64 = 7, from: Double = 5.25, to: Double = 1, _ status: SportsRecording.Status = .completed
    ) -> SportsRecording {
        let now = SportsFeedFake().now
        return SportsRecording(
            id: id, channelID: channel, start: now - from * 3600, end: now - to * 3600, status: status, path: "/recordings/\(id)"
        )
    }

    private func addRecording(_ stage: Stage) {
        stage.host.recordableProviderIDs = [alpha.id.uuidString]
        stage.host.numbers = [first: 7]
        stage.host.recordings = [recording()]
    }

    /// Presses the game and returns its window, which looks by now.
    private func open(_ game: SportsGame, _ stage: Stage, line: UInt = #line) async throws -> SportsEndedGame {
        stage.model.opener.press(game, key: card)
        await waitUntil("the window", line: line) { !stage.model.opener.isRunning }
        guard case .ended(let ended, _) = stage.model.window else {
            XCTFail("no window", line: line)
            throw XCTSkip("no window")
        }
        return ended
    }

    private func looked(_ ended: SportsEndedGame, line: UInt = #line) async {
        await waitUntil("looked", line: line) { !ended.isLooking }
    }

    // MARK: What is found

    func testEveryMixIsFoundInTheOrderOfTheRows() async throws {
        for mix in 0..<8 {
            let (hasRecording, hasReplay, hasArchive) = (mix & 1 != 0, mix & 2 != 0, mix & 4 != 0)
            let stage = makeStage()
            if hasRecording { addRecording(stage) }
            if hasReplay { stage.host.replay = replay }
            let ended = try await open(game(broadcasts: hasArchive ? ["ESPN"] : []), stage)
            await looked(ended)
            var expected: [SportsEndedRow] = []
            if hasRecording { expected.append(.recording) }
            if hasReplay { expected.append(.replay) }
            if hasArchive { expected.append(.playFromStart) }
            XCTAssertEqual(ended.choices.map(\.row), expected)
            XCTAssertEqual(stage.model.channels.searchCount, 1, "one lookup for both")
            XCTAssertEqual(stage.host.calls, [], "nothing live is opened")
            stage.model.setShown(false)
        }
    }

    func testEachIsShownWhenItIsThereInAnyOrder() async throws {
        for replayFirst in [true, false] {
            let stage = makeStage()
            addRecording(stage)
            stage.host.replay = replay
            stage.host.held = ["replay", "recordings"]
            let ended = try await open(game(), stage)
            await waitUntil("both asked") { stage.host.isHolding("replay") && stage.host.isHolding("recordings") }
            XCTAssertEqual(ended.choices.map(\.row), [.playFromStart], "waits for neither")
            XCTAssertTrue(ended.isLooking)

            stage.host.release(replayFirst ? "replay" : "recordings")
            await waitUntil("the next") { ended.choices.count == 2 }
            XCTAssertEqual(ended.choices.map(\.row), [replayFirst ? .replay : .recording, .playFromStart])
            XCTAssertTrue(ended.isLooking)
            stage.host.release()
            await looked(ended)
            XCTAssertEqual(ended.choices.map(\.row), [.recording, .replay, .playFromStart])
            stage.model.setShown(false)
        }
    }

    func testALookupThatIsNotCompleteEndsToo() async throws {
        let stage = makeStage()
        stage.lineup.set([])
        stage.lineup.isFirstLoadRunning = true
        let ended = try await open(game(), stage)
        await waitUntil("waiting for the load") { stage.feed.held.contains("wait 1") }
        profile.setSwitch(false)
        stage.model.channels.checkPermission()
        stage.feed.release("wait 1")
        await looked(ended)
        XCTAssertEqual(ended.choices, [])
        XCTAssertEqual(stage.host.questions, ["replay"])
        stage.model.setShown(false)
    }

    // MARK: The recording

    func testWithoutARecordableChannelTheListIsNotAsked() async throws {
        let stage = makeStage()
        addRecording(stage)
        stage.host.recordableProviderIDs = [UUID().uuidString]
        let ended = try await open(game(), stage)
        await looked(ended)
        XCTAssertNil(ended.recording)
        XCTAssertEqual(stage.host.questions.sorted(), ["providers", "replay"])
        stage.model.setShown(false)
    }

    func testTheRecordingOfTheBestChannelIsTakenAndTheListReadOnce() async throws {
        let stage = makeStage()
        stage.host.recordableProviderIDs = [alpha.id.uuidString, beta.id.uuidString]
        // The first has no number; that the third has its recording earlier in the list changes nothing.
        stage.host.numbers = [second: 8, network: 9]
        stage.host.recordings = [recording(3, channel: 9), recording(2, channel: 8)]
        let ended = try await open(game(), stage)
        await looked(ended)
        XCTAssertEqual(ended.recording?.id, 2)
        XCTAssertEqual(
            stage.host.questions.filter { $0 != "replay" }, ["providers", "recordings", "number \(first)", "number \(second)"]
        )
        stage.model.setShown(false)
    }

    func testOnlyARecordingOfThatChannelThatHoldsTheStartCounts() async throws {
        let cases: [(String, SportsRecording, Bool)] = [
            ("completed", recording(), true),
            ("still running", recording(to: -1, .recording), true),
            ("from the very start", recording(from: 5), true),
            ("until the very start", recording(to: 5), true),
            ("begun too late", recording(from: 4.9), false),
            ("over before", recording(from: 9, to: 5.1), false),
            ("scheduled or broken", recording(1, .other), false),
            ("another channel", recording(channel: 8), false),
        ]
        for (name, recording, counts) in cases {
            let stage = makeStage()
            addRecording(stage)
            stage.host.recordings = [recording]
            let ended = try await open(game(), stage)
            await looked(ended)
            XCTAssertEqual(ended.recording, counts ? recording : nil, name)
            stage.model.setShown(false)
        }
    }

    // MARK: Play from start

    func testPlayFromStartNeedsANetworkAndAnArchiveThatReachesBack() async throws {
        let stage = makeStage()
        func find(_ game: SportsGame) async -> SportsPlayFromStart? {
            let options = await stage.model.channels.lookup(game).options
            return SportsPlayFromStart(game: game, options: options, now: stage.feed.now)
        }
        let long = game(hoursAgo: 5)
        let found = await find(long)
        XCTAssertEqual(found?.start, long.start)
        XCTAssertEqual(found?.end, long.start + 4 * 3600)
        XCTAssertNotNil(found?.channel.catchupInfo)
        let short = await find(game(hoursAgo: 3))
        XCTAssertEqual(short?.end, stage.feed.now, "not past now")
        let noBroadcast = await find(game(broadcasts: []))
        XCTAssertNil(noBroadcast)
        let tooOld = await find(game(hoursAgo: 5 * 24 + 1))
        XCTAssertNil(tooOld)
        let notBegun = await find(game(hoursAgo: -1))
        XCTAssertNil(notBegun)
        stage.model.setShown(false)
    }

    /// The options as given: channels by name, network and days of archive.
    private func options(_ rows: [(name: String, network: String?, days: Int)]) async -> [SportsChannelOption] {
        let lineup = LineupFake()
        // The name of a source has a letter per day.
        let sources = rows.map { LineupFake.source(String(repeating: "x", count: $0.days)) }
        lineup.set(zip(rows, sources).map { ($1, [.init($0.name)]) }, grouped: false)
        return zip(rows, sources).map { row, source in
            let channel = lineup.sportsPicture.lineup.baseChannels.first { $0.sourceID == source.id }!
            return SportsChannelOption(
                match: SportsChannelMatch(
                    key: row.name, providerID: source.id.uuidString, channelName: row.name, reasons: [], score: 1, network: row.network
                ),
                providerName: "", programme: nil, channel: channel
            )
        }
    }

    func testPlayFromStartTakesTheFirstChannelThatCanDoIt() async {
        let game = game(hoursAgo: 3 * 24)
        let all = await options([("a", nil, 9), ("b", "ESPN", 2), ("c", "ESPN", 4), ("d", "ESPN", 9)])
        let now = SportsFeedFake().now
        XCTAssertEqual(SportsPlayFromStart(game: game, options: all, now: now)?.channel.name, "c")
        XCTAssertNil(SportsPlayFromStart(game: game, options: Array(all[..<2]), now: now))
        XCTAssertNil(SportsPlayFromStart(game: game, options: [], now: now))
    }

    // MARK: Closing, the background, a player

    func testAClosedWindowAsksNothingMore() async throws {
        let ways: [(String, @MainActor (Stage) -> Void)] = [
            ("Done", { $0.model.closeWindow() }),
            ("Back", { XCTAssertTrue($0.model.back()) }),
            ("another tab", { $0.model.setShown(false) }),
            ("another window", { $0.model.show(.settings) }),
            ("another screen", { $0.model.screenAppeared(UUID()) }),
            ("another profile", { stage in
                let models = SportsModels()
                _ = models.model(for: "a") { stage.model }
                models.keepOnly("b")
            }),
        ]
        for (name, close) in ways {
            for step in ["providers", "recordings", "number \(first)"] {
                let stage = makeStage()
                addRecording(stage)
                stage.host.replay = replay
                stage.host.held = ["replay", step]
                let ended = try await open(game(), stage)
                await waitUntil("both asked") { stage.host.isHolding("replay") && stage.host.isHolding(step) }
                let before = stage.host.questions
                close(stage)
                XCTAssertFalse(ended.isLooking, name)
                stage.host.release()
                // Neither does coming back.
                stage.model.setInFront(false)
                stage.model.setInFront(true)
                ended.resume()
                await settle()
                XCTAssertEqual(stage.host.questions, before, "\(name) at \(step)")
                XCTAssertEqual(ended.choices.map(\.row), [.playFromStart], "\(name) at \(step)")
                stage.model.setShown(false)
            }
        }
    }

    func testTheBackgroundAndAPlayerPauseOnlyWhatIsOpen() async throws {
        let covers: [(String, @MainActor (SportsScreenModel, Bool) -> Void)] = [
            ("background", { $0.setInFront(!$1) }), ("player", { $0.setCovered($1) }),
        ]
        for (name, cover) in covers {
            let stage = makeStage()
            addRecording(stage)
            stage.host.replay = replay
            stage.host.held = ["recordings"]
            let ended = try await open(game(), stage)
            await waitUntil("the replay") { ended.replay != nil && stage.host.isHolding("recordings") }
            cover(stage.model, true)
            stage.host.release()
            await settle()
            XCTAssertNil(ended.recording, "\(name): an answer that came meanwhile")
            XCTAssertEqual(ended.choices.map(\.row), [.replay, .playFromStart], name)
            XCTAssertEqual(stage.host.questions.sorted(), ["providers", "recordings", "replay"], name)

            cover(stage.model, false)
            await looked(ended)
            XCTAssertEqual(ended.choices.map(\.row), [.recording, .replay, .playFromStart], name)
            XCTAssertEqual(stage.host.questions.filter { $0 == "replay" }.count, 1, name)
            XCTAssertEqual(stage.model.channels.searchCount, 1, name)
            // With everything answered nothing is asked again.
            let before = stage.host.questions
            cover(stage.model, true)
            cover(stage.model, false)
            await settle()
            XCTAssertEqual(stage.host.questions, before, name)
            stage.model.setShown(false)
        }
    }

    func testALookupCutOffByTheBackgroundIsMadeAgain() async throws {
        let stage = makeStage()
        stage.lineup.set([])
        stage.lineup.isFirstLoadRunning = true
        let ended = try await open(game(), stage)
        await waitUntil("waiting for the load") { stage.feed.held.contains("wait 1") }
        stage.model.setInFront(false)
        await settle()
        XCTAssertTrue(ended.isLooking)
        XCTAssertNil(ended.playFromStart)
        stage.lineup.set([(alpha, [.init(first), .init(network)])], grouped: false)
        stage.lineup.isFirstLoadRunning = false
        stage.model.setInFront(true)
        await looked(ended)
        XCTAssertNotNil(ended.playFromStart)
        stage.model.setShown(false)
    }

    func testItGoesOnOnlyInFrontAndUncovered() async throws {
        let stage = makeStage()
        stage.host.held = ["replay"]
        let ended = try await open(game(), stage)
        await waitUntil("asked") { stage.host.isHolding("replay") }
        stage.model.setCovered(true)
        stage.model.setInFront(false)
        stage.host.release()
        stage.model.setInFront(true)
        await settle()
        XCTAssertEqual(stage.host.questions.filter { $0 == "replay" }.count, 1, "a player is over it")
        stage.model.setCovered(false)
        await looked(ended)
        XCTAssertEqual(stage.host.questions.filter { $0 == "replay" }.count, 2)
        stage.model.setShown(false)
    }

    // MARK: The final score

    func testTheScoreIsOfferedOnlyWhileHiddenAndKnown() async throws {
        let stage = makeStage()
        let ended = try await open(game(), stage)
        XCTAssertTrue(ended.offersFinalScore(stage.model.data.visibility))
        XCTAssertFalse(ended.offersFinalScore(SportsScoreVisibility(showsAllScores: true)), "the setting")
        for scores in [["17", nil], [nil, nil]] as [[String?]] {
            let unknown = SportsEndedGame(
                game: game(scores: scores), channels: stage.model.channels, sources: stage.host.endedSources, now: { Date() }
            )
            XCTAssertFalse(unknown.offersFinalScore(stage.model.data.visibility), "nothing to show")
        }

        stage.model.opener.showFinalScore(of: ended)
        await waitUntil("shown") { !ended.offersFinalScore(stage.model.data.visibility) }
        XCTAssertEqual(ended.game.finalScoreText(stage.model.data.visibility), "Cowboys 17 – Texans 24")
        XCTAssertEqual(stage.memory.shownGameIDs(profileID: profile.id), ["1"], "this game alone")
        XCTAssertEqual(stage.memory.shownGameIDs(profileID: "another"), [], "this profile alone")
        XCTAssertFalse(stage.model.data.visibility.showsAllScores)
        stage.model.setShown(false)
    }

    // MARK: Opening

    func testWhatWasFoundOpensInOrderAndUnderTheGivenName() async throws {
        let stage = makeStage()
        addRecording(stage)
        stage.host.replay = replay
        let places = try XCTUnwrap(SportsReplayPlaces(profileID: profile.id))
        places.note(replay.placeKey, position: 600, duration: 9000, now: stage.feed.now)
        stage.host.places = places
        let game = game()
        let channelID = LineupFake.id(alpha, network)
        for index in 0..<3 {
            let ended = try await open(game, stage)
            await looked(ended)
            XCTAssertEqual(ended.choices.count, 3)
            let before = stage.host.calls.count
            stage.model.opener.play(ended.choices[index], of: ended, title: words)
            XCTAssertNil(stage.model.window)
            XCTAssertFalse(ended.isLooking)
            XCTAssertEqual(stage.model.takeFocusRequest(), card)
            XCTAssertEqual(stage.model.opener.findingGameID, "1")
            await waitUntil("opened") { !stage.model.opener.isRunning }
            XCTAssertEqual(Array(stage.host.calls.dropFirst(before)), ["end all", "film", "wait", "open film"])
            let film = try XCTUnwrap(stage.host.film)
            XCTAssertEqual(film.title, words)
            XCTAssertEqual(film.resumeFrom, index == 1 ? 600 : nil)
            switch index {
            case 0:
                XCTAssertEqual(film.metaID, "dvr:recording:1")
                XCTAssertEqual(film.headers, ["A": "b"])
            case 1:
                XCTAssertEqual(film.metaID, "sports:replay:\(replay.placeKey)")
            default:
                let channel = try XCTUnwrap(ended.playFromStart?.channel)
                XCTAssertEqual(channel.rawChannelID, channelID)
                XCTAssertEqual(film.metaID, "catchup:sports:\(channel.id):\(Int(game.start.timeIntervalSince1970))")
            }
            XCTAssertEqual(SportsFilm.placeKey(ofMetaID: film.metaID), index == 1 ? replay.placeKey : nil)
        }
        stage.model.setShown(false)
    }

    func testNoFilmIsAnError() async throws {
        for answer in [SportsPlaybackHostFake.Answer.empty, .failure] {
            let stage = makeStage()
            stage.host.replay = replay
            stage.host.filmAnswer = answer
            let ended = try await open(game(), stage)
            await looked(ended)
            stage.model.opener.play(.replay(replay), of: ended, title: words)
            await waitUntil("given up") { !stage.model.opener.isRunning }
            XCTAssertEqual(stage.host.calls, ["end all", "film"])
            XCTAssertTrue(stage.model.opener.hasPlaybackError)
            stage.model.setShown(false)
        }
    }

    func testAnInterruptedOpeningOpensNothingLate() async throws {
        let interruptions: [(String, @MainActor (Stage) -> Void)] = [
            ("Back", { XCTAssertTrue($0.model.back()) }),
            ("another tab", { $0.model.setShown(false) }),
            ("background", { $0.model.setInFront(false) }),
            ("a newer press", { [card] stage in
                stage.model.opener.press(
                    SportsGame(
                        id: "2", eventID: "2", leagueKey: "football/nfl", title: "Other", start: stage.feed.now - 9 * 3600,
                        state: .finished, competitors: []
                    ), key: card
                )
            }),
            ("not allowed", { $0.host.mayOpen = false }),
        ]
        for step in ["start", "film", "wait"] {
            for (what, interrupt) in interruptions {
                let name = "\(what) at \(step)"
                let stage = makeStage()
                stage.host.replay = replay
                let ended = try await open(game(), stage)
                await looked(ended)
                stage.host.held = [step]
                // What comes late is a failure for some of them, which must not show either.
                if what == "Back" { stage.host.filmAnswer = .empty }
                if step == "wait" { stage.host.filmAnswer = .stream }
                stage.model.opener.play(.replay(replay), of: ended, title: words)
                if step != "start" { await waitUntil(name) { stage.host.isHolding(step) } }
                let before = stage.host.calls
                interrupt(stage)
                stage.host.release()
                await waitUntil("over") { !stage.model.opener.isRunning }
                await settle()
                XCTAssertEqual(stage.host.calls, before, name)
                XCTAssertNil(stage.host.film, name)
                XCTAssertFalse(stage.model.opener.hasPlaybackError, name)
                stage.model.setShown(false)
            }
        }
    }

    func testAPressStoppedBeforeItRunsShowsNoWindow() async {
        let stage = makeStage()
        stage.model.opener.press(game(), key: card)
        stage.model.opener.stop()
        await settle()
        XCTAssertNil(stage.model.window)
        XCTAssertEqual(stage.host.questions, [])
        stage.model.setShown(false)
    }

    // MARK: The highlight

    private var found: [SportsEndedChoice] { [.recording(recording()), .replay(replay)] }

    func testTheFirstFoundRowTakesTheHighlightOnce() {
        XCTAssertEqual(SportsEndedHighlight.start, .done)
        var highlight = SportsEndedHighlight()
        highlight.noteFocus(nil)
        highlight.noteFocus(.done)
        XCTAssertNil(highlight.found([]))
        XCTAssertEqual(highlight.found([.replay(replay)]), .replay)
        highlight.noteFocus(.replay)
        XCTAssertNil(highlight.found(found), "one that comes later and stands above it")
    }

    func testAViewerWhoMovedKeepsTheHighlight() {
        var highlight = SportsEndedHighlight()
        highlight.noteFocus(.done)
        highlight.noteFocus(.finalScore)
        highlight.noteFocus(.done)
        XCTAssertNil(highlight.found(found))
    }

    func testAfterTheScoreTheHighlightGoesToTheFirstRowOrDone() {
        var highlight = SportsEndedHighlight()
        XCTAssertEqual(highlight.finalScoreShown(found), .recording)
        highlight = SportsEndedHighlight()
        XCTAssertEqual(highlight.finalScoreShown([]), .done)
        XCTAssertNil(highlight.found(found), "the viewer moved to the score")
    }
}
