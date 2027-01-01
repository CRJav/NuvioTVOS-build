import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T14: what a fight page reads and when, what it shows of a category, its window, and playing a replay. Feeds, clock, the
/// search for replays and the app's side are stand-ins; all fights are made up.
@MainActor
final class SportsFightPageTests: XCTestCase {
    private typealias Fake = SportsFightReplaysFake

    private let feed = SportsFeedFake()
    private let search = SportsFightReplaysFake()
    private let host = SportsPlaybackHostFake()
    private var profile: FilmTestProfile!
    private let all: [FightCategory] = [.ufc, .ufcPPV, .pflBellator, .oneFC, .oneFridayFights, .bkfc]
    private let calendarPath = "mma/ufc/scoreboard"
    private let wwePath = "eventsnextleague.php?id=4444"

    /// Two cards that are over and two to come.
    override func setUp() async throws {
        profile = FilmTestProfile()
        let ufc = [("UFC 333: Old", "2026-11-15"), ("UFC 334: Late", "2026-11-19"), ("UFC 335: Soon", "2026-11-28")]
        feed[calendarPath] = SportsFeedText.calendar(
            (name: ufc[0].0, start: "\(ufc[0].1)T23:00Z"), (name: ufc[1].0, start: "\(ufc[1].1)T23:00Z"),
            (name: ufc[2].0, start: "\(ufc[2].1)T23:00Z")
        )
        for (name, day) in ufc {
            feed["mma/ufc/scoreboard?dates=\(day.filter { $0 != "-" })"] = SportsFeedText.card(name, "\(day)T20:00Z")
        }
        feed["mma/pfl/scoreboard"] = SportsFeedText.calendar((name: "PFL Soon", start: "2026-11-29T23:00Z"))
        feed["mma/pfl/scoreboard?dates=20261129"] = SportsFeedText.card("PFL Soon", "2026-11-29T20:00Z")
        feed[wwePath] = SportsFeedText.events("Invented Show")
    }

    override func tearDown() async throws { profile.remove() }

    private func makeData() -> SportsData {
        let feed = feed, search = search
        return SportsData(
            profileID: profile.id, reader: feed.makeReader(), fightReplays: { await search.search($0) },
            memory: SportsSessionMemory(), now: { feed.now }, sleep: { try await feed.sleep($0) },
            zone: { TimeZone(identifier: "America/New_York")! }
        )
    }

    private func makeModel() -> SportsScreenModel {
        let feed = feed, lineup = LineupFake()
        let model = SportsScreenModel(
            data: makeData(),
            channels: SportsChannels(
                profileID: profile.id, now: { feed.now }, sleep: { try await feed.sleep($0) }, makeLineup: { lineup }
            ),
            recorder: SportsRecorderFake(), memory: SportsSessionMemory(), now: { feed.now }
        )
        model.opener.host = host
        return model
    }

    private func loaded(_ model: SportsScreenModel, line: UInt = #line) async {
        await waitUntil("the page", line: line) { !model.data.isLoading }
    }

    /// A shown page, read to the end.
    private func openPage(_ posterKey: String = "mma") async -> SportsScreenModel {
        let model = makeModel()
        model.open(.sport(posterKey: posterKey))
        model.setShown(true)
        await loaded(model)
        _ = model.takeFocusRequest()
        return model
    }

    // MARK: What lands

    func testTheCardsArriveBeforeTheReplays() async {
        search.isHeld = true
        search.found = [Fake.replay("UFC 333 (2026)")]
        let model = makeModel()
        model.open(.sport(posterKey: "mma"))
        model.setShown(true)
        await waitUntil("the cards") { !model.upcomingFightCards.isEmpty }
        XCTAssertEqual(model.upcomingFightCards.map(\.name), ["UFC 335: Soon", "PFL Soon"])
        XCTAssertEqual(model.data.fights.recent.map(\.name), ["UFC 333: Old", "UFC 334: Late"])
        XCTAssertEqual(model.fightCardsWithoutReplay, [], "nobody knows yet")
        XCTAssertTrue(model.data.isLoading)
        search.isHeld = false
        await loaded(model)
        XCTAssertEqual(model.fightReplays.map(\.title), ["UFC 333 (2026)"])
        XCTAssertEqual(model.fightCardsWithoutReplay.map(\.name), ["UFC 334: Late"])
        XCTAssertEqual(search.asked, [all])
        XCTAssertTrue(model.data.status.isComplete)
        model.setShown(false)
    }

