import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T8: when the Sports tab is there, its pages and Back, the highlight it gives back, the status line, and when the screen's
/// model reads. Feeds, clock and channels are stand-ins.
@MainActor
final class SportsScreenModelTests: XCTestCase {
    private final class Lineup: SportsLineup {
        var lineupRevision = 0
        var sportsPicture = SportsLineupPicture()
        var isFirstLoadRunning = false
        private(set) var isRead = false
        private(set) var begun = 0
        func beginSportsReading() {
            isRead = true
            begun += 1
        }
        func endSportsReading() { isRead = false }
        func refreshChannelNames(olderThan age: TimeInterval) async -> Bool { false }
        func refreshGuideForSportsIfDue(now: Date) {}
    }

    private let feed = SportsFeedFake()
    private let lineup = Lineup()
    private var profile: FilmTestProfile!

    override func setUp() async throws { profile = FilmTestProfile() }
    override func tearDown() async throws { profile.remove() }

    private func makeModel() -> SportsScreenModel {
        let feed = feed, lineup = lineup
        return SportsScreenModel(
            data: SportsData(
                profileID: profile.id, reader: feed.makeReader(), memory: SportsSessionMemory(), now: { feed.now },
                sleep: { try await feed.sleep($0) }, zone: { TimeZone(identifier: "America/New_York")! }
            ),
            channels: SportsChannels(
                profileID: profile.id, now: { feed.now }, sleep: { try await feed.sleep($0) }, makeLineup: { lineup }
            ),
            recorder: SportsRecorderFake()
        )
    }

    // MARK: The tab

    func testTheTabIsThereOnlyWithLiveTVAndItsSwitch() {
        XCTAssertTrue(SportsTabRule.isShown(showsLiveTV: true, glassLiveTV: true))
        XCTAssertFalse(SportsTabRule.isShown(showsLiveTV: true, glassLiveTV: false))
        XCTAssertFalse(SportsTabRule.isShown(showsLiveTV: false, glassLiveTV: true))
        XCTAssertFalse(SportsTabRule.isShown(showsLiveTV: false, glassLiveTV: false))
    }

    // MARK: Pages

    func testBackGoesToTheStartPageAndThePosterShownLast() {
        let model = makeModel()
        XCTAssertFalse(model.canGoBack)
        XCTAssertFalse(model.back())
        XCTAssertNil(model.takeFocusRequest())

        model.open(.sport(posterKey: "nba"))
        XCTAssertEqual(model.page, .sport(posterKey: "nba"))
        XCTAssertTrue(model.canGoBack)
        XCTAssertEqual(model.takeFocusRequest(), .tab(.fixtures))
        XCTAssertNil(model.takeFocusRequest(), "once")
        XCTAssertTrue(model.back())
        XCTAssertEqual(model.page, .start)
        XCTAssertEqual(model.takeFocusRequest(), .poster("nba"))

        // From a sport to My Teams: one step back to the start page, on My Teams.
        model.open(.sport(posterKey: "nba"))
        model.open(.myTeams)
        XCTAssertTrue(model.back())
        XCTAssertEqual(model.page, .start)
        XCTAssertEqual(model.takeFocusRequest(), .header(.myTeams))
        XCTAssertFalse(model.back())
    }

    func testTheOpenPageAgainChangesNothing() {
        let model = makeModel()
        model.open(.myTeams)
        _ = model.takeFocusRequest()
        model.open(.myTeams)
        XCTAssertNil(model.focusRequest)
    }

    func testWhereTheHighlightGoesOnEachPage() throws {
        let model = makeModel()
        XCTAssertEqual(model.defaultKey, .poster("futbol"))
        try XCTUnwrap(SportsSettingsStore(profileID: profile.id)).setStarredSports(["nhl"])
        XCTAssertEqual(model.defaultKey, .poster("nhl"))
        XCTAssertEqual(model.posters.count, SportsPoster.all.count)
        model.open(.myTeams)
        XCTAssertEqual(model.defaultKey, .header(.myTeams))
        for sport in ["futbol", "nfl", "f1"] {
            model.open(.sport(posterKey: sport))
            XCTAssertEqual(model.defaultKey, .tab(.fixtures))
        }
        model.open(.sport(posterKey: "mma"))
        XCTAssertEqual(model.defaultKey, .fightCategory(nil))
    }

