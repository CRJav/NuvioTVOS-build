import XCTest
@testable import NuvioTV

/// An add-on added on "Set Up From Phone": the full list is stored and announced, so account sync sends it.
final class PhoneSetupAddonTests: XCTestCase {
    private final class Announcements: @unchecked Sendable {
        var lists: [[StreamAddonPreference]] = []
        var profileIDs: [String?] = []
    }

    private let firstURL = "https://first.example/manifest.json"
    private let newURL = "https://new.example/manifest.json"
    private let cinemetaURL = "https://v3-cinemeta.strem.io/manifest.json"
    private var profileID = ""
    private var observer: NSObjectProtocol?
    private var announcements = Announcements()

    override func setUp() {
        super.setUp()
        profileID = "phone-addon-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        store([StreamAddonPreference(url: firstURL, enabled: true)])
        let box = Announcements()
        announcements = box
        observer = NotificationCenter.default.addObserver(
            forName: NuvioSyncManager.addonOrderChangedNotification, object: nil, queue: nil
        ) { note in
            box.lists.append(note.object as? [StreamAddonPreference] ?? [])
            box.profileIDs.append(note.userInfo?[NuvioSyncManager.addonEditedProfileIdUserInfoKey] as? String)
        }
    }

    override func tearDown() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        let settings = ProfileSettings.store(for: profileID)
        ProfileSettings.clearActiveProfile()
        HomeCatalogPayloadStore.removeAll(in: settings, profileID: profileID)
        settings.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        super.tearDown()
    }

    private var settings: UserDefaults { ProfileSettings.store(for: profileID) }

    private var stored: [StreamAddonPreference] {
        CinemetaCatalogRepository.configuredStreamAddonPreferences(in: settings)
    }

    private func store(_ preferences: [StreamAddonPreference]) {
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(preferences, in: settings)
    }

    @MainActor
    private func add(_ url: String, isReadOnly: Bool = false) throws -> (status: Int, text: String?) {
        let body = try JSONSerialization.data(withJSONObject: ["url": url])
        let response = PhoneSetupSheet.addAddon(body: body, isReadOnly: isReadOnly).response
        let answer = try JSONSerialization.jsonObject(with: response.body) as? [String: String]
        return (response.status, answer?["message"] ?? answer?["error"])
    }

    @MainActor
    func testNewAddonIsStoredWithTheListAndAnnouncedForItsProfile() throws {
        let off = "https://off.example/manifest.json"
        store([StreamAddonPreference(url: firstURL, enabled: true), StreamAddonPreference(url: off, enabled: false)])

        let answer = try add(newURL)

        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(answer.text, "Added! Return to Apple TV.")
        let expected = [
            StreamAddonPreference(url: firstURL, enabled: true),
            StreamAddonPreference(url: off, enabled: false),
            StreamAddonPreference(url: newURL, enabled: true)
        ]
        XCTAssertEqual(stored, expected)
        XCTAssertEqual(announcements.lists, [expected])
        XCTAssertEqual(announcements.profileIDs, [profileID])
    }

    @MainActor
    func testAddonThatIsOffIsSwitchedOnAndKeepsItsPlaceAndName() throws {
        store([
            StreamAddonPreference(url: newURL, enabled: false, name: "Mine"),
            StreamAddonPreference(url: firstURL, enabled: true)
        ])

        XCTAssertEqual(try add("https://NEW.example/manifest.json").text, "Added! Return to Apple TV.")

        let expected = [
            StreamAddonPreference(url: newURL, enabled: true, name: "Mine"),
            StreamAddonPreference(url: firstURL, enabled: true)
        ]
        XCTAssertEqual(stored, expected)
        XCTAssertEqual(announcements.lists, [expected])
    }

    @MainActor
    func testAddonThatIsOnIsNotAddedTwice() throws {
        // Without the file name it is the same add-on.
        for url in [firstURL, "https://first.example", "https://FIRST.example/manifest.json"] {
            let answer = try add(url)
            XCTAssertEqual(answer.status, 200, url)
            XCTAssertEqual(answer.text, "Add-on is already installed.", url)
        }
        XCTAssertEqual(stored, [StreamAddonPreference(url: firstURL, enabled: true)])
        XCTAssertTrue(announcements.lists.isEmpty)
    }

    @MainActor
    func testCinemetaComesBackAfterItWasDeleted() throws {
        CinemetaCatalogRepository.setCinemetaDisabled(true, in: settings)
        settings.set(try JSONEncoder().encode(["cinemeta", "other"]), forKey: SettingsKey.deletedLocalAddons)

        XCTAssertEqual(try add(cinemetaURL).text, "Added! Return to Apple TV.")

        XCTAssertFalse(settings.bool(forKey: SettingsKey.cinemetaDisabled))
        let deleted = try XCTUnwrap(settings.data(forKey: SettingsKey.deletedLocalAddons))
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: deleted), ["other"])
        XCTAssertEqual(stored.last, StreamAddonPreference(url: cinemetaURL, enabled: true))
        XCTAssertEqual(announcements.lists.count, 1)
    }

    @MainActor
    func testCinemetaListedAsOnButMarkedDisabledIsSwitchedOn() throws {
        store([StreamAddonPreference(url: cinemetaURL, enabled: true)])
        CinemetaCatalogRepository.setCinemetaDisabled(true, in: settings)

        XCTAssertEqual(try add(cinemetaURL).text, "Added! Return to Apple TV.")

        XCTAssertFalse(settings.bool(forKey: SettingsKey.cinemetaDisabled))
        XCTAssertEqual(stored, [StreamAddonPreference(url: cinemetaURL, enabled: true)])
        XCTAssertEqual(announcements.lists.count, 1)
    }

    func testALinkLeavesCinemetasMarksAlone() {
        CinemetaCatalogRepository.setCinemetaDisabled(true, in: settings)
        XCTAssertTrue(CommunityAddonCatalog.install(manifestURL: cinemetaURL))
        XCTAssertTrue(settings.bool(forKey: SettingsKey.cinemetaDisabled))
    }

    @MainActor
    func testProfileWithTheFirstProfilesAddonsStoresAndSendsNothing() throws {
        let answer = try add(newURL, isReadOnly: true)

        XCTAssertEqual(answer.status, 400)
        XCTAssertEqual(answer.text, "This profile uses the first profile's add-ons. Add it in the first profile.")
        XCTAssertEqual(stored, [StreamAddonPreference(url: firstURL, enabled: true)])
        XCTAssertTrue(announcements.lists.isEmpty)
    }

    @MainActor
    func testBadAddressIsRefused() throws {
        for url in ["", "new.example", "stremio://new.example/manifest.json", "https://"] {
            let answer = try add(url)
            XCTAssertEqual(answer.status, 400, url)
            XCTAssertEqual(answer.text, "Enter a valid http(s) manifest URL.", url)
        }
        XCTAssertEqual(stored, [StreamAddonPreference(url: firstURL, enabled: true)])
        XCTAssertTrue(announcements.lists.isEmpty)
    }
}
