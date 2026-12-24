import XCTest
@testable import NuvioTV

/// Device check 5, old fault 3 (2.4 T79): a Home folder that fails for a missing TMDB key says so and names the place
/// in Settings; any other failure, and Streaming Home off, keep the words they had.
@MainActor
final class CollectionFolderFailureWordsTests: XCTestCase {
    private typealias Words = CollectionFolderFailureWords
    private let keyMissing = CollectionFolderFailureLog.errorKind(CollectionSourceError.missingTmdbAPIKey)
    private let tmdb = NuvioCollectionSource(provider: "tmdb", tmdbSourceType: "DISCOVER", title: "List")
    private let trakt = NuvioCollectionSource(provider: "trakt", title: "Trakt list")
    private let addon = NuvioCollectionSource(
        provider: "addon", addonId: "test-addon", type: "movie", catalogId: "top", title: "Top"
    )

    func testReasonCountsOnlyTmdbSourcesWithNoKey() {
        XCTAssertEqual(Words.reason(sources: [tmdb, tmdb], errorKinds: [0: keyMissing, 1: keyMissing]), .tmdbKeyMissing)
        // The other catalog loaded (and was empty): every failure is still the key.
        XCTAssertEqual(Words.reason(sources: [tmdb, addon], errorKinds: [0: keyMissing]), .tmdbKeyMissing)
        XCTAssertEqual(Words.reason(sources: [tmdb, addon], errorKinds: [0: keyMissing, 1: "httpCode=500"]), .mixed)
        XCTAssertEqual(Words.reason(sources: [tmdb, addon], errorKinds: [0: "httpCode=401", 1: "unreadable"]), .other)
        XCTAssertEqual(Words.reason(sources: [tmdb], errorKinds: [:]), .other)
    }

    /// A missing Trakt Client ID has the same word in the log and must not ask for a TMDB key.
    func testMissingTraktClientIDIsNotATmdbKey() {
        let kind = CollectionFolderFailureLog.errorKind(CollectionSourceError.missingTraktClientID)
        XCTAssertEqual(kind, keyMissing)
        XCTAssertEqual(Words.reason(sources: [trakt], errorKinds: [0: kind]), .other)
    }

    func testScreenWords() {
        let missing = Words.screen(reason: .tmdbKeyMissing, streamingHomeActive: true, otherWords: "Other.")
        XCTAssertEqual(missing.title, Words.title)
        XCTAssertEqual(missing.message, Words.place)

        let mixed = Words.screen(reason: .mixed, streamingHomeActive: true, otherWords: "Other.")
        XCTAssertNil(mixed.title)
        XCTAssertEqual(mixed.message, "Other. \(Words.mixedNote)")

        let other = Words.screen(reason: .other, streamingHomeActive: true, otherWords: "Other.")
        XCTAssertNil(other.title)
        XCTAssertEqual(other.message, "Other.")
    }

    func testSwitchOffKeepsTheOldWords() {
        for reason in [Words.Reason.tmdbKeyMissing, .mixed, .other] {
            let words = Words.screen(reason: reason, streamingHomeActive: false, otherWords: "Other.")
            XCTAssertNil(words.title)
            XCTAssertEqual(words.message, "Other.")
        }
        XCTAssertEqual(grid(messages: [0: "Key.", 1: "Server."], active: false), "Key.")
    }

    func testGridMessage() {
        XCTAssertEqual(grid(messages: [0: "Key.", 1: "Server."], active: true), "Server. \(Words.mixedNote)")
        XCTAssertEqual(
            Words.gridMessage(
                sources: [tmdb], messages: [0: "Key."], errorKinds: [0: keyMissing], streamingHomeActive: true
            ),
            Words.line
        )
        XCTAssertNil(Words.gridMessage(sources: [tmdb], messages: [:], errorKinds: [:], streamingHomeActive: true))
    }

    func testFolderLoadWithNoKeyNamesTheKeyOnlyWithStreamingHomeOn() async {
        let previousProfileID = CollectionsStore.activeProfileId
        defer { CollectionsStore.setActiveProfile(previousProfileID) }

        let on = await loadFolder(streamingHome: true)
        XCTAssertEqual(on.message, Words.place)
        XCTAssertEqual(on.title, Words.title)
        XCTAssertEqual(on.failures.map(\.needsTmdbKey), [true, true])

        let off = await loadFolder(streamingHome: false)
        XCTAssertEqual(
            off.message,
            L10n.string("account_error_generic_retry", fallback: "Something went wrong. Please try again.")
        )
        XCTAssertNil(off.title)
        XCTAssertEqual(off.failures.map(\.needsTmdbKey), [false, false])
    }

    private func grid(messages: [Int: String], active: Bool) -> String? {
        Words.gridMessage(
            sources: [tmdb, addon], messages: messages, errorKinds: [0: keyMissing, 1: "httpCode=500"],
            streamingHomeActive: active
        )
    }

    /// Both sources stop at the missing key, before any request.
    private func loadFolder(
        streamingHome: Bool
    ) async -> (message: String?, title: String?, failures: [CollectionHomeFailure]) {
        let profileID = "test-profile-\(UUID().uuidString)"
        CollectionsStore.setActiveProfile(profileID)
        let settings = ProfileSettings.store(for: profileID)
        settings.set(streamingHome, forKey: SettingsKey.streamingHome)
        settings.set("Modern", forKey: SettingsKey.homeLayout)
        defer {
            settings.removeObject(forKey: SettingsKey.streamingHome)
            settings.removeObject(forKey: SettingsKey.homeLayout)
        }
        let folder = try! JSONDecoder().decode(
            NuvioCollectionFolder.self, from: Data(#"{"id": "fold1", "title": "Folder 1"}"#.utf8)
        )
        let destination = CollectionHomeDestination(
            id: CollectionHomeID(profileID: profileID, collectionID: "col1", folderID: "fold1"),
            collectionTitle: "Test Collection",
            folder: TVCollectionFolderItem(
                collectionId: "col1", folder: folder, sources: [tmdb, tmdb],
                viewMode: .followLayout, showAllTab: false
            )
        )
        let model = CollectionHomeModel(destination: destination, repository: CinemetaCatalogRepository())
        let message = await model.load(
            identity: TVHomeContentIdentity(
                profileId: profileID, catalogRevision: 1, collectionScope: destination.id.key
            ),
            force: true
        )
        return (message, model.loadFailureTitle, model.failures)
    }
}