    func testBackClosesTheWindowFirst() {
        let model = makeModel()
        model.open(.sport(posterKey: "nba"))
        _ = model.takeFocusRequest()
        model.show(.settings)
        XCTAssertTrue(model.back())
        XCTAssertNil(model.window)
        XCTAssertEqual(model.page, .sport(posterKey: "nba"))
        XCTAssertEqual(model.takeFocusRequest(), .header(.settings))
        model.closeWindow()
        XCTAssertNil(model.focusRequest, "none was open")

        XCTAssertTrue(model.back())
        model.show(.settings)
        XCTAssertTrue(model.canGoBack, "a window on the start page")
        XCTAssertTrue(model.back())
        XCTAssertFalse(model.canGoBack)
    }

    // MARK: The highlight

    func testTheHighlightComesBackAfterACoverInEitherOrder() {
        for coverFirst in [true, false] {
            var memory = SportsFocusMemory()
            XCTAssertNil(memory.noteReachable(true))
            memory.noteFocus(.item("7"), isReachable: true)
            if coverFirst { XCTAssertNil(memory.noteReachable(false)) }
            memory.noteFocus(nil, isReachable: false)
            if !coverFirst { XCTAssertNil(memory.noteReachable(false)) }
            XCTAssertEqual(memory.noteReachable(true), .item("7"))
            XCTAssertNil(memory.noteReachable(true), "only when it changes")
        }
    }

    func testAViewerWhoLeftThePageIsNotPulledBack() {
        var memory = SportsFocusMemory()
        _ = memory.noteReachable(true)
        memory.noteFocus(.header(.refresh), isReachable: true)
        memory.noteFocus(nil, isReachable: true)
        _ = memory.noteReachable(false)
        XCTAssertNil(memory.noteReachable(true))

        memory.noteFocus(.poster("nfl"), isReachable: true)
        _ = memory.noteReachable(false)
        memory.noteFocus(nil, isReachable: false)
        memory.forget()
        XCTAssertNil(memory.noteReachable(true), "the tab was left")
    }

    func testADroppedClaimIsNotAViewerWhoLeft() {
        var memory = SportsFocusMemory()
        _ = memory.noteReachable(true)
        memory.beginClaim(.item("7"))
        memory.noteFocus(.item("7"), isReachable: true)
        memory.noteFocus(nil, isReachable: true)
        _ = memory.noteReachable(false)
        XCTAssertEqual(memory.noteReachable(true), .item("7"), "a player opened during the claim")

        memory.beginClaim(.item("7"))
        memory.noteFocus(nil, isReachable: true)
        memory.endClaim(focus: nil)
        _ = memory.noteReachable(false)
        XCTAssertNil(memory.noteReachable(true), "it ended without the highlight")

        memory.beginClaim(.item("7"))
        memory.noteFocus(.poster("nfl"), isReachable: true)
        memory.endClaim(focus: .poster("nfl"))
        memory.noteFocus(nil, isReachable: true)
        _ = memory.noteReachable(false)
        XCTAssertNil(memory.noteReachable(true), "the viewer left afterwards")
    }

    // MARK: The second after the page is back

    private typealias Places = [SportsFocusReturn.Place]

    /// One place per look, until the watch says stop. The steps, and the line of the export.
    private func watch(
        _ places: Places, wanted: SportsFocusKey? = .item("7"), viewer: SportsFocusReturn.ViewerMove? = nil, from: Int = 0,
        coveredFrom: Int = .max
    ) -> (steps: [SportsFocusReturn.Step], line: String) {
        var watch = SportsFocusReturn(wanted: wanted)
        var steps: [SportsFocusReturn.Step] = []
        for (index, place) in places.enumerated() {
            steps.append(watch.look(
                at: SportsFocusReturn.lookTimes[index], place: place, viewerMove: index >= from ? viewer : nil,
                isReachable: index < coveredFrom
            ))
            if steps.last == .stop { break }
        }
        return (steps, watch.line(wasCut: false))
    }

    func testAHighlightThatStaysIsLeftAlone() {
        let (steps, line) = watch(Places(repeating: .wanted, count: 7))
        XCTAssertEqual(steps, Array(repeating: .wait, count: 7))
        XCTAssertEqual(line, "return wanted=item looks=0.10:wanted,0.25:wanted,0.40:wanted,0.55:wanted,0.70:wanted,0.85:wanted,"
            + "1.00:wanted again=0 viewer=no end=stayed")
    }

