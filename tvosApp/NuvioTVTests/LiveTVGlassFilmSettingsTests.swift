import XCTest
@testable import NuvioTV

/// 2.5 T7: "Use VOD", the movie list address and the words about a provider's films. The download is a stand-in.
@MainActor final class LiveTVGlassFilmSettingsTests: XCTestCase {
    private actor Download {
        private(set) var started: [UUID] = []
        private(set) var cancelled = 0
        private var isHolding = false

        func hold(_ on: Bool) { isHolding = on }

        func run(_ source: IPTVSource, _ remembered: IPTVFilmRemembered, _ nowMs: Int64) async -> IPTVFilmRefresh.Result {
            started.append(source.id)
            while isHolding, !Task.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            guard !Task.isCancelled else {
                cancelled += 1
                return .init(outcome: nil, remembered: remembered)
            }
            var new = remembered
            new.lastSuccessMs = nowMs
            return .init(outcome: .init(count: 1, failed: false, message: "1 movies"), remembered: new)
        }
    }

    private var profile: FilmTestProfile!
    private var download: Download!

    private func prepare(switchOn: Bool = true) {
        profile = FilmTestProfile(switchOn: switchOn)
        download = Download()
        addTeardownBlock { @MainActor [self] in profile.remove() }
    }

    private func refresher() -> LiveTVGlassFilmRefresher {
        var parts = LiveTVGlassFilmRefresher.Parts()
        parts.store = profile.store
        parts.servers = profile.servers
        parts.work = { [download = download!] source, _, remembered, nowMs, _ in await download.run(source, remembered, nowMs) }
        parts.rememberLogin = { true }
        parts.isVideoOpen = { false }
        parts.nowMs = { 1_800_000_000_000 }
        return LiveTVGlassFilmRefresher(parts: parts)
    }

    private func useVod() throws -> LiveTVGlassUseVodStore { try XCTUnwrap(LiveTVGlassUseVodStore(profileID: profile.id)) }

    // MARK: - Use VOD

    func testUseVodIsOnUntilTurnedOffAndLeavesTheRecordAlone() async throws {
        prepare()
        let one = FilmTestProfile.xtream(), two = FilmTestProfile.xtream("Two")
        try profile.save([one, two])
        let settings = ProfileSettings.store(for: profile.id)
        XCTAssertTrue(try useVod().isOn(sourceID: one.id))
        XCTAssertNil(settings.object(forKey: LiveTVGlassStores.useVodOffKey))
        let refresher = refresher()
        refresher.setUseVod(false, profileID: profile.id, sourceID: one.id)
        XCTAssertFalse(try useVod().isOn(sourceID: one.id))
        XCTAssertTrue(LiveTVGlassUseVodStore.hidesFilms(sourceID: one.id, profileID: profile.id))
        XCTAssertFalse(LiveTVGlassUseVodStore.hidesFilms(sourceID: two.id, profileID: profile.id))
        XCTAssertEqual(try IPTVSourceStore().load(profileID: profile.id), [one, two])
        refresher.setUseVod(true, profileID: profile.id, sourceID: one.id)
        XCTAssertNil(settings.object(forKey: LiveTVGlassStores.useVodOffKey), "on is stored as nothing")
    }

    func testOffStopsTheRefreshByItselfButNotTheOneByHand() async throws {
        prepare()
        let one = FilmTestProfile.xtream(), two = FilmTestProfile.xtream("Two")
        try profile.save([one, two])
        try useVod().set(false, sourceID: one.id)
        let refresher = refresher()
        XCTAssertEqual(refresher.eligibleSources(profileID: profile.id).map(\.id), [two.id])
        refresher.startWhenIdle(profileID: profile.id, sourceID: one.id)
        await settle()
        var started = await download.started
        XCTAssertEqual(started, [])
        XCTAssertTrue(refresher.start(profileID: profile.id, source: one))
        await waitUntil("it ends") { refresher.runs.values.allSatisfy { !$0.isRunning } }
        started = await download.started
        XCTAssertEqual(started, [one.id])
    }

    func testTheSwitchOffHidesAndStoresNothing() async throws {
        prepare(switchOn: false)
        let one = FilmTestProfile.xtream()
        try profile.save([one])
        let refresher = refresher()
        refresher.setUseVod(false, profileID: profile.id, sourceID: one.id)
        XCTAssertTrue(try useVod().isOn(sourceID: one.id))
        try useVod().set(false, sourceID: one.id)
        XCTAssertFalse(LiveTVGlassUseVodStore.hidesFilms(sourceID: one.id, profileID: profile.id))
        XCTAssertFalse(refresher.saveListAddress("list.example.com", profileID: profile.id, source: one))
        XCTAssertNil(profile.servers.address(forServer: one.playlistURL))
    }