    func testTheReplaysDoNotWaitForTheCards() async {
        feed.holdsRequests = true
        let model = makeModel()
        model.open(.sport(posterKey: "mma"))
        model.setShown(true)
        await waitUntil("both are asked") { self.search.asked.count == 1 && self.feed.held.contains(self.calendarPath) }
        XCTAssertTrue(model.data.isLoading)
        feed.holdsRequests = false
        feed.release()
        await loaded(model)
        model.setShown(false)
    }

    func testCardsWithoutAReplayAreNewestFirst() async {
        let model = await openPage()
        XCTAssertEqual(model.fightCardsWithoutReplay.map(\.name), ["UFC 334: Late", "UFC 333: Old"])
        model.setShown(false)
    }

    func testARefreshKeepsTheReplaysUntilTheNewOnesAreThere() async {
        search.found = [Fake.replay("UFC 333")]
        let model = await openPage()
        search.isHeld = true
        search.found = [Fake.replay("UFC 334")]
        feed[calendarPath] = SportsFeedText.calendar(
            (name: "UFC 333: Old", start: "2026-11-15T23:00Z"), (name: "UFC 334: Late", start: "2026-11-19T23:00Z")
        )
        model.data.refresh()
        await waitUntil("the new cards") { model.upcomingFightCards.map(\.name) == ["PFL Soon"] }
        XCTAssertTrue(model.data.isLoading)
        XCTAssertEqual(model.fightReplays.map(\.title), ["UFC 333"])
        XCTAssertEqual(model.fightCardsWithoutReplay.map(\.name), ["UFC 334: Late"])
        search.isHeld = false
        await loaded(model)
        XCTAssertEqual(model.fightReplays.map(\.title), ["UFC 334"])
        XCTAssertEqual(model.fightCardsWithoutReplay.map(\.name), ["UFC 333: Old"])
        model.setShown(false)
    }

    func testLeavingThePageEndsTheSearch() async {
        search.isHeld = true
        search.found = [Fake.replay("UFC 333")]
        let model = makeModel()
        model.open(.sport(posterKey: "mma"))
        model.setShown(true)
        await waitUntil("the cards") { !model.upcomingFightCards.isEmpty }
        model.open(.myTeams)
        await waitUntil("cancelled") { self.search.cancelled == 1 }
        await loaded(model)
        await settle()
        XCTAssertEqual(model.data.fights, SportsFightPage())
        XCTAssertEqual(search.asked.count, 1)
        model.setShown(false)
    }

    // MARK: Not asked again

    func testNoTimerReadsFightsAgain() async {
        let data = makeData()
        data.open(.fight(posterKey: "mma"))
        await waitUntil("the page") { !data.isLoading }
        let asked = feed.asked
        feed.now += 24 * 3600
        data.readIfDue()
        XCTAssertFalse(data.isLoading)
        // And by the loop itself.
        await waitUntil("the loop waits") { self.feed.held == ["wait 60"] }
        feed.release("wait 60")
        await waitUntil("the loop waits again") { self.feed.held == ["wait 60"] }
        XCTAssertFalse(data.isLoading)
        XCTAssertEqual(feed.asked, asked)
        XCTAssertEqual(search.asked.count, 1)
        data.close()
    }

    func testAFinishedLoadIsNotRepeatedAfterAPlayerOrTheBackground() async {
        let model = await openPage()
        let asked = feed.asked
        for (leave, comeBack) in [
            ({ model.setCovered(true) }, { model.setCovered(false) }), ({ model.setInFront(false) }, { model.setInFront(true) }),
        ] {
            leave()
            feed.now += 24 * 3600
            comeBack()
            XCTAssertFalse(model.data.isLoading)
            await settle()
        }
        XCTAssertEqual(feed.asked, asked)
        XCTAssertEqual(search.asked.count, 1)

        // One that did not finish starts over.
        search.isHeld = true
        model.data.refresh()
        await waitUntil("searching") { self.search.asked.count == 2 }
        model.setCovered(true)
        XCTAssertFalse(model.data.isLoading)
        search.isHeld = false
        model.setCovered(false)
        XCTAssertTrue(model.data.isLoading)
        await loaded(model)
        XCTAssertEqual(search.asked.count, 3)
        model.setShown(false)
    }

