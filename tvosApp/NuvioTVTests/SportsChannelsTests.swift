import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T7: the channels of a game, from an invented lineup. Clock, waits and the loading of names are stand-ins; locks and folders
/// on the real model are in `LiveTVGlassLineupOwnerTests`.
@MainActor
final class SportsChannelsTests: XCTestCase {
    /// Whether the clock goes on during the short waits of a lookup for the first load.
    private final class ShortWaits: @unchecked Sendable { var pass = true }

    private let clock = SportsFeedFake()
    private let shortWaits = ShortWaits()
    private var profile: FilmTestProfile!
    private let alpha = LineupFake.source("Alpha"), beta = LineupFake.source("Beta")
    private var lineup = LineupFake()
    private var made = 0

    private let title = "NFL Football: Dallas Cowboys at Houston Texans"
    private let eventName = "NFL 01: Dallas Cowboys at Houston Texans"

    override func setUp() async throws { profile = FilmTestProfile() }
    override func tearDown() async throws { profile.remove() }

    private func game(
        _ id: String = "1", _ state: SportsGameState = .live, in seconds: TimeInterval = 0, on networks: [String] = ["ESPN"]
    ) -> SportsGame {
        SportsGame(
            id: id, eventID: id, leagueKey: "football/nfl", title: "Dallas Cowboys at Houston Texans", start: clock.now + seconds,
            state: state,
            competitors: [
                SportsCompetitor(teamID: "6", name: "Dallas Cowboys", shortName: "Cowboys", isHome: false, location: "Dallas"),
                SportsCompetitor(teamID: "34", name: "Houston Texans", shortName: "Texans", isHome: true, location: "Houston"),
            ],
            broadcasts: networks
        )
    }

    private func makeChannels() -> SportsChannels {
        let clock = clock, shortWaits = shortWaits
        return SportsChannels(
            profileID: profile.id, now: { clock.now },
            sleep: { seconds in
                guard seconds < 1 else { return try await clock.sleep(seconds) }
                if shortWaits.pass { clock.now += seconds }
                try await Task.sleep(nanoseconds: 1_000_000)
            },
            makeLineup: {
                self.made += 1
                return self.lineup
            }
        )
    }

    /// Open channels over the lineup as it is.
    private func open() -> SportsChannels {
        let channels = makeChannels()
        channels.open()
        return channels
    }

    /// As `open()`; from then on a loading of names runs until the test ends it.
    private func openHolding() async -> SportsChannels {
        let channels = open()
        await waitUntil("old names") { self.lineup.asked == [1800] }
        await settle()
        lineup.answersAtOnce = nil
        return channels
    }

