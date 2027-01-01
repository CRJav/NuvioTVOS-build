import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T9: what follows when a channel opened for a game fails, and the wait for streams that ended. All around it is a stand-in.
@MainActor
final class SportsGamePlayTests: XCTestCase {
    private let feed = SportsFeedFake()
    private let memory = SportsSessionMemory()
    private let host = SportsPlaybackHostFake()
    private var profile: FilmTestProfile!
    private let alpha = LineupFake.source("Alpha"), beta = LineupFake.source("Beta"), gamma = LineupFake.source("Gamma")
    private let nflPath = "football/nfl/scoreboard?dates=20261121"

    override func setUp() async throws { profile = FilmTestProfile() }
    override func tearDown() async throws { profile.remove() }

    private func option(_ name: String, _ source: IPTVSource, isSure: Bool = true) -> SportsChannelOption {
        SportsChannelOption(
            match: SportsChannelMatch(
                key: name, providerID: source.id.uuidString, channelName: name, reasons: [isSure ? .guide : .network], score: 1
            ),
            providerName: source.name, programme: nil,
            channel: IPTVBaseChannel(
                id: name, sourceID: source.id, sourceName: source.name, rawChannelID: name, name: name, logoURL: nil, group: "",
                category: "", guideID: nil, brandColorIndex: 0, logoText: "", streamURL: LineupFake.url(source, name)
            )
        )
    }

    /// The first option is open.
    private func play(_ options: SportsChannelOption...) -> SportsGamePlay {
        let feed = feed
        return SportsGamePlay(
            game: SportsGame(
                id: "1", eventID: "1", leagueKey: "football/nfl", title: "Game 1", start: feed.now - 3600, state: .live
            ),
            options: options, opened: options[0],
            data: SportsData(
                profileID: profile.id, reader: feed.makeReader(), memory: memory, now: { feed.now },
                sleep: { try await feed.sleep($0) }
            ),
            channels: SportsChannels(
                profileID: profile.id, now: { feed.now }, sleep: { try await feed.sleep($0) }, makeLineup: { LineupFake() }
            ),
            memory: memory, host: host, now: { feed.now }
        )
    }

    /// - Parameter opens: the player opens the answer; not so when the app left the front meanwhile.
    private func next(_ play: SportsGamePlay, _ source: IPTVSource, isInUse: Bool = false, opens: Bool = true) async -> String {
        let step = await play.next(afterFailureAt: source.id.uuidString, isInUse: isInUse)
        if opens, case .open(let channel) = step { channel.willOpen() }
        return text(step)
    }

    private func text(_ step: SportsPlayerStep) -> String {
        switch step {
        case .open(let channel): return "open \(channel.name)"
        case .ended(let score): return "ended \(score ?? "-")"
        case .giveUp: return "give up"
        }
    }

    private var failed: Set<String> { memory.failedChannels(gameID: "1", profileID: profile.id, now: feed.now) }

    // MARK: The next channel

    func testAFailedChannelIsMarkedAndTheNextSureOneOpens() async {
        let play = play(option("a1", alpha), option("x", alpha, isSure: false), option("a2", alpha))
        let step = await next(play, alpha)
        XCTAssertEqual(step, "open a2")
        XCTAssertEqual(failed, ["a1"])
        XCTAssertEqual(play.closedProviderIDs, [])
        XCTAssertEqual(feed.asked, [nflPath], "the score first")
        let last = await next(play, alpha)
        XCTAssertEqual(last, "give up", "one that is not sure is never opened")
        XCTAssertEqual(failed, ["a1", "a2"])
    }

    func testAProviderInUseIsClosedAndItsChannelNotMarked() async {
        let play = play(option("a1", alpha), option("a2", alpha), option("b1", beta))
        let step = await next(play, alpha, isInUse: true)
        XCTAssertEqual(step, "open b1")
        XCTAssertEqual(failed, [])
        XCTAssertEqual(play.closedProviderIDs, [alpha.id.uuidString])
    }

