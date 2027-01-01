import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T6: when a page of the Sports tab is read, and what lands on it. The feeds, the clock and every wait are stand-ins.
@MainActor
final class SportsDataTests: XCTestCase {
    private let feed = SportsFeedFake()
    private let memory = SportsSessionMemory()
    private var profile: FilmTestProfile!
    private let nflPage = SportsDataPage.league(posterKey: "nfl", filter: .today)
    private let nflPath = "football/nfl/scoreboard?dates=20261121"
    private let soccerPath = "soccer/all/scoreboard?dates=20261121&limit=1000"
    private let live = SportsFeedText.game("1", .live, "2026-11-21T19:00Z", score: 7)
    private let over = SportsFeedText.game("1", .finished, "2026-11-21T17:00Z", score: 7)

    override func setUp() async throws { profile = FilmTestProfile() }
    override func tearDown() async throws { profile.remove() }

    private func makeData() -> SportsData {
        let feed = feed
        return SportsData(
            profileID: profile.id, reader: feed.makeReader(), memory: memory, now: { feed.now },
            sleep: { try await feed.sleep($0) }, zone: { TimeZone(identifier: "America/New_York")! }
        )
    }

    /// Opens a page and waits until it is read.
    private func open(_ page: SportsDataPage, _ data: SportsData) async {
        data.open(page)
        await loaded(data)
    }

    private func loaded(_ data: SportsData) async { await waitUntil("loaded") { !data.isLoading } }

    private func settings() throws -> SportsSettingsStore { try XCTUnwrap(SportsSettingsStore(profileID: profile.id)) }

    private func team(_ id: String) -> FollowedSportsTeam {
        FollowedSportsTeam(leagueKey: "football/nfl", teamID: id, name: "Team \(id)", logoURL: nil)
    }

    // MARK: What may be read

    func testALeaguePageHoldsTheGamesOfItsFilter() async {
        feed[nflPath] = SportsFeedText.games(live, SportsFeedText.game("2", .scheduled, "2026-11-22T18:00Z"))
        let data = makeData()
        await open(nflPage, data)
        XCTAssertEqual(data.games.map(\.id), ["1"])
        XCTAssertEqual(data.status.scoresReadAt, feed.now)
        XCTAssertEqual(data.status.failedSources, [])
    }

    func testNothingIsReadUnlessAPageIsOpenInFrontWithTheSwitchOn() async throws {
        feed[nflPath] = SportsFeedText.games(live)
        let data = makeData()
        data.refresh()
        data.readIfDue()
        let closed = await data.teams(ofLeague: "football/nfl")
        XCTAssertNil(closed.value)
        XCTAssertFalse(closed.failed)

        await open(nflPage, data)
        let game = try XCTUnwrap(data.games.first)
        let conditions: [(off: () -> Void, on: () -> Void)] = [
            ({ data.setInFront(false) }, { data.setInFront(true) }),
            ({ data.setPlayerUp(true) }, { data.setPlayerUp(false) }),
            ({ self.profile.setSwitch(false) }, { self.profile.setSwitch(true); data.checkPermission() }),
            ({ data.close() }, { data.open(self.nflPage) }),
        ]
        for condition in conditions {
            feed.takeAsked()
            condition.off()
            feed.now += 7200
            data.readIfDue()
            data.refresh()
            let teams = await data.teams(ofLeague: "football/nfl")
            XCTAssertNil(teams.value)
            await settle()
            XCTAssertEqual(feed.asked, [])
            XCTAssertFalse(data.isLoading)
            XCTAssertEqual(data.games, [game])
            condition.on()
            await loaded(data)
            XCTAssertEqual(feed.asked, [nflPath])
        }
    }

    func testAFreshGameIsReadWithThePlayerUpButNotWithTheSwitchOff() async throws {
        feed[nflPath] = SportsFeedText.games(live)
        let data = makeData()
        await open(nflPage, data)
        let game = try XCTUnwrap(data.games.first)
        data.setPlayerUp(true)
        feed.takeAsked()
        let fresh = await data.freshGame(game)
        XCTAssertEqual(fresh?.id, "1")
        XCTAssertEqual(feed.asked, [nflPath])
        profile.setSwitch(false)
        let none = await data.freshGame(game)
        XCTAssertNil(none)
        XCTAssertEqual(feed.asked, [nflPath])
    }

