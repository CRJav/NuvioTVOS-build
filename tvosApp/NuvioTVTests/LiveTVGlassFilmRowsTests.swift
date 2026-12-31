import XCTest
@testable import NuvioTV

/// 2.5 T10: the Library's film providers, their rows and what a pressed film hands the player. The download is a stand-in.
@MainActor final class LiveTVGlassFilmRowsTests: XCTestCase {
    private actor Download {
        private(set) var started: [UUID] = []
        private var isHolding = false
        private var failure: String?

        func hold(_ on: Bool) { isHolding = on }
        func fail(_ message: String?) { failure = message }

        func run(_ source: IPTVSource, _ remembered: IPTVFilmRemembered, _ profile: FilmTestProfile) async -> IPTVFilmRefresh.Result {
            started.append(source.id)
            while isHolding, !Task.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
            guard !Task.isCancelled else { return .init(outcome: nil, remembered: remembered) }
            if let failure { return .init(outcome: .init(count: 0, failed: true, message: failure), remembered: remembered) }
            try? profile.addFilms(source)
            return .init(outcome: .init(count: 1, failed: false, message: "1 movies"), remembered: remembered)
        }
    }

    private var profile: FilmTestProfile!
    private var download: Download!
    private var refresher: LiveTVGlassFilmRefresher!

    private func prepare(switchOn: Bool = true) {
        profile = FilmTestProfile(switchOn: switchOn)
        download = Download()
        var parts = LiveTVGlassFilmRefresher.Parts()
        parts.store = profile.store
        parts.servers = profile.servers
        parts.work = { [download = download!, profile = profile!] source, _, remembered, _, _ in
            await download.run(source, remembered, profile)
        }
        parts.rememberLogin = { true }
        parts.isVideoOpen = { false }
        refresher = LiveTVGlassFilmRefresher(parts: parts)
        addTeardownBlock { @MainActor [profile = profile!, download = download!] in
            await download.hold(false)
            profile.remove()
        }
    }

    private func model(_ source: IPTVSource) -> LiveTVGlassFilmRowsModel {
        LiveTVGlassFilmRowsModel(profileID: profile.id, sourceID: source.id, store: profile.store, refresher: refresher)
    }

    /// `films` in one category that has a row, with what makes them English and popular.
    private func install(_ source: IPTVSource, films: Int, category: String? = "Drama") throws {
        let builder = try profile.store.makeBuilder(profileID: profile.id, sourceID: source.id)
        for number in 1...films {
            try builder.add(.film(IPTVFilmEntry(
                streamID: "\(number)", tmdbID: number == 1 ? nil : "\(number)", name: "Paper Lanterns \(number)", year: 2020,
                containerExtension: "mkv"
            )))
            if category != nil { try builder.add(.filmCategories(streamID: "\(number)", [7])) }
        }
        if let category { try builder.add(.category(id: 7, name: category)) }
        _ = try builder.finish(state: IPTVFilmStoreState(lastSuccessMs: 1, origin: "a"))
        _ = try profile.store.install(builder, profileID: profile.id, sourceID: source.id) { true }
    }

    // MARK: - Choices

    func testChoicesAreTheProvidersWithFilmsByName() throws {
        prepare()
        let b = FilmTestProfile.xtream("bravo"), a = FilmTestProfile.xtream("Alpha"), empty = FilmTestProfile.xtream("Empty")
        let hidden = FilmTestProfile.xtream("Hidden"), never = FilmTestProfile.xtream("Never")
        var off = FilmTestProfile.xtream("Off")
        off.isEnabled = false
        try profile.save([b, off, empty, hidden, never, a])
        for source in [a, b, off, hidden] { profile.remember(IPTVFilmRemembered(count: 1_506), source) }
        profile.remember(IPTVFilmRemembered(count: 0), empty)
        LiveTVGlassUseVodStore(profileID: profile.id)?.set(false, sourceID: hidden.id)
        let choices = LiveTVGlassFilmChoice.all(profileID: profile.id)
        XCTAssertEqual(choices.map(\.name), ["Alpha", "bravo"], "no films in the store: the remembered count decides")
        XCTAssertEqual(choices.map(\.count), [1_506, 1_506])
        profile.setSwitch(false)
        XCTAssertEqual(LiveTVGlassFilmChoice.all(profileID: profile.id), [])
    }

    func testChoicesWithOneNameKeepTheirOrder() throws {
        prepare()
        let sources = (0..<4).map { _ in FilmTestProfile.xtream("My TV") }
        try profile.save(sources)
        for source in sources { profile.remember(IPTVFilmRemembered(count: 1), source) }
        XCTAssertEqual(
            LiveTVGlassFilmChoice.all(profileID: profile.id).map(\.id.uuidString), sources.map(\.id.uuidString).sorted()
        )
    }

