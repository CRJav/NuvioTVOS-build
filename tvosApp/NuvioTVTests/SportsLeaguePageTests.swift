import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T11: what is chosen on the page of a sport, and what it reads and shows. Feeds, clock and channels are stand-ins; all teams
/// are made up.
@MainActor
final class SportsLeaguePageTests: XCTestCase {
    private let feed = SportsFeedFake()
    private let lineup = LineupFake()
    private let host = SportsPlaybackHostFake()
    private var profile: FilmTestProfile!
    private let english = "soccer/eng.1", spanish = "soccer/esp.1"
    private let englishTeams = "soccer/eng.1/teams?limit=1000", spanishTeams = "soccer/esp.1/teams?limit=1000"
    private let allLeagues = SoccerLeagueRow.allLeaguesKey

    override func setUp() async throws {
        profile = FilmTestProfile()
        feed["soccer/all/scoreboard?dates=20261121&limit=1000"] = SportsFeedText.games(
            SportsFeedText.game("english", .live, "2026-11-21T19:00Z", soccerID: "700"),
            SportsFeedText.game("spanish", .live, "2026-11-21T19:00Z", soccerID: "740")
        )
        feed[englishTeams] = SportsFeedText.teams("1", "2")
        feed[spanishTeams] = SportsFeedText.teams("3")
    }

    override func tearDown() async throws { profile.remove() }

    private func makeModel() -> SportsScreenModel {
        let feed = feed, lineup = lineup
        let model = SportsScreenModel(
            data: SportsData(
                profileID: profile.id, reader: feed.makeReader(), memory: SportsSessionMemory(), now: { feed.now },
                sleep: { try await feed.sleep($0) }, zone: { TimeZone(identifier: "America/New_York")! }
            ),
            channels: SportsChannels(
                profileID: profile.id, now: { feed.now }, sleep: { try await feed.sleep($0) }, makeLineup: { lineup }
            ),
            recorder: SportsRecorderFake(), memory: SportsSessionMemory(), now: { feed.now }
        )
        model.opener.host = host
        return model
    }

    /// A shown page, read to the end.
    private func openPage(_ posterKey: String) async -> SportsScreenModel {
        let model = makeModel()
        model.open(.sport(posterKey: posterKey))
        model.setShown(true)
        await loaded(model)
        _ = model.takeFocusRequest()
        feed.takeAsked()
        return model
    }

    private func loaded(_ model: SportsScreenModel, line: UInt = #line) async {
        await waitUntil("the page", line: line) { !model.data.isLoading }
    }

    private func leagues(_ model: SportsScreenModel) -> [String] { model.soccerGroups.map(\.league.key) }

    // MARK: What is read

    func testWhatEachPageReads() {
        func read(_ page: SportsPage, _ choice: SportsPageChoice = SportsPageChoice()) -> SportsDataPage? {
            page.dataPage(for: choice)
        }
        func sport(_ key: String, _ choice: SportsPageChoice = SportsPageChoice()) -> SportsDataPage? {
            read(.sport(posterKey: key), choice)
        }
        XCTAssertEqual(read(.start), .start)
        XCTAssertEqual(read(.myTeams), .myTeams)
        XCTAssertEqual(sport("nfl"), .league(posterKey: "nfl", filter: .all))
        XCTAssertEqual(sport("f1"), .league(posterKey: "f1", filter: .all))
        XCTAssertEqual(sport("futbol"), .soccer(filter: .all))
        XCTAssertEqual(sport("mma"), .fight(posterKey: "mma"))
        XCTAssertEqual(sport("wwe"), .fight(posterKey: "wwe"))

        let live = SportsPageChoice(filter: .live, soccerLeague: english)
        XCTAssertEqual(sport("nfl", live), .league(posterKey: "nfl", filter: .live))
        XCTAssertEqual(sport("f1", live), .league(posterKey: "f1", filter: .live))
        XCTAssertEqual(sport("futbol", live), .soccer(filter: .live), "a league only filters what was read")

        let teams = SportsPageChoice(tab: .teams, filter: .live, soccerLeague: english)
        XCTAssertEqual(sport("nfl", teams), .teams(leagueKey: "football/nfl"))
        XCTAssertEqual(sport("futbol", teams), .teams(leagueKey: english))
        XCTAssertNil(sport("futbol", SportsPageChoice(tab: .teams, highlightedSoccerLeague: english)))
        XCTAssertEqual(sport("f1", teams), .league(posterKey: "f1", filter: .live), "racing has no teams")
        XCTAssertEqual(sport("mma", teams), .fight(posterKey: "mma"))
        XCTAssertEqual(read(.start, teams), .start)
        XCTAssertEqual(read(.myTeams, teams), .myTeams)
    }