    func testAHighlightTakenAwayIsClaimedAgainAtMostTwice() {
        let fixtures = SportsFocusReturn.Place.page(.tab(.fixtures))
        let once = watch([.wanted, .wanted, fixtures, .wanted, .wanted, .wanted, .wanted])
        XCTAssertEqual(once.steps, [.wait, .wait, .claimAgain, .wait, .wait, .wait, .wait])
        XCTAssertTrue(once.line.hasSuffix("again=1 viewer=no end=stayed"), once.line)

        XCTAssertEqual(watch([.wanted, fixtures, .wanted, .nothing, .wanted, fixtures, fixtures]).steps,
                       [.wait, .claimAgain, .wait, .claimAgain, .wait, .wait, .wait], "the third time it stays there")
        XCTAssertEqual(watch([.wanted, .wanted, .wanted, .wanted, .wanted, .wanted, fixtures, fixtures]).steps,
                       [.wait, .wait, .wait, .wait, .wait, .wait, .claimAgain, .wait], "nothing is claimed after the second")
    }

    func testAClaimThatNeverLandsHasTimeAndEnds() {
        for place in [SportsFocusReturn.Place.page(.tab(.fixtures)), .bar, .outside] {
            let (steps, line) = watch(Places(repeating: place, count: 7))
            XCTAssertEqual(steps, [.wait, .claimAgain, .wait, .claimAgain, .wait, .wait, .wait])
            XCTAssertTrue(line.hasSuffix("again=2 viewer=no end=elsewhere"), line)
        }
    }

    func testACardThatIsGoneIsGivenUp() {
        let (steps, line) = watch(Places(repeating: .nothing, count: 7), wanted: .liveCard)
        XCTAssertEqual(steps.filter { $0 == .claimAgain }.count, 2)
        XCTAssertEqual(steps.last, .wait, "the screen then gives the highlight its first place")
        XCTAssertTrue(line.hasPrefix("return wanted=liveCard looks=0.10:nothing,"), line)
    }

    func testTheViewerAlwaysWins() {
        for move in [SportsFocusReturn.ViewerMove.direction, .key, .ok] {
            let (steps, line) = watch([.wanted, .page(.item("8"))], viewer: move, from: 1)
            XCTAssertEqual(steps, [.wait, .stop])
            XCTAssertEqual(line, "return wanted=item looks=0.10:wanted,0.25:item again=0 viewer=\(move.rawValue) end=viewer")
            XCTAssertEqual(watch([.nothing, .nothing], viewer: move).steps, [.stop], "before the claim landed")
            XCTAssertEqual(watch([.wanted, .page(.allSports), .page(.allSports)], viewer: move, from: 2).steps,
                           [.wait, .claimAgain, .stop], "after it was claimed again")
        }
    }

    func testNobodyIsPulledOutOfTheBarOrTheSidebar() {
        for place in [SportsFocusReturn.Place.bar, .outside] {
            XCTAssertEqual(watch([.wanted, place, place, place, place, place, place]).steps, Array(repeating: .wait, count: 7))
        }
    }

    func testAPageCoveredAgainEndsTheWatch() {
        let (steps, line) = watch([.wanted, .nothing], coveredFrom: 1)
        XCTAssertEqual(steps, [.wait, .stop])
        XCTAssertTrue(line.hasSuffix("end=covered"), line)
        XCTAssertTrue(SportsFocusReturn(wanted: nil).line(wasCut: true).hasSuffix("end=cut"))
    }

    func testWithoutACardItOnlyLooks() {
        let (steps, line) = watch(Places(repeating: .page(.team("football/nfl/12")), count: 7), wanted: nil)
        XCTAssertEqual(steps, Array(repeating: .wait, count: 7))
        XCTAssertTrue(line.hasPrefix("return wanted=none looks=0.10:team,0.25:team,"), line)
        XCTAssertFalse(line.contains("nfl"))
    }