    func testARemovedProviderLeavesNoUseVodBehind() async throws {
        prepare()
        let one = FilmTestProfile.xtream()
        try profile.save([one])
        try useVod().set(false, sourceID: one.id)
        var providers = try XCTUnwrap(LiveTVGlassProviders(profileID: profile.id))
        providers.films = refresher()
        XCTAssertEqual(providers.remove(id: one.id), .saved(one.id))
        XCTAssertNil(ProfileSettings.store(for: profile.id).object(forKey: LiveTVGlassStores.useVodOffKey))
    }

    /// 2.6 T13.
    func testReplaysAreIndependentOfUseVodAndForgottenWithTheProvider() async throws {
        prepare()
        let one = FilmTestProfile.xtream(), two = FilmTestProfile.xtream("Two")
        try profile.save([one, two])
        let replays = try XCTUnwrap(LiveTVGlassReplaysStore(profileID: profile.id))
        replays.set(false, sourceID: one.id)
        replays.set(false, sourceID: two.id)
        XCTAssertTrue(try useVod().isOn(sourceID: one.id))
        var providers = try XCTUnwrap(LiveTVGlassProviders(profileID: profile.id))
        providers.films = refresher()
        XCTAssertEqual(providers.remove(id: one.id), .saved(one.id))
        XCTAssertTrue(replays.isOn(sourceID: one.id))
        XCTAssertFalse(replays.isOn(sourceID: two.id))
    }

    // MARK: - The movie list address

    func testSavingAnAddressLoadsEveryProviderOnThatServerAgain() async throws {
        prepare()
        let one = FilmTestProfile.xtream(), same = FilmTestProfile.xtream("Same")
        let off = FilmTestProfile.xtream("Off"), other = FilmTestProfile.xtream("Other", server: "http://two.example.com")
        try profile.save([one, same, off, other])
        try useVod().set(false, sourceID: off.id)
        let refresher = refresher()
        await download.hold(true)
        XCTAssertTrue(refresher.start(profileID: profile.id, source: one))
        await waitUntil("the old run") { await download.started.count == 1 }
        XCTAssertTrue(refresher.saveListAddress(" list.example.com/films/ ", profileID: profile.id, source: one))
        XCTAssertEqual(profile.servers.address(forServer: one.playlistURL), "http://list.example.com/films")
        await waitUntil("both") { await download.started.count == 3 }
        let started = await download.started, cancelled = await download.cancelled
        XCTAssertEqual(started.first, one.id)
        XCTAssertEqual(Set(started.dropFirst()), [one.id, same.id])
        XCTAssertEqual(cancelled, 1, "the run with the old address is given up")
        XCTAssertEqual(refresher.runs.count, 2)
        await download.hold(false)
        await waitUntil("both end") { refresher.runs.values.allSatisfy { !$0.isRunning && $0.outcome?.failed == false } }
    }

    func testABadAddressChangesNothingAndClearingKeepsTheFilms() async throws {
        prepare()
        let one = FilmTestProfile.xtream()
        try profile.save([one])
        try profile.addFilms(one)
        let refresher = refresher()
        for bad in ["", "  ", "ftp://list.example.com", "http://user" + ":pass@list.example.com"] {
            XCTAssertFalse(refresher.saveListAddress(bad, profileID: profile.id, source: one), bad)
        }
        XCTAssertTrue(refresher.runs.isEmpty)
        XCTAssertNil(profile.servers.address(forServer: one.playlistURL))
        XCTAssertTrue(refresher.saveListAddress("list.example.com", profileID: profile.id, source: one))
        await waitUntil("it ends") { refresher.runs.values.allSatisfy { !$0.isRunning } }
        refresher.clearListAddress(of: one)
        XCTAssertNil(profile.servers.address(forServer: one.playlistURL))
        XCTAssertTrue(profile.hasFilms(one))
    }

    // MARK: - The words

    func testCardLine() {
        XCTAssertEqual(LiveTVGlassFilmText.cardLine(nil), "VOD: not downloaded yet")
        XCTAssertEqual(LiveTVGlassFilmText.cardLine(IPTVFilmRemembered()), "VOD: not downloaded yet")
        XCTAssertEqual(
            LiveTVGlassFilmText.cardLine(IPTVFilmRemembered(lastError: "No movie list address")),
            "VOD: last error: No movie list address"
        )
        XCTAssertEqual(
            LiveTVGlassFilmText.cardLine(IPTVFilmRemembered(count: 146_678, lastSuccessMs: 1, lastError: "later")),
            "VOD: 146,678 movies"
        )
    }

    func testMenuLine() {
        XCTAssertEqual(LiveTVGlassFilmText.menuLine(nil, lastRefreshed: "never refreshed"), "Movies: 0 — never refreshed")
        XCTAssertEqual(
            LiveTVGlassFilmText.menuLine(IPTVFilmRemembered(count: 12, lastSuccessMs: 1), lastRefreshed: "today"),
            "Movies: 12 — today"
        )
        XCTAssertEqual(
            LiveTVGlassFilmText.menuLine(
                IPTVFilmRemembered(count: 12, lastSuccessMs: 1, lastError: "Movie list server unreachable"), lastRefreshed: "today"
            ),
            "Movies: 12 — last error: Movie list server unreachable"
        )
    }
}