    /// Waits without letting much time pass, to act while a search runs.
    private func soon(_ condition: () -> Bool) async {
        for _ in 0..<20_000 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 200_000)
        }
        XCTFail("never")
    }

    /// The programme on now, on a guide id of its own.
    private func programme(
        _ source: IPTVSource, _ guideID: String, _ title: String, _ subtitle: String? = nil,
        from: TimeInterval = -600, to: TimeInterval = 7200
    ) -> IPTVProgramme {
        IPTVProgramme(
            channelID: IPTVPreparedLineup.scopedGuideID(sourceID: source.id, rawGuideID: guideID),
            title: title, start: clock.now + from, end: clock.now + to, subtitle: subtitle
        )
    }

    private func settings() throws -> SportsSettingsStore { try XCTUnwrap(SportsSettingsStore(profileID: profile.id)) }

    private func key(_ source: IPTVSource, _ name: String) -> String {
        IPTVFavoritesStore.key(sourceID: source.id, channelID: LineupFake.id(source, name))
    }

    // MARK: Each provider's own copy

    func testTheFirstProvidersCopyComesFirstWhicheverIsTheMainChannel() async throws {
        // The second has the better picture, or the same one.
        for (first, second) in [("ESPN HD", "ESPN 4K"), ("ESPN 4K", "ESPN HD"), ("ESPN HD", "ESPN HD")] {
            lineup = LineupFake()
            lineup.set([(alpha, [.init(first, "espn")]), (beta, [.init(second, "espn")])])
            lineup.setGuide([programme(alpha, "espn", title), programme(beta, "espn", title)])
            XCTAssertEqual(lineup.sportsPicture.lineup.baseChannels.count, 1, "merged")
            let channels = open()
            for order in [[alpha, beta], [beta, alpha]] {
                try settings().setProviderOrder(order.map(\.id.uuidString))
                let answer = await channels.lookup(game())
                XCTAssertEqual(answer.options.map(\.providerName), order.map(\.name))
                XCTAssertTrue(answer.isComplete)
                let option = try XCTUnwrap(answer.options.first)
                let name = order[0] == alpha ? first : second
                XCTAssertTrue(option.match.isSure)
                XCTAssertEqual(option.id, key(order[0], name))
                XCTAssertEqual(option.channel.id, LineupFake.id(order[0], name))
                XCTAssertEqual(option.channel.name, name)
                XCTAssertEqual(option.channel.sourceID, order[0].id)
                XCTAssertEqual(option.channel.streamURL, LineupFake.url(order[0], name))
                XCTAssertEqual(option.channel.group, "\(order[0].name) Sports")
                XCTAssertEqual(option.channel.catchupInfo, LineupFake.catchup(order[0]))
                XCTAssertEqual(option.channel.guideID, IPTVPreparedLineup.scopedGuideID(sourceID: order[0].id, rawGuideID: "espn"))
                XCTAssertEqual(option.channel.backups, [])
                XCTAssertEqual(option.channel.memberSourceIDs, [order[0].id])
            }
            channels.close()
        }
    }

    func testABorrowedGuideDoesNotCount() async throws {
        lineup.set([(alpha, [.init("ESPN 4K")]), (beta, [.init("ESPN", "espn")])])
        lineup.setGuide([programme(beta, "espn", title)])
        let row = try XCTUnwrap(lineup.sportsPicture.lineup.baseChannels.first)
        XCTAssertEqual(row.sourceID, alpha.id)
        XCTAssertNotNil(row.guideID, "the row shows the other copy's guide")
        let answer = await open().lookup(game())
        XCTAssertEqual(answer.options.map(\.providerName), ["Beta", "Alpha"])
        XCTAssertEqual(answer.options.map(\.match.isSure), [true, false])
        XCTAssertNil(answer.options[1].programme)
        XCTAssertNil(answer.options[1].channel.guideID)
    }

    func testAGuideFoundByNameAndOneChosenByTheViewerCount() async throws {
        lineup.set([(alpha, [.init("Arena One", "one"), .init("Arena Two"), .init("Arena Three", "three")])])
        lineup.setGuide([
            programme(alpha, "one", "Cooking"), programme(alpha, "name:\(LineupFake.id(alpha, "Arena Two"))", title),
            programme(alpha, "three", title),
        ])
        let channels = open()
        var names = await channels.lookup(game()).options.map(\.channel.name)
        XCTAssertEqual(names, ["Arena Two", "Arena Three"])
        lineup.guideOverrides = [key(alpha, "Arena One"): IPTVPreparedLineup.scopedGuideID(sourceID: alpha.id, rawGuideID: "three")]
        names = await channels.lookup(game()).options.map(\.channel.name)
        XCTAssertEqual(names, ["Arena One", "Arena Two", "Arena Three"])
    }

    func testTheSubtitleAloneNamesTheGameAtItsMoment() async {
        lineup.set([(alpha, [.init("Arena One", "one"), .init("Arena Two", "two")])])
        lineup.setGuide([
            programme(alpha, "one", "Live Sports", "Dallas Cowboys at Houston Texans", to: 3600),
            programme(alpha, "two", "Studio", to: 3600),
            programme(alpha, "two", "Live Sports", "Dallas Cowboys at Houston Texans", from: 3600, to: 7200),
        ])
        let channels = open()
        let now = await channels.lookup(game())
        XCTAssertEqual(now.options.map(\.channel.name), ["Arena One"])
        XCTAssertEqual(now.options.first?.programme?.subtitle, "Dallas Cowboys at Houston Texans")
        // Ten minutes after the start of a game to come.
        let later = await channels.lookup(game("2", .scheduled, in: 3500))
        XCTAssertEqual(later.options.map(\.channel.name), ["Arena Two"])
    }

    func testWithoutAGuideTheNamesDecide() async {
        lineup.set([(alpha, [.init(eventName), .init("ESPN"), .init("Cooking")])])
        let answer = await open().lookup(game())
        XCTAssertEqual(answer.options.map(\.channel.name), [eventName, "ESPN"])
        XCTAssertEqual(answer.options.map(\.match.isSure), [true, false])
    }

    func testEverySureChannelIsOfferedAndThirtyInAll() async {
        lineup.set([(alpha, (1...40).map { .init("\($0) ESPN") })], grouped: false)
        let unsure = await open().lookup(game("1", .finished))
        XCTAssertEqual(unsure.options.count, 30)
        lineup.set([(alpha, (1...35).map { .init("NFL \($0): Dallas Cowboys at Houston Texans") } + [.init("ESPN")])], grouped: false)
        let sure = await open().lookup(game())
        XCTAssertEqual(sure.options.count, 35)
    }

    func testWithoutAProviderThereIsNothingAndNoWait() async {
        let answer = await open().lookup(game("1", .finished))
        XCTAssertEqual(answer, SportsChannelAnswer(options: [], isComplete: true))
    }

    // MARK: What is left out

    func testAHiddenCopyIsLeftOutTheOtherProvidersStays() async {
        lineup.set([(alpha, [.init(eventName)]), (beta, [.init(eventName)])])
        let channels = open()
        for (hidden, other) in [(alpha, beta), (beta, alpha)] {
            lineup.access.hiddenChannelIDs = [LineupFake.id(hidden, eventName)]
            let answer = await channels.lookup(game())
            XCTAssertEqual(answer.options.map(\.providerName), [other.name])
        }
    }

    func testALockedGroupTakesItsRowOut() async {
        lineup.set([(alpha, [.init(eventName)]), (beta, [.init(eventName)])])
        let channels = open()
        // The main channel of the row is Alpha's.
        for (locked, offered) in [(alpha, []), (beta, ["Alpha"])] {
            lineup.access.lockedGroupKeys = [key(locked, eventName)]
            let hidden = await channels.lookup(game("1", .finished))
            XCTAssertEqual(hidden.options.map(\.providerName), offered)
        }
        lineup.access.lockedGroupKeys = []
        let shown = await channels.lookup(game("1", .finished))
        XCTAssertEqual(shown.options.map(\.providerName), ["Alpha", "Beta"])
    }

    func testAProviderThatIsNotLoadedIsLeftOut() async {
        lineup.set([(alpha, [.init(eventName)]), (beta, [.init(eventName)])])
        lineup.access.loadedSourceIDs = [beta.id]
        let answer = await open().lookup(game())
        XCTAssertEqual(answer.options.map(\.providerName), ["Beta"])
    }

    // MARK: The other copies of a channel

    func testAPlayedCopyHasTheOthersOfItsRowAsBackups() async throws {
        let gamma = LineupFake.source("Gamma")
        lineup.set([(alpha, [.init("ESPN 4K")]), (beta, [.init("ESPN FHD", "espn")]), (gamma, [.init("ESPN HD")])])
        lineup.setGuide([programme(beta, "espn", title)])
        let row = try XCTUnwrap(lineup.sportsPicture.lineup.baseChannels.first)
        XCTAssertEqual(row.backups.map(\.sourceName), ["Beta", "Gamma"])
        let options = await open().lookup(game()).options
        func played(_ source: IPTVSource) throws -> IPTVBaseChannel {
            let option = try XCTUnwrap(options.first { $0.channel.sourceID == source.id })
            return lineup.sportsPicture.withBackups(option.channel)
        }
        XCTAssertEqual(try played(alpha).backups, row.backups)
        let copy = try played(beta)
        XCTAssertEqual(copy.id, LineupFake.id(beta, "ESPN FHD"))
        XCTAssertEqual(copy.backups.map(\.sourceName), ["Alpha", "Gamma"])
        XCTAssertEqual(copy.memberSourceIDs, [alpha.id, beta.id, gamma.id])
        let main = try XCTUnwrap(copy.backups.first)
        XCTAssertEqual(main.id, row.id)
        XCTAssertEqual(main.streamURL, LineupFake.url(alpha, "ESPN 4K"))
        XCTAssertEqual(main.catchupInfo, LineupFake.catchup(alpha))
        XCTAssertNil(main.guideID, "the row's guide is another copy's")

        lineup.access.hiddenChannelIDs = [row.id]
        XCTAssertEqual(try played(beta).backups.map(\.sourceName), ["Gamma"])
        lineup.access.hiddenChannelIDs = []
        lineup.access.lockedGroupKeys = [key(gamma, "ESPN HD")]
        XCTAssertEqual(try played(beta).backups.map(\.sourceName), ["Alpha"])
        // The lineup changed meanwhile.
        lineup.set([])
        XCTAssertEqual(try played(beta).backups, [])
    }

    func testWhetherAChannelIsHiddenOrInALockedGroup() {
        lineup.set([(alpha, [.init("ESPN 4K")]), (beta, [.init("ESPN HD")])])
        let main = LineupFake.id(alpha, "ESPN 4K"), backup = LineupFake.id(beta, "ESPN HD")
        func left(_ id: String) -> Bool { lineup.sportsPicture.isHiddenOrInLockedGroup(channelID: id) }
        XCTAssertFalse(left(main) || left(backup) || left("unknown"))
        lineup.access.hiddenChannelIDs = [backup]
        XCTAssertTrue(left(backup))
        XCTAssertFalse(left(main))
        lineup.access.hiddenChannelIDs = []
        lineup.access.lockedGroupKeys = [key(beta, "ESPN HD")]
        XCTAssertTrue(left(backup))
        XCTAssertFalse(left(main))
        lineup.access.lockedGroupKeys = [key(alpha, "ESPN 4K")]
        XCTAssertTrue(left(backup), "the whole row")
        XCTAssertTrue(left(main))
    }

    // MARK: The player

    func testThePlayerGetsTheCopyAndNotItsRowTwice() async throws {
        lineup.set([(alpha, [.init("ESPN 4K"), .init("Cooking")]), (beta, [.init("ESPN HD")])])
        let picture = lineup.sportsPicture
        let row = try XCTUnwrap(picture.lineup.baseChannels.first { $0.name == "ESPN 4K" })
        let backup = try XCTUnwrap(row.backups.first)
        var copy = IPTVBaseChannel(
            id: backup.id, sourceID: backup.sourceID, sourceName: backup.sourceName, rawChannelID: backup.rawChannelID,
            name: backup.name, logoURL: nil, group: "", category: "", guideID: nil, brandColorIndex: 0, logoText: "",
            streamURL: backup.streamURL
        )
        copy = picture.withBackups(copy)
        XCTAssertEqual(picture.playerChannels(playing: copy).map(\.name), ["ESPN HD", "Cooking"])
        XCTAssertEqual(picture.playerChannels(playing: copy).first?.backups.map(\.id), [row.id])
        XCTAssertEqual(picture.playerChannels(playing: picture.withBackups(row)).map(\.name), ["ESPN 4K", "Cooking"])
        // The lineup changed meanwhile.
        XCTAssertEqual(SportsLineupPicture().playerChannels(playing: copy).map(\.name), ["ESPN HD"])
    }

    /// As `LiveTVGlassModel.channelList(.recent)` looks keys up: by those of the rows.
    func testRecentGetsTheKeyOfTheRowThatItLists() async throws {
        lineup.set([(alpha, [.init("ESPN 4K")]), (beta, [.init("ESPN HD")])])
        let picture = lineup.sportsPicture
        let rowKey = try XCTUnwrap(picture.lineup.orderedFavoriteKeys.first)
        XCTAssertEqual(picture.lineup.orderedFavoriteKeys.count, 1, "merged")
        let options = await open().lookup(game()).options
        XCTAssertEqual(Set(options.map(\.id)), [key(alpha, "ESPN 4K"), key(beta, "ESPN HD")])
        for option in options {
            XCTAssertEqual(picture.recentKey(for: option.channel), rowKey)
            XCTAssertEqual(SportsLineupPicture().recentKey(for: option.channel), option.id, "its row is gone")
        }
    }

    func testALockedFolderCountsInThePlayerOnlyForOtherChannels() throws {
        lineup.set([(alpha, [.init("ESPN 4K"), .init("Cooking")])])
        let rows = lineup.sportsPicture.lineup.baseChannels
        let sport = try XCTUnwrap(rows.first { $0.name == "ESPN 4K" }), other = try XCTUnwrap(rows.first { $0.name == "Cooking" })
        func isLocked(_ channel: IPTVBaseChannel, folderLocked: Bool) -> Bool {
            SportsLineupPicture.isLockedInPlayer(
                channel, gameChannelIDs: [sport.id], picture: { lineup.sportsPicture }, isLockedOut: { _ in folderLocked }
            )
        }
        XCTAssertFalse(isLocked(sport, folderLocked: true))
        XCTAssertTrue(isLocked(other, folderLocked: true))
        XCTAssertFalse(isLocked(other, folderLocked: false))
        // Locked or hidden while it plays.
        lineup.access.lockedGroupKeys = [key(alpha, "ESPN 4K")]
        XCTAssertTrue(isLocked(sport, folderLocked: false))
        lineup.access.lockedGroupKeys = []
        lineup.access.hiddenChannelIDs = [sport.id]
        XCTAssertTrue(isLocked(sport, folderLocked: false))
    }

    func testTheChooserGivesTheSurestReason() {
        func reason(_ reasons: Set<SportsMatchReason>, _ network: String? = nil, isUnclear: Bool = false) -> SportsChannelReason {
            SportsChannelReason(SportsChannelMatch(
                key: "a", providerID: "1", channelName: "A", reasons: reasons, score: 1, network: network, isUnclear: isUnclear
            ))
        }
        XCTAssertEqual(reason([.network, .providerNetwork, .channelName, .guide], "ESPN"), .guide)
        XCTAssertEqual(reason([.network, .providerNetwork, .channelName], "ESPN"), .channelName)
        XCTAssertEqual(reason([.network, .providerNetwork], "ESPN"), .providerNetwork("ESPN"))
        XCTAssertEqual(reason([.providerNetwork]), .providerNetwork(nil))
        XCTAssertEqual(reason([.network], "ESPN"), .network("ESPN"))
        XCTAssertEqual(reason([]), .network(nil))
        // Doubt comes before all of them.
        for reasons: Set<SportsMatchReason> in [[.guide], [.channelName], [.network], [.network, .channelName, .guide]] {
            XCTAssertEqual(reason(reasons, "ESPN", isUnclear: true), .unclear)
        }
    }

    // MARK: A kept answer

    func testAnAnswerIsKeptForThirtySeconds() async {
        lineup.set([(alpha, [.init(eventName)])])
        lineup.countsRevisions = false
        let channels = open()
        let first = await channels.lookup(game())
        lineup.set([(alpha, [.init("Cooking")])])
        clock.now += 29
        let kept = await channels.lookup(game())
        XCTAssertEqual(kept, first)
        clock.now += 1
        let second = await channels.lookup(game("1", .finished))
        XCTAssertEqual(second.options, [])
    }

    func testEachChangeDropsAKeptAnswer() async throws {
        lineup.set([(alpha, [.init("KHOU 11 Houston")])])
        let channels = open()
        let game = game("1", .finished, on: ["CBS"])
        var searched = lineup.pictures
        func expect(_ again: Bool, _ what: String) async {
            _ = await channels.lookup(game)
            // A search reads the picture once more at its end.
            XCTAssertEqual(lineup.pictures - searched, again ? 2 : 1, what)
            searched = lineup.pictures
        }
        await expect(true, "first")
        await expect(false, "nothing changed")
        lineup.rise()
        await expect(true, "lineup, guide, locks, hidden channels")
        try settings().setHomeCity("Springfield")
        await expect(true, "home city")
        try settings().setProviderOrder([alpha.id.uuidString])
        await expect(false, "the same order")
        lineup.set([(alpha, [.init("ESPN")]), (beta, [.init("ESPN")])])
        await expect(true, "a provider more")
        try settings().setProviderOrder([beta.id.uuidString])
        await expect(true, "order")
        channels.forget(gameID: "2")
        await expect(false, "another game")
        channels.forget(gameID: "1")
        await expect(true, "forgotten")
        channels.close()
        channels.open()
        await expect(true, "closed")
    }

    func testTwoLookupsOfAGameShareOneSearch() async {
        lineup.set([(alpha, (0..<10_000).map { .init("Channel \($0)") } + [.init(eventName)])], grouped: false)
        let channels = open()
        let game = game()
        let first = Task { await channels.lookup(game) }
        let second = Task { await channels.lookup(game) }
        let third = Task { await channels.lookup(game) }
        await soon { lineup.pictures == 3 }
        XCTAssertEqual(channels.searchCount, 1)
        first.cancel()
        let (cancelled, answer, same) = await (first.value, second.value, third.value)
        XCTAssertEqual(cancelled, SportsChannelAnswer())
        XCTAssertEqual(answer.options.count, 1)
        XCTAssertEqual(same, answer)
        XCTAssertEqual(channels.searchCount, 1)
    }

    func testTheChannelsAsTheyAreNowWaitForNothingAndLoadNothing() async {
        lineup.set([(alpha, [.init("ESPN")])])
        lineup.isFirstLoadRunning = true
        shortWaits.pass = false
        let channels = makeChannels()
        XCTAssertFalse(channels.isFirstLoadRunning)
        let closed = await channels.options(for: game())
        XCTAssertNil(closed)
        channels.open()
        await waitUntil("old names") { self.lineup.asked == [1800] }
        XCTAssertTrue(channels.isFirstLoadRunning)
        for _ in 0..<2 {
            let options = await channels.options(for: game())
            XCTAssertEqual(options?.map(\.match.isSure), [false])
        }
        XCTAssertEqual(channels.searchCount, 1, "the second is a kept one")
        lineup.isFirstLoadRunning = false
        clock.now += 3600
        _ = await channels.options(for: game())
        XCTAssertEqual(lineup.asked, [1800], "no names are loaded")
        channels.setInFront(false)
        let behind = await channels.options(for: game())
        XCTAssertNil(behind)
        channels.setInFront(true)
        _ = await channels.lookup(game())
        XCTAssertTrue(lineup.asked.contains(120), "a press still loads them: the pause did not begin")
        channels.close()
    }

    // MARK: Changes during a lookup

    func testAChannelLockedOrAProviderChangedDuringTheSearchIsNotOffered() async {
        let many = (0..<10_000).map { LineupFake.Channel("Channel \($0)") } + [.init(eventName)]
        let changes: [(String, (LineupFake) -> Void)] = [
            ("locked", { [self] in $0.access.lockedGroupKeys = [key(alpha, eventName)] }),
            ("hidden", { [self] in $0.access.hiddenChannelIDs = [LineupFake.id(alpha, eventName)] }),
            ("address changed", { [self] in
                var changed = alpha
                changed.playlistURL = "http://192.0.2.9/new.m3u"
                $0.access.sources = [changed]
                $0.access.loadedSourceIDs = []
            }),
        ]
        for (what, change) in changes {
            lineup = LineupFake()
            lineup.set([(alpha, many)], grouped: false)
            let channels = open()
            let game = game("1", .finished)
            let lookup = Task { await channels.lookup(game) }
            await soon { lineup.pictures == 1 }
            change(lineup)
            let answer = await lookup.value
            XCTAssertEqual(answer.options, [], what)
            channels.close()
        }
    }

    func testTheSwitchGoingOffOrClosingEndsALookup() async {
        let ends: [(String, (SportsChannels) -> Void)] = [
            ("switch", { _ in self.profile.setSwitch(false) }),
            ("close", { $0.close() }),
            ("background", { $0.setInFront(false) }),
        ]
        for (what, end) in ends {
            for isReload in [false, true] {
                profile.setSwitch(true)
                lineup = LineupFake()
                lineup.set([(alpha, [.init(isReload ? "ESPN" : eventName)] + (0..<10_000).map { .init("Channel \($0)") })], grouped: false)
                let channels = await openHolding()
                let game = game(UUID().uuidString)
                let lookup = Task { await channels.lookup(game) }
                await soon { isReload ? lineup.asked.contains(120) : lineup.pictures == 1 }
                end(channels)
                if isReload { lineup.finish(true) }
                let answer = await lookup.value
                XCTAssertEqual(answer, SportsChannelAnswer(), what)
                XCTAssertFalse(lineup.isRead, what)
                XCTAssertEqual(channels.lineup == nil, what != "background")
                channels.close()
            }
        }
    }

    // MARK: When the lineup is read

    func testTheLineupIsReadOnlyWhileOpenInFrontWithTheSwitchOn() async {
        profile.setSwitch(false)
        let channels = open()
        let off = await channels.lookup(game())
        XCTAssertEqual(off, SportsChannelAnswer())
        XCTAssertEqual(made, 0)
        profile.setSwitch(true)
        channels.checkPermission()
        XCTAssertEqual(made, 1)
        XCTAssertTrue(lineup.isRead)
        let old = lineup
        channels.setInFront(false)
        XCTAssertFalse(old.isRead)
        XCTAssertNotNil(channels.lineup)
        lineup = LineupFake()
        channels.setInFront(true)
        XCTAssertTrue(lineup.isRead, "one that replaced it meanwhile")
        XCTAssertTrue(channels.lineup === lineup)
        channels.checkPermission()
        channels.open()
        XCTAssertEqual(made, 2)
        channels.close()
        XCTAssertFalse(lineup.isRead)
        XCTAssertNil(channels.lineup)
        channels.setInFront(true)
        XCTAssertEqual(made, 2)
    }

    func testTheMinuteChecksTheGuideAndTheSwitch() async {
        let channels = open()
        await waitUntil("the minute") { self.clock.held.contains("wait 60") }
        clock.now += 60
        clock.release("wait 60")
        await waitUntil("the guide") { self.lineup.guideChecks == [self.clock.now] }
        await waitUntil("the next minute") { self.clock.held.contains("wait 60") }
        profile.setSwitch(false)
        clock.release("wait 60")
        await waitUntil("the end") { channels.lineup == nil }
        XCTAssertEqual(lineup.guideChecks.count, 1)
        XCTAssertFalse(lineup.isRead)
    }

    func testClosedChannelsAreLetGo() async {
        var channels: SportsChannels? = open()
        weak var gone = channels
        await waitUntil("the minute") { self.clock.held.contains("wait 60") }
        channels?.close()
        channels = nil
        await waitUntil("gone") { gone == nil && self.clock.held == [] }
    }

    // MARK: Loading names again

    func testOldNamesAreRefreshedInTheBackground() async {
        lineup.set([(alpha, [.init(eventName)])])
        let channels = open()
        await waitUntil("on opening") { self.lineup.asked == [1800] }
        await settle()
        // A lookup does not wait for them.
        lineup.answersAtOnce = nil
        let answer = await channels.lookup(game())
        XCTAssertEqual(answer.options.count, 1)
        clock.now += 29
        _ = await channels.lookup(game())
        await settle()
        XCTAssertEqual(lineup.asked, [1800])
        clock.now += 1
        _ = await channels.lookup(game())
        await waitUntil("30 seconds later") { self.lineup.asked == [1800, 1800] }
        let meanwhile = await channels.lookup(game())
        XCTAssertEqual(meanwhile.options.count, 1)
    }

    func testAFirstLoadIsWaitedFor() async {
        shortWaits.pass = false
        lineup.isFirstLoadRunning = true
        let channels = open()
        let game = game("1", .finished)
        let lookup = Task { await channels.lookup(game) }
        await waitUntil("waiting") { self.lineup.pictures >= 2 }
        lineup.set([(alpha, [.init("Cooking")])])
        await settle()
        lineup.set([(alpha, [.init("Cooking")]), (beta, [.init(eventName)])])
        lineup.isFirstLoadRunning = false
        let answer = await lookup.value
        XCTAssertEqual(answer.options.map(\.providerName), ["Beta"])
        XCTAssertTrue(answer.isComplete)
    }

    func testAllWaitingTogetherEndsAfterEightSeconds() async {
        lineup.isFirstLoadRunning = true
        let channels = open()
        let start = clock.now
        let answer = await channels.lookup(game())
        XCTAssertEqual(clock.now, start + 8)
        XCTAssertEqual(answer, SportsChannelAnswer(options: [], isComplete: false))
        XCTAssertFalse(lineup.asked.contains(120), "no time is left for a reload")
        // Which so counts as none.
        lineup.isFirstLoadRunning = false
        _ = await channels.lookup(game())
        XCTAssertTrue(lineup.asked.contains(120))
    }

    func testAReloadThatHelps() async {
        lineup.set([(alpha, [.init("NFL 01")])])
        let channels = await openHolding()
        let lookup = Task { [game = game()] in await channels.lookup(game) }
        await waitUntil("the reload") { self.lineup.asked.contains(120) }
        lineup.set([(alpha, [.init(eventName)])])
        lineup.finish(true)
        let answer = await lookup.value
        XCTAssertEqual(answer.options.map(\.channel.name), [eventName])
        XCTAssertTrue(answer.isComplete)
        await waitUntil("the limit is gone") { !self.clock.held.contains("wait 8") }
    }

    func testAReloadWaitsForTheRunBeforeIt() async {
        lineup.set([(alpha, [.init("NFL 01")])])
        lineup.answersAtOnce = nil
        let channels = open()
        await waitUntil("old names") { self.lineup.asked == [1800] }
        let lookup = Task { [game = game()] in await channels.lookup(game) }
        await waitUntil("waiting") { self.clock.held.contains("wait 8") }
        await settle()
        XCTAssertEqual(lineup.asked, [1800])
        lineup.set([(alpha, [.init(eventName)])])
        lineup.finish(true)
        await waitUntil("its own") { self.lineup.asked == [1800, 120] }
        lineup.finish(false)
        let answer = await lookup.value
        XCTAssertEqual(answer.options.count, 1, "the run before brought it")
    }

    func testAReloadThatTakesTooLongGoesOnAndIsNotNoted() async {
        lineup.set([(alpha, [.init("NFL 01")])])
        let channels = await openHolding()
        let game = game()
        let lookup = Task { await channels.lookup(game) }
        await waitUntil("waiting") { self.clock.held.contains("wait 8") && self.lineup.asked.contains(120) }
        // The same game again, for which it runs already.
        let second = Task { await channels.lookup(game) }
        await waitUntil("both wait") { self.clock.held.filter { $0 == "wait 8" }.count == 2 }
        clock.release("wait 8")
        let (answer, same) = await (lookup.value, second.value)
        XCTAssertEqual(answer, SportsChannelAnswer())
        XCTAssertEqual(same, answer)
        lineup.set([(alpha, [.init(eventName)])])
        lineup.finish(true)
        await settle()
        let later = await channels.lookup(game)
        XCTAssertEqual(later.options.count, 1)
        XCTAssertTrue(later.isComplete)
        // Two minutes later it may be loaded again at once: nothing said that it does not help.
        lineup.set([(alpha, [.init("NFL 01")])])
        clock.now += 120
        let again = Task { await channels.lookup(game) }
        await waitUntil("old names, with it") { self.lineup.asked.last == 1800 }
        lineup.finish(false)
        await waitUntil("the second reload") { self.lineup.asked.filter { $0 == 120 }.count == 2 }
        lineup.finish(false)
        _ = await again.value
    }

    func testTheTwoPauses() async {
        lineup.set([(alpha, [.init("NFL 01")])])
        let channels = open()
        /// Whether this lookup loads the names again, without help.
        func reloads(_ game: SportsGame) async -> Bool {
            let before = lineup.asked.filter { $0 == 120 }.count
            _ = await channels.lookup(game)
            return lineup.asked.filter { $0 == 120 }.count > before
        }
        let start = clock.now
        let games = ["1", "2"].map { game($0) }
        var asked = await reloads(game("3", .scheduled, in: 901))
        XCTAssertFalse(asked, "not yet on")
        asked = await reloads(games[0])
        XCTAssertTrue(asked)
        clock.now = start + 119
        asked = await reloads(games[1])
        XCTAssertFalse(asked, "one load for all games in two minutes")
        clock.now = start + 120
        asked = await reloads(games[1])
        XCTAssertTrue(asked)
        clock.now = start + 1199
        asked = await reloads(games[0])
        XCTAssertFalse(asked, "it did not help this game")
        channels.close()
        channels.open()
        asked = await reloads(games[0])
        XCTAssertFalse(asked, "nor after another visit")
        clock.now = start + 1200
        asked = await reloads(games[0])
        XCTAssertTrue(asked)
    }

    func testACancelledLookupStopsWaiting() async {
        lineup.set([(alpha, [.init("NFL 01")])])
        let channels = await openHolding()
        let game = game()
        let lookup = Task { await channels.lookup(game) }
        await waitUntil("waiting") { self.lineup.asked.contains(120) }
        lookup.cancel()
        let answer = await lookup.value
        XCTAssertEqual(answer, SportsChannelAnswer())
        XCTAssertTrue(lineup.isRead)
        // Pressed again: the load still runs, and this lookup takes what it brings.
        let again = Task { await channels.lookup(game) }
        await waitUntil("waiting again") { self.clock.held.contains("wait 8") }
        lineup.set([(alpha, [.init(eventName)])])
        lineup.finish(true)
        let second = await again.value
        XCTAssertEqual(second.options.count, 1)
        XCTAssertEqual(lineup.asked.filter { $0 == 120 }.count, 1)
    }
}

