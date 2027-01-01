import Foundation
import CryptoKit
import UIKit

/// Device-local stores of the glass Live TV screen (phase 2.2): My Groups, locked folders, the PIN,
/// programme reminders, last refresh times, guide-source overrides, the ten Live TV options (2.2.1), favourite
/// added-at times and stream quality samples.
/// Every key is `nuvio.tv.livetv.glass.<name>.v1`, written only to the profile's own suite
/// (`ProfileSettings.store(for:)`, never `.standard`, never Keychain) and only for a non-empty profile id.
/// An empty value removes its key; an unreadable value reads as empty. The stores take no switch input:
/// only switch-on callers write them (`LiveTVGlassModel`, Settings > Live TV and `LiveTVGlassProviders`);
/// `IPTVSourceStore.removeProfile` removes them.
/// Channel identity = `IPTVFavoritesStore.key(sourceID:channelID:)`; folder identity = (sourceID, group).
enum LiveTVGlassStores {
    static let groupsKey = "nuvio.tv.livetv.glass.groups.v1"
    static let lockedFoldersKey = "nuvio.tv.livetv.glass.lockedFolders.v1"
    static let pinHashKey = "nuvio.tv.livetv.glass.pinHash.v1"
    static let pinSaltKey = "nuvio.tv.livetv.glass.pinSalt.v1"
    static let remindersKey = "nuvio.tv.livetv.glass.reminders.v1"
    static let refreshTimesKey = "nuvio.tv.livetv.glass.refreshTimes.v1"
    static let guideOverridesKey = "nuvio.tv.livetv.glass.guideOverrides.v1"
    static let remindersChangeChannelKey = "nuvio.tv.livetv.glass.remindersChangeChannel.v1"
    static let catchupOffsetMinutesKey = "nuvio.tv.livetv.glass.catchupOffsetMinutes.v1"
    /// Stream quality samples (2.2 T7, `LiveTVGlassProbe.swift`).
    static let streamQualityKey = "nuvio.tv.livetv.glass.streamQuality.v1"
    // Live TV options (2.2.1; Android LiveTvDisplaySettingsDataStore.kt:72-88).
    static let guideThemeKey = "nuvio.tv.livetv.glass.guideTheme.v1"
    static let showCountryPrefixKey = "nuvio.tv.livetv.glass.showCountryPrefix.v1"
    static let showFpsCounterKey = "nuvio.tv.livetv.glass.showFpsCounter.v1"
    static let openToKey = "nuvio.tv.livetv.glass.openTo.v1"
    static let openToFolderKey = "nuvio.tv.livetv.glass.openToFolder.v1"
    static let lastDestinationKey = "nuvio.tv.livetv.glass.lastDestination.v1"
    static let previewBeforeFullScreenKey = "nuvio.tv.livetv.glass.previewBeforeFullScreen.v1"
    static let startOnLastChannelKey = "nuvio.tv.livetv.glass.startOnLastChannel.v1"
    /// 2.3 T8 (Android LiveTvDisplaySettingsDataStore): "Switch to a backup stream", "Try a backup after".
    static let backupEnabledKey = "nuvio.tv.livetv.glass.backupEnabled.v1"
    static let backupAfterKey = "nuvio.tv.livetv.glass.backupAfter.v1"
    /// 2.3 T9 (Android LiveTvDisplaySettingsDataStore): "Rejoin after a cold start" (stored only until 2.4), "Catch up after tune-in".
    static let rejoinAfterColdStartKey = "nuvio.tv.livetv.glass.rejoinAfterColdStart.v1"
    static let catchUpAfterTuneInKey = "nuvio.tv.livetv.glass.catchUpAfterTuneIn.v1"
    /// Favourite key to the epoch ms it was added (`LiveTVGlassFavoriteTimesStore`).
    static let favoriteAddedAtKey = "nuvio.tv.livetv.glass.favoriteAddedAt.v1"
    /// 2.5 T6: what is known about each provider's film list (`LiveTVGlassFilmStateStore`).
    static let filmsKey = "nuvio.tv.livetv.glass.films.v1"
    /// 2.5 T7: the providers with "Use VOD" off (`LiveTVGlassUseVodStore`).
    static let useVodOffKey = "nuvio.tv.livetv.glass.useVodOff.v1"
    /// 2.6 T13: the providers with "Replays" off (`LiveTVGlassReplaysStore`).
    static let replaysOffKey = "nuvio.tv.livetv.glass.replaysOff.v1"
    /// 2.5 T9: what was seen while film copies played (`IPTVFilmQualityStore`).
    static let filmQualityKey = "nuvio.tv.livetv.glass.filmQuality.v1"
    /// 2.6 T6: the Sports tab (`SportsSettingsStore`).
    static let sportsFollowedTeamsKey = "nuvio.tv.livetv.glass.sportsFollowedTeams.v1"
    static let sportsStarredSportsKey = "nuvio.tv.livetv.glass.sportsStarredSports.v1"
    static let sportsStarredSoccerLeaguesKey = "nuvio.tv.livetv.glass.sportsStarredSoccerLeagues.v1"
    static let sportsShowScoreSpoilersKey = "nuvio.tv.livetv.glass.sportsShowScoreSpoilers.v1"
    static let sportsChooseChannelOnClickKey = "nuvio.tv.livetv.glass.sportsChooseChannelOnClick.v1"
    static let sportsProviderOrderKey = "nuvio.tv.livetv.glass.sportsProviderOrder.v1"
    static let sportsHomeCityKey = "nuvio.tv.livetv.glass.sportsHomeCity.v1"
    /// 2.6 T13: where replays were left (`SportsReplayPlaces`).
    static let sportsReplayPlacesKey = "nuvio.tv.livetv.glass.sportsReplayPlaces.v1"

