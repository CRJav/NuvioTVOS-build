import Observation
import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T23: "Record this game": when the window has the row, which channels it may record, and what each press leads to. The
/// recording center, feeds, clock and channels are stand-ins; held calls are released by the tests.
@MainActor
final class SportsGameRecordingTests: XCTestCase {
    /// One screen model with all around it.
    @MainActor private struct Stage {
        let feed = SportsFeedFake()
        let lineup = LineupFake()
        let recorder = SportsRecorderFake()
        let host = SportsPlaybackHostFake()
        let model: SportsScreenModel

        init(profileID: String) {
            let feed = feed, lineup = lineup, memory = SportsSessionMemory()
            model = SportsScreenModel(
                data: SportsData(
                    profileID: profileID, reader: feed.makeReader(), memory: memory, now: { feed.now },
                    sleep: { try await feed.sleep($0) }, zone: { TimeZone(identifier: "America/New_York")! }
                ),
                channels: SportsChannels(
                    profileID: profileID, now: { feed.now }, sleep: { try await feed.sleep($0) }, makeLineup: { lineup }
                ),
                recorder: recorder, memory: memory, now: { feed.now }, sleep: { try await feed.sleep($0) }
            )
            model.opener.host = host
        }
    }

    private var profile: FilmTestProfile!
    private let alpha = LineupFake.source("Alpha"), beta = LineupFake.source("Beta"), gamma = LineupFake.source("Gamma")
    private let card = SportsFocusKey.item("1")
    private let title = "NFL Football: Dallas Cowboys at Houston Texans"
    private let eventName = "NFL 01: Dallas Cowboys at Houston Texans"

    override func setUp() async throws { profile = FilmTestProfile() }
    override func tearDown() async throws { profile.remove() }

    /// A shown tab on My Teams without teams. Alpha and Beta can record, and both have the game on `Arena`.
    private func makeStage(names: [String] = ["Arena"]) -> Stage {
        let stage = Stage(profileID: profile.id)
        stage.lineup.set([(alpha, names.map { .init($0, $0) }), (beta, [.init("Arena", "Arena")])], grouped: false)
        stage.lineup.setGuide(names.map { programme(alpha, $0) } + [programme(beta, "Arena")])
        stage.recorder.recordableProfileID = profile.id
        stage.recorder.recordableProviderIDs = [alpha.id, beta.id]
        stage.model.open(.myTeams)
        stage.model.setShown(true)
        _ = stage.model.takeFocusRequest()
        return stage
    }

    /// As `makeStage`, with only Alpha's channel to record.
    private func makeSingleStage() -> Stage {
        let stage = makeStage()
        stage.recorder.recordableProviderIDs = [alpha.id]
        return stage
    }

    /// Enough of them for the search to take a while.
    private func setManyChannels(_ stage: Stage) {
        stage.lineup.set([(alpha, (0..<10_000).map { .init("Channel \($0)") } + [.init("Arena", "Arena")])], grouped: false)
    }

