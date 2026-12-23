import Foundation

/// The "Nuvio Home Live TV" switch (generation 2): one gate for every new Live TV behaviour.
/// Per profile and synced (`SettingsKey.nuvioHomeLiveTV`, not device-local); off when nothing is stored.
/// Every site reads it through this helper, never through the key; sites are listed in `docs/live-tv-switch.md`.
/// With the switch off, every Live TV path is today's, and Live TV stores are never rewritten.
enum LiveTVGlassSwitch {
    /// The stored key, for `@AppStorage` observers and the Settings row only.
    static let storageKey = SettingsKey.nuvioHomeLiveTV
    static let defaultValue = false

    /// The switch as stored in a profile's settings suite; `defaultValue` when nothing is stored.
    static func isOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: storageKey) as? Bool ?? defaultValue
    }

    /// The switch for a profile (`ProfileSettings.store(for:)`; `.standard` for a nil or empty id).
    static func isOn(profileID: String?) -> Bool {
        isOn(in: ProfileSettings.store(for: profileID))
    }
}
