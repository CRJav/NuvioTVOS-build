import XCTest
@testable import NuvioTV

/// 2.5 T9: titles of a provider's films in Continue Watching when only the stored film list knows them, and the id a film
/// from the Library keeps its place under. All films are invented.
@MainActor final class ContinueWatchingFilmStoreTitleTests: XCTestCase {
    private let source = FilmTestProfile.xtream("My TV", server: "http://192.168.1.100:8080")
    private let watchedAt = Date(timeIntervalSince1970: 1_790_000_000)
    private var profile: FilmTestProfile!
    private var previousSettings: (id: String?, isPrimary: Bool) = (nil, false)
    private var previousWatched: String?
    private var previousStore: String?

    override func setUp() async throws {
        try await super.setUp()
        previousSettings = (
            ProfileSettings.activeProfileID, ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        )
        previousWatched = WatchedStore.activeProfileId
        previousStore = ContinueWatchingStore.activeProfileId
        profile = FilmTestProfile()
        try profile.save([source])
        activateProfile()
    }

    private func activateProfile() {
        ProfileSettings.setActiveProfile(profile.id, isPrimary: false)
        WatchedStore.setActiveProfile(profile.id)
        ContinueWatchingStore.setActiveProfile(profile.id)
    }

    override func tearDown() async throws {
        ContinueWatchingBuilder.cancelScheduledRebuild()
        IPTVFilmStore.shared.removeProfile(profile.id)
        ContinueWatchingStore.eraseProfile(profile.id)
        WatchedStore.eraseProfile(profile.id)
        WatchedStore.setActiveProfile(previousWatched)
        ContinueWatchingStore.setActiveProfile(previousStore)
        if let id = previousSettings.id {
            ProfileSettings.setActiveProfile(id, isPrimary: previousSettings.isPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        profile.remove()
        try await super.tearDown()
    }

    // MARK: - Titles

    func testAFilmOnlyTheStoreKnowsIsRepairedAndAGoodTitleStays() async throws {
        let numbered = filmID("771"), unknown = filmID("772")
        addProgress(numbered)
        addProgress(unknown)
        ContinueWatchingStore.replaceAll([row(numbered, title: "771"), row(unknown, title: "Quiet Valley")])
        await ContinueWatchingBuilder.rebuild(reason: "no list")
        XCTAssertEqual(title(numbered), "771")
        XCTAssertEqual(title(unknown), "Quiet Valley")

        try installFilms(["771": "EN - Zelmora Harbor Nights"])
        await ContinueWatchingBuilder.rebuild(reason: "films stored")
        XCTAssertEqual(title(numbered), "Zelmora Harbor Nights")
        XCTAssertEqual(title(unknown), "Quiet Valley", "Neither list knows it")
        for id in [numbered, unknown] {
            let item = ContinueWatchingStore.item(for: id)
            XCTAssertEqual(item?.position, 600)
            XCTAssertEqual(item?.duration, 6_000)
            XCTAssertEqual(item?.lastWatchedAt, watchedAt)
        }
        let isLeft = await ContinueWatchingBuilder.hasRepairableProviderTitles()
        XCTAssertFalse(isLeft, "Nothing is left that would ask again")
    }

    func testTheMetadataLookupAnswersFromTheStore() async throws {
        try installFilms(["771": "EN - Zelmora Harbor Nights"], tmdbID: "990017")
        let film = try await CinemetaCatalogRepository().getMetadata(id: filmID("771"), type: "movie")
        XCTAssertEqual(film, NuvioMeta(
            id: filmID("771"), name: "Zelmora Harbor Nights", tmdbId: 990_017, type: "movie", year: 2020, releaseInfo: "2020"
        ))
    }

    func testOnlyFilmsOfTheProfilesOwnProvidersAreKnown() async throws {
        try installFilms(["771": "Zelmora Harbor Nights"])
        let series = IPTVVODItem.makeContentID(sourceID: source.id, kind: .series, providerID: "771")
        let stranger = IPTVVODItem.makeContentID(sourceID: UUID(), kind: .movie, providerID: "771")
        let known = await stored([filmID("771"), filmID("772"), series, stranger, "addon:771"])
        XCTAssertEqual(known, ["Zelmora Harbor Nights", nil, nil, nil, nil])
        try profile.save([])
        let afterRemoval = await stored([filmID("771")])
        XCTAssertEqual(afterRemoval, [nil])
    }

    func testTheSwitchOffAndTheMainThreadAskNoStore() async throws {
        let id = filmID("771")
        try installFilms(["771": "Zelmora Harbor Nights"])
        ContinueWatchingStore.replaceAll([row(id, title: "771")])
        XCTAssertNil(ContinueWatchingProviderTitles.storedFilm(forId: id), "This is the main thread")
        let withSwitch = await ContinueWatchingBuilder.hasRepairableProviderTitles()
        XCTAssertTrue(withSwitch)

        profile.setSwitch(false)
        let known = await stored([id])
        XCTAssertEqual(known, [nil])
        let withoutSwitch = await ContinueWatchingBuilder.hasRepairableProviderTitles()
        XCTAssertFalse(withoutSwitch)
    }

    // MARK: - Asking once

    /// The app that hosts the tests may still be starting: that can switch the profile, cancels a rebuild that waits, and
    /// slows everything down. So the asking is counted by itself, and the repair is asked for again, as on a return to Home.
    func testAFilmListThatLandsAsksForOneRepair() async throws {
        let id = filmID("771")
        addProgress(id)
        ContinueWatchingStore.replaceAll([row(id, title: "771")])
        var parts = LiveTVGlassFilmRefresher.Parts()
        parts.servers = profile.servers
        parts.rememberLogin = { true }
        var asked = 0
        parts.repairTitles = { asked += 1 }
        parts.work = { source, profileID, remembered, _, _ in
            let count = try? Self.install(["771": "Zelmora Harbor Nights"], profileID: profileID, source: source)
            return .init(outcome: .init(count: count ?? 0, failed: count == nil, message: ""), remembered: remembered)
        }
        let refresher = LiveTVGlassFilmRefresher(parts: parts)
        activateProfile()
        XCTAssertTrue(refresher.start(profileID: profile.id, source: source))
        let key = LiveTVGlassFilmRefresher.Key(profileID: profile.id, sourceID: source.id)
        await waitUntil("the run ended") { refresher.runs[key]?.isRunning == false }
        XCTAssertEqual(refresher.runs[key]?.outcome?.failed, false)
        XCTAssertEqual(asked, 1)

        for _ in 0..<60 where title(id) != "Zelmora Harbor Nights" {
            if WatchProgressLedger.activeProfileId != profile.id { activateProfile() }
            LiveTVGlassFilmRefresher.Parts().repairTitles()
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        XCTAssertEqual(title(id), "Zelmora Harbor Nights")
    }

    func testTheSameStateIsAskedAboutOnce() throws {
        func ask() -> Bool {
            ContinueWatchingBuilder.shouldAskForTitleRepair(
                profileId: profile.id, listRevision: 1, filmsRevision: IPTVFilmStore.shared.revision(for: profile.id)
            )
        }
        XCTAssertTrue(ask())
        XCTAssertFalse(ask())
        try installFilms(["771": "Zelmora Harbor Nights"])
        XCTAssertTrue(ask(), "A film list landed")
        XCTAssertFalse(ask())
        XCTAssertTrue(IPTVFilmStore.shared.updateState(profileID: profile.id, sourceID: source.id, lastSuccessMs: 2))
        XCTAssertFalse(ask(), "The server said the list is unchanged")
    }

    // MARK: - The Library's id

    func testNoUsableTMDBIdGivesNoId() async {
        for tmdbID in [nil, "", "  ", "abc", "0", "-5", "12a"] as [String?] {
            let id = await IPTVFilmProgress.contentID(tmdbID: tmdbID) { _ in "tt9900017" }
            XCTAssertNil(id, tmdbID ?? "nil")
        }
    }

    func testThePageAndTheLibraryMeetUnderTheIMDbId() async throws {
        let id = await IPTVFilmProgress.contentID(tmdbID: " 990017 ") { $0 == 990_017 ? "tt9900017" : nil }
        XCTAssertEqual(id, "tt9900017")
        // An add-on's answer need not name the TMDB id.
        try assertMeet(id, page: NuvioMeta(id: "tt9900017", name: "Page", type: "movie"))
    }

    func testThePageAndTheLibraryMeetWithoutAnIMDbId() async throws {
        let unknown = await IPTVFilmProgress.contentID(tmdbID: "990017") { _ in nil }
        XCTAssertEqual(unknown, "tmdb:990017")
        let started = Date()
        let late = await IPTVFilmProgress.contentID(tmdbID: "990017", longestWait: 0.05) { _ in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            return "tt9900017"
        }
        XCTAssertEqual(late, "tmdb:990017")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        try assertMeet(late, page: NuvioMeta(id: "tmdb:990017", name: "Page", tmdbId: 990_017, type: "movie"))
        // The page found the IMDb id after all.
        try assertMeet(late, page: NuvioMeta(
            id: "tt9900017", name: "Page", imdbId: "tt9900017", tmdbId: 990_017, type: "movie"
        ))
    }

    /// Whichever of the two saved a place, the other finds it. The titles differ: only the ids can match.
    private func assertMeet(_ id: String?, page: NuvioMeta, line: UInt = #line) throws {
        let card = NuvioMeta(id: try XCTUnwrap(id), name: "Card", type: "movie")
        XCTAssertTrue(WatchedStore.sameContent(card, page), line: line)
        for (saved, asked) in [(card, page), (page, card)] {
            ContinueWatchingStore.replaceAll([])
            ContinueWatchingStore.save(meta: saved, streamUrl: "http://192.168.1.100/1.mkv", position: 600, duration: 6_000)
            XCTAssertEqual(ContinueWatchingStore.item(for: asked)?.position, 600, line: line)
        }
    }

    // MARK: - Helpers

    private func filmID(_ number: String) -> String {
        IPTVVODItem.makeContentID(sourceID: source.id, kind: .movie, providerID: number)
    }

    private func title(_ id: String) -> String? { ContinueWatchingStore.item(for: id)?.meta.name }

    /// The stored titles, asked for away from the main thread.
    private func stored(_ ids: [String]) async -> [String?] {
        await Task.detached { ids.map { ContinueWatchingProviderTitles.storedFilm(forId: $0)?.name } }.value
    }

    private func installFilms(_ films: [String: String], tmdbID: String? = nil) throws {
        _ = try Self.install(films, tmdbID: tmdbID, profileID: profile.id, source: source)
    }

    nonisolated private static func install(
        _ films: [String: String], tmdbID: String? = nil, profileID: String, source: IPTVSource
    ) throws -> Int {
        let builder = try IPTVFilmStore.shared.makeBuilder(profileID: profileID, sourceID: source.id)
        for (id, name) in films.sorted(by: { $0.key < $1.key }) {
            try builder.add(.film(IPTVFilmEntry(streamID: id, tmdbID: tmdbID, name: name, year: 2020, containerExtension: "mkv")))
        }
        let count = try builder.finish(state: IPTVFilmStoreState(lastSuccessMs: 1, origin: "a"))
        _ = try IPTVFilmStore.shared.install(builder, profileID: profileID, sourceID: source.id) { true }
        return count
    }

    private func row(_ id: String, title: String) -> ContinueWatchingItem {
        ContinueWatchingItem(
            meta: NuvioMeta(id: id, name: title, type: "movie"),
            streamUrl: "", position: 600, duration: 6_000, lastWatchedAt: watchedAt
        )
    }

    private func addProgress(_ id: String) {
        WatchProgressLedger.upsert(WatchProgressRecord(
            progressKey: WatchProgressLedger.progressKey(contentId: id, season: nil, episode: nil),
            contentId: id, contentType: "movie",
            videoId: WatchProgressLedger.videoId(contentId: id, season: nil, episode: nil),
            season: nil, episode: nil, position: 600, duration: 6_000, lastWatchedAt: watchedAt
        ))
    }
}