    // MARK: When it is read again

    func testAPageWithAnActiveGameIsReadEveryMinuteAndAnyOtherHourly() async {
        let start = feed.now
        feed[nflPath] = SportsFeedText.games(live)
        let data = makeData()
        await open(nflPage, data)
        feed.now = start + 59
        data.readIfDue()
        XCTAssertFalse(data.isLoading)
        feed.now = start + 60
        feed[nflPath] = SportsFeedText.games(over)
        // This time by the loop itself.
        await waitUntil("the loop waits") { self.feed.held == ["wait 60"] }
        feed.release("wait 60")
        await waitUntil("read again") { data.games.first?.state == .finished }
        XCTAssertEqual(feed.asked.count, 2)

        feed.now = start + 60 + 3599
        data.readIfDue()
        XCTAssertFalse(data.isLoading)
        feed.now = start + 60 + 3600
        data.readIfDue()
        XCTAssertTrue(data.isLoading)
        await loaded(data)
        XCTAssertEqual(feed.asked.count, 3)
    }

    func testTheLoopLeavesARunningLoadAlone() async {
        feed[nflPath] = SportsFeedText.games(live)
        feed.holdsRequests = true
        let data = makeData()
        data.open(nflPage)
        await waitUntil("asked") { self.feed.held.contains(self.nflPath) }
        feed.now += 7200
        data.readIfDue()
        await settle()
        XCTAssertEqual(feed.cancelled, 0)
        feed.release()
        await loaded(data)
        XCTAssertEqual(data.games.map(\.id), ["1"])
        XCTAssertEqual(feed.asked, [nflPath])
    }

    func testComingBackFromALongFilmReadsAtOnce() async {
        feed[nflPath] = SportsFeedText.games(live)
        let data = makeData()
        await open(nflPage, data)
        data.setPlayerUp(true)
        feed.now += 7200
        data.setPlayerUp(false)
        XCTAssertTrue(data.isLoading)
        await loaded(data)
        XCTAssertEqual(feed.asked, [nflPath, nflPath])
    }

    func testComingBackSoonWaitsOnlyForTheRestOfTheMinute() async {
        feed[nflPath] = SportsFeedText.games(live)
        let data = makeData()
        await open(nflPage, data)
        data.setPlayerUp(true)
        await waitUntil("the loop has ended") { self.feed.held == [] }
        feed.now += 45
        data.setPlayerUp(false)
        XCTAssertFalse(data.isLoading)
        await waitUntil("the loop waits") { self.feed.held == ["wait 15"] }
        feed.now += 15
        feed.release("wait 15")
        await waitUntil("read again") { self.feed.asked.count == 2 }
    }

    func testAnUnfinishedRefreshStartsOverAfterThePlayer() async {
        feed[nflPath] = SportsFeedText.games(live)
        let data = makeData()
        await open(nflPage, data)
        feed.holdsRequests = true
        data.refresh()
        await waitUntil("asked") { self.feed.held.contains(self.nflPath) }
        data.setPlayerUp(true)
        XCTAssertFalse(data.isLoading)
        XCTAssertEqual(data.games.map(\.id), ["1"])
        await waitUntil("cancelled") { self.feed.cancelled == 1 && self.feed.running == 0 }
        feed.holdsRequests = false
        data.setPlayerUp(false)
        XCTAssertTrue(data.isLoading)
        await loaded(data)
        // The kept answer is seconds old: only a refresh asks again.
        XCTAssertEqual(feed.asked.count, 3)
        XCTAssertEqual(data.status.failedSources, [])
    }

    func testTeamListsAndFightsAreNotReadAgainByThemselves() async {
        feed["football/nfl/teams?limit=1000"] = SportsFeedText.teams("2", "1")
        feed["eventsnextleague.php?id=4444"] = SportsFeedText.events("Invented Show")
        let data = makeData()
        await open(.teams(leagueKey: "football/nfl"), data)
        XCTAssertEqual(data.teams.map(\.id), ["1", "2"])
        feed.now += 24 * 3600
        data.readIfDue()
        XCTAssertFalse(data.isLoading)
        await open(.fight(posterKey: "wwe"), data)
        XCTAssertEqual(data.teams, [])
        XCTAssertEqual(data.fights.events.map(\.title), ["Invented Show"])
        feed.now += 24 * 3600
        data.readIfDue()
        XCTAssertFalse(data.isLoading)
        XCTAssertEqual(feed.asked.count, 2)
    }

