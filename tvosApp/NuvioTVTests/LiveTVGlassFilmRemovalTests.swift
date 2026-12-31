import XCTest
@testable import NuvioTV

/// 2.5 T6: what goes with a removed or changed provider and with a profile, and the remembered recording server.
@MainActor final class LiveTVGlassFilmRemovalTests: XCTestCase {
    private final class LoginStorage: LiveTVGlassDvrLoginStorage {
        var data: Data?
        var isLocked = false
        private struct Locked: Error {}
        func read() throws -> Data? { if isLocked { throw Locked() } else { return data } }
        func write(_ new: Data) throws { if isLocked { throw Locked() } else { data = new } }
        func remove() throws { data = nil }
    }

    private var profile: FilmTestProfile!
    private let one = FilmTestProfile.xtream(), two = FilmTestProfile.xtream("Two")

    private func prepare() throws {
        let profile = FilmTestProfile()
        self.profile = profile
        addTeardownBlock { profile.remove() }
        try profile.save([one, two])
        for source in [one, two] {
            try profile.addFilms(source)
            profile.remember(IPTVFilmRemembered(count: 1, lastSuccessMs: 1), source)
        }
    }

    private func providers(videoOpen: Bool = true) throws -> (LiveTVGlassProviders, LiveTVGlassFilmRefresher) {
        var parts = LiveTVGlassFilmRefresher.Parts()
        parts.store = profile.store
        parts.servers = profile.servers
        parts.rememberLogin = { true }
        parts.isVideoOpen = { videoOpen }
        parts.sleep = { _ in try? await Task.sleep(nanoseconds: 5_000_000) }
        parts.work = { _, _, remembered, _, _ in
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            return .init(outcome: nil, remembered: remembered)
        }
        let refresher = LiveTVGlassFilmRefresher(parts: parts)
        var providers = try XCTUnwrap(LiveTVGlassProviders(profileID: profile.id))
        providers.films = refresher
        return (providers, refresher)
    }

    private func form(name: String = "One", server: String, user: String = "user", password: String = "") -> LiveTVGlassProviders.Form {
        .init(kind: .xtream, name: name, serverURL: server, username: user, password: password, playlistURL: "", xmltvURL: "")
    }

    private func assertOnlyTwoIsLeft(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(profile.hasFilms(one), file: file, line: line)
        XCTAssertTrue(profile.hasFilms(two), file: file, line: line)
        XCTAssertEqual(Array(profile.states.keys), [two.id.uuidString], file: file, line: line)
    }

    func testARemovedProviderTakesItsFilmsAndItsRunWithIt() async throws {
        try prepare()
        let (providers, refresher) = try providers()
        XCTAssertTrue(refresher.start(profileID: profile.id, source: one))
        await settle()
        XCTAssertEqual(providers.remove(id: one.id), .saved(one.id))
        assertOnlyTwoIsLeft()
        XCTAssertTrue(refresher.runs.isEmpty)
        let key = LiveTVGlassProviderLock.Key(profileID: profile.id, sourceID: one.id)
        try await LiveTVGlassProviderLock.shared.acquire(key) // the cancelled run ends
        LiveTVGlassProviderLock.shared.release(key)
        assertOnlyTwoIsLeft()
    }

    func testAnotherAccountLosesTheFilmsANewNameOrPasswordDoesNot() async throws {
        try prepare()
        let (providers, _) = try providers()
        XCTAssertEqual(providers.update(id: one.id, form: form(name: "New", server: one.playlistURL)), .saved(one.id))
        XCTAssertEqual(providers.update(id: one.id, form: form(server: one.playlistURL, password: "other")), .saved(one.id))
        XCTAssertTrue(profile.hasFilms(one))
        XCTAssertEqual(profile.states.count, 2)
        XCTAssertEqual(providers.update(id: one.id, form: form(server: one.playlistURL, user: "someone")), .saved(one.id))
        assertOnlyTwoIsLeft()
        try profile.addFilms(one)
        XCTAssertEqual(providers.update(id: one.id, form: form(server: "http://new.example.com", user: "someone")), .saved(one.id))
        assertOnlyTwoIsLeft()
    }

    func testARemovedProfileTakesItsFilmsWithIt() async throws {
        try prepare()
        IPTVSourceStore.removeProfile(profile.id, films: profile.store)
        XCTAssertFalse(profile.hasFilms(one))
        XCTAssertFalse(profile.hasFilms(two))
        XCTAssertTrue(profile.states.isEmpty)
    }

    func testSigningOutDeletesAllFilms() async throws {
        try prepare()
        IPTVSourceStore.removeAllSources(profileIDs: [profile.id], films: profile.store) {}
        XCTAssertFalse(profile.hasFilms(one))
        XCTAssertFalse(FileManager.default.fileExists(atPath: profile.folder.path))
    }

    func testFilmsClearedBySystemAreFetchedAgain() async throws {
        try prepare()
        try FileManager.default.removeItem(at: profile.folder)
        XCTAssertEqual(profile.store.count(profileID: profile.id, sourceID: one.id), 0)
        let reason = IPTVFilmRefreshPolicy.isDue(
            moment: .appStart, remembered: try XCTUnwrap(profile.states[one.id.uuidString]),
            fileExists: profile.hasFilms(one), route: .serverList, hasCategories: false, nowMs: 2
        )
        XCTAssertEqual(reason, .cleared)
    }

    // MARK: - The recording server

    func testTheRecordingServerIsRememberedPastTheLogin() async throws {
        try prepare()
        let storage = LoginStorage(), servers = profile.servers
        let login = LiveTVGlassDvrLogin(serverUrl: "http://one.example.com:9191/", username: "a", password: "b", verifiedAtEpochMs: 1)
        storage.isLocked = true
        XCTAssertThrowsError(try LiveTVGlassDvrLoginStore.save(login, profileID: profile.id, storage: storage, servers: servers))
        XCTAssertNil(servers.recordingServer, "nothing was saved")
        storage.isLocked = false
        try LiveTVGlassDvrLoginStore.save(login, profileID: profile.id, storage: storage, servers: servers)
        XCTAssertEqual(servers.recordingServer, "http://one.example.com:9191")
        try LiveTVGlassDvrLoginStore.clear(profileID: profile.id, storage: storage)
        XCTAssertNil(storage.data)
        XCTAssertEqual(servers.recordingServer, "http://one.example.com:9191")
    }

    func testALoginSavedByAnEarlierVersionIsRememberedAtTheStart() async throws {
        try prepare()
        let storage = LoginStorage(), servers = profile.servers
        XCTAssertTrue(LiveTVGlassFilmServers.rememberLogin(in: storage, servers: servers))
        XCTAssertNil(servers.recordingServer)
        storage.data = try JSONEncoder().encode(
            LiveTVGlassDvrLogin(serverUrl: "http://one.example.com:9191", username: "a", password: "b", verifiedAtEpochMs: 1)
        )
        storage.isLocked = true
        XCTAssertFalse(LiveTVGlassFilmServers.rememberLogin(in: storage, servers: servers), "tried again later")
        storage.isLocked = false
        XCTAssertTrue(LiveTVGlassFilmServers.rememberLogin(in: storage, servers: servers))
        XCTAssertEqual(servers.recordingServer, "http://one.example.com:9191")
    }
}