    /// Waits without letting much time pass, to act while a search runs.
    private func soon(_ condition: () -> Bool) async {
        for _ in 0..<20_000 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 200_000)
        }
        XCTFail("never")
    }

    /// In an hour.
    private func game(_ state: SportsGameState = .scheduled, on networks: [String] = ["ESPN"]) -> SportsGame {
        SportsGame(
            id: "1", eventID: "1", leagueKey: "football/nfl", title: "Dallas Cowboys at Houston Texans",
            start: SportsFeedFake().now + (state == .scheduled ? 3600 : -3600), state: state,
            competitors: [
                SportsCompetitor(teamID: "6", name: "Dallas Cowboys", shortName: "Cowboys", isHome: false, location: "Dallas"),
                SportsCompetitor(teamID: "34", name: "Houston Texans", shortName: "Texans", isHome: true, location: "Houston"),
            ],
            broadcasts: networks
        )
    }

    /// From the start of the game for three hours.
    private func programme(_ source: IPTVSource, _ guideID: String, _ title: String? = nil) -> IPTVProgramme {
        let start = game().start
        return IPTVProgramme(
            channelID: IPTVPreparedLineup.scopedGuideID(sourceID: source.id, rawGuideID: guideID),
            title: title ?? self.title, start: start, end: start + 3 * 3600
        )
    }

    /// Holds OK on the game and returns what its window records with.
    private func open(_ stage: Stage, _ game: SportsGame? = nil, line: UInt = #line) async throws -> SportsGameRecording {
        stage.model.opener.hold(game ?? self.game(), key: card)
        await waitUntil("the window", line: line) { !stage.model.opener.isRunning }
        guard case .channels(let chooser) = stage.model.window else {
            XCTFail("no window", line: line)
            throw XCTSkip("no window")
        }
        return chooser.recording
    }

    private func searched(_ recording: SportsGameRecording, line: UInt = #line) async {
        await waitUntil("searched", line: line) { recording.step != .searching }
    }

    private func answered(_ recording: SportsGameRecording, line: UInt = #line) async {
        await waitUntil("answered", line: line) { recording.step != .searching && recording.step != .submitting }
    }

    private func running(_ id: Int64 = 7) -> LiveTVGlassDvrRecording {
        LiveTVGlassDvrRecording(
            id: id, channelId: 3, startEpochMs: 1, endEpochMs: 2, status: .recording, title: nil, subTitle: nil, description: nil,
            fileUrl: nil
        )
    }

    private func prompt(canExtend: Bool = true, error: LiveTVGlassDvrError? = nil) -> LiveTVGlassRecordingCenter.DuplicatePrompt {
        LiveTVGlassRecordingCenter.DuplicatePrompt(
            request: LiveTVGlassDvrScheduleRequest(channelId: 3, startEpochMs: 1, endEpochMs: 2, programme: nil),
            existing: error == nil ? running() : nil, checkError: error, canExtend: canExtend
        )
    }

    // MARK: The row

    func testTheRowNeedsAGameToComeAndAProviderThatIsOnAndRecords() async throws {
        let cases: [(String, @MainActor (Stage) -> Void, Bool)] = [
            ("a provider", { _ in }, true),
            ("no login, or none recordable", { $0.recorder.recordableProviderIDs = [] }, false),
            ("not read yet", { $0.recorder.recordableProfileID = nil }, false),
            ("read for another profile", { $0.recorder.recordableProfileID = "other" }, false),
            ("only a provider that is off", { [gamma] in $0.recorder.recordableProviderIDs = [gamma.id] }, false),
            ("turned off", { $0.lineup.access.sources = [] }, false),
        ]
        for (what, change, isOffered) in cases {
            let stage = makeStage()
            change(stage)
            let recording = try await open(stage)
            XCTAssertEqual(recording.isOffered, isOffered, what)
            if !isOffered {
                recording.press()
                XCTAssertEqual(recording.step, .idle, what)
            }
            stage.model.setShown(false)
        }
        let stage = makeStage()
        let live = try await open(stage, game(.live))
        XCTAssertFalse(live.isOffered, "it began")
        stage.model.setShown(false)
    }

    func testTheRowComesWithALateAnswer() async throws {
        let stage = makeStage()
        stage.recorder.recordableProviderIDs = []
        let recording = try await open(stage)
        let changed = expectation(description: "the window hears of it")
        let isOffered = withObservationTracking { recording.isOffered } onChange: { changed.fulfill() }
        XCTAssertFalse(isOffered)
        stage.recorder.recordableProviderIDs = [beta.id]
        await fulfillment(of: [changed], timeout: 5)
        XCTAssertTrue(recording.isOffered)
        stage.model.setShown(false)
    }

    func testTheProvidersAreAskedForWhenSportsOpensAndWhenTheyChange() async {
        let stage = Stage(profileID: profile.id)
        stage.model.open(.myTeams)
        stage.model.providersChanged()
        XCTAssertEqual(stage.recorder.refreshes, 0, "not before the tab is shown")
        stage.model.setShown(true)
        stage.model.setShown(true)
        XCTAssertEqual(stage.recorder.refreshes, 1)
        stage.model.providersChanged()
        XCTAssertEqual(stage.recorder.refreshes, 2)
        await settle()
        XCTAssertEqual(stage.recorder.refreshes, 2, "no first load ran")
        stage.model.setShown(false)
        stage.model.setShown(true)
        XCTAssertEqual(stage.recorder.refreshes, 3)
        stage.model.setShown(false)
    }

    func testTheProvidersAreAskedForAgainWhenTheFirstLoadEnds() async {
        let stage = Stage(profileID: profile.id)
        stage.model.open(.myTeams)
        stage.lineup.isFirstLoadRunning = true
        stage.model.setShown(true)
        await waitUntil("waiting") { stage.feed.held.contains("wait 1") }
        stage.feed.release("wait 1")
        await waitUntil("still waiting") { stage.feed.held.contains("wait 1") }
        XCTAssertEqual(stage.recorder.refreshes, 1)
        stage.lineup.isFirstLoadRunning = false
        stage.feed.release("wait 1")
        await waitUntil("asked again") { stage.recorder.refreshes == 2 }

        // A tab that was left asks no more.
        stage.lineup.isFirstLoadRunning = true
        stage.model.providersChanged()
        await waitUntil("waiting") { stage.feed.held.contains("wait 1") }
        stage.model.setShown(false)
        stage.lineup.isFirstLoadRunning = false
        await settle()
        XCTAssertFalse(stage.feed.held.contains("wait 1"))
        XCTAssertEqual(stage.recorder.refreshes, 3)
    }

    // MARK: Which channels

    /// Open channels over a lineup, and what they may record of Alpha and Beta.
    private func found(_ lineup: LineupFake, _ game: SportsGame? = nil, in providers: [IPTVSource]? = nil) async -> [String]? {
        let now = SportsFeedFake().now
        let channels = SportsChannels(profileID: profile.id, now: { now }, makeLineup: { lineup })
        channels.open()
        defer { channels.close() }
        let ids = Set((providers ?? [alpha, beta]).map(\.id))
        let options = await channels.recordingOptions(for: game ?? self.game(), providerIDs: ids)
        XCTAssertEqual(channels.searchCount, 0, "apart from the search for playing")
        return options?.map { "\($0.providerName) \($0.channel.name)" }
    }

    private func playable(_ lineup: LineupFake) async -> Int? {
        let now = SportsFeedFake().now
        let channels = SportsChannels(profileID: profile.id, now: { now }, makeLineup: { lineup })
        channels.open()
        defer { channels.close() }
        return await channels.options(for: game())?.count
    }

    func testOnlyAChannelThatNamesTheGameAndHasAProgrammeIsRecorded() async {
        let lineup = LineupFake()
        lineup.set([(alpha, [
            .init(eventName), .init("ESPN", "network"), .init("City", "city"), .init("Arena", "arena"),
            .init("NFL 02: Dallas Cowboys at Houston Texans", "event"),
        ])], grouped: false)
        lineup.setGuide([
            programme(alpha, "network", "Cooking"), programme(alpha, "city", "Dallas at Houston"), programme(alpha, "arena"),
            programme(alpha, "event", "Football"),
        ])
        let names = await found(lineup)
        XCTAssertEqual(names.map(Set.init), ["Alpha Arena", "Alpha NFL 02: Dallas Cowboys at Houston Texans"])
        let all = await playable(lineup)
        XCTAssertEqual(all, 5, "all may play")
    }

    func testALockedFolderIsNotRecordedButPlays() async {
        let lineup = LineupFake()
        func lock(_ source: IPTVSource, _ folder: String) {
            lineup.lockedFolders = [LiveTVGlassLockedFolder(sourceID: source.id.uuidString, folderID: folder)]
        }
        for grouped in [false, true] {
            lineup.set([(alpha, [.init("ESPN HD", "a")]), (beta, [.init("ESPN HD", "b")])], grouped: grouped)
            lineup.setGuide([programme(alpha, "a"), programme(beta, "b")])
            XCTAssertEqual(lineup.sportsPicture.lineup.baseChannels.count, grouped ? 1 : 2)
            lineup.lockedFolders = []
            var names = await found(lineup)
            XCTAssertEqual(names, ["Alpha ESPN HD", "Beta ESPN HD"], "none locked, or locked ones shown")

            lock(beta, "Beta Sports")
            names = await found(lineup)
            XCTAssertEqual(names, ["Alpha ESPN HD"], "its own folder")
            lock(alpha, "Alpha Sports")
            names = await found(lineup)
            XCTAssertEqual(names, grouped ? [] : ["Beta ESPN HD"], "the folder of the row takes all of its copies out")
            // Live TV's rule: the row's folder under any of its providers.
            lock(beta, "Alpha Sports")
            names = await found(lineup)
            XCTAssertEqual(names, grouped ? [] : ["Alpha ESPN HD", "Beta ESPN HD"])
            let count = await playable(lineup)
            XCTAssertEqual(count, 2, "offered for playing")
        }
    }

    func testHiddenChannelsPinGroupsAndOtherProvidersAreLeftOut() async {
        let lineup = LineupFake()
        lineup.set([(alpha, [.init("Arena", "a")]), (beta, [.init("Arena", "b")]), (gamma, [.init("Arena", "c")])], grouped: false)
        lineup.setGuide([programme(alpha, "a"), programme(beta, "b"), programme(gamma, "c")])
        var names = await found(lineup)
        XCTAssertEqual(names, ["Alpha Arena", "Beta Arena"], "Gamma cannot record")
        names = await found(lineup, in: [])
        XCTAssertEqual(names, [])
        lineup.access.hiddenChannelIDs = [LineupFake.id(alpha, "Arena")]
        names = await found(lineup)
        XCTAssertEqual(names, ["Beta Arena"])
        lineup.access.hiddenChannelIDs = []
        lineup.access.lockedGroupKeys = [IPTVFavoritesStore.key(sourceID: beta.id, channelID: LineupFake.id(beta, "Arena"))]
        names = await found(lineup)
        XCTAssertEqual(names, ["Alpha Arena"])
        lineup.access.lockedGroupKeys = []
        lineup.access.loadedSourceIDs = [beta.id]
        names = await found(lineup)
        XCTAssertEqual(names, ["Beta Arena"], "not loaded")
    }

    func testTheOrderIsTheViewers() async throws {
        let lineup = LineupFake()
        lineup.set([(alpha, [.init("ESPN", "a")]), (beta, [.init("ESPN", "b")])])
        lineup.setGuide([programme(alpha, "a"), programme(beta, "b")])
        for order in [[beta, alpha], [alpha, beta]] {
            try XCTUnwrap(SportsSettingsStore(profileID: profile.id)).setProviderOrder(order.map(\.id.uuidString))
            let names = await found(lineup)
            XCTAssertEqual(names, order.map { "\($0.name) ESPN" })
        }
    }

    func testAChangeDuringTheSearchIsSearchedAgainAndNothingIsReadWhenItMayNot() async {
        let now = SportsFeedFake().now
        let many = (0..<10_000).map { LineupFake.Channel("Channel \($0)") }
        let changes: [(String, @MainActor (LineupFake, SportsChannels) -> Void, [String]?)] = [
            ("folder", { [alpha] lineup, _ in
                lineup.lockedFolders = [LiveTVGlassLockedFolder(sourceID: alpha.id.uuidString, folderID: "Alpha Sports")]
            }, []),
            ("hidden", { [alpha] lineup, _ in lineup.access.hiddenChannelIDs = [LineupFake.id(alpha, "Arena")] }, []),
            ("guide alone", { lineup, _ in lineup.rise() }, ["Arena"]),
            ("background", { $1.setInFront(false) }, nil),
            ("closed", { $1.close() }, nil),
            ("switch", { [profile] _, _ in profile!.setSwitch(false) }, nil),
        ]
        for (what, change, expected) in changes {
            let lineup = LineupFake()
            lineup.set([(alpha, many + [.init("Arena", "a")])], grouped: false)
            lineup.setGuide([programme(alpha, "a")])
            let channels = SportsChannels(profileID: profile.id, now: { now }, makeLineup: { lineup })
            channels.open()
            let game = game(), ids: Set = [alpha.id]
            let before = lineup.pictures
            let search = Task { await channels.recordingOptions(for: game, providerIDs: ids) }
            await soon { lineup.pictures > before }
            change(lineup, channels)
            let options = await search.value
            XCTAssertEqual(options?.map(\.channel.name), expected, what)
            channels.close()
            let closed = await channels.recordingOptions(for: game, providerIDs: ids)
            XCTAssertNil(closed, what)
        }
    }

    // MARK: One, several, none

    func testASingleChannelIsRecordedAtOnceAndTheWindowCloses() async throws {
        let stage = makeSingleStage()
        let recording = try await open(stage)
        recording.press()
        XCTAssertEqual(recording.step, .searching)
        await waitUntil("closed") { stage.model.window == nil }
        XCTAssertEqual(stage.recorder.calls, ["schedule Arena"])
        XCTAssertEqual(stage.recorder.programmes, [programme(alpha, "Arena")])
        let notice = try XCTUnwrap(stage.model.recordingNotice)
        XCTAssertEqual(notice.channel.sourceID, alpha.id)
        XCTAssertEqual(
            .scheduled(startEpochMs: notice.startEpochMs, endEpochMs: notice.endEpochMs),
            SportsRecorderFake.scheduled(programme(alpha, "Arena"))
        )
        XCTAssertEqual(stage.model.takeFocusRequest(), card)
        XCTAssertEqual(stage.host.calls, [], "nothing plays")
        stage.model.setShown(false)
    }

    func testOfSeveralThePickedCopyIsRecorded() async throws {
        let stage = makeStage()
        let recording = try await open(stage)
        recording.press()
        await searched(recording)
        XCTAssertEqual(recording.step, .choosing)
        XCTAssertEqual(recording.options.map(\.providerName), ["Alpha", "Beta"])
        XCTAssertEqual(stage.recorder.calls, [], "only with a press")
        recording.choose(recording.options[1])
        await waitUntil("closed") { stage.model.window == nil }
        let channel = try XCTUnwrap(stage.recorder.channels.first)
        XCTAssertEqual(channel.sourceID, beta.id)
        XCTAssertEqual(channel.streamURL, LineupFake.url(beta, "Arena"))
        XCTAssertEqual(stage.recorder.programmes, [programme(beta, "Arena")])
        XCTAssertEqual(stage.recorder.calls.count, 1)
        stage.model.setShown(false)
    }

    func testWithoutAGuideListingItSaysSo() async throws {
        let stage = makeStage()
        stage.lineup.setGuide([])
        let recording = try await open(stage)
        recording.press()
        await searched(recording)
        XCTAssertEqual(recording.step, .noListing)
        recording.close()
        XCTAssertEqual(recording.step, .idle)
        XCTAssertNotNil(stage.model.window)
        XCTAssertEqual(stage.recorder.calls, [])
        stage.model.setShown(false)
    }

    func testAFailureStaysInTheWindow() async throws {
        let stage = makeSingleStage()
        stage.recorder.answer = .done(.failed(.unreachable))
        let recording = try await open(stage)
        recording.press()
        await answered(recording)
        XCTAssertEqual(recording.step, .message(.failed(.unreachable)))
        XCTAssertNotNil(stage.model.window)
        XCTAssertNil(stage.model.recordingNotice)
        recording.close()
        XCTAssertEqual(recording.step, .idle)
        XCTAssertEqual(recording.options, [])
        stage.recorder.answer = nil
        recording.press()
        await waitUntil("the next one works") { stage.model.window == nil }
        stage.model.setShown(false)
    }

    // MARK: The question

    func testEachAnswerToTheQuestion() async throws {
        for question in [prompt(), prompt(canExtend: false, error: .unreachable)] {
            let stage = makeStage()
            stage.recorder.answer = .duplicate(question)
            let recording = try await open(stage)
            recording.press()
            await searched(recording)
            let option = recording.options[1]
            func ask() async {
                recording.choose(option)
                await answered(recording)
                XCTAssertEqual(recording.step, .asking(question, channel: option.channel))
            }
            await ask()
            recording.close()
            recording.press()
            recording.choose(option)
            XCTAssertEqual(recording.step, .asking(question, channel: option.channel), "only its own answers count")
            recording.cancelQuestion()
            XCTAssertEqual(recording.step, .choosing)
            XCTAssertEqual(recording.options.count, 2)
            XCTAssertEqual(stage.recorder.calls, ["schedule Arena"])

            await ask()
            recording.addHour()
            await answered(recording)
            if question.canExtend {
                XCTAssertEqual(recording.step, .message(.extended(endEpochMs: 9)))
                XCTAssertEqual(stage.recorder.calls.last, "hour 7")
                XCTAssertNotNil(stage.model.window)
                recording.close()
                recording.press()
                await searched(recording)
                await ask()
            } else {
                XCTAssertEqual(stage.recorder.calls.count, 2, "no hour is offered")
            }

            recording.recordAnyway()
            recording.recordAnyway()
            await waitUntil("closed") { stage.model.window == nil }
            XCTAssertEqual(stage.recorder.prompts, [question], "once")
            XCTAssertEqual(
                stage.model.recordingNotice, SportsRecordingNotice(
                    game: recording.game, channel: option.channel, startEpochMs: 1, endEpochMs: 2
                )
            )
            stage.model.setShown(false)
        }
    }

    func testAFailedRecordAnywayStaysAndACancelledSingleChannelCanBePressed() async throws {
        let stage = makeSingleStage()
        stage.recorder.answer = .duplicate(prompt())
        stage.recorder.anywayMessage = .failed(.forbidden)
        let recording = try await open(stage)
        recording.press()
        await answered(recording)
        recording.cancelQuestion()
        XCTAssertEqual(recording.step, .idle, "nothing to pick from")
        XCTAssertEqual(recording.options, [])
        XCTAssertEqual(stage.recorder.calls.count, 1)
        recording.press()
        await answered(recording)
        recording.recordAnyway()
        await answered(recording)
        XCTAssertEqual(recording.step, .message(.failed(.forbidden)))
        stage.model.setShown(false)
    }

    // MARK: The highlight

    func testTheHighlightGoesToTheFirstControlOfEachStep() async throws {
        let stage = makeStage()
        let several = await stage.model.channels.recordingOptions(for: game(), providerIDs: [alpha.id, beta.id]) ?? []
        XCTAssertEqual(several.count, 2)
        let first = SportsChooserRow.candidate(several[0].id)
        let asking = SportsGameRecording.Step.asking(prompt(), channel: several[0].channel)
        func after(
            _ old: SportsGameRecording.Step, _ new: SportsGameRecording.Step, _ candidates: [SportsChannelOption] = [],
            isOffered: Bool = true
        ) -> SportsChooserRow? {
            SportsChooserRow.after(old, new, candidates: candidates, isOffered: isOffered, channels: several)
        }
        XCTAssertEqual(SportsChooserRow.start(isOffered: true, channels: several), .record)
        XCTAssertEqual(SportsChooserRow.start(isOffered: false, channels: several), .channel(several[0].id))
        XCTAssertEqual(SportsChooserRow.start(isOffered: false, channels: []), .done)

        XCTAssertEqual(after(.idle, .searching), .cancel)
        XCTAssertEqual(after(.searching, .noListing), .cancel)
        XCTAssertEqual(after(.searching, .choosing, several), first)
        XCTAssertEqual(after(.searching, .submitting, [several[0]]), .cancel)
        XCTAssertNil(after(.choosing, .submitting, several), "on the picked row")
        XCTAssertNil(after(.submitting, asking, several), "the question places it")
        XCTAssertEqual(after(asking, .choosing, several), first)
        XCTAssertEqual(after(asking, .submitting, several), first)
        XCTAssertEqual(after(asking, .submitting, [several[0]]), .cancel)
        XCTAssertEqual(after(.submitting, .message(.failed(.unreachable)), several), .cancel)
        XCTAssertEqual(after(.choosing, .idle), .record)
        XCTAssertEqual(after(.noListing, .idle, isOffered: false), .channel(several[0].id), "the provider went away")
    }

    // MARK: Ends and double presses

    func testNothingIsScheduledWhenTheSearchIsEnded() async throws {
        let ends: [(String, @MainActor (Stage, SportsGameRecording) -> Void)] = [
            ("cancelled", { $1.close() }),
            ("window closed", { stage, _ in stage.model.closeWindow() }),
            ("Back", { stage, _ in stage.model.back() }),
            ("another window", { stage, _ in stage.model.show(.settings) }),
            ("another screen", { stage, _ in stage.model.screenAppeared(UUID()) }),
            ("tab left", { stage, _ in stage.model.setShown(false) }),
            ("background", { stage, _ in stage.model.setInFront(false) }),
            ("player", { stage, _ in stage.model.setCovered(true) }),
            ("switch", { [profile] _, _ in profile!.setSwitch(false) }),
        ]
        for (what, end) in ends {
            for isRunning in [false, true] {
                profile.setSwitch(true)
                let stage = makeSingleStage()
                setManyChannels(stage)
                let recording = try await open(stage)
                let before = stage.lineup.pictures
                recording.press()
                // The press looks at the providers twice before the search begins.
                if isRunning { await soon { stage.lineup.pictures > before + 2 } }
                XCTAssertEqual(recording.step, .searching, what)
                end(stage, recording)
                if what == "switch" { await searched(recording) }
                await settle()
                XCTAssertEqual(stage.recorder.calls, [], what)
                XCTAssertNil(stage.model.recordingNotice, what)
                if stage.model.window != nil, stage.model.window != .settings {
                    XCTAssertEqual(recording.step, .idle, "\(what): not \"no guide listing\"")
                }
                stage.model.setShown(false)
            }
        }
    }

    func testAClosedWindowDropsTheAnswerToWhatWasSent() async throws {
        for answer in [nil, .duplicate(prompt()), .done(.failed(.unreachable))] as [LiveTVGlassRecordingCenter.ScheduleAnswer?] {
            let stage = makeSingleStage()
            stage.recorder.answer = answer
            stage.recorder.isHeld = true
            let recording = try await open(stage)
            recording.press()
            await waitUntil("sent") { stage.recorder.isHolding }
            recording.close()
            XCTAssertEqual(recording.step, .submitting, "it cannot be taken back")
            stage.model.closeWindow()
            _ = stage.model.takeFocusRequest()
            stage.model.show(.settings)
            stage.recorder.release()
            await settle()
            XCTAssertEqual(stage.recorder.calls.count, 1)
            XCTAssertNil(stage.model.recordingNotice)
            XCTAssertEqual(stage.model.window, .settings, "the next window stays")
            recording.press()
            recording.recordAnyway()
            await settle()
            XCTAssertEqual(stage.recorder.calls.count, 1, "a window on its way out")
            stage.model.setShown(false)
        }
    }

    func testTheBackgroundDoesNotEndWhatWasSent() async throws {
        let stage = makeSingleStage()
        stage.recorder.answer = .done(.failed(.unreachable))
        stage.recorder.isHeld = true
        let recording = try await open(stage)
        recording.press()
        await waitUntil("sent") { stage.recorder.isHolding }
        stage.model.setInFront(false)
        stage.recorder.release()
        await answered(recording)
        stage.model.setInFront(true)
        XCTAssertEqual(recording.step, .message(.failed(.unreachable)))
        stage.model.setShown(false)
    }

    func testAPressRightAfterCancellingSearchesAnew() async throws {
        let stage = makeSingleStage()
        setManyChannels(stage)
        let recording = try await open(stage)
        let before = stage.lineup.pictures
        recording.press()
        recording.close()
        recording.press()
        // Both presses look once, each search again, and the second reads the lineup.
        await soon { stage.lineup.pictures >= before + 5 }
        XCTAssertEqual(recording.step, .searching, "the end of the first search is not that of the second")
        await waitUntil("recorded") { stage.model.window == nil }
        XCTAssertEqual(stage.recorder.calls.count, 1)
        stage.model.setShown(false)
    }

    func testASecondPressDoesNothing() async throws {
        let stage = makeStage()
        stage.recorder.isHeld = true
        let recording = try await open(stage)
        recording.press()
        recording.press()
        await searched(recording)
        recording.press()
        XCTAssertEqual(recording.step, .choosing)
        recording.choose(recording.options[0])
        recording.choose(recording.options[1])
        recording.press()
        await waitUntil("sent") { stage.recorder.isHolding }
        recording.choose(recording.options[1])
        stage.recorder.release()
        await waitUntil("closed") { stage.model.window == nil }
        XCTAssertEqual(stage.recorder.calls.count, 1)
        XCTAssertEqual(stage.recorder.channels.first?.sourceID, alpha.id)
        stage.model.setShown(false)
    }

    // MARK: The notice

    func testTheNoticeGoesAfterFourSecondsAndWithTheTab() async throws {
        let stage = makeStage(names: ["Arena", "Dome"])
        func record(_ index: Int) async throws {
            let recording = try await open(stage)
            recording.press()
            await searched(recording)
            recording.choose(recording.options[index])
            await waitUntil("closed") { stage.model.window == nil }
        }
        try await record(0)
        let first = stage.model.recordingNotice
        XCTAssertNotNil(first)
        await waitUntil("its time runs") { stage.feed.held.filter { $0 == "wait 4" }.count == 1 }
        try await record(1)
        XCTAssertNotNil(stage.model.recordingNotice)
        XCTAssertNotEqual(stage.model.recordingNotice, first, "the newer one")
        await waitUntil("only the time of the newer one") { stage.feed.held.filter { $0 == "wait 4" }.count == 1 }
        await settle()
        XCTAssertNotNil(stage.model.recordingNotice, "the end of the first did not take it")
        stage.feed.release("wait 4")
        await waitUntil("gone") { stage.model.recordingNotice == nil }

        try await record(0)
        stage.model.setShown(false)
        XCTAssertNil(stage.model.recordingNotice)
        await waitUntil("no wait is left") { !stage.feed.held.contains("wait 4") }
    }
}
