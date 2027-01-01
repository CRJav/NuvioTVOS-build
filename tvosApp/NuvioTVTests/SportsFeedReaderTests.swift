import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T6: when the sports feeds are asked, what is kept and what a failure leaves. The feeds and the clock are stand-ins.
@MainActor
final class SportsFeedReaderTests: XCTestCase {
    private let feed = SportsFeedFake()
    private lazy var reader = feed.makeReader()
    private let eastern = TimeZone(identifier: "America/New_York")!
    private let nfl = "football/nfl"
    private let today = "20261121"
    private let todayPath = "football/nfl/scoreboard?dates=20261121"

    private func day(force: Bool = false) async -> SportsLoad<[SportsGame]> {
        await reader.leagueDays(nfl, days: [today], force: force)
    }

    private func status(_ marks: [SportsReadMark]) -> SportsReadStatus { SportsReadStatus(marks: marks) }

    // MARK: Ages

    func testADayIsKeptForAnHour() async {
        let start = feed.now
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .finished, "2026-11-21T02:00Z"))
        _ = await day()
        feed.now = start + 3599
        let kept = await day()
        XCTAssertEqual(feed.count(todayPath), 1)
        XCTAssertEqual(kept.marks.map(\.readAt), [start])
        XCTAssertEqual(kept.marks.map(\.holdsActiveGames), [false])
        feed.now = start + 3600
        let again = await day()
        XCTAssertEqual(feed.count(todayPath), 2)
        XCTAssertEqual(again.marks.map(\.readAt), [start + 3600])
    }

    func testADayWithAnActiveGameIsKeptForUnderAMinute() async {
        let start = feed.now
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .live, "2026-11-21T19:00Z", score: 7))
        _ = await day()
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .live, "2026-11-21T19:00Z", score: 14))
        feed.now = start + 54
        let kept = await day()
        XCTAssertEqual(kept.value.map(\.awayScore), ["7"])
        XCTAssertEqual(kept.marks.map(\.holdsActiveGames), [true])
        feed.now = start + 55
        let again = await day()
        XCTAssertEqual(again.value.map(\.awayScore), ["14"])
        XCTAssertEqual(feed.count(todayPath), 2)
    }

    func testAGameBecomesActiveByTheClockAlone() async {
        let start = feed.now
        // In 30 minutes: active 15 minutes before that.
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .scheduled, "2026-11-21T20:30Z"))
        _ = await day()
        feed.now = start + 14 * 60
        _ = await day()
        XCTAssertEqual(feed.count(todayPath), 1)
        feed.now = start + 15 * 60
        _ = await day()
        XCTAssertEqual(feed.count(todayPath), 2)
    }

    func testAClockSetBackMakesAnswersOutOfDate() async {
        feed[todayPath] = SportsFeedText.games()
        _ = await day()
        feed.now -= 3600
        let again = await day()
        XCTAssertEqual(feed.count(todayPath), 2)
        XCTAssertEqual(again.marks.map(\.readAt), [feed.now])
    }

    func testRefreshAsksAgain() async {
        feed[todayPath] = SportsFeedText.games()
        _ = await day()
        _ = await day(force: true)
        XCTAssertEqual(feed.count(todayPath), 2)
    }

    func testTheTimeIsThatOfTheArrival() async {
        let start = feed.now
        feed[todayPath] = SportsFeedText.games()
        feed.holdsRequests = true
        let load = Task { await day() }
        await waitUntil("asked") { self.feed.held.count == 1 }
        feed.now = start + 12
        feed.release()
        let marks = await load.value.marks
        XCTAssertEqual(marks.map(\.readAt), [start + 12])
    }

    /// On a slow network the page's next step, a minute after the last, still brings new scores.
    func testTheAgeCountsFromTheQuestion() async {
        let start = feed.now
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .live, "2026-11-21T19:00Z"))
        feed.holdsRequests = true
        let load = Task { await day() }
        await waitUntil("asked") { self.feed.held.count == 1 }
        feed.now = start + 12
        feed.holdsRequests = false
        feed.release()
        _ = await load.value
        feed.now = start + 54
        _ = await day()
        XCTAssertEqual(feed.count(todayPath), 1)
        feed.now = start + 60
        let again = await day()
        XCTAssertEqual(feed.count(todayPath), 2)
        XCTAssertEqual(again.marks.map(\.readAt), [start + 60])
    }

    func testAnAnswerNobodyUsedForSixHoursIsDropped() async {
        let start = feed.now
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .finished, "2026-11-21T02:00Z"))
        feed["hockey/nhl/teams?limit=1000"] = SportsFeedText.teams("1")
        _ = await day()
        feed.now = start + 6 * 3600 - 1
        _ = await reader.teams(leagueKey: "hockey/nhl")
        feed[todayPath] = nil
        let kept = await day()
        XCTAssertEqual(kept.value.map(\.id), ["1"])
        feed.now = start + 12 * 3600
        _ = await reader.teams(leagueKey: "hockey/nhl")
        let dropped = await day()
        XCTAssertTrue(status(dropped.marks).hasNothing)
    }

    // MARK: Requests

    func testNeverMoreThanFourRequestsAtOnceAlsoWhenWaitersLeave() async {
        let days = (10...29).map { "202611\($0)" }
        for day in days { feed["football/nfl/scoreboard?dates=\(day)"] = SportsFeedText.games() }
        feed.holdsRequests = true
        let leaves = Task { await reader.leagueDays(nfl, days: Array(days.prefix(10))) }
        await waitUntil("four run") { self.feed.running == 4 }
        let stays = Task { await reader.leagueDays(nfl, days: Array(days.suffix(10))) }
        await settle()
        XCTAssertEqual(feed.asked.count, 4)
        leaves.cancel()
        _ = await leaves.value
        // All ten who left are gone, running or waiting: their places go to the others.
        let others = Set(days.suffix(10).map { "football/nfl/scoreboard?dates=\($0)" })
        await waitUntil("four of the others run") { self.feed.held.count == 4 && others.isSuperset(of: self.feed.held) }
        feed.holdsRequests = false
        feed.release()
        let marks = await stays.value.marks
        XCTAssertEqual(marks.filter(\.failed), [])
        XCTAssertEqual(feed.mostRunning, 4)
        XCTAssertEqual(feed.asked.filter(others.contains).count, 10)
        XCTAssertEqual(feed.running, 0)
    }

    func testTwoCallersShareOneRequestAndOneMayLeave() async {
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .live, "2026-11-21T19:00Z"))
        feed.holdsRequests = true
        let first = Task { await day() }
        let second = Task { await day(force: true) }
        await waitUntil("asked") { self.feed.held.count == 1 }
        await settle()
        first.cancel()
        let left = await first.value
        XCTAssertEqual(left.value, [])
        XCTAssertEqual(left.marks.map(\.failed), [false])
        XCTAssertEqual(feed.cancelled, 0)
        feed.release()
        let games = await second.value.value
        XCTAssertEqual(games.map(\.id), ["1"])
        XCTAssertEqual(feed.asked, [todayPath])
    }

    func testTheLastCallerWhoLeavesCancelsTheRequestWithoutAFailure() async {
        feed[todayPath] = SportsFeedText.games()
        feed.holdsRequests = true
        let loads = [Task { await day() }, Task { await day() }]
        await waitUntil("asked") { self.feed.held.count == 1 }
        await settle()
        loads.forEach { $0.cancel() }
        for load in loads { _ = await load.value }
        await waitUntil("cancelled") { self.feed.cancelled == 1 }
        feed.holdsRequests = false
        let again = await day()
        XCTAssertEqual(again.marks.map(\.failed), [false])
        XCTAssertEqual(feed.count(todayPath), 2)
    }

    func testACancelledRefreshLeavesTheKeptAnswerUnmarked() async {
        let start = feed.now
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .finished, "2026-11-21T02:00Z"))
        _ = await day()
        feed.holdsRequests = true
        let refresh = Task { await day(force: true) }
        await waitUntil("asked") { self.feed.held.count == 1 }
        refresh.cancel()
        _ = await refresh.value
        await waitUntil("cancelled") { self.feed.cancelled == 1 }
        let kept = await day()
        XCTAssertEqual(kept.value.map(\.id), ["1"])
        XCTAssertEqual(kept.marks.map(\.failed), [false])
        XCTAssertEqual(kept.marks.map(\.readAt), [start])
    }

    func testTwoPagesOfTheSameDayAskOnce() async {
        feed["soccer/all/scoreboard?dates=20261121&limit=1000"] = SportsFeedText.games()
        feed["soccer/all/scoreboard?dates=20261122&limit=1000"] = SportsFeedText.games()
        _ = await reader.soccerDays([today])
        _ = await reader.soccerDays([today, "20261122"])
        XCTAssertEqual(feed.asked.count, 2)
    }

    // MARK: Failures

    func testAFailureKeepsTheAnswerAndItsTime() async {
        let start = feed.now
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .live, "2026-11-21T19:00Z", score: 7))
        _ = await day()
        feed[todayPath] = nil
        feed.now = start + 60
        let failed = await day()
        XCTAssertEqual(failed.value.map(\.awayScore), ["7"])
        XCTAssertEqual(failed.marks.map(\.readAt), [start])
        XCTAssertEqual(failed.marks.map(\.failed), [true])
        XCTAssertTrue(status(failed.marks).isPartial)
        XCTAssertFalse(status(failed.marks).hasNothing)
        // A success clears the mark.
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .live, "2026-11-21T19:00Z", score: 14))
        let read = await day()
        XCTAssertEqual(read.marks.map(\.failed), [false])
        XCTAssertEqual(read.marks.map(\.readAt), [start + 60])
    }

    func testAFailedRefreshStaysMarkedWhileTheAnswerIsYoung() async {
        feed[todayPath] = SportsFeedText.games()
        _ = await day()
        feed[todayPath] = nil
        _ = await day(force: true)
        let young = await day()
        XCTAssertEqual(feed.count(todayPath), 2)
        XCTAssertEqual(young.marks.map(\.failed), [true])
    }

    func testOneFailedLeagueIsNamedAndTheOthersHaveTheNewTime() async {
        let start = feed.now
        let followed = ["football/nfl", "basketball/nba", "hockey/nhl"].map {
            FollowedSportsTeam(leagueKey: $0, teamID: "1", name: "Team 1", logoURL: nil)
        }
        for team in followed { feed["\(team.leagueKey)/teams/1/schedule"] = SportsFeedText.games() }
        let window = SportsMyTeamsWindow.range(now: start, zone: eastern)
        _ = await reader.myTeams(followed, window: window)
        feed["basketball/nba/teams/1/schedule"] = nil
        feed.now = start + 3600
        let load = await reader.myTeams(followed, window: window)
        XCTAssertEqual(status(load.marks).failedSources, [.team(followed[1])])
        XCTAssertEqual(load.marks.map(\.readAt), [start + 3600, start, start + 3600])
        XCTAssertTrue(status(load.marks).isPartial)
    }

    func testEverythingFailingHasNothing() async {
        let load = await reader.leagueDays(nfl, days: [today, "20261122"])
        XCTAssertTrue(status(load.marks).hasNothing)
        XCTAssertFalse(status(load.marks).isPartial)
        XCTAssertEqual(status(load.marks).failedSources, [.league(nfl)])
        XCTAssertNil(status(load.marks).scoresReadAt)
    }

    func testALoginPageIsAFailure() async {
        let start = feed.now
        feed[todayPath] = " \n" + SportsFeedText.games(SportsFeedText.game("1", .finished, "2026-11-21T02:00Z"))
        _ = await day()
        feed[todayPath] = "<html><body>Sign in {</body></html>"
        feed.now = start + 3600
        let load = await day()
        XCTAssertEqual(load.value.map(\.id), ["1"])
        XCTAssertEqual(load.marks.map(\.failed), [true])
        XCTAssertEqual(load.marks.map(\.readAt), [start])
    }

    func testTheShownTimeIsTheOldestOfTheActiveReads() {
        let now = feed.now
        func mark(_ age: TimeInterval?, active: Bool) -> SportsReadMark {
            SportsReadMark(source: .soccer, readAt: age.map { now - $0 }, failed: false, holdsActiveGames: active)
        }
        XCTAssertEqual(status([mark(900, active: false), mark(20, active: true), mark(40, active: true)]).scoresReadAt, now - 40)
        XCTAssertEqual(status([mark(900, active: false), mark(20, active: false)]).scoresReadAt, now - 900)
        XCTAssertEqual(status([mark(900, active: false), mark(nil, active: true)]).scoresReadAt, now - 900)
        XCTAssertNil(status([]).scoresReadAt)
        XCTAssertFalse(status([]).hasNothing)
    }

    // MARK: TheSportsDB

    func testEventsAreKeptSixHoursAndPausedAfterAFailure() async throws {
        let start = feed.now
        let path = "eventsnextleague.php?id=4445"
        let boxing = try XCTUnwrap(SportsPoster.poster(forKey: "boxing"))
        func next(force: Bool = false) async -> SportsPosterNext {
            await reader.posterNext(boxing, starredSoccer: [], zone: eastern, force: force)
        }
        feed[path] = SportsFeedText.events("Invented Cup")
        let first = await next()
        let event = ESPNSportsFeed.date(from: "2026-11-28T20:00Z")
        XCTAssertEqual(first.next, .event(title: "Invented Cup", start: event, isTimeKnown: true))
        feed.now = start + 6 * 3600 - 1
        _ = await next(force: true)
        XCTAssertEqual(feed.count(path), 1)

        feed[path] = nil
        let failedAt = start + 6 * 3600
        feed.now = failedAt
        _ = await next()
        XCTAssertEqual(feed.count(path), 2)
        feed.now = failedAt + 15 * 60 - 1
        let paused = await next(force: true)
        XCTAssertEqual(feed.count(path), 2)
        XCTAssertEqual(paused.next, first.next)
        XCTAssertEqual(paused.marks, [
            SportsReadMark(source: .poster("boxing"), readAt: start, failed: true, holdsActiveGames: false),
        ])
        feed.now = failedAt + 15 * 60
        _ = await next()
        XCTAssertEqual(feed.count(path), 3)
    }

    // MARK: My Teams

    func testMyTeamsTakesTheScoresOfItsOwnGamesFromTheScoreboard() async {
        let otters = FollowedSportsTeam(leagueKey: nfl, teamID: "1", name: "Team 1", logoURL: nil)
        feed["football/nfl/teams/1/schedule"] = SportsFeedText.games(
            SportsFeedText.game("past", .finished, "2026-11-15T18:00Z", teams: ("3", "1")),
            SportsFeedText.game("on", .scheduled, "2026-11-21T19:00Z", teams: ("1", "2")),
            SportsFeedText.game("far", .scheduled, "2026-12-25T18:00Z", teams: ("1", "4"))
        )
        feed[todayPath] = SportsFeedText.games(
            SportsFeedText.game("on", .live, "2026-11-21T19:00Z", score: 21),
            SportsFeedText.game("other", .live, "2026-11-21T19:00Z", teams: ("8", "9"))
        )
        let window = SportsMyTeamsWindow.range(now: feed.now, zone: eastern)
        let load = await reader.myTeams([otters], window: window)
        XCTAssertEqual(load.value.map(\.id), ["past", "on"])
        XCTAssertEqual(load.value.last?.state, .live)
        XCTAssertEqual(load.value.last?.awayScore, "21")
        XCTAssertEqual(load.marks.map(\.source), [.team(otters), .league(nfl)])
        XCTAssertEqual(load.marks.map(\.holdsActiveGames), [false, true])
        // The scoreboard is read again under a minute later, the schedule is not.
        feed.takeAsked()
        feed.now += 55
        _ = await reader.myTeams([otters], window: window)
        XCTAssertEqual(feed.asked, [todayPath])
    }

    func testMyTeamsReadsSoccerTwiceAndARaceByItsDays() async {
        let club = FollowedSportsTeam(leagueKey: "soccer/eng.1", teamID: "7", name: "Team 7", logoURL: nil)
        let sameClub = FollowedSportsTeam(leagueKey: "soccer/uefa.champions", teamID: "7", name: "Team 7", logoURL: nil)
        let races = FollowedSportsTeam(leagueKey: "racing/f1", teamID: "*", name: "Races", logoURL: nil)
        feed["racing/f1/scoreboard?dates=20261121"] = SportsFeedText.games(SportsFeedText.race("r", .live, "2026-11-21T19:00Z"))
        let window = SportsMyTeamsWindow.range(now: feed.now, zone: eastern)
        let load = await reader.myTeams([club, sameClub, races], window: window, force: true)
        XCTAssertEqual(load.value.map(\.id), ["r"])
        // 7 days back, today and 7 more, and the live race needs no request of its own.
        let days = SportsReadRules.feedDays(from: window.lowerBound, through: feed.now + 7 * 24 * 3600)
        XCTAssertEqual(days.count, 15)
        XCTAssertEqual(feed.asked.sorted(), (
            ["soccer/all/teams/7/schedule", "soccer/all/teams/7/schedule?fixture=true"]
                + days.map { "racing/f1/scoreboard?dates=\($0)" }
        ).sorted())
        XCTAssertEqual(load.marks.filter(\.holdsActiveGames).map(\.source), [.league("racing/f1")])
        XCTAssertEqual(status(load.marks).failedSources, [.team(club), .league("racing/f1")])
    }

    // MARK: Posters and fights

    func testALeaguePosterStopsAtTheFirstDayWithAGame() async throws {
        let poster = try XCTUnwrap(SportsPoster.poster(forKey: "nfl"))
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("over", .finished, "2026-11-21T17:00Z"))
        feed["football/nfl/scoreboard?dates=20261122"] = SportsFeedText.games(
            SportsFeedText.game("late", .scheduled, "2026-11-22T21:00Z"),
            SportsFeedText.game("early", .scheduled, "2026-11-22T18:00Z")
        )
        let next = await reader.posterNext(poster, starredSoccer: [], zone: eastern)
        guard case .game(let game) = next.next else { return XCTFail("no game") }
        XCTAssertEqual(game.id, "early")
        XCTAssertEqual(next.games.map(\.id), ["over", "early", "late"])
        XCTAssertEqual(feed.asked, [todayPath, "football/nfl/scoreboard?dates=20261122"])
    }

    func testALeaguePosterAsksWithoutADayLast() async throws {
        let poster = try XCTUnwrap(SportsPoster.poster(forKey: "nfl"))
        for day in SportsFixtureFilter.all.feedDays(now: feed.now, zone: eastern) {
            feed["football/nfl/scoreboard?dates=\(day)"] = SportsFeedText.games()
        }
        feed["football/nfl/scoreboard"] = SportsFeedText.games(SportsFeedText.game("1", .scheduled, "2026-12-20T18:00Z"))
        let next = await reader.posterNext(poster, starredSoccer: [], zone: eastern)
        XCTAssertEqual(next.games.map(\.id), ["1"])
        XCTAssertNotNil(next.next)
        XCTAssertEqual(feed.asked.count, 8)
        XCTAssertEqual(feed.asked.last, "football/nfl/scoreboard")
    }

    func testTheSoccerPosterPrefersAStarredLeague() async throws {
        let poster = try XCTUnwrap(SportsPoster.poster(forKey: "futbol"))
        feed["soccer/all/scoreboard?dates=20261121&limit=1000"] = SportsFeedText.games(
            SportsFeedText.game("english", .live, "2026-11-21T19:00Z", soccerID: "700"),
            SportsFeedText.game("spanish", .scheduled, "2026-11-21T21:00Z", soccerID: "740"),
            SportsFeedText.game("unknown", .live, "2026-11-21T19:00Z", soccerID: "1")
        )
        let plain = await reader.posterNext(poster, starredSoccer: [], zone: eastern)
        let starred = await reader.posterNext(poster, starredSoccer: ["soccer/esp.1"], zone: eastern)
        XCTAssertEqual(plain.next, plain.games.first { $0.id == "english" }.map { .game($0) })
        XCTAssertEqual(starred.next, starred.games.first { $0.id == "spanish" }.map { .game($0) })
        XCTAssertEqual(starred.games.count, 2)
        XCTAssertEqual(feed.asked.count, 1)
    }

    func testTheFightPageLooksForEachCardOnItsDays() async throws {
        let poster = try XCTUnwrap(SportsPoster.poster(forKey: "mma"))
        feed["mma/ufc/scoreboard"] = SportsFeedText.calendar(
            ("Long ago", "2026-11-01T23:00Z"), ("Last week", "2026-11-15T23:00Z"), ("Tonight", "2026-11-21T10:00Z")
        )
        feed["mma/pfl/scoreboard"] = SportsFeedText.calendar(("Soon", "2026-11-27T23:00Z"))
        feed["mma/ufc/scoreboard?dates=20261115"] = SportsFeedText.card("Last week", "2026-11-15T20:00Z")
        // Filed under the day before its own.
        feed["mma/ufc/scoreboard?dates=20261121"] = #"{"events":[]}"#
        feed["mma/ufc/scoreboard?dates=20261120"] = SportsFeedText.card("Tonight", "2026-11-21T07:00Z")
        let page = await reader.fightPage(poster)
        XCTAssertEqual(page.value.upcoming.map(\.name), ["Tonight"])
        XCTAssertEqual(page.value.recent.map(\.name), ["Last week"])
        XCTAssertEqual(status(page.marks).failedSources, [.league("mma/pfl")])
        XCTAssertEqual(page.marks.filter(\.holdsActiveGames), [])

        // Ten hours after its start the card still counts, two and a half later the next one does.
        let now = await reader.posterNext(poster, starredSoccer: [], zone: eastern)
        XCTAssertEqual(now.next, .event(title: "Tonight", start: ESPNSportsFeed.date(from: "2026-11-21T10:00Z"), isTimeKnown: true))
        feed.now += 2.5 * 3600
        let later = await reader.posterNext(poster, starredSoccer: [], zone: eastern)
        XCTAssertEqual(later.next, .event(title: "Soon", start: ESPNSportsFeed.date(from: "2026-11-27T23:00Z"), isTimeKnown: true))
    }

    // MARK: Before a game is opened

    private func liveGame() async -> SportsGame? {
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .live, "2026-11-21T19:00Z", score: 7))
        return await day().value.first
    }

    func testAFreshGameIsAskedAndKept() async throws {
        let loaded = await liveGame()
        let game = try XCTUnwrap(loaded)
        feed[todayPath] = SportsFeedText.games(SportsFeedText.game("1", .finished, "2026-11-21T19:00Z", score: 28))
        feed.now += 10
        let fresh = await reader.freshGame(game)
        XCTAssertEqual(fresh?.state, .finished)
        XCTAssertEqual(feed.count(todayPath), 2)
        let page = await day()
        XCTAssertEqual(feed.count(todayPath), 2)
        XCTAssertEqual(page.value.map(\.awayScore), ["28"])
        XCTAssertEqual(page.marks.map(\.readAt), [feed.now])
        // Not listed, and failed.
        feed[todayPath] = SportsFeedText.games()
        let missing = await reader.freshGame(game)
        XCTAssertNil(missing)
        feed[todayPath] = nil
        let failed = await reader.freshGame(game)
        XCTAssertNil(failed)
        let unmarked = await day()
        XCTAssertEqual(unmarked.marks.map(\.failed), [false])
    }

    func testAFreshGameGoesFirstAndEndsAfterThreeSecondsInTheQueue() async throws {
        let loaded = await liveGame()
        let game = try XCTUnwrap(loaded)
        feed.holdsRequests = true
        feed.takeAsked()
        let days = (10...19).map { "202611\($0)" }
        let page = Task { await reader.leagueDays(nfl, days: days) }
        await waitUntil("four run") { self.feed.held.filter { !$0.hasPrefix("wait") }.count == 4 }
        await settle()

        // No place becomes free: it gives up after its three seconds, and is never sent.
        let late = Task { await reader.freshGame(game) }
        await waitUntil("it waits") { self.feed.held.contains("wait 3") }
        await settle()
        feed.release("wait 3")
        let none = await late.value
        XCTAssertNil(none)
        XCTAssertEqual(feed.count(todayPath), 0)

        // The first free place is its own, before the page's days that wait longer.
        let fresh = Task { await reader.freshGame(game) }
        await waitUntil("it waits") { self.feed.held.contains("wait 3") }
        await settle()
        feed.release(feed.asked[0])
        await waitUntil("five were sent") { self.feed.asked.count == 5 }
        XCTAssertEqual(feed.asked.last, todayPath)
        feed.release(todayPath)
        let found = await fresh.value
        XCTAssertEqual(found?.id, "1")
        XCTAssertFalse(feed.held.contains("wait 3"))
        page.cancel()
        _ = await page.value
        XCTAssertEqual(feed.mostRunning, 4)
    }

    func testAFreshGameDoesNotJoinASlowPageRead() async throws {
        let loaded = await liveGame()
        let game = try XCTUnwrap(loaded)
        feed.holdsRequests = true
        feed.takeAsked()
        let page = Task { await day(force: true) }
        await waitUntil("the page asks") { self.feed.held == [self.todayPath] }
        feed.holdsRequests = false
        feed.now += 2
        let fresh = await reader.freshGame(game)
        XCTAssertEqual(fresh?.id, "1")
        XCTAssertEqual(feed.count(todayPath), 2)
        // The page's older request fails after that: it knows nothing newer.
        feed[todayPath] = nil
        feed.release()
        let load = await page.value
        XCTAssertEqual(load.marks.map(\.failed), [false])
        XCTAssertEqual(load.marks.map(\.readAt), [feed.now])
    }
}