    func testAFilterAsksOnlyForItsDays() async {
        let model = makeModel()
        model.open(.sport(posterKey: "nfl"))
        model.choose(filter: .today)
        XCTAssertEqual(feed.asked, [], "the tab is not shown")
        model.setShown(true)
        await loaded(model)
        XCTAssertEqual(model.data.page, .league(posterKey: "nfl", filter: .today))
        XCTAssertEqual(feed.takeAsked(), ["football/nfl/scoreboard?dates=20261121"])
        model.choose(filter: .tomorrow)
        XCTAssertTrue(model.data.isLoading)
        await loaded(model)
        XCTAssertEqual(model.data.page, .league(posterKey: "nfl", filter: .tomorrow))
        model.setShown(false)
    }

    func testTheTeamsOfATeamLeague() async {
        feed["football/nfl/teams?limit=1000"] = SportsFeedText.teams("7", "8")
        let model = await openPage("nfl")
        model.pressTeams()
        await loaded(model)
        XCTAssertEqual(model.choice, SportsPageChoice(tab: .teams))
        XCTAssertEqual(model.data.teams.map(\.id), ["7", "8"])
        model.choose(tab: .fixtures)
        XCTAssertEqual(model.data.page, .league(posterKey: "nfl", filter: .all))
        model.setShown(false)
    }

    func testRacingAndFightsHaveNoTeams() {
        let model = makeModel()
        for (sport, hasTeams) in [("futbol", true), ("nfl", true), ("f1", false), ("mma", false)] {
            model.open(.sport(posterKey: sport))
            XCTAssertEqual(model.page.hasTeams, hasTeams, sport)
            if !hasTeams {
                model.pressTeams()
                model.choose(tab: .teams)
                XCTAssertEqual(model.choice, SportsPageChoice(), sport)
            }
        }
        XCTAssertFalse(SportsPage.start.hasTeams)
        XCTAssertFalse(SportsPage.myTeams.hasTeams)
    }

    // MARK: Soccer

    func testAStarredLeagueIsFirstWithoutANewRead() async {
        let model = await openPage("futbol")
        XCTAssertEqual(leagues(model), [english, spanish])
        model.data.toggleSoccerStar(leagueKey: spanish)
        XCTAssertEqual(leagues(model), [spanish, english])
        XCTAssertEqual(model.soccerGroups.map(\.isStarred), [true, false])
        XCTAssertFalse(model.data.isLoading)
        XCTAssertEqual(SportsSettingsStore(profileID: profile.id)?.starredSoccerLeagues, [spanish])
        model.data.toggleSoccerStar(leagueKey: spanish)
        XCTAssertEqual(leagues(model), [english, spanish])
        XCTAssertEqual(feed.asked, [])
        model.setShown(false)
    }

    func testAChosenLeagueOnlyFiltersTheGames() async {
        let model = await openPage("futbol")
        model.choose(soccerLeague: spanish)
        XCTAssertEqual(leagues(model), [spanish])
        XCTAssertFalse(model.data.isLoading)
        model.choose(soccerLeague: "soccer/ita.1")
        XCTAssertEqual(leagues(model), [], "no games there")
        model.choose(soccerLeague: nil)
        XCTAssertEqual(leagues(model), [english, spanish])
        XCTAssertEqual(feed.asked, [])
        model.setShown(false)
    }