    func testAnOpenPageDoesNotKeepTheDataAlive() async {
        feed[nflPath] = SportsFeedText.games(live)
        var data: SportsData? = makeData()
        weak var gone = data
        await open(nflPage, data!)
        await waitUntil("the loop waits") { self.feed.held == ["wait 60"] }
        data = nil
        XCTAssertNil(gone)
        await waitUntil("the loop has ended") { self.feed.held == [] }
    }

    // MARK: What lands

    func testALateAnswerOfAPageThatWasLeftDoesNotLand() async {
        feed[nflPath] = SportsFeedText.games(live)
        feed["hockey/nhl/scoreboard?dates=20261121"] = SportsFeedText.games(SportsFeedText.game("9", .live, "2026-11-21T19:00Z"))
        feed.holdsRequests = true
        let data = makeData()
        data.open(nflPage)
        await waitUntil("asked") { self.feed.held.contains(self.nflPath) }
        data.open(.league(posterKey: "nhl", filter: .today))
        feed.release(nflPath)
        await settle()
        XCTAssertTrue(data.isLoading)
        XCTAssertEqual(data.status, SportsReadStatus())
        feed.holdsRequests = false
        feed.release()
        await loaded(data)
        await settle()
        XCTAssertEqual(data.games.map(\.id), ["9"])
        XCTAssertEqual(data.status.marks.map(\.source), [.league("hockey/nhl")])
    }

    func testPostersArriveOneByOneAndStay() async {
        feed[soccerPath] = SportsFeedText.games(SportsFeedText.game("s", .live, "2026-11-21T19:00Z", soccerID: "700"))
        feed["eventsnextleague.php?id=4445"] = SportsFeedText.events("Invented Cup")
        feed.holdsRequests = true
        let data = makeData()
        data.open(.start)
        for _ in 0..<80 where !feed.held.contains(soccerPath) {
            // Ten posters for four places: what is before it in the queue has to go first.
            await waitUntil("requests run") { self.feed.held.contains { !$0.hasPrefix("wait") } }
            if !feed.held.contains(soccerPath) { feed.release() }
            await settle()
        }
        XCTAssertNil(data.posters["futbol"])
        feed.release(soccerPath)
        await waitUntil("one poster") { data.posters["futbol"] != nil }
        XCTAssertEqual(data.posters["futbol"]?.games.map(\.id), ["s"])
        feed.holdsRequests = false
        feed.release()
        await loaded(data)
        XCTAssertEqual(data.posters.count, 10)
        XCTAssertTrue(data.status.isPartial)
        XCTAssertTrue(data.status.failedSources.contains(.league("football/nfl")))
        XCTAssertFalse(data.status.failedSources.contains(.soccer))

        await open(nflPage, data)
        XCTAssertEqual(data.posters.count, 10)
        XCTAssertTrue(data.status.hasNothing)
    }

    func testTheStartPageIsReadEveryMinuteWhileAPosterHasAnActiveGame() async {
        feed[soccerPath] = SportsFeedText.games(SportsFeedText.game("s", .live, "2026-11-21T19:00Z", soccerID: "700"))
        let data = makeData()
        await open(.start, data)
        feed.now += 60
        data.readIfDue()
        XCTAssertTrue(data.isLoading)
        await loaded(data)
        XCTAssertEqual(feed.count(soccerPath), 2)
    }

    func testTheOwnerHearsOfTheStartPageOnly() async throws {
        let data = makeData()
        var calls: [Int] = []
        data.startPageChanged = { calls.append(data.posters.count) }
        await open(nflPage, data)
        try settings().setShowsScoreSpoilers(true)
        XCTAssertEqual(calls, [])
        XCTAssertFalse(data.isStartPageRead)
        await open(.start, data)
        XCTAssertTrue(data.isStartPageRead)
        XCTAssertEqual(calls, Array(1...10) + [10], "each poster and the end")
        try settings().setShowsScoreSpoilers(false)
        XCTAssertEqual(calls.count, 12)
        data.setPlayerUp(true)
        XCTAssertFalse(data.isStartPageRead)
    }

    // MARK: Settings

