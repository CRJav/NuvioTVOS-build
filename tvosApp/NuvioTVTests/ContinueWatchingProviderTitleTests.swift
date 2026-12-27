import Foundation
import XCTest
@testable import NuvioTV

/// Answers a lookup the way the app does without the provider's list: a title invented from the id.
private final class InventedTitleRepository: MockCatalogRepository {
    override func getMetadata(id: String, type: String) async throws -> NuvioMeta {
        NuvioMeta(id: id, name: CinemetaCatalogRepository.fallbackTitle(forId: id), type: type)
    }
}

private actor SearchedTitles {
    private(set) var titles: [String] = []
    func note(_ title: String) { titles.append(title) }
}

/// Counts the store's notices, which are posted on the writer's own thread.
private final class NoticeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: ContinueWatchingStore.changedNotification, object: nil, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.count += 1 }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var value: Int { lock.withLock { count } }
}

/// Titles of provider films and series in Continue Watching: the provider's list is in memory
/// only, and without it a lookup can offer nothing but the number at the end of the id.
@MainActor
final class ContinueWatchingProviderTitleTests: XCTestCase {
    private let profileId = "cw-provider-title-\(UUID().uuidString)"
    private let source = IPTVSource(
        id: UUID(), name: "My TV", playlistURL: "https://iptv.example.test",
        kind: .xtream, username: "u", password: "p"
    )
    private let watchedAt = Date(timeIntervalSince1970: 1_790_000_000)
    private var previousSettings: (id: String?, isPrimary: Bool) = (nil, false)
    private var previousWatched: String?
    private var previousStore: String?
    private var previousLedger: String?
    private var previousDismissals: String?

    override func setUp() async throws {
        try await super.setUp()
        previousSettings = (
            ProfileSettings.activeProfileID,
            ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        )
        previousWatched = WatchedStore.activeProfileId
        previousStore = ContinueWatchingStore.activeProfileId
        previousLedger = WatchProgressLedger.activeProfileId
        previousDismissals = ContinueWatchingDismissStore.activeProfileId
        ProfileSettings.setActiveProfile(profileId, isPrimary: false)
        WatchedStore.setActiveProfile(profileId)
        ContinueWatchingStore.setActiveProfile(profileId)
        // What a profile change sets off on the main queue is over before the test counts notices.
        try await Task.sleep(nanoseconds: 100_000_000)
    }

