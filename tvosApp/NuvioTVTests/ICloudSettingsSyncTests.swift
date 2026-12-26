import XCTest
@testable import NuvioTV

@MainActor
final class ICloudSettingsSyncTests: XCTestCase {
    private var originalEnabled = false

    override func setUp() async throws {
        try await super.setUp()
        originalEnabled = UserDefaults.standard.bool(forKey: SettingsKey.iCloudSyncEnabled)
    }

    override func tearDown() async throws {
        let manager = ICloudSettingsSyncManager.shared
        manager.stopForTesting()
        UserDefaults.standard.set(originalEnabled, forKey: SettingsKey.iCloudSyncEnabled)
        try await super.tearDown()
    }

    /// The Settings switch is bound with @AppStorage, so the key is already true when
    /// `.onChange` sets `isEnabled`. Sync must still start without a relaunch.
    func testTurningOnAfterTheSwitchStoredTheKeyStartsSync() {
        let manager = ICloudSettingsSyncManager.shared
        manager.isEnabled = false
        manager.stopForTesting()
        XCTAssertFalse(manager.isStarted)

        UserDefaults.standard.set(true, forKey: SettingsKey.iCloudSyncEnabled)
        manager.isEnabled = true

        XCTAssertTrue(manager.isStarted)
    }

    func testTurningOffDoesNotStartSync() {
        let manager = ICloudSettingsSyncManager.shared
        manager.isEnabled = false
        manager.stopForTesting()

        manager.isEnabled = false

        XCTAssertFalse(manager.isStarted)
    }

    func testPayloadMatchingICloudIsNotPushed() {
        let key = "nuvio.icloud.profile.settings.1"
        let payload: [String: Any] = ["theme": "Ocean", "rows": NSNumber(value: 4)]

        let changed = ICloudSettingsSyncManager.payloadsToPush(
            local: [key: payload],
            cloud: [key: payload as NSDictionary, "nuvio.icloud.lastModified": 1_700_000_000.0]
        )

        XCTAssertTrue(changed.isEmpty)
    }

    func testChangedValueIsPushed() {
        let key = "nuvio.icloud.global.settings"
        let changed = ICloudSettingsSyncManager.payloadsToPush(
            local: [key: ["theme": "Ocean"]],
            cloud: [key: ["theme": "Crimson"] as NSDictionary]
        )

        XCTAssertEqual(Set(changed.keys), [key])
        XCTAssertEqual(changed[key]?["theme"] as? String, "Ocean")
    }

    func testPayloadMissingFromICloudIsPushed() {
        let key = "nuvio.icloud.profile.settings.2"
        let changed = ICloudSettingsSyncManager.payloadsToPush(
            local: [key: ["theme": "Ocean"]],
            cloud: [:]
        )

        XCTAssertEqual(Set(changed.keys), [key])
    }

    func testEmptyPayloadIsNotPushed() {
        let changed = ICloudSettingsSyncManager.payloadsToPush(
            local: ["nuvio.icloud.profile.settings.3": [:]],
            cloud: [:]
        )

        XCTAssertTrue(changed.isEmpty)
    }

    func testSecretOnlyCloudPayloadIsClearedWithoutLocalSettings() {
        let key = "nuvio.icloud.profile.settings.credential-only"
        let changed = ICloudSettingsSyncManager.payloadsToPush(
            local: [key: [:]],
            cloud: [key: [
                SettingsKey.tmdbApiKey: ["api_key": "nested-key"]
            ] as NSDictionary]
        )

        XCTAssertEqual(Set(changed.keys), [key])
        XCTAssertTrue(changed[key]?.isEmpty == true)
    }

    func testSecretFieldsAreRemovedWhileCloudSettingsArePreserved() {
        let key = "nuvio.icloud.profile.settings.9"
        let changed = ICloudSettingsSyncManager.payloadsToPush(
            local: [key: [SettingsKey.theme: "Ocean"]],
            cloud: [key: [
                SettingsKey.theme: "Crimson",
                SettingsKey.language: "fr",
                SettingsKey.mdbListApiKey: ["api_key": "old-mdblist-key"]
            ] as NSDictionary]
        )

        let payload = try! XCTUnwrap(changed[key])
        XCTAssertEqual(payload[SettingsKey.theme] as? String, "Ocean")
        XCTAssertEqual(payload[SettingsKey.language] as? String, "fr")
        XCTAssertNil(payload[SettingsKey.mdbListApiKey])
    }

    func testImportSkipsLegacyProviderCredentials() {
        let suiteName = "ICloudSettingsCredentialTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let didChange = ICloudSettingsSyncManager.shared.applySettingsPayload(
            [SettingsKey.tmdbApiKey: "cloud-key", SettingsKey.theme: "Ocean"],
            to: defaults
        )
        let extracted = ICloudSettingsSyncManager.shared.extractSettingsPayload(from: defaults)