    // MARK: - Rows

    func testARowHasThirtyFilmsAtMost() async throws {
        prepare()
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        try install(source, films: 45)
        let model = model(source)
        model.start()
        await waitUntil("rows") { model.state != .loading }
        guard case .rows(let rows) = model.state else { return XCTFail("\(model.state)") }
        XCTAssertEqual(rows.map(\.title), ["Drama"])
        XCTAssertEqual(rows.first?.items.count, 30)
        XCTAssertEqual(rows.first?.items.contains { $0.tmdbID == nil }, true, "a film without a TMDB id is shown too")
        let started = await download.started
        XCTAssertEqual(started, [])
    }

    func testNoQuestionIsUnlimited() {
        var questions: [IPTVFilmQuestion] = []
        let categories = [(1, "25 Current Most Popular Movies"), (2, "Drama"), (3, "Top 100 Movies From 1990s"), (4, "TV Movies")]
            .map { IPTVFilmCategory(id: $0.0, name: $0.1) }
        _ = LiveTVGlassFilmRowsModel.rows(categories: categories, tmdbAvailable: true) {
            questions.append($0)
            return [IPTVFilmSummary(streamID: "1", tmdbID: nil, title: "Paper Lanterns", year: 0)]
        }
        XCTAssertEqual(questions.count, 4)
        for question in questions {
            switch question {
            case .inCategories(_, _, let limit), .popularBackfill(_, _, let limit):
                XCTAssertLessThanOrEqual(limit ?? .max, 30)
            case .titleAZ, .newestYear:
                XCTFail("asks for every film")
            }
        }
    }

    func testWithoutCategoriesThereAreNoRowsAndNoError() async throws {
        prepare()
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        try install(source, films: 3, category: nil)
        let model = model(source)
        model.start()
        await waitUntil("rows") { model.state != .loading }
        XCTAssertEqual(model.state, .rows([]))
    }

    func testAClearedListIsLoadedAgain() async throws {
        prepare()
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        await download.hold(true)
        let model = model(source)
        model.start()
        await waitUntil("started") { await download.started == [source.id] }
        XCTAssertEqual(model.state, .loading)
        await download.hold(false)
        await waitUntil("rows") { model.state == .rows([]) }
    }

    func testARunUnderWayIsWaitedFor() async throws {
        prepare()
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        await download.hold(true)
        refresher.start(profileID: profile.id, source: source)
        await waitUntil("started") { await download.started.count == 1 }
        let model = model(source)
        model.start()
        await settle()
        XCTAssertEqual(model.state, .loading)
        await download.hold(false)
        await waitUntil("rows") { model.state == .rows([]) }
        let started = await download.started
        XCTAssertEqual(started.count, 1)
    }

    func testAFailureShowsItsWordsAndRetryStartsAgain() async throws {
        prepare()
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        await download.fail("no answer")
        let model = model(source)
        model.start()
        await waitUntil("error") { model.state == .failed("no answer") }
        await download.fail(nil)
        model.retry()
        XCTAssertEqual(model.state, .loading)
        await waitUntil("rows") { model.state == .rows([]) }
        let started = await download.started
        XCTAssertEqual(started.count, 2)
    }

    func testARunThatEndsWithoutAResultIsAnError() async throws {
        prepare()
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        await download.hold(true)
        let model = model(source)
        model.start()
        await waitUntil("started") { await download.started.count == 1 }
        refresher.forget(profileID: profile.id, sourceID: source.id)
        await waitUntil("error") { model.state == .failed(nil) }
    }

    func testALateAnswerOfAnotherProviderLandsNothing() async throws {
        prepare()
        let late = FilmTestProfile.xtream("Late"), chosen = FilmTestProfile.xtream("Chosen")
        try profile.save([late, chosen])
        try install(chosen, films: 2)
        await download.hold(true)
        let lateModel = model(late), chosenModel = model(chosen)
        lateModel.start()
        await waitUntil("started") { await download.started == [late.id] }
        chosenModel.start()
        await waitUntil("rows") { chosenModel.state != .loading }
        let shown = chosenModel.state
        await download.hold(false)
        await waitUntil("the late one") { lateModel.state != .loading }
        await settle()
        XCTAssertEqual(chosenModel.state, shown)
        XCTAssertNotEqual(lateModel.state, shown)
    }

    func testANewListShowsAtTheNextVisitOnly() async throws {
        prepare()
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        try install(source, films: 2)
        let model = model(source)
        func count() -> Int? {
            guard case .rows(let rows) = model.state else { return nil }
            return rows.first?.items.count
        }
        model.start()
        await waitUntil("rows") { count() == 2 }
        try install(source, films: 5)
        model.start()
        await settle()
        XCTAssertEqual(count(), 2)
        model.visit()
        await waitUntil("the new rows") { count() == 5 }
    }