    func testMyTeamsWithoutTeamsAsksNothingAndFollowsTheSettings() async throws {
        let schedule = "football/nfl/teams/1/schedule"
        feed[schedule] = SportsFeedText.games(over)
        let data = makeData()
        await open(.myTeams, data)
        XCTAssertEqual(data.games, [])
        XCTAssertEqual(data.status, SportsReadStatus())
        XCTAssertFalse(data.status.hasNothing)
        XCTAssertEqual(feed.asked, [])

        try settings().setFollowedTeams([team("1")])
        XCTAssertEqual(data.settings.followedTeams, [team("1")])
        await loaded(data)
        XCTAssertEqual(data.games.map(\.id), ["1"])
        XCTAssertEqual(feed.asked, [schedule])

        try settings().setFollowedTeams([])
        await loaded(data)
        XCTAssertEqual(data.games, [])
        XCTAssertEqual(feed.asked, [schedule])
    }

    func testAStarRegroupsSoccerWithoutARequest() async throws {
        feed[soccerPath] = SportsFeedText.games(
            SportsFeedText.game("english", .live, "2026-11-21T19:00Z", soccerID: "700"),
            SportsFeedText.game("spanish", .live, "2026-11-21T19:00Z", soccerID: "740")
        )
        let data = makeData()
        await open(.soccer(filter: .today), data)
        XCTAssertEqual(data.soccerGroups.map(\.league.key), ["soccer/eng.1", "soccer/esp.1"])
        try settings().setStarredSoccerLeagues(["soccer/esp.1"])
        XCTAssertEqual(data.soccerGroups.map(\.league.key), ["soccer/esp.1", "soccer/eng.1"])
        XCTAssertFalse(data.isLoading)
        XCTAssertEqual(feed.asked.count, 1)

        // The start page names a game of the starred league.
        await open(.start, data)
        guard case .game(let starred) = data.posters["futbol"]?.next else { return XCTFail("no game") }
        XCTAssertEqual(starred.id, "spanish")
        try settings().setStarredSoccerLeagues([])
        XCTAssertTrue(data.isLoading)
        await loaded(data)
        guard case .game(let first) = data.posters["futbol"]?.next else { return XCTFail("no game") }
        XCTAssertEqual(first.id, "english")
        XCTAssertEqual(feed.count(soccerPath), 1)
    }

    func testScoresAreShownByTheSettingOrForOneGame() async throws {
        let data = makeData()
        XCTAssertEqual(data.visibility, SportsScoreVisibility(showsAllScores: false))
        memory.showFinalScore(gameID: "1", profileID: profile.id)
        memory.showFinalScore(gameID: "2", profileID: "another")
        XCTAssertEqual(data.visibility, SportsScoreVisibility(showsAllScores: false, shownGameIDs: ["1"]))
        // From another thread it arrives a moment later.
        let id: String = profile.id
        await Task.detached { SportsSettingsStore(profileID: id)?.setShowsScoreSpoilers(true) }.value
        await waitUntil("the setting arrives") { data.visibility.showsAllScores }
        memory.removeProfile(profile.id)
        XCTAssertEqual(data.visibility.shownGameIDs, [])
    }

    // MARK: Choosing teams

    func testTheTeamsToChooseFrom() async {
        feed["hockey/nhl/teams?limit=1000"] = SportsFeedText.teams("5")
        let data = makeData()
        await open(.myTeams, data)
        let hockey = await data.teams(ofLeague: "hockey/nhl")
        XCTAssertEqual(hockey.value?.map(\.id), ["5"])
        let failed = await data.teams(ofLeague: "basketball/nba")
        XCTAssertNil(failed.value)
        XCTAssertTrue(failed.failed)
        feed.takeAsked()
        let racing = await data.teams(ofLeague: "racing/f1")
        XCTAssertEqual(racing.value?.map(\.id), [SportsLeague.wholeLeagueTeamID])
        XCTAssertEqual(feed.asked, [])
    }

    func testThePlayerEndsTheReadOfTheTeams() async {
        let data = makeData()
        await open(.myTeams, data)
        feed.holdsRequests = true
        let teams = Task { await data.teams(ofLeague: "hockey/nhl") }
        await waitUntil("asked") { self.feed.held.contains("hockey/nhl/teams?limit=1000") }
        data.setPlayerUp(true)
        let read = await teams.value
        XCTAssertNil(read.value)
        XCTAssertFalse(read.failed)
        await waitUntil("cancelled") { self.feed.cancelled == 1 }
    }
}