    private static let allKeys = [
        groupsKey, lockedFoldersKey, pinHashKey, pinSaltKey, remindersKey,
        refreshTimesKey, guideOverridesKey, remindersChangeChannelKey, catchupOffsetMinutesKey,
        streamQualityKey,
        guideThemeKey, showCountryPrefixKey, showFpsCounterKey, openToKey, openToFolderKey,
        lastDestinationKey, previewBeforeFullScreenKey, startOnLastChannelKey, favoriteAddedAtKey,
        backupEnabledKey, backupAfterKey, rejoinAfterColdStartKey, catchUpAfterTuneInKey,
        filmsKey, useVodOffKey, filmQualityKey, // 2.5 T6, T7, T9
        sportsFollowedTeamsKey, sportsStarredSportsKey, sportsStarredSoccerLeaguesKey, sportsShowScoreSpoilersKey,
        sportsChooseChannelOnClickKey, sportsProviderOrderKey, sportsHomeCityKey, // 2.6 T6
        replaysOffKey, sportsReplayPlacesKey // 2.6 T13
    ]

    /// Posted by `LiveTVGlassProviders` after it writes favourites or a removed provider's data;
    /// object: the profile id (String). The model reloads its stored state on it.
    static let settingsDataDidChange = Notification.Name("LiveTVGlassSettingsDataDidChange")

    /// The profile's suite, or nil for an empty id (or a suite that resolved to `.standard`).
    static func defaults(profileID: String) -> UserDefaults? {
        guard !profileID.isEmpty else { return nil }
        let defaults = ProfileSettings.store(for: profileID)
        return defaults === UserDefaults.standard ? nil : defaults
    }

    /// Forgets every glass Live TV value, for a deleted profile.
    static func removeAll(defaults: UserDefaults) {
        for key in allKeys { defaults.removeObject(forKey: key) }
    }

