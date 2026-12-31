import XCTest
@testable import NuvioTV

/// 2.5 T6: when the film refreshes run. The download itself is a stand-in that ends when the test says so.
@MainActor final class LiveTVGlassFilmRefresherTests: XCTestCase {
    private actor Download {
        private(set) var started: [UUID] = []
        private var isHolding = false
        private var fails = false

        func hold(_ on: Bool) { isHolding = on }
        func fail(_ on: Bool) { fails = on }

        func run(_ source: IPTVSource, _ remembered: IPTVFilmRemembered, _ nowMs: Int64) async -> IPTVFilmRefresh.Result {
            started.append(source.id)
            while isHolding, !Task.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            guard !Task.isCancelled else { return .init(outcome: nil, remembered: remembered) }
            var new = remembered
            new.lastAttemptMs = nowMs
            if !fails { new.lastSuccessMs = nowMs }
            return .init(outcome: .init(count: 1, failed: fails, message: fails ? "no" : "1 movies"), remembered: new)
        }
    }

    private var profile: FilmTestProfile!
    private var download: Download!
    private var videoOpen = false
    private var loginReads = 0
    private var isLoginReadable = true
    private var clock: Int64 = 1_800_000_000_000
    private var sleeps: [TimeInterval] = []
    private var sleepers: [CheckedContinuation<Void, Never>] = []

    private func prepare(switchOn: Bool = true) {
        profile = FilmTestProfile(switchOn: switchOn)
        download = Download()
        videoOpen = false
        loginReads = 0
        isLoginReadable = true
        sleeps = []
        addTeardownBlock { @MainActor [self] in
            wake()
            profile.remove()
        }
    }

    private func wake() {
        let all = sleepers
        sleepers = []
        all.forEach { $0.resume() }
    }

    private func refresher() -> LiveTVGlassFilmRefresher {
        var parts = LiveTVGlassFilmRefresher.Parts()
        parts.store = profile.store
        parts.servers = profile.servers
        parts.lock = .shared
        parts.work = { [download = download!] source, _, remembered, nowMs, _ in await download.run(source, remembered, nowMs) }
        parts.rememberLogin = {
            self.loginReads += 1
            return self.isLoginReadable
        }
        parts.isVideoOpen = { self.videoOpen }
        parts.sleep = { seconds in
            self.sleeps.append(seconds)
            await withCheckedContinuation { self.sleepers.append($0) }
        }
        parts.nowMs = { self.clock }
        return LiveTVGlassFilmRefresher(parts: parts)
    }

    private func key(_ source: IPTVSource) -> LiveTVGlassFilmRefresher.Key { .init(profileID: profile.id, sourceID: source.id) }

    private func assertStarted(
        _ sources: [IPTVSource], file: StaticString = #filePath, line: UInt = #line
    ) async {
        if !sources.isEmpty {
            await waitUntil("\(sources.count) started", file: file, line: line) { await download.started.count >= sources.count }
        }
        await settle()
        let started = await download.started
        XCTAssertEqual(started, sources.map(\.id), file: file, line: line)
    }

    // MARK: - By hand