    func testARefreshDoesNotForceTheSportsDB() async {
        let model = await openPage("wwe")
        XCTAssertEqual(feed.asked, [wwePath])
        model.data.refresh()
        await loaded(model)
        XCTAssertEqual(feed.asked, [wwePath])
        XCTAssertEqual(search.asked, [[.wwe], [.wwe]])
        XCTAssertEqual(model.fightEvents.map(\.title), ["Invented Show"])
        model.setShown(false)
    }

    // MARK: Categories

    func testACategoryOnlyShowsFewer() async {
        search.found = [
            Fake.replay("UFC 300", added: 100), Fake.replay("UFC 302", added: 900, isBeta: true),
            Fake.replay("UFC PPV 1", in: "UFC PPV", added: 300), Fake.replay("PFL 5", in: "PFL/Bellator", added: 200),
        ]
        let model = await openPage()
        let asked = feed.asked
        XCTAssertNil(model.choice.fightCategory)
        XCTAssertEqual(model.fightReplays.map(\.title), ["UFC PPV 1", "PFL 5", "UFC 300", "UFC 302"])

        model.choose(fightCategory: .ufc)
        XCTAssertEqual(model.fightReplays.map(\.title), ["UFC 300", "UFC 302"])
        XCTAssertEqual(model.upcomingFightCards.map(\.name), ["UFC 335: Soon"])
        XCTAssertEqual(model.fightCardsWithoutReplay.count, 2)
        model.choose(fightCategory: .pflBellator)
        XCTAssertEqual(model.fightReplays.map(\.title), ["PFL 5"])
        XCTAssertEqual(model.upcomingFightCards.map(\.name), ["PFL Soon"])
        XCTAssertEqual(model.fightCardsWithoutReplay, [])
        model.choose(fightCategory: .bkfc)
        XCTAssertEqual(model.fightReplays, [])
        XCTAssertEqual(model.upcomingFightCards, [])

        XCTAssertFalse(model.data.isLoading)
        await settle()
        XCTAssertEqual(feed.asked, asked)
        XCTAssertEqual(search.asked.count, 1)

        // Every visit starts with all.
        model.open(.sport(posterKey: "boxing"))
        XCTAssertNil(model.choice.fightCategory)
        model.setShown(false)
    }