    static func loadJSON<T: Decodable>(_ type: T.Type, key: String, defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func saveJSON<T: Encodable>(_ value: T, isEmpty: Bool, key: String, defaults: UserDefaults) {
        if isEmpty {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    /// Epoch milliseconds of a date.
    static func epochMs(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }

    static func date(epochMs: Int64) -> Date {
        Date(timeIntervalSince1970: Double(epochMs) / 1000)
    }
}

// MARK: - My Groups

struct LiveTVGlassGroup: Codable, Equatable {
    struct Member: Codable, Equatable {
        let key: String
        let addedAtMs: Int64
    }

    let id: String
    var name: String
    var sortOrder: Int
    var locked: Bool
    var members: [Member]

    // Pure logic (stdlib only). Android LiveTvRepository.kt:759-839.

    /// Ordered by sortOrder; ties keep their stored order.
    static func ordered(_ groups: [LiveTVGlassGroup]) -> [LiveTVGlassGroup] {
        groups.enumerated().sorted { lhs, rhs in
            lhs.element.sortOrder == rhs.element.sortOrder
                ? lhs.offset < rhs.offset
                : lhs.element.sortOrder < rhs.element.sortOrder
        }.map(\.element)
    }

    /// Leading and trailing whitespace removed (Kotlin `trim()`).
    static func trimmed(_ text: String) -> String {
        let head = text.drop(while: { $0.isWhitespace })
        return String(head.reversed().drop(while: { $0.isWhitespace }).reversed())
    }

    /// A new unlocked group placed last, or nil for an empty name.
    static func creating(name: String, id: String, in groups: [LiveTVGlassGroup]) -> [LiveTVGlassGroup]? {
        let name = trimmed(name)
        guard !name.isEmpty else { return nil }
        let sortOrder = (groups.map(\.sortOrder).max() ?? -1) + 1
        return ordered(groups + [LiveTVGlassGroup(id: id, name: name, sortOrder: sortOrder, locked: false, members: [])])
    }

    /// Nil for an empty name.
    static func renaming(id: String, to name: String, in groups: [LiveTVGlassGroup]) -> [LiveTVGlassGroup]? {
        let name = trimmed(name)
        guard !name.isEmpty else { return nil }
        return groups.map { group in
            var group = group
            if group.id == id { group.name = name }
            return group
        }
    }

    static func deleting(id: String, in groups: [LiveTVGlassGroup]) -> [LiveTVGlassGroup] {
        groups.filter { $0.id != id }
    }

    static func settingLocked(_ locked: Bool, id: String, in groups: [LiveTVGlassGroup]) -> [LiveTVGlassGroup] {
        groups.map { group in
            var group = group
            if group.id == id { group.locked = locked }
            return group
        }
    }

    /// Adds `key` (added now) to the group, or removes it when already a member.
    static func togglingMembership(
        id: String,
        key: String,
        nowMs: Int64,
        in groups: [LiveTVGlassGroup]
    ) -> [LiveTVGlassGroup] {
        groups.map { group in
            var group = group
            if group.id == id {
                if group.members.contains(where: { $0.key == key }) {
                    group.members.removeAll { $0.key == key }
                } else {
                    group.members.append(Member(key: key, addedAtMs: nowMs))
                }
            }
            return group
        }
    }

    static func groupIDs(containing key: String, in groups: [LiveTVGlassGroup]) -> [String] {
        groups.filter { group in group.members.contains(where: { $0.key == key }) }.map(\.id)
    }

    /// Member keys newest first; ties keep their stored order.
    static func memberKeysNewestFirst(_ group: LiveTVGlassGroup) -> [String] {
        group.members.enumerated().sorted { lhs, rhs in
            lhs.element.addedAtMs == rhs.element.addedAtMs
                ? lhs.offset < rhs.offset
                : lhs.element.addedAtMs > rhs.element.addedAtMs
        }.map { $0.element.key }
    }
}

struct LiveTVGlassGroupStore {
    let defaults: UserDefaults

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
    }

    func load() -> [LiveTVGlassGroup] {
        let groups = LiveTVGlassStores.loadJSON(
            [LiveTVGlassGroup].self, key: LiveTVGlassStores.groupsKey, defaults: defaults
        ) ?? []
        return LiveTVGlassGroup.ordered(groups)
    }

    func save(_ groups: [LiveTVGlassGroup]) {
        LiveTVGlassStores.saveJSON(groups, isEmpty: groups.isEmpty, key: LiveTVGlassStores.groupsKey, defaults: defaults)
    }
}

// MARK: - Locked folders and PIN

struct LiveTVGlassLockedFolder: Codable, Hashable {
    let sourceID: String
    let folderID: String
}

/// Android LiveTvPin.kt:15-29, LiveTvLockDataStore.kt:36-63.
enum LiveTVGlassPin {
    // Pure logic (stdlib only).

    /// Exactly four ASCII digits.
    static func isValid(_ pin: String) -> Bool {
        pin.utf8.count == 4 && pin.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// Lowercase hex, two digits per byte.
    static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// 16 random bytes as lowercase hex.
    static func newSalt() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<16).map { _ in UInt8.random(in: UInt8.min...UInt8.max, using: &generator) }
        return hex(bytes)
    }

    /// SHA-256 of salt then PIN, as lowercase hex.
    static func hash(pin: String, salt: String) -> String {
        hex(Array(SHA256.hash(data: Data(salt.utf8) + Data(pin.utf8))))
    }
}

struct LiveTVGlassLockStore {
    let defaults: UserDefaults

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
    }

    func loadLockedFolders() -> Set<LiveTVGlassLockedFolder> {
        let folders = LiveTVGlassStores.loadJSON(
            [LiveTVGlassLockedFolder].self, key: LiveTVGlassStores.lockedFoldersKey, defaults: defaults
        ) ?? []
        return Set(folders)
    }

    func saveLockedFolders(_ folders: Set<LiveTVGlassLockedFolder>) {
        let sorted = folders.sorted {
            $0.sourceID == $1.sourceID ? $0.folderID < $1.folderID : $0.sourceID < $1.sourceID
        }
        LiveTVGlassStores.saveJSON(
            sorted, isEmpty: sorted.isEmpty, key: LiveTVGlassStores.lockedFoldersKey, defaults: defaults
        )
    }

    var isPinSet: Bool {
        defaults.string(forKey: LiveTVGlassStores.pinHashKey) != nil
    }