    func testACopyOfAnotherProviderInUseClosesThatOne() async {
        let play = play(option("a1", alpha), option("b1", beta), option("a2", alpha))
        let step = await next(play, beta, isInUse: true)
        XCTAssertEqual(step, "open a2")
        XCTAssertEqual(play.closedProviderIDs, [beta.id.uuidString])
        XCTAssertEqual(failed, [])
    }

    func testAChannelThatDoesNotResolveIsSkippedAndCounts() async {
        host.answers = ["a2": .empty, "a3": .failure]
        let play = play(option("a1", alpha), option("a2", alpha), option("a3", alpha), option("a4", alpha))
        let step = await next(play, alpha)
        XCTAssertEqual(step, "give up", "three channels in all")
        XCTAssertEqual(host.calls, ["resolve a2", "resolve a3"])
        XCTAssertEqual(failed, ["a1", "a2", "a3"])
    }

    func testThreeChannelsAtMost() async {
        let play = play(option("a1", alpha), option("b1", beta), option("c1", gamma), option("a2", alpha))
        var steps: [String] = []
        for source in [alpha, beta, gamma] { steps.append(await next(play, source)) }
        XCTAssertEqual(steps, ["open b1", "open c1", "give up"])
    }

    func testAnAnswerThePlayerDroppedIsNotTheOpenChannel() async {
        let play = play(option("a1", alpha), option("b1", beta), option("c1", gamma))
        let dropped = await next(play, alpha, opens: false)
        XCTAssertEqual(dropped, "open b1")
        let again = await next(play, alpha)
        XCTAssertEqual(again, "open b1", "it never played, so it has not failed")
        XCTAssertEqual(failed, ["a1"])
    }

    func testChannelsThatFailedBeforeThePressAreSkipped() async {
        memory.markFailed("a2", gameID: "1", profileID: profile.id, now: feed.now)
        let play = play(option("a1", alpha), option("a2", alpha), option("a3", alpha))
        let step = await next(play, alpha)
        XCTAssertEqual(step, "open a3")
    }

    // MARK: The game is over

    func testAGameThatIsOverOpensNothing() async throws {
        feed[nflPath] = SportsFeedText.games(SportsFeedText.game("1", .finished, "2026-11-21T19:00Z", score: 7))
        let hidden = await next(play(option("a1", alpha), option("a2", alpha)), alpha)
        XCTAssertEqual(hidden, "ended -")
        XCTAssertEqual(failed, [])
        XCTAssertEqual(host.calls, [])
        try XCTUnwrap(SportsSettingsStore(profileID: profile.id)).setShowsScoreSpoilers(true)
        let shown = await next(play(option("a1", alpha), option("a2", alpha)), alpha)
        XCTAssertEqual(shown, "ended Team 1 7 – Team 2 7")
    }

    // MARK: Cancelled

    func testACancelledQuestionOpensAndMarksNothingMore() async {
        feed.holdsRequests = true
        let reading = play(option("a1", alpha), option("a2", alpha))
        let first = Task { await self.next(reading, self.alpha, isInUse: true) }
        await waitUntil("the score") { self.feed.held.contains(self.nflPath) }
        first.cancel()
        let duringRead = await first.value
        XCTAssertEqual(duringRead, "give up")
        XCTAssertEqual(host.calls, [])
        feed.holdsRequests = false

        for answer in [SportsPlaybackHostFake.Answer.stream, .empty] {
            host.answers["b1"] = answer
            host.held = ["resolve"]
            let resolving = play(option("a1", alpha), option("b1", beta), option("c1", gamma))
            let second = Task { await self.next(resolving, self.alpha, isInUse: true) }
            await waitUntil("resolving") { self.host.isHolding }
            let before = host.calls
            second.cancel()
            host.release()
            let duringResolve = await second.value
            XCTAssertEqual(duringResolve, "give up")
            XCTAssertEqual(host.calls, before)
            XCTAssertEqual(failed, [])
        }
    }

    // MARK: Streams that ended

