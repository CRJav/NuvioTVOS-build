import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T10: the live card of the start page and what the page asks the feeds for. Feeds, clock, waits and channels are stand-ins;
/// all teams are made up.
@MainActor
final class SportsLiveCardTests: XCTestCase {
    /// The card's waits: each lasts a moment, and moves the clock while `pass` is on. Called from any task.
    private final class CardWaits: @unchecked Sendable {
        private let lock = NSLock()
        private var _pass = false
        private var _waited: [TimeInterval] = []

        var pass: Bool {
            get { lock.withLock { _pass } }
            set { lock.withLock { _pass = newValue } }
        }
        var waited: [TimeInterval] { lock.withLock { _waited } }

        func wait(_ seconds: TimeInterval, _ feed: SportsFeedFake) async throws {
            let passes = lock.withLock {
                _waited.append(seconds)
                return _pass
            }
            if passes { feed.now += seconds }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    /// While `isRestless` the locks change at every look, so that a search starts over and over and never answers.
    @MainActor private final class Lineup: SportsLineup {
        let base = LineupFake()
        var isRestless = false
        private(set) var turns = 0

        var lineupRevision: Int { base.lineupRevision + turns }
        var isFirstLoadRunning: Bool { base.isFirstLoadRunning }
        var sportsPicture: SportsLineupPicture {
            var picture = base.sportsPicture
            if isRestless {
                turns += 1
                picture.access.hiddenChannelIDs = ["turn \(turns)"]
            }
            return picture
        }
        func beginSportsReading() { base.beginSportsReading() }
        func endSportsReading() { base.endSportsReading() }
        func refreshChannelNames(olderThan age: TimeInterval) async -> Bool { await base.refreshChannelNames(olderThan: age) }
        func refreshGuideForSportsIfDue(now: Date) { base.refreshGuideForSportsIfDue(now: now) }
    }

    @MainActor private struct Stage {
        let feed = SportsFeedFake()
        let waits = CardWaits()
        let lineup = Lineup()
        let memory = SportsSessionMemory()
        let model: SportsScreenModel
        var card: SportsLiveCard { model.liveCard }

        init(profileID: String) {
            let feed = feed, waits = waits, lineup = lineup
            model = SportsScreenModel(
                data: SportsData(
                    profileID: profileID, reader: feed.makeReader(), memory: memory, now: { feed.now },
                    sleep: { try await feed.sleep($0) }, zone: { TimeZone(identifier: "America/New_York")! }
                ),
                channels: SportsChannels(
                    profileID: profileID, now: { feed.now }, sleep: { try await feed.sleep($0) }, makeLineup: { lineup }
                ),
                recorder: SportsRecorderFake(), memory: memory, now: { feed.now },
                // The model's own waits are longer.
                sleep: { $0 < 1 ? try await waits.wait($0, feed) : try await feed.sleep($0) }
            )
        }

        func loaded(line: UInt = #line) async { await waitUntil("loaded", line: line) { !model.data.isLoading } }

        /// The page's next step, a minute later.
        func nextMinute(line: UInt = #line) async {
            feed.now += 60
            model.data.readIfDue()
            XCTAssertTrue(model.data.isLoading, line: line)
            await loaded(line: line)
            await settle()
        }

        func shows(_ id: String, line: UInt = #line) async {
            await waitUntil("game \(id)", line: line) { card.game?.id == id }
        }
    }

    private var profile: FilmTestProfile!
    private let alpha = LineupFake.source("Alpha")
    private let nfl = "football/nfl/scoreboard?dates=20261121", nhl = "hockey/nhl/scoreboard?dates=20261121"
    private let soccer = "soccer/all/scoreboard?dates=20261121&limit=1000"
    private let soccerNextDay = "soccer/all/scoreboard?dates=20261122&limit=1000"
    private let teams: [String: (away: String, home: String)] = [
        "a": ("Otters", "Herons"), "b": ("Badgers", "Foxes"), "c": ("Walruses", "Goats"),
    ]

    override func setUp() async throws { profile = FilmTestProfile() }
    override func tearDown() async throws { profile.remove() }

    private func settings() throws -> SportsSettingsStore { try XCTUnwrap(SportsSettingsStore(profileID: profile.id)) }

    /// Game `a`, `b` or `c`.
    private func text(
        _ id: String, _ state: SportsFeedText.State = .live, _ start: String = "2026-11-21T19:00Z", score: Int = 0,
        soccerID: String? = nil
    ) -> String {
        SportsFeedText.game(id, state, start, score: score, teams: teams[id]!, soccerID: soccerID)
    }

    /// The name of a channel that is sure for a game.
    private func channelName(_ id: String, _ number: Int = 1) -> String {
        "Event \(number): Team \(teams[id]!.away) at Team \(teams[id]!.home)"
    }

    private func makeStage(channels: [String] = []) -> Stage {
        let stage = Stage(profileID: profile.id)
        stage.lineup.base.set([(alpha, channels.map { .init($0) })], grouped: false)
        return stage
    }

    /// Opens the start page with game `a` on, and waits until the card shows it.
    private func showA(_ stage: Stage, line: UInt = #line) async {
        stage.feed[nfl] = SportsFeedText.games(text("a", score: 7))
        stage.model.setShown(true)
        await stage.loaded(line: line)
        await stage.shows("a", line: line)
    }

    /// Lets every request but `path` go until all other posters with games have landed.
    private func land(allBut path: String, poster: String, _ stage: Stage) async {
        await waitUntil("the other posters") {
            for name in stage.feed.held where name != path && !name.hasPrefix("wait ") { stage.feed.release(name) }
            return stage.feed.held.contains(path)
                && SportsPoster.all.allSatisfy { $0.key == poster || stage.model.data.posters[$0.key] != nil }
        }
    }

    // MARK: What is asked

    /// Every league as on a Saturday afternoon: American football is on and has another game in the evening, baseball starts in ten minutes, hockey plays on Monday,
    /// basketball not this week.
    private func fillFeeds(_ feed: SportsFeedFake) {
        let none = SportsFeedText.games()
        feed[nfl] = SportsFeedText.games(text("a"), SportsFeedText.game("evening", .scheduled, "2026-11-22T01:00Z"))
        feed["football/college-football/scoreboard?dates=20261121"] =
            SportsFeedText.games(SportsFeedText.game("c1", .finished, "2026-11-21T17:00Z"))
        feed["football/college-football/scoreboard?dates=20261122"] =
            SportsFeedText.games(SportsFeedText.game("c2", .scheduled, "2026-11-22T18:00Z"))
        for day in 21...27 { feed["basketball/nba/scoreboard?dates=202611\(day)"] = none }
        feed["basketball/nba/scoreboard"] = none
        feed["baseball/mlb/scoreboard?dates=20261121"] =
            SportsFeedText.games(SportsFeedText.game("m", .scheduled, "2026-11-21T20:10Z"))
        feed[nhl] = none
        feed["hockey/nhl/scoreboard?dates=20261122"] = none
        feed["hockey/nhl/scoreboard?dates=20261123"] =
            SportsFeedText.games(SportsFeedText.game("h", .scheduled, "2026-11-24T00:00Z"))
        feed["racing/f1/scoreboard"] = #"{"events":[\#(SportsFeedText.race("r", .live, "2026-11-21T19:30Z"))]}"#
        feed[soccer] = SportsFeedText.games(text("b", soccerID: "700"))
        feed["mma/ufc/scoreboard"] = SportsFeedText.calendar(("Invented Night", "2026-11-28T23:00Z"))
        feed["mma/pfl/scoreboard"] = SportsFeedText.calendar(("Invented Final", "2026-12-05T23:00Z"))
        feed["eventsnextleague.php?id=4445"] = SportsFeedText.events("Invented Cup")
        feed["eventsnextleague.php?id=4444"] = SportsFeedText.events("Invented Show")
    }

    func testTheFirstOpenAsksExactlyWhatAndroidAsks() async {
        let stage = makeStage(channels: [channelName("a")])
        fillFeeds(stage.feed)
        stage.model.setShown(true)
        await stage.loaded()
        await stage.shows("a")
        XCTAssertEqual(stage.card.channel?.channel.name, channelName("a"))
        stage.card.update()
        await settle()
        // By hand from the Android app's `posterNext`, poster by poster.
        XCTAssertEqual(stage.feed.asked.sorted(), [
            "soccer/all/scoreboard?dates=20261121&limit=1000",
            "football/nfl/scoreboard?dates=20261121",
            "football/college-football/scoreboard?dates=20261121",
            "football/college-football/scoreboard?dates=20261122",
            "basketball/nba/scoreboard?dates=20261121",
            "basketball/nba/scoreboard?dates=20261122",
            "basketball/nba/scoreboard?dates=20261123",
            "basketball/nba/scoreboard?dates=20261124",
            "basketball/nba/scoreboard?dates=20261125",
            "basketball/nba/scoreboard?dates=20261126",
            "basketball/nba/scoreboard?dates=20261127",
            "basketball/nba/scoreboard",
            "baseball/mlb/scoreboard?dates=20261121",
            "hockey/nhl/scoreboard?dates=20261121",
            "hockey/nhl/scoreboard?dates=20261122",
            "hockey/nhl/scoreboard?dates=20261123",
            "racing/f1/scoreboard",
            "eventsnextleague.php?id=4445",
            "mma/ufc/scoreboard",
            "mma/pfl/scoreboard",
            "eventsnextleague.php?id=4444",
        ].sorted())
        stage.model.setShown(false)
    }

    func testAMinuteLaterOnlyLeaguesWithAGameOnOrAboutToStartAreReadAgain() async {
        let stage = makeStage(channels: [channelName("a")])
        fillFeeds(stage.feed)
        stage.model.setShown(true)
        await stage.loaded()
        await stage.shows("a")
        stage.feed.takeAsked()
        let active = [
            "soccer/all/scoreboard?dates=20261121&limit=1000", "football/nfl/scoreboard?dates=20261121",
            "baseball/mlb/scoreboard?dates=20261121", "racing/f1/scoreboard",
        ]
        await stage.nextMinute()
        XCTAssertEqual(stage.feed.takeAsked().sorted(), active.sorted())
        guard case .game(let on) = stage.model.data.posters["nfl"]?.next else { return XCTFail("no game") }
        XCTAssertEqual(on.state, .live)

        // It ends; the evening's is next.
        stage.feed[nfl] = SportsFeedText.games(
            text("a", .finished), SportsFeedText.game("evening", .scheduled, "2026-11-22T01:00Z")
        )
        await stage.nextMinute()
        XCTAssertEqual(stage.feed.takeAsked().sorted(), active.sorted())
        guard case .game(let next) = stage.model.data.posters["nfl"]?.next else { return XCTFail("no game") }
        XCTAssertEqual(next.id, "evening")
        XCTAssertEqual(next.state, .scheduled)

        await stage.nextMinute()
        XCTAssertEqual(stage.feed.takeAsked().sorted(), active.filter { !$0.hasPrefix("football") }.sorted())
        stage.model.setShown(false)
    }

    func testASoccerGameStaysOverMidnightUntilItEnds() async {
        let stage = makeStage()
        let feed = stage.feed
        // 23:30 in New York.
        feed.now = ESPNSportsFeed.date(from: "2026-11-22T04:30Z")!
        feed[soccer] = SportsFeedText.games(text("a", .live, "2026-11-22T03:30Z", soccerID: "700"))
        feed[soccerNextDay] = SportsFeedText.games(text("b", .scheduled, "2026-11-22T15:00Z", soccerID: "700"))
        func soccerAsked() -> [String] { feed.takeAsked().filter { $0.hasPrefix("soccer/") }.sorted() }
        stage.model.setShown(true)
        await stage.loaded()
        await stage.shows("a")
        XCTAssertEqual(soccerAsked(), [soccer])

        feed.now += 1800
        await stage.nextMinute()
        XCTAssertEqual(soccerAsked(), [soccer, soccerNextDay])
        XCTAssertEqual(stage.model.data.posters["futbol"]?.games.map(\.id), ["a", "b"])
        XCTAssertEqual(stage.model.data.posters["futbol"]?.next, stage.card.game.map { .game($0) })
        XCTAssertEqual(stage.card.game?.id, "a")

        feed[soccer] = SportsFeedText.games(text("a", .finished, "2026-11-22T03:30Z", soccerID: "700"))
        await stage.nextMinute()
        XCTAssertEqual(soccerAsked(), [soccer], "the other day has nothing on")
        XCTAssertNil(stage.card.game)
        stage.model.data.refresh()
        await stage.loaded()
        XCTAssertEqual(soccerAsked(), [soccerNextDay], "the day before is over")
        stage.model.setShown(false)
    }

    func testAFirstOpenAfterMidnightAsksOneSoccerDay() async {
        let stage = makeStage()
        stage.feed.now = ESPNSportsFeed.date(from: "2026-11-22T05:30Z")!
        stage.model.setShown(true)
        await stage.loaded()
        XCTAssertEqual(stage.feed.asked.filter { $0.hasPrefix("soccer/") }, [soccerNextDay])
        stage.model.setShown(false)
    }

    // MARK: The poster of the card's game

    private let nflNextDay = "football/nfl/scoreboard?dates=20261122", nhlNextDay = "hockey/nhl/scoreboard?dates=20261122"

    /// The game the poster shows beside the card.
    private func posterGame(_ key: String, _ stage: Stage) -> String? {
        switch SportsPosterLine(stage.model.data.posters[key], without: stage.card.game?.id) {
        case .live(let game), .game(let game): game.id
        default: nil
        }
    }

    /// Game `a` is the only one today, the next day has `later`. Waits until only the next day is still held.
    private func openWithALaterGame(_ stage: Stage) async {
        stage.feed[nfl] = SportsFeedText.games(text("a"))
        stage.feed[nflNextDay] = SportsFeedText.games(SportsFeedText.game("later", .scheduled, "2026-11-22T18:00Z"))
        stage.feed.holdsRequests = true
        stage.model.setShown(true)
        await land(allBut: nflNextDay, poster: "none", stage)
    }

    func testThePosterAndTheCardChangeInOneStep() async {
        let stage = makeStage()
        await openWithALaterGame(stage)
        await settle()
        XCTAssertNil(stage.card.game, "the later day is not there yet")
        XCTAssertEqual(posterGame("nfl", stage), "a")
        stage.feed.release(nflNextDay)
        await stage.shows("a")
        XCTAssertEqual(posterGame("nfl", stage), "later")

        // A minute later it is read again, and stays while it is.
        stage.feed.takeAsked()
        stage.feed.now += 60
        stage.model.data.readIfDue()
        await waitUntil("the day") { stage.feed.held.contains(nfl) }
        XCTAssertEqual(posterGame("nfl", stage), "later")
        stage.feed.holdsRequests = false
        stage.feed.release()
        await stage.loaded()
        XCTAssertEqual(posterGame("nfl", stage), "later")
        XCTAssertEqual(stage.feed.count(nflNextDay), 0)
        stage.model.setShown(false)
    }

    func testASlowLaterDayHoldsTheCardFourSecondsAtMost() async {
        let stage = makeStage()
        stage.waits.pass = true
        await openWithALaterGame(stage)
        await stage.shows("a")
        XCTAssertNil(posterGame("nfl", stage), "the sport alone, never the card's game")
        stage.feed.release(nflNextDay)
        await waitUntil("the later game") { posterGame("nfl", stage) == "later" }
        stage.model.setShown(false)
    }

    func testAFailedLaterDayLeavesTheSportAlone() async {
        let stage = makeStage()
        await showA(stage)
        XCTAssertNil(posterGame("nfl", stage))
        XCTAssertEqual(stage.feed.count(nflNextDay), 1)
        stage.model.setShown(false)
    }

    func testThePostersFollowTheCardToItsNextGame() async {
        let stage = makeStage()
        stage.feed[nflNextDay] = SportsFeedText.games(SportsFeedText.game("later", .scheduled, "2026-11-22T18:00Z"))
        stage.feed[nhlNextDay] = SportsFeedText.games(SportsFeedText.game("hockey", .scheduled, "2026-11-22T18:00Z"))
        stage.feed[nhl] = SportsFeedText.games(text("c"))
        await showA(stage)
        XCTAssertEqual(posterGame("nfl", stage), "later")
        XCTAssertEqual(posterGame("nhl", stage), "c")
        XCTAssertEqual(stage.feed.count(nhlNextDay), 0, "its game is not on the card")

        stage.feed[nfl] = SportsFeedText.games(text("a", .finished))
        await stage.nextMinute()
        await stage.shows("c")
        XCTAssertEqual(posterGame("nfl", stage), "later")
        XCTAssertEqual(posterGame("nhl", stage), "hockey")

        stage.feed[nhl] = SportsFeedText.games(text("c", .finished))
        await stage.nextMinute()
        XCTAssertNil(stage.card.game)
        XCTAssertNil(stage.model.data.largeCardGameID)
        XCTAssertEqual(posterGame("nhl", stage), "hockey")
        stage.model.setShown(false)
    }

    func testAChoiceThatIsCutOffLeavesNoGameBehind() async {
        let stage = makeStage()
        await openWithALaterGame(stage)
        XCTAssertEqual(stage.model.data.largeCardGameID, "a")
        stage.model.setCovered(true)
        await settle()
        XCTAssertNil(stage.model.data.largeCardGameID)
        XCTAssertNil(stage.card.game)
        stage.model.setShown(false)
    }

    // MARK: Choosing a game

    func testItWaitsForEveryPoster() async throws {
        let stage = makeStage()
        try settings().setStarredSoccerLeagues(["soccer/eng.1"])
        stage.feed[nfl] = SportsFeedText.games(text("a"))
        stage.feed[soccer] = SportsFeedText.games(text("b", soccerID: "700"))
        stage.feed.holdsRequests = true
        stage.model.setShown(true)
        await land(allBut: soccer, poster: "futbol", stage)
        await settle()
        XCTAssertNotNil(stage.model.data.posters["nfl"])
        XCTAssertNil(stage.card.game, "soccer is missing")
        stage.feed.release(soccer)
        await waitUntil("a game") { stage.card.game != nil }
        XCTAssertEqual(stage.card.game?.id, "b", "the better one, which landed last")
        XCTAssertEqual(Set(stage.waits.waited), [0.5])
        stage.model.setShown(false)
    }

    func testItWaitsForTheFirstLoadOfTheChannels() async {
        let stage = makeStage(channels: [channelName("a")])
        stage.lineup.base.isFirstLoadRunning = true
        stage.feed[nfl] = SportsFeedText.games(text("a"))
        stage.model.setShown(true)
        await stage.loaded()
        await settle()
        XCTAssertNil(stage.card.game)
        stage.lineup.base.isFirstLoadRunning = false
        await stage.shows("a")
        XCTAssertNotNil(stage.card.channel)
        stage.model.setShown(false)
    }

    func testAPosterThatCouldNotBeReadIsNotWaitedFor() async {
        let stage = makeStage()
        // Every other poster fails, and the clock stands still.
        await showA(stage)
        XCTAssertTrue(stage.model.data.hasLandedAllGames)
        stage.model.data.refresh()
        XCTAssertFalse(stage.model.data.hasLandedAllGames, "a new load")
        stage.model.setShown(false)
    }

    func testItWaitsFourSecondsAtMost() async {
        let stage = makeStage()
        stage.waits.pass = true
        stage.lineup.base.isFirstLoadRunning = true
        stage.feed[nfl] = SportsFeedText.games(text("a"))
        stage.feed.holdsRequests = true
        stage.model.setShown(true)
        await land(allBut: soccer, poster: "futbol", stage)
        await stage.shows("a")
        XCTAssertEqual(stage.waits.waited, Array(repeating: 0.5, count: 8))
        XCTAssertNil(stage.card.channel)
        stage.model.setShown(false)
    }

    func testAGameWithASureChannelIsPreferred() async {
        let stage = makeStage(channels: [channelName("b")])
        stage.feed[nfl] = SportsFeedText.games(text("a"))
        stage.feed[nhl] = SportsFeedText.games(text("b"))
        stage.model.setShown(true)
        await stage.shows("b")
        XCTAssertEqual(stage.card.channel?.channel.name, channelName("b"))
        stage.model.setShown(false)
    }

    func testWithoutAGameOnThereIsNone() async {
        let stage = makeStage(channels: [channelName("a")])
        stage.feed[nfl] = SportsFeedText.games(text("a", .scheduled, "2026-11-21T20:05Z"))
        stage.model.setShown(true)
        await stage.loaded()
        await settle()
        XCTAssertNil(stage.card.game)
        XCTAssertEqual(stage.waits.waited, [])
        stage.feed[nfl] = SportsFeedText.games(text("a", .live, "2026-11-21T20:05Z"))
        await stage.nextMinute()
        await stage.shows("a")
        stage.model.setShown(false)
    }

    func testAGameThatEndsDuringTheChoiceIsNotShown() async {
        let stage = makeStage()
        stage.lineup.isRestless = true
        stage.feed[nfl] = SportsFeedText.games(text("a"))
        stage.feed[nhl] = SportsFeedText.games(text("b"))
        stage.model.setShown(true)
        await stage.loaded()
        await waitUntil("a search") { stage.lineup.turns > 1 }
        stage.feed[nfl] = SportsFeedText.games(text("a", .finished))
        await stage.nextMinute()
        XCTAssertNil(stage.card.game)
        stage.lineup.isRestless = false
        await waitUntil("a game") { stage.card.game != nil }
        XCTAssertEqual(stage.card.game?.id, "b")
        stage.model.setShown(false)
    }

    // MARK: A shown game

    func testItKeepsItsGameAgainstABetterOne() async throws {
        let stage = makeStage(channels: [channelName("a"), channelName("b")])
        await showA(stage)
        XCTAssertEqual(stage.card.game?.awayScore, "7")
        try settings().setFollowedTeams([
            FollowedSportsTeam(leagueKey: "hockey/nhl", teamID: "Foxes", name: "Team Foxes", logoURL: nil),
        ])
        stage.model.data.toggleStar(posterKey: "nhl")
        stage.feed[nfl] = SportsFeedText.games(text("a", score: 14))
        stage.feed[nhl] = SportsFeedText.games(text("b"))
        await stage.nextMinute()
        XCTAssertEqual(stage.model.data.posters["nhl"]?.games.map(\.id), ["b"])
        XCTAssertEqual(stage.card.game?.id, "a")
        XCTAssertEqual(stage.card.game?.awayScore, "14", "the fresh value")
        XCTAssertEqual(stage.card.channel?.channel.name, channelName("a"))
        stage.model.setShown(false)
    }

    func testAtItsEndItGoesAndTheNextOneComes() async {
        let stage = makeStage(channels: [channelName("a")])
        await showA(stage)
        stage.feed[nfl] = SportsFeedText.games(text("a", .finished))
        stage.feed[nhl] = SportsFeedText.games(text("b"))
        await stage.nextMinute()
        await stage.shows("b")
        XCTAssertNil(stage.card.channel, "that of the game before is gone")
        stage.feed[nhl] = SportsFeedText.games()
        await stage.nextMinute()
        XCTAssertNil(stage.card.game)
        stage.model.setShown(false)
    }

    func testAHeldCardStaysAtTheEndUntilItIsLeft() async {
        let stage = makeStage(channels: [channelName("a"), channelName("b")])
        await showA(stage)
        XCTAssertNotNil(stage.card.channel)
        stage.card.isHeld = true
        stage.feed[nfl] = SportsFeedText.games(text("a", .finished, score: 21))
        stage.feed[nhl] = SportsFeedText.games(text("b"))
        await stage.nextMinute()
        XCTAssertEqual(stage.card.game?.id, "a")
        XCTAssertEqual(stage.card.game?.state, .finished)
        XCTAssertEqual(stage.card.game?.awayScore, "21")
        XCTAssertNil(stage.card.channel)

        // No answer lists it any more.
        stage.feed[nfl] = SportsFeedText.games()
        stage.model.data.refresh()
        await stage.loaded()
        await settle()
        XCTAssertEqual(stage.card.game?.state, .finished)

        stage.card.isHeld = false
        XCTAssertNil(stage.card.game)
        await stage.shows("b")
        XCTAssertEqual(stage.card.channel?.channel.name, channelName("b"))
        stage.model.setShown(false)
    }

    func testItsGameSurvivesWhateverCoversThePage() async {
        let stage = makeStage(channels: [channelName("a")])
        await showA(stage)
        let model = stage.model
        let ways: [(off: () -> Void, on: () -> Void)] = [
            ({ model.setCovered(true) }, { model.setCovered(false) }),
            ({ model.setInFront(false) }, { model.setInFront(true) }),
            ({ model.setShown(false) }, { model.setShown(true) }),
            ({ model.open(.myTeams) }, { model.back() }),
        ]
        for way in ways {
            way.off()
            await settle()
            XCTAssertEqual(stage.card.game?.id, "a")
            XCTAssertNotNil(stage.card.channel)
            way.on()
            XCTAssertEqual(stage.card.game?.id, "a")
            await stage.loaded()
        }
        model.setShown(false)
    }

    // MARK: Its channel

    func testTheChannelIsTheOneAPressWouldStart() async throws {
        let stage = makeStage(channels: [channelName("a", 1), channelName("a", 2)])
        await showA(stage)
        func channel(_ name: String?, line: UInt = #line) async {
            stage.card.update()
            await waitUntil("channel \(name ?? "none")", line: line) { stage.card.channel?.channel.name == name }
        }
        await channel(channelName("a", 1))
        // The change of the setting alone updates the card.
        try settings().setChoosesChannelOnClick(true)
        await waitUntil("the list") { stage.card.channel == nil }
        let second = IPTVFavoritesStore.key(sourceID: alpha.id, channelID: LineupFake.id(alpha, channelName("a", 2)))
        stage.memory.chooseChannel(second, gameID: "a", profileID: profile.id)
        await channel(channelName("a", 2))
        stage.memory.markFailed(second, gameID: "a", profileID: profile.id, now: stage.feed.now)
        await channel(channelName("a", 1))
        stage.lineup.base.set([(alpha, [.init("Cooking")])])
        await channel(nil)
        stage.model.setShown(false)
    }

    func testSeveralSureChannelsAreSureAlsoWhenTheViewerChooses() async throws {
        let stage = makeStage(channels: [channelName("b", 1), channelName("b", 2)])
        try settings().setChoosesChannelOnClick(true)
        stage.feed[nfl] = SportsFeedText.games(text("a"))
        stage.feed[nhl] = SportsFeedText.games(text("b"))
        stage.model.setShown(true)
        await waitUntil("a game") { stage.card.game != nil }
        XCTAssertEqual(stage.card.game?.id, "b")
        XCTAssertNil(stage.card.channel, "a press shows the list")
        stage.model.setShown(false)
    }

    func testTheChannelStaysUntilTheNextAnswer() async {
        let stage = makeStage(channels: [channelName("a")])
        await showA(stage)
        await settle()
        stage.lineup.base.set([(alpha, [.init("Cooking")])])
        stage.lineup.isRestless = true
        await stage.nextMinute()
        XCTAssertEqual(stage.card.channel?.channel.name, channelName("a"))
        stage.lineup.isRestless = false
        await waitUntil("the answer") { stage.card.channel == nil }
        stage.model.setShown(false)
    }

    // MARK: Late answers

    func testAChoiceDoesNotLandAfterThePageWasCovered() async {
        let stage = makeStage(channels: [channelName("a")])
        stage.lineup.isRestless = true
        stage.feed[nfl] = SportsFeedText.games(text("a"))
        stage.model.setShown(true)
        await stage.loaded()
        await waitUntil("a search") { stage.lineup.turns > 1 }
        stage.model.setCovered(true)
        stage.lineup.isRestless = false
        await settle()
        XCTAssertNil(stage.card.game)
        stage.model.setCovered(false)
        await stage.shows("a")
        stage.model.setShown(false)
    }

    func testAnEndedChoiceDoesNotLandBesideANewOne() async {
        let stage = makeStage(channels: [channelName("b")])
        stage.lineup.isRestless = true
        stage.feed[nfl] = SportsFeedText.games(text("a"))
        stage.feed[nhl] = SportsFeedText.games(text("b"))
        stage.model.setShown(true)
        await stage.loaded()
        await waitUntil("a search") { stage.lineup.turns > 1 }
        stage.model.setCovered(true)
        stage.model.setCovered(false)
        await settle()
        XCTAssertNil(stage.card.game, "the first choice ended without a channel")
        stage.lineup.isRestless = false
        await waitUntil("a game") { stage.card.game != nil }
        XCTAssertEqual(stage.card.game?.id, "b")
        stage.model.setShown(false)
    }

    func testAChannelDoesNotLandAfterStop() async {
        let stage = makeStage(channels: [channelName("a")])
        await showA(stage)
        await settle()
        stage.lineup.base.set([(alpha, [.init("Cooking")])])
        stage.card.update()
        stage.card.stop()
        await settle()
        XCTAssertNotNil(stage.card.channel)
        stage.model.setShown(false)
    }
}
