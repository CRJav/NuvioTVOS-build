import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T13: which film folders are asked for a game's replay, in which order, and when the search ends.
final class SportsReplayReaderTests: XCTestCase {
    /// The servers behind the providers. Notes every request.
    private final class Servers: @unchecked Sendable {
        struct Down: Error {}
        private let lock = NSLock()
        private var asked: [String] = []
        private var logged: [String] = []
        var folders: [UUID: [(id: String, name: String)]] = [:]
        /// By folder id. A folder that isn't here fails.
        var titles: [String: [String]] = [:]
        var tooLarge: Set<String> = []
        /// This folder, or every folder list ("list"), answers only once its task is cancelled.
        var hanging: String?

        /// The folder lists first, by provider: they are read side by side.
        var requests: [String] { lists + lock.withLock { asked.filter { !$0.hasSuffix(": list") } } }
        var lists: [String] { lock.withLock { asked.filter { $0.hasSuffix(": list") }.sorted() } }
        var log: [String] { lock.withLock { logged } }

        private func note(_ request: String) { lock.withLock { asked.append(request) } }
        func forget() { lock.withLock { asked = [] } }

        private func hang(_ name: String) async {
            while hanging == name, !Task.isCancelled { try? await Task.sleep(nanoseconds: 1_000_000) }
        }

