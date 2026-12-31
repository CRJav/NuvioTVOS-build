import Foundation
import Security

/// The saved Dispatcharr Admin login for server recording (2.4 T6): Android `LiveTvDvrSavedLogin` +
/// `LiveTvDvrLoginStore` (`A/livetv/data/dvr/LiveTvDvrLoginStore.kt` at f017f4c63). Device-wide, not per profile,
/// never synced. Settings writes it only after `LiveTVGlassDvrClient.verifyAdminLogin` succeeded, so "a login is
/// saved" is the single switch for every recording control (with the profile's Live TV switch).
/// `serverUrl` is `scheme://host:port` (`LiveTVGlassDvr.normalizeServerUrl`); `autoDeleteRule` is the stored form
/// of `LiveTVGlassDvrAutoDeleteRule`, nil = keep forever. Its descriptions and mirror show the server only.
struct LiveTVGlassDvrLogin: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var serverUrl: String
    var username: String
    var password: String
    var verifiedAtEpochMs: Int64
    var autoDeleteRule: String? = nil

    /// The auto-delete rule; missing or unreadable is keep forever.
    var rule: LiveTVGlassDvrAutoDeleteRule { .decode(autoDeleteRule) }

    var description: String { "LiveTVGlassDvrLogin(server=\(LiveTVGlassDvr.displayHostPort(serverUrl)))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["server": LiveTVGlassDvr.displayHostPort(serverUrl)]) }
}

enum LiveTVGlassDvrLoginStoreError: Error, Equatable {
    /// The profile's Live TV switch is off: nothing was written.
    case switchOff
    /// The server address is not an http(s) address.
    case invalidServerUrl
    case encoding
    case keychain(OSStatus)
}

protocol LiveTVGlassDvrLoginStorage {
    func read() throws -> Data?
    func write(_ data: Data) throws
    func remove() throws
}

/// Its own Keychain item (never the IPTV sources item): one fixed account, readable after first unlock, this device
/// only; add, then update on a duplicate (the `IPTVKeychainStorage` pattern, `Core/IPTV/IPTVSourceStore.swift:365-411`).
struct LiveTVGlassDvrKeychainStorage: LiveTVGlassDvrLoginStorage {
    static let service = "com.nuvio.tv.livetv.dvr.login"
    static let account = "device"

    func read() throws -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw LiveTVGlassDvrLoginStoreError.keychain(status) }
        guard let data = result as? Data else { throw LiveTVGlassDvrLoginStoreError.keychain(errSecDecode) }
        return data
    }

    func write(_ data: Data) throws {
        let query = baseQuery()
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = data
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw LiveTVGlassDvrLoginStoreError.keychain(status) }
    }

    func remove() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LiveTVGlassDvrLoginStoreError.keychain(status) }
    }

    private func baseQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account]
    }
}

/// Android `LiveTvDvrLoginStore`. Writes need the profile's Live TV switch on (switch off: no write).
enum LiveTVGlassDvrLoginStore {
    /// The saved login, or nil when none is saved or it can't be read. Never log the password.
    static func load(storage: LiveTVGlassDvrLoginStorage = LiveTVGlassDvrKeychainStorage()) -> LiveTVGlassDvrLogin? {
        guard let data = try? storage.read() else { return nil }
        return try? JSONDecoder().decode(LiveTVGlassDvrLogin.self, from: data)
    }

    /// Android `save` (`:77-89`): stores `login` with its server normalised. The stored auto-delete rule is kept only
    /// when the server is the same; a different server resets it to keep forever. `login.autoDeleteRule` is ignored.
    /// 2.5 T6: `servers` remembers the server, also after `clear`.
    static func save(
        _ login: LiveTVGlassDvrLogin,
        profileID: String?,
        storage: LiveTVGlassDvrLoginStorage = LiveTVGlassDvrKeychainStorage(),
        servers: IPTVFilmServerStore = .init()
    ) throws {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { throw LiveTVGlassDvrLoginStoreError.switchOff }
        guard let server = LiveTVGlassDvr.normalizeServerUrl(login.serverUrl) else { throw LiveTVGlassDvrLoginStoreError.invalidServerUrl }
        let existing = load(storage: storage)
        var stored = login
        stored.serverUrl = server
        stored.autoDeleteRule = existing?.serverUrl == server ? existing?.autoDeleteRule : nil
        try write(stored, storage: storage)
        servers.rememberRecordingServer(server) // 2.5 T6
    }

    /// Android `setAutoDeleteRule` (`:105-107`); nothing happens without a saved login.
    static func setAutoDeleteRule(
        _ rule: LiveTVGlassDvrAutoDeleteRule,
        profileID: String?,
        storage: LiveTVGlassDvrLoginStorage = LiveTVGlassDvrKeychainStorage()
    ) throws {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { throw LiveTVGlassDvrLoginStoreError.switchOff }
        guard var login = load(storage: storage) else { return }
        login.autoDeleteRule = rule.encoded
        try write(login, storage: storage)
    }