    /// Writes a new salt and hash; false (nothing written) for an invalid PIN.
    @discardableResult
    func setPin(_ pin: String) -> Bool {
        guard LiveTVGlassPin.isValid(pin) else { return false }
        let salt = LiveTVGlassPin.newSalt()
        defaults.set(LiveTVGlassPin.hash(pin: pin, salt: salt), forKey: LiveTVGlassStores.pinHashKey)
        defaults.set(salt, forKey: LiveTVGlassStores.pinSaltKey)
        return true
    }

    func verifyPin(_ pin: String) -> Bool {
        guard let hash = defaults.string(forKey: LiveTVGlassStores.pinHashKey),
              let salt = defaults.string(forKey: LiveTVGlassStores.pinSaltKey) else { return false }
        return LiveTVGlassPin.hash(pin: pin, salt: salt) == hash
    }

    func removePin() {
        defaults.removeObject(forKey: LiveTVGlassStores.pinHashKey)
        defaults.removeObject(forKey: LiveTVGlassStores.pinSaltKey)
    }
}

// MARK: - Reminders

/// Android LiveTvReminders.kt:39-60, LiveTvReminderStore.kt:36-50.
struct LiveTVGlassReminder: Codable, Equatable {
    let sourceID: String
    let channelKey: String
    let channelName: String
    let title: String
    let startMs: Int64
    let stopMs: Int64
    /// The base channel id Watch tunes to (2.2 T8); nil in reminders saved before it, so old JSON decodes.
    let channelID: String?

    // Pure logic (stdlib only).

    /// Shown this long before the programme starts.
    static let leadMs: Int64 = 120_000

    var key: String { Self.key(sourceID: sourceID, channelKey: channelKey, startMs: startMs) }

    static func key(sourceID: String, channelKey: String, startMs: Int64) -> String {
        "\(sourceID)|\(channelKey)|\(startMs)"
    }

    /// The earliest reminder in its window and not dismissed; ties by key.
    static func due(_ reminders: [LiveTVGlassReminder], nowMs: Int64, dismissed: Set<String>) -> LiveTVGlassReminder? {
        reminders
            .filter { !dismissed.contains($0.key) && nowMs >= $0.startMs - leadMs && nowMs < $0.stopMs }
            .min { lhs, rhs in
                lhs.startMs == rhs.startMs ? lhs.key < rhs.key : lhs.startMs < rhs.startMs
            }
    }

    /// Reminders not yet over, the first of each key kept.
    static func pruned(_ reminders: [LiveTVGlassReminder], nowMs: Int64) -> [LiveTVGlassReminder] {
        var seen = Set<String>()
        return reminders.filter { $0.stopMs > nowMs && seen.insert($0.key).inserted }
    }

    static func adding(_ reminder: LiveTVGlassReminder, to reminders: [LiveTVGlassReminder], nowMs: Int64) -> [LiveTVGlassReminder] {
        let key = reminder.key
        return pruned(reminders.filter { $0.key != key } + [reminder], nowMs: nowMs)
    }

    static func removing(key: String, from reminders: [LiveTVGlassReminder], nowMs: Int64) -> [LiveTVGlassReminder] {
        pruned(reminders.filter { $0.key != key }, nowMs: nowMs)
    }
}

struct LiveTVGlassReminderStore {
    /// Posted after every save; object: the profile id (String). The model and the reminder pop-up reload on it.
    static let didChange = Notification.Name("LiveTVGlassReminderStoreDidChange")

    let defaults: UserDefaults
    let profileID: String

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
        self.profileID = profileID
    }

    func load() -> [LiveTVGlassReminder] {
        LiveTVGlassStores.loadJSON(
            [LiveTVGlassReminder].self, key: LiveTVGlassStores.remindersKey, defaults: defaults
        ) ?? []
    }

    /// Every write prunes.
    func save(_ reminders: [LiveTVGlassReminder], nowMs: Int64) {
        let pruned = LiveTVGlassReminder.pruned(reminders, nowMs: nowMs)
        LiveTVGlassStores.saveJSON(pruned, isEmpty: pruned.isEmpty, key: LiveTVGlassStores.remindersKey, defaults: defaults)
        NotificationCenter.default.post(name: Self.didChange, object: profileID)
    }
}

// MARK: - Refresh times

struct LiveTVGlassRefreshTime: Codable, Equatable {
    var playlistMs: Int64?
    var guideMs: Int64?
}