    override func tearDown() async throws {
        ContinueWatchingBuilder.cancelScheduledRebuild()
        IPTVVODLibraryIndex.shared.removeProfile(profileId)
        ContinueWatchingStore.eraseProfile(profileId)
        WatchedStore.eraseProfile(profileId)
        WatchedStore.setActiveProfile(previousWatched)
        ContinueWatchingStore.setActiveProfile(previousStore)
        WatchProgressLedger.setActiveProfile(previousLedger)
        ContinueWatchingDismissStore.setActiveProfile(previousDismissals)
        if let id = previousSettings.id {
            ProfileSettings.setActiveProfile(id, isPrimary: previousSettings.isPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileId)")
        try await super.tearDown()
    }

    // MARK: - The rebuild

    func testGoodRowStaysWithoutTheListAndANumberIsRepairedOnceItArrives() async {
        let good = seriesID("4001")
        let numbered = seriesID("4002")
        addProgress(good)
        addProgress(numbered)
        ContinueWatchingStore.replaceAll([
            row(good, title: "Harbor Lights"),
            row(numbered, title: "4002")
        ])

        await ContinueWatchingBuilder.rebuild(reason: "list missing")
        XCTAssertEqual(title(good), "Harbor Lights")
        XCTAssertEqual(title(numbered), "4002")
        let hasRepairableWithoutList = await ContinueWatchingBuilder.hasRepairableProviderTitles()
        XCTAssertFalse(hasRepairableWithoutList)

        loadList([("4001", "Harbor Lights"), ("4002", "Quiet Valley")])
        let hasRepairable = await ContinueWatchingBuilder.hasRepairableProviderTitles()
        XCTAssertTrue(hasRepairable)
        let notices = NoticeCounter()
        await ContinueWatchingBuilder.rebuild(reason: "list arrived")
        XCTAssertEqual(title(good), "Harbor Lights")
        XCTAssertEqual(title(numbered), "Quiet Valley")
        XCTAssertEqual(notices.value, 1)
        assertProgressUntouched(good)
        assertProgressUntouched(numbered)
    }

    func testSameProgressTwiceIsRepairedAndThenSkipped() async {
        let id = seriesID("4002")
        addProgress(id)

        await ContinueWatchingBuilder.rebuild(reason: "list missing")
        XCTAssertEqual(title(id), "4002", "With no stored row the number keeps the progress reachable")

        loadList([("4002", "Quiet Valley")])
        await ContinueWatchingBuilder.rebuild(reason: "list arrived")
        XCTAssertEqual(title(id), "Quiet Valley")
        XCTAssertTrue(ContinueWatchingBuilder.diagnostic.hasPrefix("list arrived"))
        assertProgressUntouched(id)

        let notices = NoticeCounter()
        await ContinueWatchingBuilder.rebuild(reason: "nothing new")
        XCTAssertTrue(ContinueWatchingBuilder.diagnostic.hasPrefix("list arrived"), "The rebuild is skipped again")
        XCTAssertEqual(notices.value, 0)
    }

    func testTheListArrivingAsksForOneRebuildThatRepairs() async throws {
        let id = seriesID("4002")
        addProgress(id)
        await ContinueWatchingBuilder.rebuild(reason: "list missing")
        loadList([("4002", "Quiet Valley")])

        ContinueWatchingBuilder.repairProviderTitlesIfNeeded(reason: "provider list arrived")
        for _ in 0..<50 where title(id) != "Quiet Valley" {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(title(id), "Quiet Valley")
        let hasRepairable = await ContinueWatchingBuilder.hasRepairableProviderTitles()
        XCTAssertFalse(hasRepairable, "Nothing is left that would ask again")
    }

    func testTheRepairIsAskedForOncePerListRevision() {
        let ask = { ContinueWatchingBuilder.shouldAskForTitleRepair(profileId: self.profileId, listRevision: $0) }
        XCTAssertTrue(ask(1))
        XCTAssertFalse(ask(1))
        XCTAssertTrue(ask(2), "The list changed")
        ContinueWatchingBuilder.cancelScheduledRebuild()
        XCTAssertTrue(ask(2), "A cancelled rebuild may be asked for again")
    }

    func testSeriesReallyCalledByItsNumberCausesNoLoop() async {
        let id = seriesID("1923")
        addProgress(id)
        await ContinueWatchingBuilder.rebuild(reason: "list missing")
        loadList([("1923", "1923")])

        let hasRepairable = await ContinueWatchingBuilder.hasRepairableProviderTitles()
        XCTAssertFalse(hasRepairable)
        let notices = NoticeCounter()
        await ContinueWatchingBuilder.rebuild(reason: "list arrived")
        XCTAssertTrue(ContinueWatchingBuilder.diagnostic.hasPrefix("list missing"), "The rebuild is skipped")
        XCTAssertEqual(title(id), "1923")
        XCTAssertEqual(notices.value, 0)
    }

    // MARK: - The second writer

    func testMissingEpisodeDetailsKeepTheTitleWithoutTheList() async {
        let id = seriesID("4001")
        ContinueWatchingStore.replaceAll([row(id, title: "Harbor Lights")])
        let before = ContinueWatchingStore.items()

        await ContinueWatchingStore.refreshMissingEpisodeDetails()
        XCTAssertEqual(ContinueWatchingStore.items(), before)

        loadList([("4001", "Harbor Lights")])
        await ContinueWatchingStore.refreshMissingEpisodeDetails()
        XCTAssertEqual(title(id), "Harbor Lights")
        XCTAssertEqual(ContinueWatchingStore.item(for: id)?.episodeOverview, "The ferry is late.")
        assertProgressUntouched(id)
    }

    // MARK: - Lookup, add-ons, announcement

    func testAnInventedNumberIsNotSearchedForButAnAddOnTitleIs() async {
        let searched = SearchedTitles()
        func look(_ id: String) async -> NuvioMeta? {
            await ContinueWatchingBuilder.lookupMetadata(
                id: id,
                type: "movie",
                needsVideos: false,
                repository: InventedTitleRepository(),
                fallbackMeta: NuvioMeta(id: id, name: "Stored", type: "movie"),
                resolveTmdbToImdb: { _, _ in nil },
                resolveTitleToImdb: { title, _, _ in
                    await searched.note(title)
                    return nil
                }
            ).meta
        }

        let provider = await look(IPTVVODItem.makeContentID(sourceID: source.id, kind: .movie, providerID: "771"))
        XCTAssertEqual(provider?.name, "771")
        let afterProvider = await searched.titles
        XCTAssertEqual(afterProvider, [])

        _ = await look("addon:771")
        let afterAddOn = await searched.titles
        XCTAssertFalse(afterAddOn.isEmpty, "Rows of add-ons are looked up as before")
    }

    func testRowsOfAddOnsAreNeverTakenForInventedTitles() {
        let addOn = NuvioMeta(id: "addon:4002", name: "4002", type: "series")
        XCTAssertFalse(ContinueWatchingProviderTitles.isUnlisted(addOn.id))
        XCTAssertFalse(ContinueWatchingProviderTitles.isInvented(id: addOn.id, name: addOn.name))
        XCTAssertFalse(ContinueWatchingProviderTitles.needsRepair(addOn))
    }

    func testAChangedTitleOrPictureIsAnnouncedOnce() {
        let id = "addon:5001"
        ContinueWatchingStore.replaceAll([row(id, title: "Old Name")])
        let notices = NoticeCounter()
        ContinueWatchingStore.replaceAll([row(id, title: "New Name")])
        XCTAssertEqual(notices.value, 1)
        ContinueWatchingStore.replaceAll([row(id, title: "New Name", poster: "https://images.example/new.jpg")])
        XCTAssertEqual(notices.value, 2)
        ContinueWatchingStore.replaceAll([row(id, title: "New Name", poster: "https://images.example/new.jpg")])
        XCTAssertEqual(notices.value, 2)
    }

    // MARK: - Helpers

    private func seriesID(_ number: String) -> String {
        IPTVVODItem.makeContentID(sourceID: source.id, kind: .series, providerID: number)
    }

    private func title(_ id: String) -> String? {
        ContinueWatchingStore.item(for: id)?.meta.name
    }

    private func row(_ id: String, title: String, poster: String? = nil) -> ContinueWatchingItem {
        ContinueWatchingItem(
            meta: NuvioMeta(id: id, name: title, posterUrl: poster, type: "series"),
            streamUrl: "",
            position: 600,
            duration: 1_800,
            lastWatchedAt: watchedAt,
            season: 1,
            episode: 2
        )
    }

    private func addProgress(_ id: String) {
        WatchProgressLedger.upsert(WatchProgressRecord(
            progressKey: WatchProgressLedger.progressKey(contentId: id, season: 1, episode: 2),
            contentId: id,
            contentType: "series",
            videoId: WatchProgressLedger.videoId(contentId: id, season: 1, episode: 2),
            season: 1,
            episode: 2,
            position: 600,
            duration: 1_800,
            lastWatchedAt: watchedAt
        ))
    }

    private func assertProgressUntouched(_ id: String, line: UInt = #line) {
        let item = ContinueWatchingStore.item(for: id)
        XCTAssertEqual(item?.position, 600, line: line)
        XCTAssertEqual(item?.duration, 1_800, line: line)
        XCTAssertEqual(item?.season, 1, line: line)
        XCTAssertEqual(item?.episode, 2, line: line)
        XCTAssertEqual(item?.lastWatchedAt, watchedAt, line: line)
    }

    /// The provider's series list as it stands in memory after loading, with one episode each.
    private func loadList(_ titles: [(number: String, name: String)]) {
        let items = titles.map { entry in
            IPTVVODItem(
                id: seriesID(entry.number),
                sourceID: source.id,
                sourceName: source.name,
                sourceKind: .xtream,
                kind: .series,
                providerID: entry.number,
                name: entry.name,
                normalizedTitle: entry.name.lowercased(),
                year: nil,
                tmdbID: nil,
                posterURL: URL(string: "https://images.example/\(entry.number).jpg"),
                backdropURL: nil,
                category: nil,
                rating: nil,
                plot: nil,
                containerExtension: nil,
                streamURL: nil,
                stalkerCommand: nil
            )
        }
        IPTVVODLibraryIndex.shared.store(items: items, kind: .series, for: source, profileID: profileId)
        for item in items {
            let episode = IPTVVODEpisode(
                id: "\(item.id):1:2",
                providerID: "9\(item.providerID)",
                season: 1,
                episode: 2,
                title: "The Crossing",
                plot: "The ferry is late.",
                posterURL: nil,
                duration: nil,
                streamURL: nil,
                stalkerCommand: nil,
                stalkerEpisodeNumber: nil
            )
            IPTVVODLibraryIndex.shared.storeSeriesDetails(
                IPTVVODSeriesDetails(
                    item: item,
                    plot: nil,
                    backdropURL: nil,
                    cast: [],
                    director: [],
                    genres: [],
                    seasons: [1],
                    episodesBySeason: [1: [episode]]
                ),
                profileID: profileId
            )
        }
    }
}