    /// Android `clear` (`:109-118`): removes the login and its auto-delete rule.
    static func clear(profileID: String?, storage: LiveTVGlassDvrLoginStorage = LiveTVGlassDvrKeychainStorage()) throws {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { throw LiveTVGlassDvrLoginStoreError.switchOff }
        try storage.remove()
    }

    private static func write(_ login: LiveTVGlassDvrLogin, storage: LiveTVGlassDvrLoginStorage) throws {
        guard let data = try? JSONEncoder().encode(login) else { throw LiveTVGlassDvrLoginStoreError.encoding }
        try storage.write(data)
    }
}

/// Android `LiveTvDvrExtendedRecordingStore` (`A/livetv/data/dvr/LiveTvDvrExtendedRecordingStore.kt`): the recording
/// ids "+1 h" was pressed on, so it is offered once only, across an app restart. Device-local
/// (`UserDefaults.standard`), insertion order kept, pruned past 2 days and capped at 200 (oldest first).
enum LiveTVGlassDvrExtendedRecordings {
    static let storageKey = "nuvio.tv.livetv.glass.dvrExtendedRecordings.v1"
    static let maxEntries = 200
    static let pruneAfterMs: Int64 = 2 * 24 * 60 * 60 * 1000

    struct Entry: Codable, Equatable, Sendable {
        let id: Int64
        let extendedAtEpochMs: Int64
    }

    /// Every id extended and not yet pruned as of `nowEpochMs`; empty when nothing is stored or it is unreadable.
    static func extendedIds(nowEpochMs: Int64, defaults: UserDefaults = .standard) -> Set<Int64> {
        Set(pruned(read(defaults), nowEpochMs: nowEpochMs).map(\.id))
    }

    /// Records `recordingId` as extended at `nowEpochMs` (the only writer). Switch off: no write.
    static func recordExtended(_ recordingId: Int64, nowEpochMs: Int64, profileID: String?, defaults: UserDefaults = .standard) {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return }
        let entries = inserting(recordingId, nowEpochMs: nowEpochMs, into: read(defaults))
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: storageKey)
    }

    /// Android `recordExtended`'s edit: prune by age, move `recordingId` to the end, then drop the oldest past the cap.
    static func inserting(_ recordingId: Int64, nowEpochMs: Int64, into entries: [Entry]) -> [Entry] {
        var current = pruned(entries, nowEpochMs: nowEpochMs)
        current.removeAll { $0.id == recordingId }
        current.append(Entry(id: recordingId, extendedAtEpochMs: nowEpochMs))
        if current.count > maxEntries { current.removeFirst(current.count - maxEntries) }
        return current
    }

    /// Android `prune`: drops entries older than `pruneAfterMs`.
    static func pruned(_ entries: [Entry], nowEpochMs: Int64) -> [Entry] {
        let cutoff = nowEpochMs - pruneAfterMs
        return entries.filter { $0.extendedAtEpochMs >= cutoff }
    }

    private static func read(_ defaults: UserDefaults) -> [Entry] {
        guard let data = defaults.data(forKey: storageKey),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }
}

/// Android `observeRecordableProviderIds` + `isRecordable` (`A/livetv/data/dvr/LiveTvDvrRepository.kt:157-170,
/// 507-525`): which sources' channels can be recorded.
enum LiveTVGlassDvrGate {
    /// Empty unless the profile's Live TV switch is on and a login is saved. Xtream: its server is the login's server.
    /// M3U: its playlist URL is the login's server, else `sampleStreamURL` (one channel's stream URL, asked only
    /// then) is shaped `/proxy/ts/stream/<uuid>`. Stalker and add-on sources are never recordable. Same server =
    /// equal scheme and `serverHostPort`. Every source passed is judged; the caller picks which to pass.
    static func recordableProviderIDs(
        profileID: String?,
        sources: [IPTVSource],
        login: LiveTVGlassDvrLogin?,
        sampleStreamURL: (IPTVSource) -> String?
    ) -> Set<UUID> {
        guard LiveTVGlassSwitch.isOn(profileID: profileID), let login,
              let loginServer = LiveTVGlassDvr.normalizeServerUrl(login.serverUrl) else { return [] }
        var ids = Set<UUID>()
        for source in sources where isRecordable(source, loginServerUrl: loginServer, sampleStreamURL: sampleStreamURL) {
            ids.insert(source.id)
        }
        return ids
    }

    static func isRecordable(_ source: IPTVSource, loginServerUrl: String, sampleStreamURL: (IPTVSource) -> String?) -> Bool {
        switch source.kind {
        case .xtream:
            return LiveTVGlassDvr.isSameServer(source.playlistURL, loginServerUrl)
        case .m3u:
            if LiveTVGlassDvr.isSameServer(source.playlistURL, loginServerUrl) { return true }
            return LiveTVGlassDvr.isM3uProviderRecordable(
                loginServerUrl: loginServerUrl, playlistUrl: source.playlistURL, sampleStreamUrl: sampleStreamURL(source)
            )
        case .stalker, .addon:
            return false
        }
    }
}