    func testAtMostThreeEventsAreShown() async {
        let rows = (1...5).map { #"{"strEvent":"Show \#($0)","strTimestamp":"2026-11-28T20:00:00"}"# }
        feed[wwePath] = #"{"events":[\#(rows.joined(separator: ","))]}"#
        let model = await openPage("wwe")
        XCTAssertEqual(model.fightEvents.map(\.title), ["Show 1", "Show 2", "Show 3"])
        model.setShown(false)
    }

    // MARK: Keys and the window

    func testTheKeysOfAFightPageAreDistinct() {
        let start = feed.now
        let cards = [
            FightCard(leagueKey: "mma/ufc", name: "UFC Fight Night", start: start),
            FightCard(leagueKey: "mma/ufc", name: "UFC Fight Night", start: start + 86400),
            FightCard(leagueKey: "mma/pfl", name: "UFC Fight Night", start: start),
        ]
        let events = [start, nil].map { TheSportsDBFeed.Event(title: "UFC Fight Night", start: $0, isTimeKnown: false) }
        let replays = [Fake.replay("UFC Fight Night"), Fake.replay("UFC Fight Night", isBeta: true)]
        let keys = cards.map(SportsFocusKey.fightCard) + events.map(SportsFocusKey.fightEvent)
            + replays.map(SportsFocusKey.fightReplay)
        XCTAssertEqual(Set(keys).count, 7)
        XCTAssertEqual(SportsFocusKey.fightCard(cards[0]), keys[0])
    }

    func testACardOpensItsWindowAndTheHighlightReturnsToIt() async throws {
        let model = await openPage()
        let card = try XCTUnwrap(model.upcomingFightCards.first)
        model.openFightCard(card)
        XCTAssertEqual(model.window, .fightCard(card, openerKey: .fightCard(card)))
        XCTAssertFalse(model.mayOpenPlayer)
        model.openFightCard(model.upcomingFightCards[1])
        XCTAssertEqual(model.window, .fightCard(card, openerKey: .fightCard(card)), "a second press")
        XCTAssertTrue(model.back())
        XCTAssertNil(model.window)
        XCTAssertEqual(model.takeFocusRequest(), .fightCard(card))
        model.setShown(false)
    }

    // MARK: Playing a replay

    private let replay = Fake.replay("UFC 333: Stone beats Marsh").id.replay

    private func finished(_ model: SportsScreenModel, line: UInt = #line) async {
        await waitUntil("finished", line: line) { !model.opener.isRunning }
    }

    func testAReplayPlaysUnderTheCallersTitleFromItsPlace() async throws {
        let places = try XCTUnwrap(SportsReplayPlaces(profileID: profile.id))
        places.note(replay.placeKey, position: 600, duration: 6000, now: feed.now)
        host.places = places
        let model = await openPage()
        model.opener.play(replay, title: "Stone vs Marsh")
        XCTAssertEqual(model.opener.findingGameID, replay.placeKey)
        await finished(model)
        XCTAssertEqual(host.calls, ["end all", "film", "wait", "open film"])
        XCTAssertEqual(host.film?.title, "Stone vs Marsh")
        XCTAssertEqual(host.film?.resumeFrom, 600)
        XCTAssertEqual(SportsFilm.placeKey(ofMetaID: host.film?.metaID), replay.placeKey)
        XCTAssertFalse(model.opener.hasPlaybackError)
        model.setShown(false)
    }

    func testTheSameReplayAgainGoesOnAndAnotherTakesOver() async {
        host.held = ["film"]
        let model = await openPage()
        model.opener.play(replay, title: "One")
        await waitUntil("looking") { self.host.isHolding }
        model.opener.play(replay, title: "One")
        await settle()
        XCTAssertEqual(host.calls, ["end all", "film"])

        model.opener.play(Fake.replay("UFC 334").id.replay, title: "Two")
        await waitUntil("looking for the second") { self.host.calls.count == 4 }
        host.release()
        await finished(model)
        XCTAssertEqual(host.calls.filter { $0 == "open film" }.count, 1)
        XCTAssertEqual(host.film?.title, "Two")
        model.setShown(false)
    }

    func testAReplayOpensNothingLateOrWithoutPermission() async {
        let interruptions: [(String, @MainActor (SportsScreenModel) -> Void)] = [
            ("another page", { $0.open(.start) }), ("another category", { $0.choose(fightCategory: .ufc) }),
            ("another tab", { $0.setShown(false) }), ("Back", { XCTAssertTrue($0.back()) }),
            ("not allowed", { _ in self.host.mayOpen = false }),
        ]
        for moment in ["film", "wait"] {
            for (what, interrupt) in interruptions {
                host.mayOpen = true
                host.held = [moment]
                let model = await openPage()
                model.opener.play(replay, title: "One")
                await waitUntil("\(moment)") { self.host.isHolding }
                let before = host.calls
                interrupt(model)
                host.release()
                await finished(model)
                await settle()
                XCTAssertEqual(host.calls, before, "\(what) during \(moment)")
                XCTAssertFalse(model.opener.hasPlaybackError, what)
                model.setShown(false)
            }
        }
        let model = await openPage()
        let before = host.calls
        host.mayOpen = false
        model.opener.play(replay, title: "One")
        XCTAssertFalse(model.opener.isRunning)
        XCTAssertEqual(host.calls, before)
        model.setShown(false)
    }

    func testAReplayWithoutAStreamIsAnError() async {
        for answer in [SportsPlaybackHostFake.Answer.empty, .failure] {
            host.filmAnswer = answer
            let model = await openPage()
            model.opener.play(replay, title: "One")
            await finished(model)
            XCTAssertTrue(model.opener.hasPlaybackError)
            XCTAssertNil(host.film)
            model.choose(fightCategory: .ufc)
            XCTAssertFalse(model.opener.hasPlaybackError, "it goes with the page")
            model.setShown(false)
        }
    }
}