struct LiveTVGlassRefreshStore {
    let defaults: UserDefaults

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
    }

    /// Keyed by source UUID string.
    func load() -> [String: LiveTVGlassRefreshTime] {
        LiveTVGlassStores.loadJSON(
            [String: LiveTVGlassRefreshTime].self, key: LiveTVGlassStores.refreshTimesKey, defaults: defaults
        ) ?? [:]
    }

    func recordPlaylist(sourceID: UUID, at date: Date) {
        var times = load()
        times[sourceID.uuidString, default: LiveTVGlassRefreshTime()].playlistMs = LiveTVGlassStores.epochMs(date)
        save(times)
    }

    func recordGuide(sourceID: UUID, at date: Date) {
        var times = load()
        times[sourceID.uuidString, default: LiveTVGlassRefreshTime()].guideMs = LiveTVGlassStores.epochMs(date)
        save(times)
    }

    /// Forgets a removed provider's times (`LiveTVGlassProviders.remove`).
    func remove(sourceID: UUID) {
        var times = load()
        guard times.removeValue(forKey: sourceID.uuidString) != nil else { return }
        save(times)
    }

    private func save(_ times: [String: LiveTVGlassRefreshTime]) {
        LiveTVGlassStores.saveJSON(times, isEmpty: times.isEmpty, key: LiveTVGlassStores.refreshTimesKey, defaults: defaults)
    }
}

// MARK: - Film lists (2.5 T6)

/// What is known about each provider's film list. Not in Caches, where the films are and tvOS may clear them.
struct LiveTVGlassFilmStateStore {
    let defaults: UserDefaults

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
    }

    /// Keyed by source UUID string.
    func load() -> [String: IPTVFilmRemembered] {
        LiveTVGlassStores.loadJSON(
            [String: IPTVFilmRemembered].self, key: LiveTVGlassStores.filmsKey, defaults: defaults
        ) ?? [:]
    }

    func save(_ remembered: IPTVFilmRemembered, sourceID: UUID) {
        var all = load()
        all[sourceID.uuidString] = remembered
        save(all)
    }

    func remove(sourceID: UUID) {
        var all = load()
        guard all.removeValue(forKey: sourceID.uuidString) != nil else { return }
        save(all)
    }

    private func save(_ all: [String: IPTVFilmRemembered]) {
        LiveTVGlassStores.saveJSON(all, isEmpty: all.isEmpty, key: LiveTVGlassStores.filmsKey, defaults: defaults)
    }
}

/// A provider's "Use VOD" (2.5 T7; Android showMoviesOnMoviePages, default on). Beside the shared provider record, never
/// in it: only the providers that are off are stored. Off hides the provider's films and stops their refresh by itself;
/// the provider menu's own "Refresh movie list" still runs.
struct LiveTVGlassUseVodStore {
    let defaults: UserDefaults

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
    }

    /// Whether this provider's films must not be shown. False with the profile's Live TV switch off. Any thread.
    static func hidesFilms(sourceID: UUID, profileID: String) -> Bool {
        guard LiveTVGlassSwitch.isOn(profileID: profileID), let store = Self(profileID: profileID) else { return false }
        return !store.isOn(sourceID: sourceID)
    }

    func isOn(sourceID: UUID) -> Bool { !off.contains(sourceID.uuidString) }

    func set(_ on: Bool, sourceID: UUID) {
        var ids = off
        if on { ids.remove(sourceID.uuidString) } else { ids.insert(sourceID.uuidString) }
        LiveTVGlassStores.saveJSON(
            ids.sorted(), isEmpty: ids.isEmpty, key: LiveTVGlassStores.useVodOffKey, defaults: defaults
        )
    }

    private var off: Set<String> {
        Set(LiveTVGlassStores.loadJSON([String].self, key: LiveTVGlassStores.useVodOffKey, defaults: defaults) ?? [])
    }
}

/// A provider's "Replays" (2.6 T13, default on), stored like "Use VOD" and independent of it. Off: Sports asks it for no
/// replays and leaves out the folders that carry its name on another provider.
struct LiveTVGlassReplaysStore {
    let defaults: UserDefaults

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
    }

    func isOn(sourceID: UUID) -> Bool { !off.contains(sourceID.uuidString) }

    func set(_ on: Bool, sourceID: UUID) {
        var ids = off
        if on { ids.remove(sourceID.uuidString) } else { ids.insert(sourceID.uuidString) }
        LiveTVGlassStores.saveJSON(
            ids.sorted(), isEmpty: ids.isEmpty, key: LiveTVGlassStores.replaysOffKey, defaults: defaults
        )
    }

    private var off: Set<String> {
        Set(LiveTVGlassStores.loadJSON([String].self, key: LiveTVGlassStores.replaysOffKey, defaults: defaults) ?? [])
    }
}

// MARK: - Guide-source overrides and display options