    func testWhatHoldsTheHighlight() {
        var memory = SportsFocusMemory()
        _ = memory.noteReachable(true)
        XCTAssertFalse(memory.holds(.liveCard))
        memory.noteFocus(.liveCard, isReachable: true)
        XCTAssertTrue(memory.holds(.liveCard))
        XCTAssertFalse(memory.holds(.poster("nfl")))
        memory.noteFocus(nil, isReachable: false)
        _ = memory.noteReachable(false)
        XCTAssertTrue(memory.holds(.liveCard), "a player is over it")
        XCTAssertEqual(memory.noteReachable(true), .liveCard)
        memory.beginClaim(.liveCard)
        memory.noteFocus(nil, isReachable: true)
        XCTAssertTrue(memory.holds(.liveCard), "it is being given back")
        memory.endClaim(focus: .liveCard)
        memory.noteFocus(.poster("nfl"), isReachable: true)
        XCTAssertFalse(memory.holds(.liveCard))
        memory.noteFocus(.liveCard, isReachable: true)
        memory.noteFocus(nil, isReachable: true)
        XCTAssertFalse(memory.holds(.liveCard), "the viewer went to the bar")
        memory.noteFocus(.liveCard, isReachable: true)
        memory.forget()
        XCTAssertFalse(memory.holds(.liveCard), "the tab was left")
    }

    func testAStarMovesAPosterToTheFrontAndBack() {
        let model = makeModel()
        let before = model.posters.map(\.key)
        model.data.toggleStar(posterKey: "nhl")
        model.data.toggleStar(posterKey: "wwe")
        XCTAssertEqual(model.posters.map(\.key), ["nhl", "wwe"] + before.filter { $0 != "nhl" && $0 != "wwe" })
        XCTAssertEqual(SportsSettingsStore(profileID: profile.id)?.starredSports, ["nhl", "wwe"])
        model.data.toggleStar(posterKey: "nhl")
        XCTAssertEqual(model.posters.first?.key, "wwe")
        model.data.toggleStar(posterKey: "wwe")
        XCTAssertEqual(model.posters.map(\.key), before)
    }

    // MARK: The status line

    private func mark(_ source: SportsReadSource, failed: Bool = false, readAt: Date? = nil) -> SportsReadMark {
        SportsReadMark(source: source, readAt: readAt, failed: failed, holdsActiveGames: false)
    }

    private func line(_ marks: [SportsReadMark], isLoading: Bool = false, isTeamList: Bool = false) -> SportsStatusLine {
        SportsStatusLine(status: SportsReadStatus(marks: marks), isLoading: isLoading, isTeamList: isTeamList)
    }

    func testTheStatusLineWithoutFailures() {
        let now = feed.now
        XCTAssertEqual(line([]), .none)
        XCTAssertEqual(line([mark(.soccer)]), .none)
        XCTAssertEqual(line([mark(.soccer, readAt: now), mark(.league("football/nfl"), readAt: now - 60)]), .updated(now - 60))
    }

    func testLoadingWinsOverAll() {
        XCTAssertEqual(line([], isLoading: true), .updating)
        XCTAssertEqual(line([mark(.soccer, failed: true)], isLoading: true), .updating)
        XCTAssertEqual(line([mark(.soccer, readAt: feed.now)], isLoading: true), .updating)
    }

    func testNothingAtAllIsAFailureAndOlderScoresAreNot() {
        let failed = mark(.league("football/nfl"), failed: true)
        XCTAssertEqual(line([failed]), .failed(.schedule))
        XCTAssertEqual(line([failed], isTeamList: true), .failed(.teams))
        XCTAssertEqual(
            line([mark(.league("football/nfl"), failed: true, readAt: feed.now)]),
            .partial(names: ["NFL"], more: 0, scoresAt: feed.now)
        )
        XCTAssertEqual(line([failed, mark(.soccer)]), .partial(names: ["NFL"], more: 0, scoresAt: nil))
    }

    func testAPageIsCompleteOnlyWhenEveryReadSucceeded() {
        let league = SportsReadSource.league("football/nfl")
        func isComplete(_ marks: SportsReadMark...) -> Bool { SportsReadStatus(marks: marks).isComplete }
        XCTAssertFalse(isComplete(), "nothing read yet")
        XCTAssertTrue(isComplete(mark(league, readAt: feed.now)))
        XCTAssertFalse(isComplete(mark(league)), "nothing was asked")
        XCTAssertFalse(isComplete(mark(league, failed: true, readAt: feed.now)), "an older answer")
        XCTAssertFalse(isComplete(mark(league, readAt: feed.now), mark(.soccer, failed: true)))
    }