    /// A clock that goes on only while something waits.
    @MainActor private final class Uptime {
        var now: TimeInterval = 100
        var slept = 0
        /// Runs in a wait.
        var onSleep: () -> Void = {}

        func sleep(_ seconds: TimeInterval) {
            now += seconds
            slept += 1
            onSleep()
        }
    }

    func testWithoutAStopThereIsNoWait() async {
        let clock = Uptime()
        let stops = SportsStreamStops(now: { clock.now })
        var settled: [TimeInterval] = []
        await stops.wait(guideStop: { nil }, settle: { settled.append($0) }, sleep: { clock.sleep($0) })
        XCTAssertEqual(settled, [])
        XCTAssertEqual(clock.slept, 0)
    }

    func testTheLaterOfBothStopsIsWaitedForAndOneDuringTheWaitAgain() async {
        let clock = Uptime()
        let stops = SportsStreamStops(now: { clock.now })
        stops.note()
        var settled: [TimeInterval] = []
        await stops.wait(
            guideStop: { 90 },
            settle: { stop in
                settled.append(stop)
                guard settled.count == 1 else { return }
                clock.now += 1
                stops.note()
            },
            sleep: { clock.sleep($0) }
        )
        XCTAssertEqual(settled, [100, 101])
        settled = []
        await stops.wait(guideStop: { 105 }, settle: { settled.append($0) }, sleep: { clock.sleep($0) })
        XCTAssertEqual(settled, [105])
    }

    func testAPlayerThatLeavesIsWaitedForUpToTheCap() async {
        let clock = Uptime()
        let stops = SportsStreamStops(now: { clock.now })
        stops.playerIsLeaving()
        clock.onSleep = {
            guard clock.slept == 3 else { return }
            stops.note()
            stops.playerHasLeft()
        }
        var settled: [TimeInterval] = []
        await stops.wait(guideStop: { nil }, settle: { settled.append($0) }, sleep: { clock.sleep($0) })
        XCTAssertEqual(clock.slept, 3)
        XCTAssertEqual(settled, [clock.now], "its stream ended as it left")

        clock.onSleep = {}
        stops.playerIsLeaving()
        let start = clock.now
        await stops.wait(guideStop: { nil }, settle: { settled.append($0) }, sleep: { clock.sleep($0) })
        XCTAssertEqual(clock.now, start + SportsStreamStops.leavingCap, accuracy: 0.1)
    }

    func testARefusalIsMeasuredFromTheLaterStopOnlyForSports() {
        let clock = Uptime()
        let stops = SportsStreamStops(now: { clock.now })
        XCTAssertNil(stops.stop(before: 102, guideStop: nil, isFromSports: true))
        XCTAssertEqual(stops.stop(before: 102, guideStop: 90, isFromSports: true), 90)
        stops.note()
        XCTAssertEqual(stops.stop(before: 102, guideStop: nil, isFromSports: true), 100)
        XCTAssertEqual(stops.stop(before: 102, guideStop: 90, isFromSports: true), 100)
        XCTAssertEqual(stops.stop(before: 102, guideStop: 101, isFromSports: true), 101)
        XCTAssertEqual(stops.stop(before: 99, guideStop: 90, isFromSports: true), 90, "stopped after the open")
        XCTAssertNil(stops.stop(before: 102, guideStop: nil, isFromSports: false))
        XCTAssertEqual(stops.stop(before: 102, guideStop: 90, isFromSports: false), 90)
    }

    func testACancelledWaitEnds() async {
        let clock = Uptime()
        let stops = SportsStreamStops(now: { clock.now })
        stops.note()
        stops.playerIsLeaving()
        var settled = 0
        var task: Task<Void, Never>?
        clock.onSleep = { task?.cancel() }
        task = Task { await stops.wait(guideStop: { nil }, settle: { _ in settled += 1 }, sleep: { clock.sleep($0) }) }
        await task?.value
        XCTAssertEqual(clock.slept, 1)
        XCTAssertEqual(settled, 0)
    }
}