struct LiveTVGlassGuideOverrideStore {
    let defaults: UserDefaults

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
    }

    /// Channel key to EPG id.
    func load() -> [String: String] {
        LiveTVGlassStores.loadJSON(
            [String: String].self, key: LiveTVGlassStores.guideOverridesKey, defaults: defaults
        ) ?? [:]
    }

    /// A nil or empty EPG id removes the override.
    func set(channelKey: String, epgID: String?) {
        var overrides = load()
        if let epgID, !epgID.isEmpty {
            overrides[channelKey] = epgID
        } else {
            overrides.removeValue(forKey: channelKey)
        }
        LiveTVGlassStores.saveJSON(
            overrides, isEmpty: overrides.isEmpty, key: LiveTVGlassStores.guideOverridesKey, defaults: defaults
        )
    }

    /// Drops the overrides of a removed provider's channels (keys "<sourceID>:<digest>").
    func removeSource(_ sourceID: UUID) {
        let prefix = "\(sourceID.uuidString):"
        let overrides = load()
        let kept = overrides.filter { !$0.key.hasPrefix(prefix) }
        guard kept.count != overrides.count else { return }
        LiveTVGlassStores.saveJSON(kept, isEmpty: kept.isEmpty, key: LiveTVGlassStores.guideOverridesKey, defaults: defaults)
    }
}

// MARK: - Live TV options (2.2.1; Android LiveTvDisplaySettingsDataStore.kt:31-60, :94-113)

/// Guide Theme (Android LiveTvGuideTheme); an unknown or missing stored value reads as grey.
enum LiveTVGlassGuideTheme: String, CaseIterable {
    case colourful = "COLOURFUL", grey = "GREY", black = "BLACK"

    static let defaultValue = LiveTVGlassGuideTheme.grey

    static func fromStored(_ raw: String?) -> LiveTVGlassGuideTheme {
        raw.flatMap { LiveTVGlassGuideTheme(rawValue: $0) } ?? defaultValue
    }
}

/// "Open Live TV to", in the order the row steps through it (livetv-core LiveTvOpenTo.kt:49-55).
enum LiveTVGlassOpenTo: String, CaseIterable {
    case providerList = "PROVIDER_LIST", last = "LAST", favourites = "FAVOURITES", recent = "RECENT", folder = "FOLDER"

    static let defaultValue = LiveTVGlassOpenTo.providerList

    static func fromStored(_ raw: String?) -> LiveTVGlassOpenTo {
        raw.flatMap { LiveTVGlassOpenTo(rawValue: $0) } ?? defaultValue
    }
}

/// One place Live TV can open to (Android LiveTvDestination). `sourceID` is a source UUID string; `id` is a
/// folder id (providerCategory) or a group id (group). Pure logic (stdlib only).
struct LiveTVGlassDestination: Codable, Equatable {
    enum Kind: String, Codable {
        case providerList = "PROVIDER_LIST", providerCategory = "PROVIDER_CATEGORY", group = "GROUP"
        case favourites = "FAVOURITES", recent = "RECENT", nfl = "NFL"
    }

    let kind: Kind
    let sourceID: String?
    let id: String?

    static let providerList = LiveTVGlassDestination(kind: .providerList, sourceID: nil, id: nil)

    /// providerCategory needs sourceID and id, group needs id only, other kinds carry neither; anything else is
    /// providerList (LiveTvOpenTo.kt:24-45 decode). An empty string counts as missing.
    var normalized: LiveTVGlassDestination {
        let hasSource = !(sourceID ?? "").isEmpty
        let hasID = !(id ?? "").isEmpty
        switch kind {
        case .providerCategory:
            return hasSource && hasID ? self : .providerList
        case .group:
            return !hasSource && hasID ? self : .providerList
        case .providerList, .favourites, .recent, .nfl:
            return !hasSource && !hasID ? LiveTVGlassDestination(kind: kind, sourceID: nil, id: nil) : .providerList
        }
    }
}

/// The twelve Live TV options with Android's defaults (ten before 2.3 T8).
struct LiveTVGlassDisplaySettings: Equatable {
    var guideTheme = LiveTVGlassGuideTheme.grey
    var showCountryPrefix = true
    /// 0 = Automatic; one of `catchupOffsetChoicesMinutes`.
    var catchupOffsetMinutes = 0
    var showFpsCounter = false
    var openTo = LiveTVGlassOpenTo.providerList
    var openToFolder = LiveTVGlassDestination.providerList
    var lastDestination = LiveTVGlassDestination.providerList
    var previewBeforeFullScreen = false
    var remindersChangeChannel = false
    var startOnLastChannel = false
    /// 2.3 T8: "Switch to a backup stream" (default on) and "Try a backup after" (default After retries).
    var backupEnabled = true
    var backupAfter = LiveTVGlassBackupAfter.retries
    /// 2.3 T9: "Rejoin after a cold start" (stored only; the reopen is 2.4) and "Catch up after tune-in", both default off.
    var rejoinAfterColdStart = false
    var catchUpAfterTuneIn = false

