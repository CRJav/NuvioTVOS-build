import XCTest
@testable import NuvioTV

/// 2.5 T6: a profile of its own for one test: its providers in memory, its settings in its own suite, its films in a
/// temporary folder and the device's film servers in a suite of their own. `remove()` in the teardown.
final class FilmTestProfile {
    private final class MemoryStorage: IPTVSourceStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var data: [String: Data] = [:]
        func read(profileID: String) throws -> Data? { lock.withLock { data[profileID] } }
        func write(_ new: Data, profileID: String) throws { lock.withLock { data[profileID] = new } }
        func remove(profileID: String) throws { lock.withLock { data[profileID] = nil } }
    }

    let id = "film-test-\(UUID().uuidString)"
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("films-\(UUID().uuidString)", isDirectory: true)
    let store: IPTVFilmStore
    let servers: IPTVFilmServerStore
    private let serversSuite = "film-servers-\(UUID().uuidString)"
    private let pendingSuite = "film-pending-\(UUID().uuidString)"
    private let savedStorage = IPTVSourceStore.defaultStorage
    private let savedPending = IPTVSourceStore.pendingRemovals

    init(switchOn: Bool = true) {
        store = IPTVFilmStore(baseDirectory: folder)
        servers = IPTVFilmServerStore(defaults: UserDefaults(suiteName: serversSuite)!)
        IPTVSourceStore.defaultStorage = MemoryStorage()
        IPTVSourceStore.pendingRemovals = IPTVPendingSourceRemovals(defaults: UserDefaults(suiteName: pendingSuite)!)
        setSwitch(switchOn)
    }

    func remove() {
        IPTVSourceStore.defaultStorage = savedStorage
        IPTVSourceStore.pendingRemovals = savedPending
        try? FileManager.default.removeItem(at: folder)
        for suite in [serversSuite, pendingSuite, "nuvio.tv.profile.settings.\(id)"] {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }

    func setSwitch(_ on: Bool) { ProfileSettings.store(for: id).set(on, forKey: LiveTVGlassSwitch.storageKey) }

    func save(_ sources: [IPTVSource]) throws { try IPTVSourceStore().save(sources, profileID: id) }

    static func xtream(_ name: String = "One", server: String = "http://one.example.com:8080") -> IPTVSource {
        IPTVSource(id: UUID(), name: name, playlistURL: server, kind: .xtream, username: "user", password: "pass")
    }

    var states: [String: IPTVFilmRemembered] { LiveTVGlassFilmStateStore(profileID: id)?.load() ?? [:] }

    func remember(_ value: IPTVFilmRemembered, _ source: IPTVSource) {
        LiveTVGlassFilmStateStore(profileID: id)?.save(value, sourceID: source.id)
    }

    /// Installs a list of one invented film.
    func addFilms(_ source: IPTVSource) throws {
        let builder = try store.makeBuilder(profileID: id, sourceID: source.id)
        try builder.add(.film(IPTVFilmEntry(streamID: "1", tmdbID: nil, name: "Paper Lanterns", year: 2020, containerExtension: "mkv")))
        _ = try builder.finish(state: IPTVFilmStoreState(lastSuccessMs: 1, origin: "a"))
        _ = try store.install(builder, profileID: id, sourceID: source.id) { true }
    }

    func hasFilms(_ source: IPTVSource) -> Bool { store.exists(profileID: id, sourceID: source.id) }
}

/// Waits until `condition` holds; fails after five seconds.
@MainActor func waitUntil(
    _ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: @MainActor () async -> Bool
) async {
    for _ in 0..<1_000 {
        if await condition() { return }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    XCTFail("never: \(what)", file: file, line: line)
}

/// Lets everything that can run now run.
@MainActor func settle() async { try? await Task.sleep(nanoseconds: 60_000_000) }