    // MARK: - Focus

    func testEveryPlaceHasAFocusKeyOfItsOwn() {
        typealias Key = LiveTVGlassFilmFocusKey
        let one = UUID(), two = UUID()
        let keys = [one, two].flatMap { id in
            [Key.film(id, row: 0, streamID: "1"), Key.film(id, row: 1, streamID: "1"), Key.seeAll(id, row: 0), Key.seeAll(id, row: 1),
             Key.browseAll(id), Key.retry(id), Key.gridFilm(id, position: 0), Key.gridFilm(id, position: 1), Key.gridSort(id),
             Key.gridState(id)]
        }
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertTrue(keys.allSatisfy { $0.hasPrefix("film:") })
    }

    // MARK: - Playing

    func testOneFilmStartsAtATimeAndNoneAfterTheViewerLeft() async {
        prepare()
        let film = LiveTVGlassFilmPlayRequest(url: URL(string: "https://example.com/1.mkv")!, meta: NuvioMeta(
            id: "tt9900017", name: "Paper Lanterns", description: nil, posterUrl: nil, backgroundUrl: nil, logoUrl: nil, imdbId: nil,
            tmdbId: nil, type: "movie", year: nil, genres: nil, rating: nil, releaseInfo: nil, runtime: nil, cast: nil, director: nil,
            writer: nil, certification: nil, country: nil, released: nil
        ), isTracked: true, fromStart: true)
        let start = LiveTVGlassFilmStart()
        var played: [LiveTVGlassFilmPlayRequest] = []
        let slow: @Sendable () async -> LiveTVGlassFilmPlayRequest? = {
            try? await Task.sleep(nanoseconds: 30_000_000)
            return film
        }
        start.start(make: slow) { played.append($0) }
        start.start(make: slow) { _ in XCTFail("the second press") }
        await waitUntil("played") { !played.isEmpty }
        start.start(make: { nil }) { _ in XCTFail("no film") }
        await waitUntil("failed") { start.hasFailed }
        start.start(make: slow) { _ in XCTFail("the viewer left") }
        XCTAssertFalse(start.hasFailed)
        start.stop()
        start.start(make: slow) { played.append($0) }
        await waitUntil("the next one") { played.count == 2 }
        await settle()
        XCTAssertEqual(played, [film, film])
        XCTAssertFalse(start.hasFailed)
    }

    /// The hold menu offers the film's page only then.
    func testOnlyAUsableTMDBIDHasAPage() {
        XCTAssertEqual(IPTVFilmProgress.pageID(tmdbID: " 603\n"), "tmdb:603")
        for id in [nil, "", "0", "-5", "tt0133093", "12x"] as [String?] {
            XCTAssertNil(IPTVFilmProgress.pageID(tmdbID: id), id ?? "none")
        }
    }

    private func request(_ streamID: String, _ source: IPTVSource, contentID: String?) async -> LiveTVGlassFilmPlayRequest? {
        await LiveTVGlassFilmPlayRequest.make(
            streamID: streamID, poster: "https://example.com/p.jpg", profileID: profile.id, sourceID: source.id,
            store: profile.store, contentID: { _ in contentID }
        )
    }

    func testWhatAFilmHandsThePlayer() async throws {
        prepare()
        let source = FilmTestProfile.xtream("My TV", server: "http://192.168.1.100:9191")
        try profile.save([source])
        try install(source, films: 2)
        let tracked = await request("2", source, contentID: "tt9900017")
        XCTAssertEqual(tracked?.url.absoluteString, "http://192.168.1.100:9191/movie/user/pass/2.mkv", "the server picks the copy")
        XCTAssertEqual(tracked?.isTracked, true)
        XCTAssertEqual(tracked?.fromStart, false)
        XCTAssertEqual(tracked?.meta.id, "tt9900017")
        XCTAssertEqual(tracked?.meta.name, "Paper Lanterns 2")
        XCTAssertEqual(tracked?.meta.year, 2020)
        XCTAssertEqual(tracked?.meta.type, "movie")
        XCTAssertEqual(tracked?.meta.posterUrl, "https://example.com/p.jpg")
        let untracked = await request("1", source, contentID: nil)
        XCTAssertEqual(untracked?.isTracked, false)
        XCTAssertEqual(untracked?.meta.id, IPTVVODItem.makeContentID(sourceID: source.id, kind: .movie, providerID: "1"))
        let unknown = await request("99", source, contentID: "tt9900017")
        XCTAssertNil(unknown)
        profile.setSwitch(false)
        let off = await request("2", source, contentID: "tt9900017")
        XCTAssertNil(off)
    }
}
