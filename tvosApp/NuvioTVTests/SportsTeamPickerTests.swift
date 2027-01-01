import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T12: the choice of teams for My Teams and its window. Feeds, clock and channels are stand-ins, all teams invented.
@MainActor
final class SportsTeamPickerTests: XCTestCase {
    private final class Lineup: SportsLineup {
        var lineupRevision = 0
        var sportsPicture = SportsLineupPicture()
        var isFirstLoadRunning = false
        func beginSportsReading() {}
        func endSportsReading() {}
        func refreshChannelNames(olderThan age: TimeInterval) async -> Bool { false }
        func refreshGuideForSportsIfDue(now: Date) {}
    }

    private struct NoPicker: Error {}

    private let feed = SportsFeedFake()
    private let football = "football/nfl/teams?limit=1000"
    private let hockey = "hockey/nhl/teams?limit=1000"
    private var profile: FilmTestProfile!

    override func setUp() async throws {
        profile = FilmTestProfile()
        feed[football] = SportsFeedText.teams("1", "2")
        feed[hockey] = SportsFeedText.teams("5")
    }

    override func tearDown() async throws { profile.remove() }

    /// The tab on My Teams, with everything read.
    private func openMyTeams() async -> SportsScreenModel {
        let feed = feed
        let model = SportsScreenModel(
            data: SportsData(
                profileID: profile.id, reader: feed.makeReader(), memory: SportsSessionMemory(), now: { feed.now },
                sleep: { try await feed.sleep($0) }, zone: { TimeZone(identifier: "America/New_York")! }
            ),
            channels: SportsChannels(
                profileID: profile.id, now: { feed.now }, sleep: { try await feed.sleep($0) }, makeLineup: { Lineup() }
            ),
            recorder: SportsRecorderFake()
        )
        model.open(.myTeams)
        model.setShown(true)
        await waitUntil("the page is read") { !model.data.isLoading }
        _ = model.takeFocusRequest()
        return model
    }

    private func openPicker(_ model: SportsScreenModel) throws -> SportsTeamPicker {
        model.pressMyTeams()
        guard case .teamPicker(let picker) = model.window else { throw NoPicker() }
        return picker
    }

    private func league(_ key: String) throws -> SportsLeague { try XCTUnwrap(SportsLeague.league(forKey: key)) }

    private func ids(_ picker: SportsTeamPicker) -> [String]? {
        if case .teams = picker.state { return picker.teams.map(\.id) }
        return nil
    }

    private func waitForTeams(_ picker: SportsTeamPicker, _ wanted: [String], line: UInt = #line) async {
        await waitUntil("teams \(wanted)", line: line) { self.ids(picker) == wanted }
    }

    // MARK: The window

    func testTheButtonOpensThePageThenTheChoice() async throws {
        let model = await openMyTeams()
        model.open(.sport(posterKey: "nba"))
        model.pressMyTeams()
        XCTAssertEqual(model.page, .myTeams)
        XCTAssertNil(model.window)
        _ = model.takeFocusRequest()

        let picker = try openPicker(model)
        XCTAssertEqual(model.window?.openerKey, .header(.myTeams))
        XCTAssertEqual(picker.leagues, SportsLeague.all)
        XCTAssertEqual(picker.league, SportsLeague.all.first)
        model.pressMyTeams()
        XCTAssertEqual(model.window, .teamPicker(picker), "a second press")
        XCTAssertNotEqual(model.window, .teamPicker(SportsTeamPicker(data: model.data)))

        XCTAssertTrue(model.back())
        XCTAssertNil(model.window)
        XCTAssertEqual(model.page, .myTeams)
        XCTAssertEqual(model.takeFocusRequest(), .header(.myTeams))
        model.setShown(false)
    }

    func testItEndsWithItsWindow() async throws {
        let model = await openMyTeams()
        feed.holdsRequests = true
        let ways: [@MainActor () -> Void] = [{ model.closeWindow() }, { model.setShown(false) }]
        for (count, close) in ways.enumerated() {
            model.setShown(true)
            await waitUntil("the page is read") { !model.data.isLoading }
            weak var picker = try openPicker(model)
            await waitUntil("asked") { self.feed.held.contains(self.football) }
            close()
            XCTAssertNil(model.window)
            await waitUntil("it is gone") { picker == nil && self.feed.cancelled == count + 1 }
        }
    }

    // MARK: Reading

    func testALateAnswerOfAnotherLeagueChangesNothing() async throws {
        let model = await openMyTeams()
        feed.holdsRequests = true
        let picker = try openPicker(model)
        await waitUntil("asked") { self.feed.held.contains(self.football) }
        picker.choose(try league("hockey/nhl"))
        await waitUntil("asked") { self.feed.held.contains(self.hockey) }
        feed.release(football)
        await settle()
        XCTAssertEqual(picker.state, .loading)
        feed.release(hockey)
        await waitForTeams(picker, ["5"])
        XCTAssertEqual(picker.league.key, "hockey/nhl")
        model.setShown(false)
    }

    func testQuickChangesEndOnTheLastLeague() async throws {
        let model = await openMyTeams()
        let picker = try openPicker(model)
        picker.choose(try league("hockey/nhl"))
        picker.choose(try league("football/nfl"))
        picker.choose(try league("hockey/nhl"))
        await waitForTeams(picker, ["5"])
        model.setShown(false)
    }