    func testTeamsOpensTheHighlightedLeagueAndKeepsItForTheGames() async {
        let model = await openPage("futbol")
        model.noteHighlighted(soccerLeague: english)
        XCTAssertEqual(leagues(model), [english, spanish], "only highlighted")
        model.pressTeams()
        XCTAssertEqual(model.choice.tab, .teams)
        XCTAssertEqual(model.choice.soccerLeague, english)
        await loaded(model)
        XCTAssertEqual(model.data.teams.map(\.leagueKey), [english, english])
        model.pressTeams()
        XCTAssertFalse(model.data.isLoading)
        XCTAssertEqual(feed.asked, [englishTeams], "once")

        model.noteHighlighted(soccerLeague: spanish)
        model.pressTeams()
        await loaded(model)
        XCTAssertEqual(model.data.teams.map(\.leagueKey), [spanish])
        model.choose(soccerLeague: english)
        await loaded(model)
        XCTAssertEqual(model.data.teams.map(\.leagueKey), [english, english], "chosen on the Teams tab")
        XCTAssertEqual(feed.count(spanishTeams), 1)

        model.choose(tab: .fixtures)
        await loaded(model)
        XCTAssertEqual(model.choice.soccerLeague, english)
        XCTAssertEqual(leagues(model), [english])
        model.setShown(false)
    }

    func testTeamsWithoutALeagueReadsNothing() async {
        let model = await openPage("futbol")
        model.noteHighlighted(soccerLeague: allLeagues)
        model.pressTeams()
        XCTAssertEqual(model.choice.tab, .teams)
        XCTAssertNil(model.choice.soccerLeague)
        XCTAssertNil(model.data.page)
        XCTAssertFalse(model.data.isLoading)
        model.choose(soccerLeague: spanish)
        await loaded(model)
        XCTAssertEqual(model.data.teams.map(\.id), ["3"])
        model.choose(soccerLeague: nil)
        XCTAssertNil(model.data.page)
        XCTAssertEqual(feed.asked, [spanishTeams])
        model.setShown(false)
    }

    func testAllLeaguesHighlightedLeavesTheChosenLeague() {
        let model = makeModel()
        model.open(.sport(posterKey: "futbol"))
        model.choose(soccerLeague: spanish)
        model.noteHighlighted(soccerLeague: allLeagues)
        model.pressTeams()
        XCTAssertEqual(model.choice.soccerLeague, spanish)
    }

    // MARK: How long a choice lasts

    func testAnotherSportBeginsAnew() {
        let model = makeModel()
        model.open(.sport(posterKey: "futbol"))
        model.choose(filter: .live)
        model.noteHighlighted(soccerLeague: english)
        model.pressTeams()
        XCTAssertEqual(
            model.choice,
            SportsPageChoice(tab: .teams, filter: .live, soccerLeague: english, highlightedSoccerLeague: english)
        )
        model.open(.sport(posterKey: "nfl"))
        XCTAssertEqual(model.choice, SportsPageChoice())
        model.choose(filter: .recent)
        model.back()
        XCTAssertEqual(model.choice, SportsPageChoice())
    }

    func testAChoiceStaysOverATabChange() async {
        let model = await openPage("futbol")
        model.choose(filter: .live)
        model.choose(soccerLeague: spanish)
        let chosen = model.choice
        model.setShown(false)
        XCTAssertNil(model.data.page)
        model.setShown(true)
        XCTAssertEqual(model.choice, chosen)
        XCTAssertEqual(model.data.page, .soccer(filter: .live))
        model.pressTeams()
        model.setShown(false)
        model.setShown(true)
        XCTAssertEqual(model.data.page, .teams(leagueKey: spanish))
        model.choose(soccerLeague: nil)
        model.setShown(false)
        model.setShown(true)
        XCTAssertNil(model.data.page, "still without a league")
        XCTAssertEqual(model.choice.tab, .teams)
        model.setShown(false)
    }

    // MARK: A game that is being opened

    private func game() -> SportsGame {
        SportsGame(id: "1", eventID: "1", leagueKey: "football/nfl", title: "Otters at Herons", start: feed.now, state: .live)
    }

    func testAChoiceStopsTheOpeningOfAGame() async {
        let model = await openPage("futbol")
        let choices: [(String, (SportsScreenModel) -> Void)] = [
            ("filter", { $0.choose(filter: .live) }), ("league", { $0.choose(soccerLeague: "soccer/eng.1") }),
            ("teams", { $0.pressTeams() }), ("tab", { $0.choose(tab: .fixtures) }),
        ]
        for (name, choose) in choices {
            model.opener.press(game(), key: .item("1"))
            XCTAssertTrue(model.opener.isRunning)
            model.noteHighlighted(soccerLeague: name == "filter" ? allLeagues : english)
            XCTAssertTrue(model.opener.isRunning, "only highlighted")
            choose(model)
            XCTAssertFalse(model.opener.isRunning, name)
            model.opener.press(game(), key: .item("1"))
            choose(model)
            XCTAssertTrue(model.opener.isRunning, "\(name) again changes nothing")
            model.opener.stop()
        }
        model.setShown(false)
    }