// MARK: - A lineup that changes when told to

/// Built by the app's own `IPTVPreparedLineup.build`.
@MainActor final class LineupFake: SportsLineup {
    struct Channel {
        let name: String
        let guideID: String?

        init(_ name: String, _ guideID: String? = nil) {
            self.name = name
            self.guideID = guideID
        }
    }

    private(set) var lineupRevision = 0
    /// Off: changes that a kept answer does not hear of.
    var countsRevisions = true
    var access = SportsLineupPicture.Access() { didSet { rise() } }
    var guideOverrides: [String: String] = [:] { didSet { rise() } }
    var lockedFolders: Set<LiveTVGlassLockedFolder> = [] { didSet { rise() } }
    private var lineup = IPTVPreparedLineup.empty
    private var guide: [String: [IPTVProgramme]] = [:]
    /// How often it was read.
    private(set) var pictures = 0

    var isFirstLoadRunning = false
    private(set) var isRead = false
    private(set) var guideChecks: [Date] = []
    /// The ages `refreshChannelNames` was called with.
    private(set) var asked: [TimeInterval] = []
    /// What it returns at once; nil: it waits for `finish`.
    var answersAtOnce: Bool? = false
    private var waiting: [CheckedContinuation<Bool, Never>] = []

    nonisolated static func source(_ name: String) -> IPTVSource {
        IPTVSource(id: UUID(), name: name, playlistURL: "http://192.0.2.1/\(name).m3u")
    }