    /// -12 h to +12 h in 30-minute steps (LiveTvCatchup.kt:126-127).
    static let catchupOffsetChoicesMinutes: [Int] = Array(stride(from: -720, through: 720, by: 30))
}

/// The Live TV options in the profile's suite; defaults when nothing is stored. Every setter posts `didChange` once.
struct LiveTVGlassDisplayOptions {
    /// Posted after every setter; object: the profile id (String). The model reloads `displaySettings` on it.
    static let didChange = Notification.Name("LiveTVGlassDisplayOptionsDidChange")

    let defaults: UserDefaults
    let profileID: String

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
        self.profileID = profileID
    }

    func load() -> LiveTVGlassDisplaySettings {
        LiveTVGlassDisplaySettings(
            guideTheme: guideTheme,
            showCountryPrefix: showCountryPrefix,
            catchupOffsetMinutes: catchupOffsetMinutes,
            showFpsCounter: showFpsCounter,
            openTo: openTo,
            openToFolder: openToFolder,
            lastDestination: lastDestination,
            previewBeforeFullScreen: previewBeforeFullScreen,
            remindersChangeChannel: remindersChangeChannel,
            startOnLastChannel: startOnLastChannel,
            backupEnabled: backupEnabled,
            backupAfter: backupAfter,
            rejoinAfterColdStart: rejoinAfterColdStart,
            catchUpAfterTuneIn: catchUpAfterTuneIn
        )
    }

    var guideTheme: LiveTVGlassGuideTheme {
        LiveTVGlassGuideTheme.fromStored(defaults.string(forKey: LiveTVGlassStores.guideThemeKey))
    }

    var showCountryPrefix: Bool {
        defaults.object(forKey: LiveTVGlassStores.showCountryPrefixKey) as? Bool ?? true
    }

    var remindersChangeChannel: Bool {
        defaults.object(forKey: LiveTVGlassStores.remindersChangeChannelKey) as? Bool ?? false
    }

    /// 0 = Automatic; a stored value not in the choices reads as 0 (Android takeIf, DataStore.kt:98).
    var catchupOffsetMinutes: Int {
        let stored = defaults.object(forKey: LiveTVGlassStores.catchupOffsetMinutesKey) as? Int ?? 0
        return LiveTVGlassDisplaySettings.catchupOffsetChoicesMinutes.contains(stored) ? stored : 0
    }

    var showFpsCounter: Bool {
        defaults.object(forKey: LiveTVGlassStores.showFpsCounterKey) as? Bool ?? false
    }

    var openTo: LiveTVGlassOpenTo {
        LiveTVGlassOpenTo.fromStored(defaults.string(forKey: LiveTVGlassStores.openToKey))
    }

    var openToFolder: LiveTVGlassDestination { destination(key: LiveTVGlassStores.openToFolderKey) }

    var lastDestination: LiveTVGlassDestination { destination(key: LiveTVGlassStores.lastDestinationKey) }

    var previewBeforeFullScreen: Bool {
        defaults.object(forKey: LiveTVGlassStores.previewBeforeFullScreenKey) as? Bool ?? false
    }

    var startOnLastChannel: Bool {
        defaults.object(forKey: LiveTVGlassStores.startOnLastChannelKey) as? Bool ?? false
    }

    var backupEnabled: Bool {
        defaults.object(forKey: LiveTVGlassStores.backupEnabledKey) as? Bool ?? true
    }

    /// The enum's raw value (`RETRIES`, `SECONDS_5`, `SECONDS_10`); missing or unknown reads as `RETRIES`.
    var backupAfter: LiveTVGlassBackupAfter {
        LiveTVGlassBackupAfter.fromStored(defaults.string(forKey: LiveTVGlassStores.backupAfterKey))
    }

    var rejoinAfterColdStart: Bool {
        defaults.object(forKey: LiveTVGlassStores.rejoinAfterColdStartKey) as? Bool ?? false
    }

    var catchUpAfterTuneIn: Bool {
        defaults.object(forKey: LiveTVGlassStores.catchUpAfterTuneInKey) as? Bool ?? false
    }

    func setGuideTheme(_ value: LiveTVGlassGuideTheme) {
        defaults.set(value.rawValue, forKey: LiveTVGlassStores.guideThemeKey)
        postChange()
    }

    func setShowCountryPrefix(_ value: Bool) {
        defaults.set(value, forKey: LiveTVGlassStores.showCountryPrefixKey)
        postChange()
    }

    func setCatchupOffsetMinutes(_ value: Int) {
        defaults.set(value, forKey: LiveTVGlassStores.catchupOffsetMinutesKey)
        postChange()
    }

    func setShowFpsCounter(_ value: Bool) {
        defaults.set(value, forKey: LiveTVGlassStores.showFpsCounterKey)
        postChange()
    }

    func setOpenTo(_ value: LiveTVGlassOpenTo) {
        defaults.set(value.rawValue, forKey: LiveTVGlassStores.openToKey)
        postChange()
    }

    func setOpenToFolder(_ value: LiveTVGlassDestination) {
        saveDestination(value, key: LiveTVGlassStores.openToFolderKey)
        postChange()
    }

    func setLastDestination(_ value: LiveTVGlassDestination) {
        saveDestination(value, key: LiveTVGlassStores.lastDestinationKey)
        postChange()
    }

    func setPreviewBeforeFullScreen(_ value: Bool) {
        defaults.set(value, forKey: LiveTVGlassStores.previewBeforeFullScreenKey)
        postChange()
    }

    func setRemindersChangeChannel(_ value: Bool) {
        defaults.set(value, forKey: LiveTVGlassStores.remindersChangeChannelKey)
        postChange()
    }

    func setStartOnLastChannel(_ value: Bool) {
        defaults.set(value, forKey: LiveTVGlassStores.startOnLastChannelKey)
        postChange()
    }

    func setBackupEnabled(_ value: Bool) {
        defaults.set(value, forKey: LiveTVGlassStores.backupEnabledKey)
        postChange()
    }

    func setBackupAfter(_ value: LiveTVGlassBackupAfter) {
        defaults.set(value.rawValue, forKey: LiveTVGlassStores.backupAfterKey)
        postChange()
    }

    func setRejoinAfterColdStart(_ value: Bool) {
        defaults.set(value, forKey: LiveTVGlassStores.rejoinAfterColdStartKey)
        postChange()
    }

    func setCatchUpAfterTuneIn(_ value: Bool) {
        defaults.set(value, forKey: LiveTVGlassStores.catchUpAfterTuneInKey)
        postChange()
    }

    /// Unreadable or missing reads as providerList.
    private func destination(key: String) -> LiveTVGlassDestination {
        let stored = LiveTVGlassStores.loadJSON(LiveTVGlassDestination.self, key: key, defaults: defaults)
        return stored?.normalized ?? .providerList
    }

    /// providerList removes the key.
    private func saveDestination(_ value: LiveTVGlassDestination, key: String) {
        let normalized = value.normalized
        LiveTVGlassStores.saveJSON(normalized, isEmpty: normalized == .providerList, key: key, defaults: defaults)
    }

    private func postChange() {
        NotificationCenter.default.post(name: Self.didChange, object: profileID)
    }
}

