import XCTest
@testable import NuvioTV

/// An existing profile keeps its provider keys (TMDB, MDBList, debrid, Seekr) whatever happens to the profile list.
///
/// A profile missing from a list is no proof that it was deleted: a sync drops rows it can't read, and an unreadable
/// profile file at launch puts the guest in place of everyone. Its keys must still be there when it is listed again.
final class ProfileProviderKeyTests: XCTestCase {
    private static let storedProfilesKey = "nuvio.profiles"
    private static let activeProfileKey = "nuvio.active_profile_id"

    private var existing: ProviderKeyTestProfile!
    private var other: ProviderKeyTestProfile!
    private var directory: URL!
    private var previousProfiles: Data?
    private var previousActive: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        previousProfiles = UserDefaults.standard.data(forKey: Self.storedProfilesKey)
        previousActive = UserDefaults.standard.string(forKey: Self.activeProfileKey)
        existing = ProviderKeyTestProfile("provider-keys-existing")
        other = ProviderKeyTestProfile("provider-keys-other")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("provider-keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Written before the manager starts, so no stored profiles are migrated.
        try JSONEncoder().encode(bothProfiles.map(StoredProfile.init(from:))).write(to: profilesFile)
        for key in ProviderCredentialStore.keys {
            XCTAssertTrue(existing.save("existing-\(key)", forKey: key), "this test needs a signed host with a Keychain")
        }
    }

    override func tearDown() {
        existing.remove()
        other.remove()
        try? FileManager.default.removeItem(at: directory)
        UserDefaults.standard.set(previousProfiles, forKey: Self.storedProfilesKey)
        UserDefaults.standard.set(previousActive, forKey: Self.activeProfileKey)
        super.tearDown()
    }

    private var profilesFile: URL { directory.appendingPathComponent("nuvio-profiles.json") }
    private var existingProfile: Profile { Profile(id: existing.id, name: "A") }
    private var bothProfiles: [Profile] { [existingProfile, Profile(id: other.id, name: "B")] }

    private func assertExistingProfileKeepsEveryKey(file: StaticString = #filePath, line: UInt = #line) {
        for key in ProviderCredentialStore.keys {
            let value = ProviderCredentialStore.string(forKey: key, in: existing.store, profileScope: existing.id)
            XCTAssertTrue(value == "existing-\(key)", "lost: \(key)", file: file, line: line)
        }
    }

    func testAnExistingProfileKeepsItsKeysWhenAnotherIsDeletedAndTheSameListIsAppliedAgain() throws {
        let manager = try ProfileManager(baseDir: directory.path)

        try manager.replaceProfiles([existingProfile])
        assertExistingProfileKeepsEveryKey()
        try manager.replaceProfiles([existingProfile])
        assertExistingProfileKeepsEveryKey()
    }

    func testAnExistingProfileKeepsItsKeysWhenAListWasShortByMistake() throws {
        let manager = try ProfileManager(baseDir: directory.path)

        try manager.replaceProfiles([Profile(id: other.id, name: "B")])
        try manager.replaceProfiles(bothProfiles)

        assertExistingProfileKeepsEveryKey()
    }

    func testAnExistingProfileKeepsItsKeysWhenTheProfileFileIsUnreadableAtLaunch() throws {
        let manager = try ProfileManager(baseDir: directory.path)
        try manager.replaceProfiles(bothProfiles)
        try Data("unreadable".utf8).write(to: profilesFile)

        // What `ProfileViewModel.loadProfiles` does when it reads no profiles, with an id of its own for the guest.
        XCTAssertTrue(try manager.getProfiles().isEmpty)
        try manager.replaceProfiles([Profile(id: "guest-\(UUID().uuidString)", name: "Guest", isAdmin: true)])
        // The next sync lists the account's profiles again.
        try manager.replaceProfiles(bothProfiles)

        assertExistingProfileKeepsEveryKey()
    }
}