    static func id(_ source: IPTVSource, _ name: String) -> String { "\(source.name)-\(name)" }

    static func url(_ source: IPTVSource, _ name: String) -> URL {
        URL(string: "http://192.0.2.1/\(source.name)/\(name.filter { $0.isLetter || $0.isNumber })")!
    }

    static func catchup(_ source: IPTVSource) -> IPTVCatchupInfo { IPTVCatchupInfo(mode: .append, days: source.name.count, sourceTemplate: source.name) }

    func set(_ providers: [(source: IPTVSource, channels: [Channel])], grouped: Bool = true) {
        lineup = IPTVPreparedLineup.build(
            sources: providers.map { source, channels in
                IPTVPreparedSourceInput(
                    source: source,
                    channels: channels.map {
                        IPTVChannel(
                            id: Self.id(source, $0.name), sourceID: source.id.uuidString, name: $0.name,
                            streamURL: Self.url(source, $0.name), guideID: $0.guideID, logoURL: nil,
                            group: "\(source.name) Sports", catchupInfo: Self.catchup(source)
                        )
                    },
                    stalkerChannels: [], addonChannels: []
                )
            },
            liveBadge: "Live", miscCategory: "Other", groupDuplicates: grouped
        )
        access.sources = providers.map(\.source)
        access.loadedSourceIDs = Set(providers.map(\.source.id))
    }

    func setGuide(_ programmes: [IPTVProgramme]) {
        guide = Dictionary(grouping: programmes, by: \.channelID)
        rise()
    }

    func rise() { if countsRevisions { lineupRevision += 1 } }

    var sportsPicture: SportsLineupPicture {
        pictures += 1
        return SportsLineupPicture(
            access: access, lineup: lineup, guideByChannel: guide, guideOverrides: guideOverrides, lockedFolders: lockedFolders
        )
    }

    func beginSportsReading() { isRead = true }

    func endSportsReading() {
        isRead = false
        finish(false)
    }

    func refreshGuideForSportsIfDue(now: Date) { guideChecks.append(now) }

    func refreshChannelNames(olderThan age: TimeInterval) async -> Bool {
        asked.append(age)
        if let answersAtOnce { return answersAtOnce }
        return await withCheckedContinuation { waiting.append($0) }
    }

    /// Ends every run that is open now.
    func finish(_ renewed: Bool) {
        let open = waiting
        waiting = []
        for run in open { run.resume(returning: renewed) }
    }
}