    func testTheNamesOfWhatFailed() {
        let now = feed.now
        let team = FollowedSportsTeam(leagueKey: "soccer/eng.1", teamID: "1", name: "Team", logoURL: nil)
        let other = FollowedSportsTeam(leagueKey: "soccer/eng.1", teamID: "2", name: "Other", logoURL: nil)
        func names(_ sources: SportsReadSource...) -> SportsStatusLine {
            line(sources.map { mark($0, failed: true) } + [mark(.league("hockey/nhl"), readAt: now)])
        }
        XCTAssertEqual(names(.soccer, .poster("wwe")), .partial(names: ["Fútbol", "WWE"], more: 0, scoresAt: now))
        XCTAssertEqual(names(.team(team), .team(other)), .partial(names: ["Team", "Other"], more: 0, scoresAt: now))
        XCTAssertEqual(
            names(.league("mma/ufc"), .league("mma/pfl")), .partial(names: ["MMA / Muay Thai"], more: 0, scoresAt: now)
        )
        XCTAssertEqual(
            names(.league("football/nfl"), .league("basketball/nba"), .league("baseball/mlb")),
            .partial(names: ["NFL", "NBA", "MLB"], more: 0, scoresAt: now)
        )
        XCTAssertEqual(
            names(.league("football/nfl"), .league("basketball/nba"), .league("baseball/mlb"), .soccer, .poster("boxing")),
            .partial(names: ["NFL", "NBA", "MLB"], more: 2, scoresAt: now)
        )
        // A key without a name is not shown, but counts.
        XCTAssertEqual(names(.league("invented/one")), .partial(names: [], more: 1, scoresAt: now))
        XCTAssertEqual(
            names(.league("invented/one"), .league("football/nfl")), .partial(names: ["NFL"], more: 1, scoresAt: now)
        )
    }

    // MARK: When it reads

    func testItReadsOnlyWhileTheTabIsShownAndKeepsThePage() async {
        let model = makeModel()
        model.open(.sport(posterKey: "nba"))
        XCTAssertNil(model.data.page)
        XCTAssertFalse(lineup.isRead)

        model.setShown(true)
        model.setShown(true)
        XCTAssertEqual(model.data.page, .league(posterKey: "nba", filter: .all))
        XCTAssertTrue(lineup.isRead)
        XCTAssertEqual(lineup.begun, 1)
        model.open(.myTeams)
        XCTAssertEqual(model.data.page, .myTeams)

        model.setShown(false)
        XCTAssertNil(model.data.page)
        XCTAssertNil(model.focusRequest, "nothing is claimed on the way back")
        XCTAssertFalse(lineup.isRead)
        XCTAssertEqual(model.page, .myTeams)
        model.setShown(true)
        XCTAssertEqual(model.data.page, .myTeams)
        model.setShown(false)
    }

    func testAPlayerStopsTheSchedulesButNotTheChannels() {
        let model = makeModel()
        model.setShown(true)
        XCTAssertTrue(model.data.isLoading)
        model.setCovered(true)
        model.setCovered(true)
        XCTAssertFalse(model.data.isLoading)
        XCTAssertTrue(lineup.isRead)
        model.setCovered(false)
        XCTAssertTrue(model.data.isLoading)
        XCTAssertEqual(lineup.begun, 1)
        model.setShown(false)
    }

    func testTheBackgroundAndTheSwitchStopBoth() {
        let model = makeModel()
        model.setShown(true)
        model.setInFront(false)
        XCTAssertFalse(model.data.isLoading)
        XCTAssertFalse(lineup.isRead)
        model.setInFront(true)
        XCTAssertTrue(model.data.isLoading)
        XCTAssertTrue(lineup.isRead)
        profile.setSwitch(false)
        model.data.checkPermission()
        model.channels.checkPermission()
        XCTAssertFalse(model.data.isLoading)
        XCTAssertFalse(lineup.isRead)
        model.setShown(false)
    }

    func testALateOldScreenDoesNotStopItsSuccessor() {
        let model = makeModel()
        let old = UUID(), new = UUID()
        model.screenAppeared(old)
        model.setShown(true)
        model.show(.settings)
        model.screenAppeared(old)
        XCTAssertEqual(model.window, .settings, "the same screen")
        model.screenAppeared(new)
        XCTAssertNil(model.window)
        model.screenDisappeared(old, isTabSelected: true)
        XCTAssertTrue(lineup.isRead)
        model.screenDisappeared(new, isTabSelected: true)
        XCTAssertFalse(lineup.isRead)
    }