        func reader(_ providers: [SportsReplayProvider]) -> SportsReplayReader {
            let names = Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0.name) })
            return SportsReplayReader(
                providers: providers,
                listFolders: { id in
                    self.note("\(names[id]!): list")
                    await self.hang("list")
                    guard let folders = self.folders[id] else { throw Down() }
                    return folders
                },
                listFilms: { id, folder in
                    self.note("\(names[id]!): \(folder)")
                    await self.hang(folder)
                    if self.tooLarge.contains(folder) { throw SportsReplayFolderTooLarge() }
                    guard let titles = self.titles[folder] else { throw Down() }
                    return titles.enumerated().map {
                        SportsReplayFilm(streamID: "\(folder)-\($0.offset)", title: $0.element, containerExtension: "mkv", added: nil)
                    }
                },
                log: { line in self.lock.withLock { self.logged.append(line) } }
            )
        }
    }

    private let servers = Servers()
    private let hit = "NFL 2026-11-29 Lakeside Herons vs Rivertown Otters"
    private let miss = "NFL 2026-11-29 Harbor Foxes vs Canyon Owls"

    /// On November 29 in New York.
    private func game(_ leagueKey: String = "football/nfl") -> SportsGame {
        SportsGame(
            id: "1", eventID: "1", leagueKey: leagueKey, title: "Otters at Herons",
            start: ISO8601DateFormatter().date(from: "2026-11-30T01:00:00Z")!, state: .finished,
            competitors: ["Rivertown Otters", "Lakeside Herons"].map {
                SportsCompetitor(teamID: $0, name: $0, shortName: String($0.split(separator: " ").last!), isHome: false)
            },
            seasonType: 2, week: 12
        )
    }

    private func provider(
        _ name: String, _ server: String = "http://192.0.2.1:8080", _ replays: SportsReplayProvider.Replays = .on,
        folders: [(id: String, name: String)]? = nil
    ) -> SportsReplayProvider {
        let provider = SportsReplayProvider(id: UUID(), name: name, server: URL(string: server), replays: replays)
        servers.folders[provider.id] = folders
        return provider
    }

    /// A provider with no address of its own that matters.
    private func provider(_ name: String, _ replays: SportsReplayProvider.Replays) -> SportsReplayProvider {
        provider(name, "http://192.0.2.9", replays)
    }

    private func find(_ providers: [SportsReplayProvider]) async throws -> String? {
        try await servers.reader(providers).replay(of: game())?.streamID
    }

    // MARK: - Folders and order

    func testOnlyFoldersOfTheLeagueAreAskedInTheViewersOrder() async throws {
        let one = provider("Box One", "http://192.0.2.1", folders: [
            ("1", "Films"), ("2", "NHL Game Replays"), ("3", "NFL Films"), ("4", "NFL Game Replays - Monthly"), ("5", "NFL Game Replays"),
        ])
        let down = provider("Box Down", "http://192.0.2.2")
        let two = provider("Box Two", "http://192.0.2.3", folders: [("6", "NFL Game Replays")])
        servers.titles = ["4": [miss], "5": [miss], "6": [miss, hit]]
        let found = try await servers.reader([one, down, two]).replay(of: game())
        XCTAssertEqual(found, SportsReplay(sourceID: two.id, streamID: "6-1", containerExtension: "mkv"))
        XCTAssertEqual(found?.placeKey, "\(two.id.uuidString)/6-1")
        XCTAssertEqual(servers.requests, [
            "Box Down: list", "Box One: list", "Box Two: list", "Box One: 5", "Box One: 4", "Box Two: 6",
        ])
    }

    func testTheSearchEndsAtTheFirstSourceWithAHitButReadsItWhole() async throws {
        let home = provider("Home", folders: [
            ("1", "Replays · NFL · Beta TV"), ("2", "Replays · NFL · Alpha TV"), ("3", "Alpha TV · NFL Game Replays"),
        ])
        let names = [provider("Alpha TV", .none), provider("Beta TV", .none)]
        servers.titles = ["1": [hit], "2": ["NFL 2026-11-30 Lakeside Herons vs Rivertown Otters"], "3": [hit]]
        let found = try await find(names + [home])
        // The exact day in the second folder of the same source wins; the other source is not asked.
        XCTAssertEqual(found, "3-0")
        XCTAssertEqual(servers.requests, ["Home: list", "Home: 2", "Home: 3"])
    }

    func testNobodyIsAskedForALeagueWithoutReplays() async throws {
        let one = provider("Box One", folders: [("1", "NFL Game Replays")])
        let found = try await servers.reader([one]).replay(of: game("soccer/eng.1"))
        XCTAssertNil(found)
        XCTAssertEqual(servers.requests, [])
    }

    // MARK: - One server behind several providers

    func testTwoProvidersOnOneServerAskEachFolderOnce() async throws {
        let one = provider("Box One", "http://TV.example.test/base/", folders: [("1", "NFL Game Replays")])
        let two = provider("Box Two", "http://tv.example.test:80/base", folders: [
            ("1", "NFL Game Replays"), ("2", "NFL Game Replays - Yearly"),
        ])
        servers.titles = ["1": [miss], "2": [miss]]
        let found = try await find([one, two])
        XCTAssertNil(found)
        XCTAssertEqual(servers.requests, ["Box One: list", "Box Two: list", "Box One: 1", "Box Two: 2"])
    }

    func testTheSchemeDoesNotMakeAnotherServerButPortAndPathDo() async throws {
        let folders = [(id: "1", name: "NFL Game Replays")]
        // A folder more each, so that only the address can tell.
        func asked(_ first: String, _ second: String) async throws -> Int {
            let servers = Servers()
            let providers = [first, second].map { SportsReplayProvider(id: UUID(), name: $0, server: URL(string: $0), replays: .on) }
            servers.folders = [providers[0].id: folders, providers[1].id: folders + [("2", "Films")]]
            _ = try await servers.reader(providers).replay(of: game())
            return servers.requests.count - 2
        }
        let scheme = try await asked("http://192.0.2.1:8443", "https://192.0.2.1:8443")
        let port = try await asked("http://192.0.2.1", "https://192.0.2.1")
        let path = try await asked("http://192.0.2.1/a", "http://192.0.2.1/b")
        XCTAssertEqual([scheme, port, path], [1, 2, 2])
    }

    func testTheSameCompleteListAtTwoAddressesIsOneServer() async throws {
        let all = [(id: "1", name: "NFL Game Replays"), (id: "2", name: "Films")]
        let home = provider("Home", "http://192.0.2.1", folders: all)
        let outside = provider("Outside", "https://tv.example.test", folders: all)
        let other = provider("Other", "http://192.0.2.3", folders: [all[0]])
        // On the server of `outside`, though with a list of its own: one server with `home` too.
        let third = provider("Third", "https://tv.example.test", folders: [all[0], ("3", "More films")])
        _ = try await find([home, third, other, outside])
        XCTAssertEqual(servers.requests.filter { !$0.hasSuffix("list") }, ["Home: 1", "Other: 1"])
    }

    // MARK: - "Replays: Off"

    func testAProviderThatIsOffIsNotAskedAndItsFoldersElsewhereAreLeftOut() async throws {
        let off = provider("Alpha TV", "http://192.0.2.1", .off, folders: [("9", "NFL Game Replays")])
        let home = provider("Home", "http://192.0.2.2", folders: [
            ("1", "Replays · NFL · Alpha TV"), ("2", "Replays · NFL · Beta TV"), ("3", "NFL Game Replays"),
        ])
        _ = try await find([off, home])
        XCTAssertEqual(servers.requests, ["Home: list", "Home: 2", "Home: 3"])
    }

    func testAnotherProviderOfThatNameThatIsOnKeepsTheFolder() async throws {
        let off = provider("Alpha TV", "http://192.0.2.1", .off)
        let same = provider("ALPHA-TV", "http://192.0.2.3", folders: [])
        let home = provider("Home", "http://192.0.2.2", folders: [("1", "Replays · NFL · Alpha TV")])
        _ = try await find([off, same, home])
        XCTAssertEqual(servers.requests.last, "Home: 1")
    }

    func testAProviderWithoutTheButtonDoesNotCountAsOn() async throws {
        let home = provider("Home", "http://192.0.2.2", folders: [("1", "Replays · NFL · Alpha TV")])
        _ = try await find([provider("Alpha TV", .none), home])
        XCTAssertEqual(servers.requests, ["Home: list", "Home: 1"])
        _ = try await find([provider("Alpha TV", .none), provider("Alpha TV", .off), home])
        XCTAssertEqual(servers.requests, ["Home: list", "Home: list", "Home: 1"])
    }

    func testANameWithoutWordsThatIsOffHidesNoLabel() async throws {
        let home = provider("Home", "http://192.0.2.2", folders: [("1", "Replays · NFL · Gamma TV")])
        _ = try await find([provider("  ", .off), home])
        XCTAssertEqual(servers.requests, ["Home: list", "Home: 1"])
    }

    // MARK: - Failing, too large, cancelled

    func testAFolderThatFailsOrIsTooLargeCountsAsEmpty() async throws {
        let home = provider("Home", folders: [
            ("1", "Replays · NFL · Beta TV"), ("2", "Replays · NFL · Gamma TV"), ("3", "NFL Game Replays"),
        ])
        servers.tooLarge = ["1"]
        servers.titles = ["3": [hit]]
        let found = try await find([home])
        XCTAssertEqual(found, "3-0")
        XCTAssertEqual(servers.log.count, 1)
        let line = try XCTUnwrap(servers.log.first)
        XCTAssertTrue(line.contains("id=1 ") && line.contains("football/nfl"), line)
        for secret in ["Beta", "Home", "192.0.2"] { XCTAssertFalse(line.contains(secret), line) }
    }

    func testACancelledSearchAsksNothingMore() async throws {
        let providers = [
            provider("Box One", "http://192.0.2.1", folders: [("1", "NFL Game Replays"), ("2", "NFL Game Replays - Monthly")]),
            provider("Box Two", "http://192.0.2.2", folders: [("3", "NFL Game Replays")]),
        ]
        servers.titles = ["1": [hit], "2": [hit], "3": [hit]]
        let game = game()
        let lists = ["Box One: list", "Box Two: list"]
        for (step, expected) in [("list", lists), ("1", lists + ["Box One: 1"])] {
            servers.forget()
            servers.hanging = step
            let reader = servers.reader(providers)
            let search = Task { try await reader.replay(of: game) }
            await waitUntil("asking for \(step)") { self.servers.requests == expected }
            search.cancel()
            let result = await search.result
            XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
            XCTAssertEqual(servers.requests, expected)
        }
    }

    func testASearchCancelledBeforeItBeginsAsksNobody() async {
        let reader = servers.reader([provider("Box One", folders: [("1", "NFL Game Replays")])])
        let game = game()
        let search = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await reader.replay(of: game)
        }
        search.cancel()
        let result = await search.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertEqual(servers.requests, [])
    }

    // MARK: - Fights

    private func fights(_ providers: [SportsReplayProvider], _ categories: [FightCategory]) async throws -> [SportsFightReplay] {
        try await servers.reader(providers).fightReplays(categories)
    }

    func testFightsComeFromTheFoldersOfEveryProvider() async throws {
        let one = provider("Box One", "http://192.0.2.1", folders: [
            ("1", "UFC Replays"), ("2", "NFL Game Replays"), ("3", "WWE Replays"), ("4", "Replays · UFC · Alpha TV"),
        ])
        let two = provider("Box Two", "http://192.0.2.2", folders: [("5", "UFC Replays"), ("6", "Fighting Replays - All Time")])
        servers.titles = [
            "1": ["UFC 300"], "4": ["UFC 301"], "5": ["UFC 300 (2026)", "UFC 299"], "6": ["Stone vs Marsh", "PFL 5", "UFC 298"],
        ]
        let found = try await fights([one, two], [.ufc, .ufcPPV, .pflBellator])
        XCTAssertEqual(servers.requests, [
            "Box One: list", "Box Two: list", "Box One: 1", "Box One: 4", "Box Two: 5", "Box Two: 6",
        ])
        XCTAssertEqual(found.map(\.title), ["UFC 301", "UFC 300", "UFC 299", "UFC 298", "PFL 5"])
        XCTAssertEqual(found.map(\.id.sourceLabel), ["Alpha TV", "Box One", "Box Two", "Box Two", "Box Two"])
        XCTAssertEqual(found.first?.id.replay, SportsReplay(sourceID: one.id, streamID: "4-0", containerExtension: "mkv"))
        XCTAssertEqual(servers.log, [])
    }

    func testFightFoldersOfOneServerAreAskedOnce() async throws {
        let folders = [(id: "1", name: "WWE Replays")]
        let one = provider("Box One", folders: folders), two = provider("Box Two", folders: folders + [("2", "Films")])
        servers.titles = ["1": ["WWE RAW #1725"]]
        let found = try await fights([one, two], [.wwe])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(servers.requests, ["Box One: list", "Box Two: list", "Box One: 1"])
    }

    func testEachFightCategoryHasThirtyAtMost() async throws {
        let one = provider("Box One", folders: [("1", "UFC Replays"), ("2", "BKFC Replays")])
        servers.titles = ["1": (1...40).map { "UFC \($0)" }, "2": (1...35).map { "BKFC \($0)" }]
        let found = try await fights([one], [.ufc, .bkfc])
        XCTAssertEqual(found.map(\.title), (11...40).reversed().map { "UFC \($0)" } + (6...35).reversed().map { "BKFC \($0)" })
    }

    func testAFightFolderThatFailsOrIsTooLargeIsSkipped() async throws {
        let one = provider("Box One", folders: [("1", "Replays · UFC · Beta TV"), ("2", "UFC PPV"), ("3", "UFC Replays")])
        servers.tooLarge = ["1"]
        servers.titles = ["3": ["UFC 300"]]
        let found = try await fights([one], [.ufc, .ufcPPV])
        XCTAssertEqual(found.map(\.title), ["UFC 300"])
        XCTAssertEqual(servers.log, ["replay folder over the limit, skipped: id=1 league=fights"])
        servers.forget()
        let none = try await fights([one], [])
        XCTAssertEqual(none, [])
        XCTAssertEqual(servers.requests, [])
    }

    func testACancelledSearchForFightsAsksNothingMore() async throws {
        let reader = servers.reader([provider("Box One", folders: [("1", "UFC Replays"), ("2", "UFC PPV")])])
        servers.titles = ["1": ["UFC 300"], "2": ["UFC 301"]]
        servers.hanging = "1"
        let search = Task { try await reader.fightReplays([.ufc, .ufcPPV]) }
        await waitUntil("asking") { self.servers.requests == ["Box One: list", "Box One: 1"] }
        search.cancel()
        let result = await search.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertEqual(servers.requests.count, 2)
    }

    // MARK: - Side by side

    func testTheListsAreReadSideBySideAndKeepTheViewersOrder() async throws {
        let one = provider("Box One", "http://192.0.2.1"), two = provider("Box Two", "http://192.0.2.2")
        let finished = Finished()
        let reader = SportsReplayReader(
            providers: [one, two],
            listFolders: { id in
                // The first answers only after the second has, which a search one after the other never gets to.
                for _ in 0..<1_000 where id == one.id {
                    if await finished.ids.contains(two.id) { break }
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                await finished.note(id)
                return [(id: "1", name: "NFL Game Replays")]
            },
            listFilms: { _, _ in [] }, log: { _ in }
        )
        let folders = try await reader.folders { _ in true }
        let order = await finished.ids
        XCTAssertEqual(order, [two.id, one.id])
        // Both lists are the same, so they count as one server, and the folder is the first provider's.
        XCTAssertEqual(folders.map(\.providerID), [one.id])
    }

    private actor Finished {
        private(set) var ids: [UUID] = []
        func note(_ id: UUID) { ids.append(id) }
    }
}