// MARK: - Favourite added-at times

/// When each favourite was added (epoch ms), for "Reset to newest first" (Android sorts by addedAt).
struct LiveTVGlassFavoriteTimesStore {
    let defaults: UserDefaults

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
    }

    /// Favourite key to epoch ms.
    func load() -> [String: Int64] {
        LiveTVGlassStores.loadJSON(
            [String: Int64].self, key: LiveTVGlassStores.favoriteAddedAtKey, defaults: defaults
        ) ?? [:]
    }

    func record(key: String, atMs: Int64) {
        var times = load()
        times[key] = atMs
        save(times)
    }

    func remove(keys: [String]) {
        var times = load()
        let before = times.count
        for key in keys { times.removeValue(forKey: key) }
        guard times.count != before else { return }
        save(times)
    }

    /// Drops every entry whose key starts with `prefix` (a removed provider's "<sourceID>:").
    func remove(prefix: String) {
        let times = load()
        let kept = times.filter { !$0.key.hasPrefix(prefix) }
        guard kept.count != times.count else { return }
        save(kept)
    }

    private func save(_ times: [String: Int64]) {
        LiveTVGlassStores.saveJSON(times, isEmpty: times.isEmpty, key: LiveTVGlassStores.favoriteAddedAtKey, defaults: defaults)
    }
}

// MARK: - Lock session

/// "Show locked" for this app session only: one profile at a time, hidden again when the scene
/// deactivates. Nothing persisted.
@MainActor final class LiveTVGlassLockSession: ObservableObject {
    static let shared = LiveTVGlassLockSession()

    @Published private(set) var unlockedProfileID: String?

    private var deactivateObserver: NSObjectProtocol?

    private init() {
        deactivateObserver = NotificationCenter.default.addObserver(
            forName: UIScene.willDeactivateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
    }

    func show(profileID: String) {
        guard !profileID.isEmpty else { return }
        unlockedProfileID = profileID
    }

    func hide() {
        if unlockedProfileID != nil { unlockedProfileID = nil }
    }

    func hide(profileID: String) {
        if unlockedProfileID == profileID { unlockedProfileID = nil }
    }

    func isShowingLocked(profileID: String) -> Bool {
        !profileID.isEmpty && unlockedProfileID == profileID
    }
}
