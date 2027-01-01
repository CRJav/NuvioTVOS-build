import XCTest
@testable import NuvioTV

/// 2.6 T15: the settings backup for the phone holds nothing of Live TV and Sports, the home city least of all.
final class SettingsBackupSportsTests: XCTestCase {
    func testTheBackupHoldsNoLiveTVOrSportsKey() throws {
        let suite = "SettingsBackupSportsTests.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        store.set("Rivertown", forKey: LiveTVGlassStores.sportsHomeCityKey)
        store.set(true, forKey: LiveTVGlassStores.sportsShowScoreSpoilersKey)
        let backup = LocalSettingsBackup.export(from: store)
        XCTAssertFalse(backup.values.keys.contains { $0.hasPrefix("nuvio.tv.livetv.glass.") })
        XCTAssertFalse(backup.values.values.contains(.string("Rivertown")))
    }
}
