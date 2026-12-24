import Foundation
@testable import NuvioTV

/// A settings profile of its own for a test that saves provider keys (TMDB, MDBList, debrid, Seekr).
///
/// `ProviderCredentialStore` keeps a key in the Keychain under the profile's name, a copy in memory, and marks for a
/// cleared key in the standard defaults. A plain `UserDefaults(suiteName:)` belongs to no profile, so its keys all go to
/// the shared name "default": the next test with such a suite reads the last one's key, or finds it marked as cleared.
/// Removing the suite takes none of that away. Call `remove()` in `tearDown`, which also runs after a failed test.
struct ProviderKeyTestProfile {
    let id: String
    let store: UserDefaults

    init(_ name: String) {
        id = "\(name)-\(UUID().uuidString)"
        store = ProfileSettings.store(for: id)
    }

    /// Saves a key the way Settings does. False means the host has no Keychain (an unsigned test host).
    func save(_ value: String, forKey key: String) -> Bool {
        ProviderCredentialStore.set(value, forKey: key, in: store, profileScope: id)
    }

    func remove() {
        Self.removeKeys(for: id)
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(id)")
    }

    /// Removes a profile's provider keys from the Keychain and from memory, with the marks of a cleared key. Use
    /// "default" after `ProfileSettings.eraseAll`, which marks every key of that shared name as cleared.
    static func removeKeys(for profileID: String) {
        let store = profileID == "default" ? UserDefaults.standard : ProfileSettings.store(for: profileID)
        for key in ProviderCredentialStore.keys {
            _ = ProviderCredentialStore.set(
                nil,
                forKey: key,
                in: store,
                profileScope: profileID,
                keychain: SystemProviderCredentialKeychain.shared,
                notifyChange: false
            )
            let account = "\(profileID):\(key)"
            UserDefaults.standard.removeObject(forKey: "nuvio.tv.security.providerCredentialDeletionPending.\(account)")
            UserDefaults.standard.removeObject(forKey: "nuvio.tv.security.providerCredentialExplicitlyCleared.\(account)")
        }
    }

    /// Removes what `TraktAuthStore.saveToken` and `TraktConfig` keep in the Keychain for these profiles. A primary
    /// profile's login is also saved for "default" and "1", so name those too after a test that uses one.
    static func removeTraktLogins(for profileIDs: [String]) {
        let storage = TraktKeychainStorage.shared
        for profileID in profileIDs {
            storage.removeSession(for: profileID)
            storage.setClientID(nil, for: profileID)
            storage.setClientSecret(nil, for: profileID)
            storage.setRedirectURI(nil, for: profileID)
        }
    }
}
