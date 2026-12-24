import XCTest
@testable import NuvioTV

/// 2.4 T90: the measurement of the account's profile row ids. All ids and accounts here are made up. Assertions that
/// look for an id or a hash give no values, so a failure prints none either.
final class ProfileRowIdCheckTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "profile-row-id-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    /// A reply with three profiles; `id` is the JSON text of the id member of number 2, or nil for none.
    private func reply(idOfTwo id: String?) -> Data {
        let member = id.map { "\"id\":\($0)," } ?? ""
        return Data("""
        [{"id":"row-one","profile_index":1,"name":"One","uses_primary_addons":false},
         {\(member)"profile_index":2,"name":"Two","avatar_id":"a2","uses_primary_addons":true},
         {"id":"row-three","profile_index":3,"name":"Three"}]
        """.utf8)
    }

    @MainActor
    private func note(_ ids: [Int: String?], account: String = "account-a", at seconds: TimeInterval = 0) {
        ProfileRowIdCheck.note(
            ids.sorted { $0.key < $1.key }.map { ProfileRowIdReading(profileIndex: $0.key, rowId: $0.value) },
            account: account,
            in: defaults,
            now: Date(timeIntervalSince1970: seconds)
        )
    }

    private var lines: [String] { ProfileRowIdCheck.exportLines(from: defaults).map(\.message) }

    // MARK: The profile list does not depend on the id

    func testEveryKindOfIdKeepsEveryProfile() throws {
        let kinds: [String?] = ["\"row-two\"", nil, "null", "17", "1.5", "true", "\"\"", "{\"a\":1}", "[1,2]"]
        for (position, kind) in kinds.enumerated() {
            let profiles = try NuvioAPIClient.profiles(fromRows: reply(idOfTwo: kind))
            XCTAssertEqual(profiles.map(\.profileIndex), [1, 2, 3], "kind \(position)")
            XCTAssertEqual(profiles.map(\.name), ["One", "Two", "Three"], "kind \(position)")
            XCTAssertEqual(profiles[1].avatarId, "a2", "kind \(position)")
            XCTAssertTrue(profiles[1].usesPrimaryAddons, "kind \(position)")
        }
    }

    func testOnlyTextAndWholeNumbersCountAsAnId() {
        let expected: [(String?, Bool)] = [
            ("\"row-two\"", true), ("17", true), (nil, false), ("null", false), ("1.5", false),
            ("true", false), ("\"\"", false), ("{\"a\":1}", false), ("[1,2]", false)
        ]
        for (position, item) in expected.enumerated() {
            let readings = NuvioAPIClient.profileRowIds(fromRows: reply(idOfTwo: item.0))
            XCTAssertEqual(readings.map(\.profileIndex), [1, 2, 3], "kind \(position)")
            XCTAssertEqual(readings.map { $0.rowId != nil }, [true, item.1, true], "kind \(position)")
        }
    }

    func testAnUnreadableReplyGivesNoReadingAndTheListKeepsItsError() {
        XCTAssertTrue(NuvioAPIClient.profileRowIds(fromRows: Data("null".utf8)).isEmpty)
        XCTAssertThrowsError(try NuvioAPIClient.profiles(fromRows: Data("[{\"id\":\"row-one\"}]".utf8)))
    }

    // MARK: The lines

    @MainActor
    func testFirstThenSameThenChanged() {
        XCTAssertEqual(lines, [])
        note([1: "a", 2: nil])
        XCTAssertEqual(lines, ["profile 1 rowId=yes same=first changed=0", "profile 2 rowId=no same=first changed=0"])
        note([1: "a", 2: nil])
        XCTAssertEqual(lines, ["profile 1 rowId=yes same=yes changed=0", "profile 2 rowId=no same=yes changed=0"])
        note([1: "b", 2: nil])
        XCTAssertEqual(lines, ["profile 1 rowId=yes same=no changed=1", "profile 2 rowId=no same=yes changed=0"])
    }

    @MainActor
    func testALaterYesDoesNotHideANo() {
        note([1: "a"])
        note([1: "b"])
        note([1: "b"])
        note([1: "b"])
        XCTAssertEqual(lines, ["profile 1 rowId=yes same=yes changed=1"])
    }

    @MainActor
    func testAnIdThatGoesAwayAndComesBackCounts() {
        note([1: "a"])
        note([1: nil])
        XCTAssertEqual(lines, ["profile 1 rowId=no same=no changed=1"])
        note([1: "a"])
        XCTAssertEqual(lines, ["profile 1 rowId=yes same=no changed=2"])
    }

    /// The throwaway profile of the TV step: gone from one list, back with the same number and another id.
    @MainActor
    func testANumberMissingFromAListKeepsItsReading() {
        note([1: "a", 5: "old"], at: 100)
        note([1: "a"], at: 200)
        let exported = ProfileRowIdCheck.exportLines(from: defaults)
        XCTAssertEqual(exported.map(\.message), [
            "profile 1 rowId=yes same=yes changed=0", "profile 5 rowId=yes same=first changed=0"
        ])
        XCTAssertEqual(exported.map(\.timestamp.timeIntervalSince1970), [200, 100])
        note([1: "a", 5: "new"], at: 300)
        XCTAssertEqual(lines, ["profile 1 rowId=yes same=yes changed=0", "profile 5 rowId=yes same=no changed=1"])
    }

    @MainActor
    func testAnotherAccountIsComparedOnlyWithItself() {
        note([1: "a"])
        note([1: "b"])
        note([1: "z"], account: "account-b")
        XCTAssertEqual(lines, ["profile 1 rowId=yes same=first changed=0"])
        note([1: "b"])
        XCTAssertEqual(lines, ["profile 1 rowId=yes same=yes changed=1"])
    }

    @MainActor
    func testAnEmptyListChangesNothing() {
        note([1: "a"])
        note([:])
        XCTAssertEqual(lines, ["profile 1 rowId=yes same=first changed=0"])
    }

    // MARK: What leaves the device

    @MainActor
    func testTheExportedFileHoldsTheLinesAndNoIdHashOrAccount() throws {
        note([1: "row-secret-one", 2: "row-secret-two"], account: "account-secret")
        let report = PlaybackDiagnosticsSnapshotStore().makeExportReport(
            logStore: PlaybackDiagnosticLogStore(), profileRowIdDefaults: defaults
        )
        let file = String(decoding: try XCTUnwrap(report.encoded()), as: UTF8.self)
        XCTAssertTrue(file.contains("\"profileRowIds\":"))
        XCTAssertTrue(file.contains("profile 1 rowId=yes same=first changed=0"))
        XCTAssertTrue(file.contains("profile 2 rowId=yes same=first changed=0"))
        XCTAssertFalse(file.contains("secret"))

        // Every hash that is kept: none is in the file, and what is kept holds no id either.
        let kept = String(decoding: try XCTUnwrap(defaults.data(forKey: ProfileRowIdCheck.storageKey)), as: UTF8.self)
        XCTAssertFalse(kept.contains("secret"))
        let hashes = kept.split { !$0.isHexDigit }.filter { $0.count == 64 }
        XCTAssertGreaterThanOrEqual(hashes.count, 3)
        XCTAssertFalse(hashes.contains { file.contains($0) })
    }

    /// iCloud copies only the names in `SettingsKey.all`; the account's settings upload reads settings by name too.
    func testTheStoredReadingIsNoSyncedSetting() {
        XCTAssertFalse(SettingsKey.all.contains(ProfileRowIdCheck.storageKey))
    }
}