    func testTheSameLeagueIsReadAgainOnlyAfterAFailure() async throws {
        feed[football] = nil
        let model = await openMyTeams()
        let picker = try openPicker(model)
        await waitUntil("failed") { picker.state == .failed }
        XCTAssertEqual(picker.teams, [])
        feed[football] = SportsFeedText.teams("1", "2")
        // A failed address is not asked again at once.
        feed.now += 3600
        feed.takeAsked()
        picker.choose(picker.league)
        XCTAssertEqual(picker.state, .loading)
        await waitForTeams(picker, ["1", "2"])
        XCTAssertEqual(feed.count(football), 1)
        picker.choose(picker.league)
        XCTAssertEqual(ids(picker), ["1", "2"])
        await settle()
        XCTAssertEqual(feed.count(football), 1)
        model.setShown(false)
    }

    func testAnOlderAnswerIsShownWhenTheNewReadFails() async throws {
        let model = await openMyTeams()
        let picker = try openPicker(model)
        await waitForTeams(picker, ["1", "2"])
        picker.choose(try league("hockey/nhl"))
        await waitForTeams(picker, ["5"])
        feed[football] = nil
        feed.now += 2 * 86_400
        feed.takeAsked()
        picker.choose(try league("football/nfl"))
        await waitForTeams(picker, ["1", "2"])
        XCTAssertEqual(feed.count(football), 1, "it was asked")
        model.setShown(false)
    }

    func testAnInterruptedReadStartsAgain() async throws {
        let model = await openMyTeams()
        feed.holdsRequests = true
        let picker = try openPicker(model)
        await waitUntil("asked") { self.feed.held.contains(self.football) }
        model.setInFront(false)
        await waitUntil("cancelled") { self.feed.cancelled == 1 }
        await settle()
        XCTAssertEqual(picker.state, .loading, "neither teams nor a failure")
        model.setInFront(true)
        await waitUntil("asked again") { self.feed.held.contains(self.football) }

        // Gone and back before the cancelled read has said so.
        model.setCovered(true)
        model.setCovered(false)
        await waitUntil("cancelled") { self.feed.cancelled == 2 }
        await waitUntil("asked again") { self.feed.held.contains(self.football) }
        feed.holdsRequests = false
        feed.release()
        await waitForTeams(picker, ["1", "2"])

        feed.takeAsked()
        model.setInFront(false)
        model.setInFront(true)
        await settle()
        XCTAssertEqual(ids(picker), ["1", "2"])
        XCTAssertEqual(feed.count(football), 0, "they are there")
        model.setShown(false)
    }

    // MARK: Following and searching

    func testFollowingIsSeenEverywhereAndReadsThePageAgain() async throws {
        let model = await openMyTeams()
        let picker = try openPicker(model)
        await waitForTeams(picker, ["1", "2"])
        let team = try XCTUnwrap(picker.teams.first)
        let football = picker.league
        XCTAssertFalse(picker.isFollowing(team))
        XCTAssertEqual(picker.followedCount(in: football), 0)
        feed.takeAsked()

        picker.toggle(team)
        XCTAssertTrue(picker.isFollowing(team))
        XCTAssertTrue(model.data.isFollowing(team))
        XCTAssertEqual(SportsSettingsStore(profileID: profile.id)?.followedTeams.map(\.teamID), ["1"])
        XCTAssertEqual(picker.followedCount(in: football), 1)
        XCTAssertEqual(picker.followedCount(in: try league("hockey/nhl")), 0)
        XCTAssertTrue(model.data.isLoading)
        await waitUntil("the page is read") { !model.data.isLoading }
        XCTAssertEqual(feed.count("football/nfl/teams/1/schedule"), 1)
        XCTAssertEqual(ids(picker), ["1", "2"], "the choice stays")

        picker.toggle(team)
        XCTAssertFalse(picker.isFollowing(team))
        XCTAssertEqual(picker.followedCount(in: football), 0)
        model.setShown(false)
    }

    func testARacingSeriesIsOneEntry() async throws {
        let model = await openMyTeams()
        let picker = try openPicker(model)
        let racing = try league("racing/f1")
        picker.choose(racing)
        await waitForTeams(picker, [SportsLeague.wholeLeagueTeamID])
        let whole = try XCTUnwrap(picker.teams.first)
        XCTAssertEqual(whole.name, racing.displayName)
        picker.toggle(whole)
        XCTAssertTrue(picker.isFollowing(whole))
        XCTAssertEqual(picker.followedCount(in: racing), 1)
        model.setShown(false)
    }

    func testTheSearchIgnoresAccentsAndStaysWithAnotherLeague() async throws {
        func team(_ id: String, _ name: String) -> String { #"{"team":{"id":"\#(id)","displayName":"\#(name)"}}"# }
        func answer(_ teams: String...) -> String {
            #"{"sports":[{"leagues":[{"teams":[\#(teams.joined(separator: ","))]}]}]}"#
        }
        feed[football] = answer(team("1", "Rivertown Otters"), team("2", "Atlético Lakeside"))
        feed[hockey] = answer(team("5", "Atletico Hilltop"), team("6", "Bayview Comets"))
        let model = await openMyTeams()
        let picker = try openPicker(model)
        await waitUntil("teams") { picker.teams.count == 2 }
        picker.query = "ATLETICO"
        XCTAssertEqual(picker.teams.map(\.id), ["2"])
        picker.choose(try league("hockey/nhl"))
        XCTAssertEqual(picker.query, "ATLETICO")
        await waitForTeams(picker, ["5"])
        picker.query = "atlético"
        XCTAssertEqual(picker.teams.map(\.id), ["5"])
        picker.query = "nobody"
        XCTAssertEqual(ids(picker), [], "the league is there, no team matches")
        picker.query = " "
        XCTAssertEqual(picker.teams.count, 2)
        model.setShown(false)
    }
}