    func testAChoiceClearsTheErrorOfAGame() async {
        let channel = "NFL 01: Dallas Cowboys at Houston Texans"
        lineup.set([(LineupFake.source("Alpha"), [.init(channel)])], grouped: false)
        host.answers[channel] = .empty
        let model = await openPage("nfl")
        let game = SportsGame(
            id: "1", eventID: "1", leagueKey: "football/nfl", title: "Dallas Cowboys at Houston Texans",
            start: feed.now - 3600, state: .live,
            competitors: [
                SportsCompetitor(teamID: "6", name: "Dallas Cowboys", shortName: "Cowboys", isHome: false, location: "Dallas"),
                SportsCompetitor(teamID: "34", name: "Houston Texans", shortName: "Texans", isHome: true, location: "Houston"),
            ]
        )
        model.opener.press(game, key: .item("1"))
        await waitUntil("the error") { model.opener.hasPlaybackError }
        model.choose(filter: .all)
        XCTAssertTrue(model.opener.hasPlaybackError, "nothing changed")
        model.choose(filter: .today)
        XCTAssertFalse(model.opener.hasPlaybackError)
        model.setShown(false)
    }

    func testAllSportsGoesToThePosterAlsoWhileAGameIsOpened() async {
        let model = await openPage("nfl")
        model.opener.press(game(), key: .item("1"))
        XCTAssertTrue(model.opener.isRunning)
        model.goToStart()
        XCTAssertFalse(model.opener.isRunning)
        XCTAssertEqual(model.page, .start)
        XCTAssertEqual(model.data.page, .start)
        XCTAssertEqual(model.takeFocusRequest(), .poster("nfl"))
        model.goToStart()
        XCTAssertNil(model.takeFocusRequest(), "there already")
        model.setShown(false)
    }

    // MARK: My Teams and empty lists

    func testFollowingTwiceRemovesAgain() {
        let data = makeModel().data
        func team(_ league: String, _ id: String, _ name: String = "Otters") -> SportsTeam {
            SportsTeam(
                leagueKey: league, id: id, name: name, shortName: name, abbreviation: nil, logoURL: "https://example.com/\(id).png"
            )
        }
        let otters = team("football/nfl", "3")
        XCTAssertFalse(data.isFollowing(otters))
        data.toggleFollow(otters)
        XCTAssertTrue(data.isFollowing(otters))
        XCTAssertTrue(data.isFollowing(team("football/nfl", "3", "Renamed")))
        XCTAssertFalse(data.isFollowing(team("hockey/nhl", "3")), "another league")
        XCTAssertFalse(data.isFollowing(team("football/nfl", "4")))
        XCTAssertEqual(SportsSettingsStore(profileID: profile.id)?.followedTeams, [
            FollowedSportsTeam(leagueKey: "football/nfl", teamID: "3", name: "Otters", logoURL: "https://example.com/3.png"),
        ])
        data.toggleFollow(otters)
        XCTAssertFalse(data.isFollowing(otters))
        XCTAssertEqual(SportsSettingsStore(profileID: profile.id)?.followedTeams, [])
    }

    func testWhatStandsInPlaceOfAnEmptyList() {
        func mark(failed: Bool = false) -> SportsReadMark {
            SportsReadMark(source: .soccer, readAt: feed.now, failed: failed, holdsActiveGames: false)
        }
        func text(_ marks: [SportsReadMark], hasContent: Bool = false, isLoading: Bool = false) -> SportsEmptyList {
            SportsEmptyList(hasContent: hasContent, isLoading: isLoading, status: SportsReadStatus(marks: marks))
        }
        XCTAssertEqual(text([mark()], hasContent: true), .nothing)
        XCTAssertEqual(text([mark()], hasContent: true, isLoading: true), .nothing)
        XCTAssertEqual(text([], isLoading: true), .loading)
        XCTAssertEqual(text([mark()], isLoading: true), .loading)
        XCTAssertEqual(text([mark()]), .noneHere)
        XCTAssertEqual(text([mark(), mark(failed: true)]), .nothing, "the status line names it")
        XCTAssertEqual(text([]), .nothing)
    }
}