    func testOneRunPerProviderAndItsResult() async throws {
        prepare()
        let one = FilmTestProfile.xtream(), two = FilmTestProfile.xtream("Two")
        try profile.save([one, two])
        let refresher = refresher()
        await download.hold(true)
        XCTAssertTrue(refresher.start(profileID: profile.id, source: one))
        XCTAssertFalse(refresher.start(profileID: profile.id, source: one))
        XCTAssertTrue(refresher.start(profileID: profile.id, source: two))
        XCTAssertEqual(refresher.runs[key(one)], .init(isRunning: true, outcome: nil))
        refresher.clearResult(profileID: profile.id, sourceID: one.id)
        XCTAssertNotNil(refresher.runs[key(one)], "a running one stays")
        var posted: [UUID?] = []
        let observer = NotificationCenter.default.addObserver(
            forName: LiveTVGlassFilmRefresher.didUpdate, object: nil, queue: nil
        ) { [id = profile.id] note in
            if note.object as? String == id { posted.append(note.userInfo?["sourceID"] as? UUID) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        await download.hold(false)
        await waitUntil("both end") { refresher.runs.values.allSatisfy { !$0.isRunning } }
        XCTAssertEqual(refresher.runs[key(one)]?.outcome?.message, "1 movies")
        XCTAssertEqual(profile.states[one.id.uuidString]?.lastSuccessMs, clock)
        XCTAssertEqual(Set(posted), [one.id, two.id])
        refresher.clearResult(profileID: profile.id, sourceID: one.id)
        XCTAssertNil(refresher.runs[key(one)])
    }

    func testByHandRunsWhileAVideoIsOpenAndTakesTheAutomaticOnesPlace() async throws {
        prepare()
        let one = FilmTestProfile.xtream()
        try profile.save([one])
        let refresher = refresher()
        videoOpen = true
        refresher.startWhenIdle(profileID: profile.id, sourceID: one.id)
        await assertStarted([])
        XCTAssertTrue(refresher.start(profileID: profile.id, source: one))
        await assertStarted([one])
        videoOpen = false
        wake()
        await assertStarted([one])
    }

    func testNothingRunsWithTheSwitchOff() async throws {
        prepare(switchOn: false)
        let one = FilmTestProfile.xtream()
        try profile.save([one])
        let refresher = refresher()
        XCTAssertFalse(refresher.start(profileID: profile.id, source: one))
        refresher.startWhenIdle(profileID: profile.id, sourceID: one.id)
        XCTAssertNil(refresher.checkAtStart(profileID: profile.id))
        let result = await refresher.runDueJobs(profileID: profile.id)
        XCTAssertEqual(result.failed + result.done, 0)
        await assertStarted([])
        XCTAssertEqual(loginReads, 0)
        XCTAssertEqual(sleeps, [])
        XCTAssertTrue(profile.states.isEmpty)
    }

    // MARK: - With the channel reload

    func testWaitsBehindAChannelRun() async throws {
        prepare()
        let one = FilmTestProfile.xtream()
        try profile.save([one])
        let refresher = refresher()
        try await LiveTVGlassProviderLock.shared.acquire(key(one))
        XCTAssertTrue(refresher.start(profileID: profile.id, source: one))
        await assertStarted([])
        XCTAssertFalse(refresher.start(profileID: profile.id, source: one), "waiting counts as running")
        LiveTVGlassProviderLock.shared.release(key(one))
        await assertStarted([one])
    }

    func testAVideoOpenedWhileItWaitsForTheReload() async throws {
        prepare()
        let one = FilmTestProfile.xtream(), two = FilmTestProfile.xtream()
        try profile.save([one, two])
        let refresher = refresher()
        try await LiveTVGlassProviderLock.shared.acquire(key(one))
        refresher.startWhenIdle(profileID: profile.id, sourceID: one.id)
        await assertStarted([])
        videoOpen = true
        LiveTVGlassProviderLock.shared.release(key(one))
        await assertStarted([])
        videoOpen = false
        wake()
        await assertStarted([one])
        // The same, but asked for by hand while it waits.
        try await LiveTVGlassProviderLock.shared.acquire(key(two))
        refresher.startWhenIdle(profileID: profile.id, sourceID: two.id)
        await assertStarted([one])
        XCTAssertFalse(refresher.start(profileID: profile.id, source: two))
        videoOpen = true
        LiveTVGlassProviderLock.shared.release(key(two))
        await assertStarted([one, two])
    }

    func testABackgroundJobLooksAgainForAVideoAfterItsWait() async throws {
        prepare()
        let one = FilmTestProfile.xtream()
        try profile.save([one])
        let refresher = refresher()
        try await LiveTVGlassProviderLock.shared.acquire(key(one))
        let id = profile.id
        let job = Task { await refresher.runDueJobs(profileID: id) }
        await waitUntil("the job waits for the provider") { refresher.runs[key(one)]?.isRunning == true }
        videoOpen = true
        LiveTVGlassProviderLock.shared.release(key(one))
        let result = await job.value
        XCTAssertEqual(result.failed + result.done, 0)
        await assertStarted([])
        XCTAssertNil(refresher.runs[key(one)])
    }

    func testNoServerIsAskedWhileTheRecordingLoginCannotBeRead() async throws {
        prepare()
        let one = FilmTestProfile.xtream()
        try profile.save([one])
        let refresher = refresher()
        isLoginReadable = false
        XCTAssertTrue(refresher.start(profileID: profile.id, source: one))
        await waitUntil("the run ended") { refresher.runs[key(one)]?.isRunning == false }
        await assertStarted([])
        XCTAssertEqual(refresher.runs[key(one)]?.outcome?.failed, true)
        XCTAssertEqual(refresher.runs[key(one)]?.outcome?.isTransient, true)
        let state = profile.states[one.id.uuidString]
        XCTAssertNotNil(state?.lastError)
        XCTAssertNil(state?.lastAttemptMs, "The next look tries again")

        // A prepared list does not come from the server itself.
        XCTAssertTrue(profile.servers.setAddress("http://films.example.com/lists", forServer: one.playlistURL))
        XCTAssertTrue(refresher.start(profileID: profile.id, source: one))
        await assertStarted([one])
        await waitUntil("that run ended") { refresher.runs[key(one)]?.isRunning == false }
        XCTAssertTrue(profile.servers.setAddress(nil, forServer: one.playlistURL))
        isLoginReadable = true
        XCTAssertTrue(refresher.start(profileID: profile.id, source: one))
        await assertStarted([one, one])
    }

    func testAChannelRunWaitsBehindTheFilms() async throws {
        prepare()
        // Nothing answers there: the reload ends at once, as failed.
        let one = FilmTestProfile.xtream(server: "http://127.0.0.1:9")
        try profile.save([one])
        let refresher = refresher()
        let reloader = LiveTVGlassReloader.shared
        await download.hold(true)
        XCTAssertTrue(refresher.start(profileID: profile.id, source: one))
        await assertStarted([one])
        let id = profile.id
        var isDone = false
        let reload = Task {
            let outcome = await reloader.run(profileID: id, source: one, mode: .channelsAndGuide)
            isDone = true
            return outcome
        }
        await settle()
        XCTAssertFalse(isDone)
        XCTAssertTrue(reloader.isRunning(profileID: id, sourceID: one.id))
        await download.hold(false)
        let outcome = await reload.value
        XCTAssertEqual(outcome?.failed, true)
        XCTAssertFalse(reloader.isRunning(profileID: id, sourceID: one.id))
        reloader.clearResult(profileID: id, sourceID: one.id)
        try await LiveTVGlassProviderLock.shared.acquire(key(one)) // given back
        LiveTVGlassProviderLock.shared.release(key(one))
    }

    func testAChannelRunCancelledWhileItWaitsLeavesNothingRunning() async throws {
        prepare()
        let one = FilmTestProfile.xtream()
        try profile.save([one])
        let reloader = LiveTVGlassReloader.shared
        let id = profile.id
        try await LiveTVGlassProviderLock.shared.acquire(key(one))
        let reload = Task { await reloader.run(profileID: id, source: one, mode: .channelsAndGuide) }
        await settle()
        reload.cancel()
        let outcome = await reload.value
        XCTAssertNil(outcome)
        XCTAssertFalse(reloader.isRunning(profileID: id, sourceID: one.id))
        XCTAssertNil(reloader.runs[key(one)])
        LiveTVGlassProviderLock.shared.release(key(one))
    }

    // MARK: - By themselves

    func testQueuedUntilTheVideoIsClosedThenOneAfterAnother() async throws {
        prepare()
        let one = FilmTestProfile.xtream(), two = FilmTestProfile.xtream("Two")
        try profile.save([one, two])
        let refresher = refresher()
        videoOpen = true
        await download.hold(true)
        for source in [one, two, one] { refresher.startWhenIdle(profileID: profile.id, sourceID: source.id) }
        await assertStarted([])
        XCTAssertEqual(sleeps, [30])
        XCTAssertTrue(refresher.runs.isEmpty)
        wake()
        await assertStarted([])
        XCTAssertEqual(sleeps, [30, 30])
        videoOpen = false
        wake()
        await assertStarted([one])
        // Goes on when a video starts; the next one waits.
        videoOpen = true
        await download.hold(false)
        await assertStarted([one])
        XCTAssertEqual(refresher.runs[key(one)]?.outcome?.failed, false)
        videoOpen = false
        wake()
        await assertStarted([one, two])
    }

    func testDroppedWhenItsTurnComes() async throws {
        prepare()
        let gone = FilmTestProfile.xtream(), kept = FilmTestProfile.xtream("Two")
        var off = FilmTestProfile.xtream("Three")
        try profile.save([gone, off, kept])
        let refresher = refresher()
        videoOpen = true
        for source in [gone, off, kept] { refresher.startWhenIdle(profileID: profile.id, sourceID: source.id) }
        off.isEnabled = false
        try profile.save([off, kept])
        videoOpen = false
        await settle()
        wake()
        await assertStarted([kept])
        videoOpen = true
        refresher.startWhenIdle(profileID: profile.id, sourceID: kept.id)
        await settle()
        profile.setSwitch(false)
        videoOpen = false
        wake()
        await assertStarted([kept])
    }

    func testAppStartCountsOncePerProcess() async throws {
        prepare()
        let failing = FilmTestProfile.xtream()
        let m3u = IPTVSource(id: UUID(), name: "Playlist", playlistURL: "http://one.example.com/list")
        try profile.save([failing, m3u])
        await download.fail(true)
        let refresher = refresher()
        let first = refresher.checkAtStart(profileID: profile.id)
        XCTAssertEqual(loginReads, 1, "before anything is asked")
        XCTAssertNil(refresher.checkAtStart(profileID: profile.id), "the first look still waits")
        await assertStarted([])
        XCTAssertEqual(sleeps, [15])
        wake()
        await first?.value
        await assertStarted([failing])
        // The next look has the job's pause after a failed attempt.
        let second = refresher.checkAtStart(profileID: profile.id)
        await settle()
        wake()
        await second?.value
        await assertStarted([failing])
        clock += IPTVFilmRefreshPolicy.pauseMs
        let third = refresher.checkAtStart(profileID: profile.id)
        await settle()
        wake()
        await third?.value
        await assertStarted([failing, failing])
    }

    func testMissingCategoriesAreNotedWhenChosen() async throws {
        prepare()
        let one = FilmTestProfile.xtream()
        try profile.save([one])
        XCTAssertTrue(profile.servers.setAddress("http://films.example.com/lists", forServer: one.playlistURL))
        try profile.addFilms(one)
        profile.remember(IPTVFilmRemembered(count: 1, lastSuccessMs: clock), one)
        videoOpen = true
        let refresher = refresher()
        let check = refresher.checkAtStart(profileID: profile.id)
        await settle()
        wake()
        await check?.value
        XCTAssertEqual(profile.states[one.id.uuidString]?.categoryAttemptMs, clock)
        await assertStarted([])
    }

    func testAtStartFilmsOfProvidersThatAreGoneAreDeleted() async throws {
        prepare()
        let gone = FilmTestProfile.xtream(), kept = FilmTestProfile.xtream("Two")
        try profile.addFilms(gone)
        try profile.addFilms(kept)
        try profile.save([kept])
        refresher().checkAtStart(profileID: profile.id)
        await waitUntil("pruned") { !profile.hasFilms(gone) }
        XCTAssertTrue(profile.hasFilms(kept))
    }

    func testBackgroundJobs() async throws {
        prepare()
        let one = FilmTestProfile.xtream(), two = FilmTestProfile.xtream("Two"), fresh = FilmTestProfile.xtream("Three")
        try profile.save([one, two, fresh])
        profile.remember(IPTVFilmRemembered(lastSuccessMs: clock), fresh)
        let refresher = refresher()
        videoOpen = true
        let shut = await refresher.runDueJobs(profileID: profile.id)
        XCTAssertEqual(shut.failed + shut.done, 0)
        videoOpen = false
        await download.fail(true)
        let failed = await refresher.runDueJobs(profileID: profile.id)
        XCTAssertEqual(failed.failed, 2)
        XCTAssertEqual(failed.done, 0)
        await assertStarted([one, two])
        clock += IPTVFilmRefreshPolicy.pauseMs
        await download.fail(false)
        await download.hold(true)
        let id = profile.id
        let expired = Task { await refresher.runDueJobs(profileID: id) }
        await settle()
        expired.cancel()
        let result = await expired.value
        XCTAssertEqual(result.failed + result.done, 0)
        await assertStarted([one, two, one])
        XCTAssertNil(refresher.runs[key(one)])
    }

    func testAnotherServerMeanwhile() async throws {
        prepare()
        var one = FilmTestProfile.xtream()
        try profile.save([one])
        let refresher = refresher()
        await download.hold(true)
        XCTAssertTrue(refresher.start(profileID: profile.id, source: one))
        await assertStarted([one])
        one.playlistURL = "http://two.example.com"
        try profile.save([one])
        await download.hold(false)
        await waitUntil("it ends") { refresher.runs.isEmpty }
        XCTAssertTrue(profile.states.isEmpty)
    }

    // MARK: - The gate

    func testAnyVideoShutsTheGate() async {
        func isOpen(_ player: Bool, _ screen: Bool, _ corner: Bool, _ preview: Bool) -> Bool {
            LiveTVGlassFilmGate.isVideoOpen(hasPlayerSession: player, keepsScreenOn: screen, hasCorner: corner, hasPreview: preview)
        }
        XCTAssertFalse(isOpen(false, false, false, false))
        XCTAssertTrue(isOpen(true, false, false, false))
        XCTAssertTrue(isOpen(false, true, false, false))
        XCTAssertTrue(isOpen(false, false, true, false))
        XCTAssertTrue(isOpen(false, false, false, true))
    }
}