    func testAPageUnderItsOwnWindowIsNotLeft() {
        let model = makeModel()
        let id = UUID()
        model.screenAppeared(id)
        model.setShown(true)
        model.show(.settings)
        model.screenDisappeared(id, isTabSelected: true)
        XCTAssertEqual(model.window, .settings)
        XCTAssertTrue(lineup.isRead)
        model.screenAppeared(id)
        XCTAssertEqual(model.window, .settings, "back under it")

        model.screenDisappeared(id, isTabSelected: false)
        XCTAssertNil(model.window, "another tab")
        XCTAssertFalse(lineup.isRead)

        model.setShown(true)
        model.show(.settings)
        let models = SportsModels()
        _ = models.model(for: "a") { model }
        models.keepOnly("b")
        XCTAssertNil(model.window, "another profile")
        XCTAssertFalse(lineup.isRead)
    }

    func testWhenAPlayerMayOpen() {
        let model = makeModel()
        XCTAssertFalse(model.mayOpenPlayer)
        model.setShown(true)
        XCTAssertTrue(model.mayOpenPlayer)
        model.setCovered(true)
        XCTAssertFalse(model.mayOpenPlayer)
        model.setCovered(false)
        model.setInFront(false)
        XCTAssertFalse(model.mayOpenPlayer)
        model.setInFront(true)
        model.show(.settings)
        XCTAssertFalse(model.mayOpenPlayer)
        model.closeWindow()
        XCTAssertTrue(model.mayOpenPlayer)
        model.setShown(false)
        XCTAssertFalse(model.mayOpenPlayer)
    }

    func testTheReleaseOfAHeldPressDoesNothingAndTheNextPressCounts() {
        let press = SportsHeldPress()
        XCTAssertTrue(press.allowsAction())
        press.began()
        XCTAssertFalse(press.allowsAction())
        XCTAssertTrue(press.allowsAction(), "never more than one is lost, whatever tvOS reports")
        press.began()
        press.ended()
        XCTAssertTrue(press.allowsAction())
    }

    func testAnotherProfileEndsTheModelOfTheOneBefore() {
        let models = SportsModels()
        var made = 0
        func model(_ id: String) -> SportsScreenModel {
            models.model(for: id) {
                made += 1
                return makeModel()
            }
        }
        let first = model("a")
        XCTAssertTrue(first === model("a"))
        first.setShown(true)
        let second = model("b")
        XCTAssertEqual(made, 2)
        models.keepOnly("b")
        XCTAssertNil(first.data.page)
        XCTAssertFalse(lineup.isRead)
        XCTAssertTrue(second === model("b"))
        XCTAssertFalse(first === model("a"))
        models.keepOnly(nil)
        XCTAssertFalse(second === model("b"))
    }

    func testTheRowAboveAPill() {
        XCTAssertEqual(SportsFocusKey.tab(.fixtures).entryRowAbove(isSoccer: false), .sports)
        XCTAssertEqual(SportsFocusKey.tab(.teams).entryRowAbove(isSoccer: false), .sports)
        XCTAssertEqual(SportsFocusKey.fightCategory(nil).entryRowAbove(isSoccer: false), .sports)
        XCTAssertEqual(SportsFocusKey.tab(.teams).entryRowAbove(isSoccer: true), .leagues)
        for filter in SportsFixtureFilter.allCases {
            XCTAssertEqual(SportsFocusKey.filter(filter).entryRowAbove(isSoccer: false), .sports)
            XCTAssertEqual(SportsFocusKey.filter(filter).entryRowAbove(isSoccer: true), .leagues)
        }
        XCTAssertEqual(SportsFocusKey.soccerLeague("any").entryRowAbove(isSoccer: true), .sports)
        // Up from the row of sports is the sidebar's, and a card has the tabs above it.
        XCTAssertNil(SportsFocusKey.sport("nfl").entryRowAbove(isSoccer: false))
        XCTAssertNil(SportsFocusKey.allSports.entryRowAbove(isSoccer: true))
        XCTAssertNil(SportsFocusKey.item("game").entryRowAbove(isSoccer: false))
    }
}