        XCTAssertTrue(didChange)
        XCTAssertNil(defaults.object(forKey: SettingsKey.tmdbApiKey))
        XCTAssertEqual(defaults.string(forKey: SettingsKey.theme), "Ocean")
        XCTAssertNil(extracted[SettingsKey.tmdbApiKey])
    }

    /// iCloud returns a stored Bool as an NSNumber; it must compare equal to the local value.
    func testBoolStoredInICloudMatchesLocalBool() {
        let key = "nuvio.icloud.profile.settings.4"
        let changed = ICloudSettingsSyncManager.payloadsToPush(
            local: [key: ["amoled": true]],
            cloud: [key: ["amoled": NSNumber(value: 1)] as NSDictionary]
        )

        XCTAssertTrue(changed.isEmpty)
    }

    /// Replaces the release's round trip test: the Home row order stays on this Apple TV.
    func testHomeCatalogOrderIsNotSentToICloud() throws {
        let (profileID, defaults) = makeProfile()
        defer { removeProfile(profileID, defaults) }
        let order = try JSONEncoder().encode(["example.addon_series_two", "example.addon_movie_one"])
        XCTAssertTrue(writeOrder(order, defaults, profileID))
        XCTAssertNotNil(defaults.data(forKey: HomeCatalogPayloadStore.durableBackupKey))
        defaults.set("Ocean", forKey: SettingsKey.theme)

        for enabled in [false, true] {
            UserDefaults.standard.set(enabled, forKey: SettingsKey.iCloudSyncEnabled)
            let payload = ICloudSettingsSyncManager.shared.extractSettingsPayload(from: defaults, profileID: profileID)

            XCTAssertNil(payload[SettingsKey.homeCatalogOrder])
            XCTAssertNil(payload[HomeCatalogPayloadStore.durableBackupKey])
            XCTAssertEqual(payload[SettingsKey.theme] as? String, "Ocean")
        }
        XCTAssertEqual(storedOrder(defaults, profileID), order)
    }

    func testICloudNeverReplacesTheStoredHomeCatalogOrder() throws {
        let (profileID, defaults) = makeProfile()
        defer { removeProfile(profileID, defaults) }
        let local = try JSONEncoder().encode(["example.addon_series_two", "example.addon_movie_one"])
        let remote = try JSONEncoder().encode(["example.addon_movie_one", "example.addon_series_two"])
        XCTAssertTrue(writeOrder(local, defaults, profileID))

        // Every start applies what iCloud holds again, so later passes must not take it either.
        for (enabled, theme) in [(false, "Ocean"), (true, "Crimson"), (true, "Ocean")] {
            UserDefaults.standard.set(enabled, forKey: SettingsKey.iCloudSyncEnabled)
            XCTAssertTrue(ICloudSettingsSyncManager.shared.applySettingsPayload(
                [SettingsKey.homeCatalogOrder: remote, SettingsKey.theme: theme],
                to: defaults,
                profileID: profileID
            ))
            XCTAssertEqual(defaults.string(forKey: SettingsKey.theme), theme)

            // Read back from storage, as after a new start.
            HomeCatalogPayloadStore.resetInMemoryCacheForTesting()
            XCTAssertEqual(storedOrder(defaults, profileID), local)
        }
    }

    func testICloudHomeCatalogOrderIsNotTakenWhenNoneIsStored() throws {
        let (profileID, defaults) = makeProfile()
        defer { removeProfile(profileID, defaults) }
        let remote = try JSONEncoder().encode(["example.addon_movie_one", "example.addon_series_two"])

        XCTAssertFalse(ICloudSettingsSyncManager.shared.applySettingsPayload(
            [SettingsKey.homeCatalogOrder: remote],
            to: defaults,
            profileID: profileID
        ))

        XCTAssertNil(storedOrder(defaults, profileID))
        XCTAssertNil(defaults.object(forKey: SettingsKey.homeCatalogOrder))
        XCTAssertNil(defaults.data(forKey: HomeCatalogPayloadStore.durableBackupKey))
    }

    private func makeProfile() -> (String, UserDefaults) {
        let profileID = "icloud-order-\(UUID().uuidString)"
        return (profileID, ProfileSettings.store(for: profileID))
    }

    private func removeProfile(_ profileID: String, _ defaults: UserDefaults) {
        HomeCatalogPayloadStore.removeAll(in: defaults, profileID: profileID)
        defaults.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
    }

    private func writeOrder(_ order: Data, _ defaults: UserDefaults, _ profileID: String) -> Bool {
        HomeCatalogPayloadStore.write(order, forKey: SettingsKey.homeCatalogOrder, in: defaults, profileID: profileID)
    }

    private func storedOrder(_ defaults: UserDefaults, _ profileID: String) -> Data? {
        HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogOrder, in: defaults, profileID: profileID)
    }
}
