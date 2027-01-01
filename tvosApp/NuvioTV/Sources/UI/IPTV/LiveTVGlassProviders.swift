import Foundation

/// Settings > Live TV writes to today's shared stores (2.2.1): the profile's `IPTVSource` list (add, edit, on/off,
/// move, remove with its cascade) and today's favourites order. Made only with the switch on, so nothing is
/// written with it off. Every list write captures `IPTVSourceStore.generation(for:)` before its load and saves
/// with it, so a profile removed meanwhile is never brought back. No fetch, no login, no reload here.
/// Stalker and add-on sources are not cards: they keep their content and array slot.
@MainActor struct LiveTVGlassProviders {
    /// Android LiveTvProviderEditState; a blank password on Edit keeps the saved one.
    struct Form: Equatable {
        var kind: IPTVSource.Kind
        var name: String
        var serverURL: String
        var username: String
        var password: String
        var playlistURL: String
        var xmltvURL: String
    }

    enum WriteResult: Equatable {
        case saved(UUID)
        /// Android's hard-coded "Could not save: <reason>" (LiveTvProviderCardsViewModel.kt:307).
        case failed(String)
    }

    let profileID: String
    private let store = IPTVSourceStore()
    var films: LiveTVGlassFilmRefresher = .shared // 2.5 T6; tests put in their own

    init?(profileID: String) {
        guard !profileID.isEmpty, LiveTVGlassSwitch.isOn(profileID: profileID) else { return nil }
        self.profileID = profileID
    }

    // MARK: - Provider list

    /// The cards: m3u and xtream sources, in stored order.
    func providers() throws -> [IPTVSource] {
        try store.load(profileID: profileID).filter(Self.isCard)
    }

    func add(_ form: Form) -> WriteResult {
        guard Self.isCardKind(form.kind) else { return .failed(Self.invalidSourceText) }
        let generation = IPTVSourceStore.generation(for: profileID)
        do {
            var list = try store.load(profileID: profileID)
            let account = Rules.added(Self.input(form))
            let source = Self.applying(account, to: IPTVSource(id: UUID(), name: account.name, playlistURL: account.playlistURL, kind: form.kind))
            list.append(source)
            guard try store.save(list, profileID: profileID, ifGeneration: generation) else {
                return .failed(Self.profileRemovedText)
            }
            return .saved(source.id)
        } catch {
            return .failed(Self.failureText(error))
        }
    }

    /// Same id, array slot and on/off; fields per the edit rule, every other field kept. Anything but a rename
    /// drops the provider's lineup and guide files after the save (the disk fingerprint has no name).
    func update(id: UUID, form: Form) -> WriteResult {
        guard Self.isCardKind(form.kind) else { return .failed(Self.invalidSourceText) }
        let generation = IPTVSourceStore.generation(for: profileID)
        do {
            var list = try store.load(profileID: profileID)
            guard let index = list.firstIndex(where: { $0.id == id }), Self.isCard(list[index]) else {
                return .failed(Self.invalidSourceText)
            }
            let existing = list[index]
            let edit = Rules.edited(existing: Self.account(existing), input: Self.input(form))
            list[index] = Self.applying(edit.account, to: existing)
            guard try store.save(list, profileID: profileID, ifGeneration: generation) else {
                return .failed(Self.profileRemovedText)
            }
            if !edit.renameOnly {
                IPTVLineupDiskCache.shared.removeSource(profileID: profileID, sourceID: id)
            }
            // 2.5 T6: film numbers belong to an account on a server; a new name or password keeps the films.
            let saved = list[index]
            if saved.kind != existing.kind || saved.playlistURL != existing.playlistURL || saved.username != existing.username {
                films.forget(profileID: profileID, sourceID: id)
            }
            return .saved(id)
        } catch {
            return .failed(Self.failureText(error))
        }
    }

    /// On/off only; caches kept.
    func setEnabled(id: UUID, _ on: Bool) -> WriteResult {
        let generation = IPTVSourceStore.generation(for: profileID)
        do {
            var list = try store.load(profileID: profileID)
            guard let index = list.firstIndex(where: { $0.id == id }), Self.isCard(list[index]) else {
                return .failed(Self.invalidSourceText)
            }
            list[index].isEnabled = on
            guard try store.save(list, profileID: profileID, ifGeneration: generation) else {
                return .failed(Self.profileRemovedText)
            }
            return .saved(id)
        } catch {
            return .failed(Self.failureText(error))
        }
    }

    /// One step among the cards (Android moveProvider LiveTvRepository.kt:475-485); at either end nothing is written.
    func move(id: UUID, delta: Int) -> WriteResult {
        let generation = IPTVSourceStore.generation(for: profileID)
        do {
            let list = try store.load(profileID: profileID)
            guard list.contains(where: { $0.id == id && Self.isCard($0) }) else { return .failed(Self.invalidSourceText) }
            let cardIDs = Set(list.filter(Self.isCard).map(\.id.uuidString))
            guard let order = Rules.movingCard(
                ids: list.map(\.id.uuidString), cardIDs: cardIDs, moving: id.uuidString, delta: delta
            ) else { return .saved(id) }
            let byID = Dictionary(uniqueKeysWithValues: list.map { ($0.id.uuidString, $0) })
            let moved = order.compactMap { byID[$0] }
            guard try store.save(moved, profileID: profileID, ifGeneration: generation) else {
                return .failed(Self.profileRemovedText)
            }
            return .saved(id)
        } catch {
            return .failed(Self.failureText(error))
        }
    }

    /// Saves the list without the provider; only after that save, deletes its data (Android's cascade,
    /// LiveTvEntities.kt). Kept: reminders (not in Android's Room) and hidden/renamed channels
    /// (`IPTVChannelPreferencesStore`, opaque digest keys; today's remove, IPTVLiveView.swift:4539, keeps them too).
    func remove(id: UUID) -> WriteResult {
        let generation = IPTVSourceStore.generation(for: profileID)
        do {
            let list = try store.load(profileID: profileID)
            guard list.contains(where: { $0.id == id && Self.isCard($0) }) else { return .failed(Self.invalidSourceText) }
            guard try store.save(list.filter { $0.id != id }, profileID: profileID, ifGeneration: generation) else {
                return .failed(Self.profileRemovedText)
            }
        } catch {
            return .failed(Self.failureText(error))
        }
        let settings = ProfileSettings.store(for: profileID)
        let channelPrefix = "\(id.uuidString):"
        // Lineup and guide files.
        IPTVLineupDiskCache.shared.removeSource(profileID: profileID, sourceID: id)
        // Folder preferences.
        IPTVCategoryPreferencesStore.remove(sourceID: id, defaults: settings)
        // Favourites (the save prunes the order key) and their added-at times.
        let favoriteStore = IPTVFavoritesStore(defaults: settings)
        favoriteStore.save(IPTVFavoritesStore.removingSource(id, from: favoriteStore.load()))
        LiveTVGlassFavoriteTimesStore(profileID: profileID)?.remove(prefix: channelPrefix)
        // Recently watched.
        IPTVRecentChannelStore(defaults: settings).removeIfOwned(by: id)
        // My Groups members (the groups themselves are kept).
        if let groupStore = LiveTVGlassGroupStore(profileID: profileID) {
            let groups = groupStore.load()
            let pruned = groups.map { group in
                var group = group
                group.members.removeAll { $0.key.hasPrefix(channelPrefix) }
                return group
            }
            if pruned != groups { groupStore.save(pruned) }
        }
        // Locked folders.
        if let lockStore = LiveTVGlassLockStore(profileID: profileID) {
            let folders = lockStore.loadLockedFolders()
            let kept = folders.filter { $0.sourceID != id.uuidString }
            if kept != folders { lockStore.saveLockedFolders(kept) }
        }
        // Guide-source overrides.
        LiveTVGlassGuideOverrideStore(profileID: profileID)?.removeSource(id)
        // Stream quality samples ("<sourceID>/<channel id>").
        if let qualityStore = LiveTVGlassStreamQualityStore(profileID: profileID) {
            let samples = qualityStore.load()
            let kept = samples.filter { !$0.key.hasPrefix("\(id.uuidString)/") }
            if kept.count != samples.count { qualityStore.save(kept) }
        }
        // Last refresh times.
        LiveTVGlassRefreshStore(profileID: profileID)?.remove(sourceID: id)
        // 2.5 T6: films, what is known about them, and a running or waiting refresh.
        films.forget(profileID: profileID, sourceID: id)
        LiveTVGlassUseVodStore(profileID: profileID)?.set(true, sourceID: id) // 2.5 T7: on is stored as nothing
        LiveTVGlassReplaysStore(profileID: profileID)?.set(true, sourceID: id) // 2.6 T13: the same
        IPTVFilmQualityStore(profileID: profileID)?.remove(sourceID: id) // 2.5 T9
        postSettingsDataChange()
        return .saved(id)
    }

    // MARK: - Favourites order (today's key, IPTVFavoritesStore)

    /// Moves a favourite one step among `visibleKeys` (shown order); hidden favourites keep their neighbours.
    func moveFavorite(key: String, delta: Int, visibleKeys: [String]) {
        let favoriteStore = IPTVFavoritesStore(defaults: ProfileSettings.store(for: profileID))
        let full = favoriteStore.reconciledOrder(favoriteStore.loadOrder(), playlistOrder: visibleKeys, favorites: favoriteStore.load())
        let moved = Rules.movingFavourite(full: full, visible: visibleKeys, moved: key, delta: delta)
        guard moved != full else { return }
        favoriteStore.saveOrder(moved)
        postSettingsDataChange()
    }

    /// Android sets every sortOrder to 0, so favourites show addedAt descending (LiveTvFavouriteDao.kt:40-48).
    func resetFavoritesToNewestFirst() {
        let favoriteStore = IPTVFavoritesStore(defaults: ProfileSettings.store(for: profileID))
        let favorites = favoriteStore.load()
        let full = favoriteStore.reconciledOrder(favoriteStore.loadOrder(), playlistOrder: favorites.sorted(), favorites: favorites)
        let addedAt = LiveTVGlassFavoriteTimesStore(profileID: profileID)?.load() ?? [:]
        favoriteStore.saveOrder(Rules.newestFirst(full, addedAt: addedAt))
        postSettingsDataChange()
    }

    // MARK: - Helpers

    private static let invalidSourceText = "Could not save: invalidSource"
    private static let profileRemovedText = "Could not save: profileRemoved"

    private static func failureText(_ error: Error) -> String {
        if let storeError = error as? IPTVSourceStoreError {
            return "Could not save: \(String(describing: storeError))"
        }
        return "Could not save: \(String(describing: type(of: error)))"
    }

    private static func isCardKind(_ kind: IPTVSource.Kind) -> Bool {
        kind == .m3u || kind == .xtream
    }

    private static func isCard(_ source: IPTVSource) -> Bool {
        isCardKind(source.kind)
    }

    private static func input(_ form: Form) -> Rules.Input {
        Rules.Input(
            kind: form.kind.rawValue, name: form.name, serverURL: form.serverURL, username: form.username,
            password: form.password, playlistURL: form.playlistURL, xmltvURL: form.xmltvURL
        )
    }

    private static func account(_ source: IPTVSource) -> Rules.Account {
        Rules.Account(
            kind: source.kind.rawValue, name: source.name, playlistURL: source.playlistURL,
            username: source.username, password: source.password, customEPGURL: source.customEPGURL
        )
    }

    /// The rule's fields on `source`; every other field kept.
    private static func applying(_ account: Rules.Account, to source: IPTVSource) -> IPTVSource {
        var source = source
        source.kind = IPTVSource.Kind(rawValue: account.kind) ?? source.kind
        source.name = account.name
        source.playlistURL = account.playlistURL
        source.username = account.username
        source.password = account.password
        source.customEPGURL = account.customEPGURL
        return source
    }

    private func postSettingsDataChange() {
        NotificationCenter.default.post(name: LiveTVGlassStores.settingsDataDidChange, object: profileID)
    }

    // MARK: - Rules (pure logic, stdlib only)

    enum Rules {
        /// The form, kind as `IPTVSource.Kind` raw value ("m3u" or "xtream").
        struct Input: Equatable {
            var kind: String
            var name: String
            var serverURL: String
            var username: String
            var password: String
            var playlistURL: String
            var xmltvURL: String
        }

        /// The source fields the edit rule writes.
        struct Account: Equatable {
            var kind: String
            var name: String
            var playlistURL: String
            var username: String?
            var password: String?
            var customEPGURL: String?
        }

        static func isBlank(_ text: String) -> Bool {
            LiveTVGlassGroup.trimmed(text).isEmpty
        }

        /// A blank name saves as "Live TV"; else the name as typed.
        static func name(_ typed: String) -> String {
            isBlank(typed) ? "Live TV" : typed
        }

        /// Android saveXtreamProvider / saveM3uProvider with no existing id (LiveTvRepository.kt:321-443).
        static func added(_ input: Input) -> Account {
            if input.kind == "xtream" {
                return Account(
                    kind: "xtream", name: name(input.name), playlistURL: LiveTVGlassGroup.trimmed(input.serverURL),
                    username: LiveTVGlassGroup.trimmed(input.username), password: input.password, customEPGURL: nil
                )
            }
            let xmltv = LiveTVGlassGroup.trimmed(input.xmltvURL)
            return Account(
                kind: "m3u", name: name(input.name), playlistURL: LiveTVGlassGroup.trimmed(input.playlistURL),
                username: nil, password: nil, customEPGURL: xmltv.isEmpty ? nil : xmltv
            )
        }

        /// The edited fields and whether only the name changed (caches kept). An Xtream source edited as M3U
        /// with both URLs blank stays Xtream and is only renamed (Android's behaviour, copied).
        static func edited(existing: Account, input: Input) -> (account: Account, renameOnly: Bool) {
            var renamed = existing
            renamed.name = name(input.name)
            let wasXtream = existing.kind == "xtream"
            let wasM3U = existing.kind == "m3u"
            if input.kind == "xtream" {
                let server = LiveTVGlassGroup.trimmed(input.serverURL)
                let username = LiveTVGlassGroup.trimmed(input.username)
                let passwordBlank = isBlank(input.password)
                if wasXtream && existing.playlistURL == server && existing.username == username && passwordBlank {
                    return (renamed, true)
                }
                let account = Account(
                    kind: "xtream", name: renamed.name, playlistURL: server, username: username,
                    password: passwordBlank ? (wasXtream ? existing.password : nil) : input.password,
                    customEPGURL: wasXtream ? existing.customEPGURL : nil
                )
                return (account, false)
            }
            let playlist = LiveTVGlassGroup.trimmed(input.playlistURL)
            let xmltv = LiveTVGlassGroup.trimmed(input.xmltvURL)
            if playlist.isEmpty && xmltv.isEmpty {
                return (renamed, true)
            }
            let account = Account(
                kind: "m3u", name: renamed.name,
                playlistURL: playlist.isEmpty ? (wasM3U ? existing.playlistURL : "") : playlist,
                username: nil, password: nil,
                customEPGURL: xmltv.isEmpty ? (wasM3U ? existing.customEPGURL : nil) : xmltv
            )
            return (account, false)
        }

        /// `ids` in stored order with `moving` moved `delta` places among the `cardIDs` subsequence; other ids keep
        /// their slots. Nil when there is nothing to move (unknown id, or either end).
        static func movingCard(ids: [String], cardIDs: Set<String>, moving: String, delta: Int) -> [String]? {
            var cards = ids.filter { cardIDs.contains($0) }
            guard let index = cards.firstIndex(of: moving) else { return nil }
            let target = index + delta
            guard target >= 0, target < cards.count, target != index else { return nil }
            cards.insert(cards.remove(at: index), at: target)
            var next = cards.makeIterator()
            return ids.map { cardIDs.contains($0) ? (next.next() ?? $0) : $0 }
        }

        /// Android moveFavouriteKey (livetv-core LiveTvFavouritesOrder.kt:12-22): `full` with `moved` put right
        /// before (delta -1) or after (+1) its visible neighbour; `full` unchanged at either end of `visible`, or
        /// when `moved` is not in both lists.
        static func movingFavourite(full: [String], visible: [String], moved: String, delta: Int) -> [String] {
            guard let visibleIndex = visible.firstIndex(of: moved), full.contains(moved) else { return full }
            let neighbourIndex = visibleIndex + delta
            guard neighbourIndex >= 0, neighbourIndex < visible.count else { return full }
            let neighbour = visible[neighbourIndex]
            var without = full
            if let movedIndex = without.firstIndex(of: moved) { without.remove(at: movedIndex) }
            guard let neighbourPosition = without.firstIndex(of: neighbour) else { return full }
            without.insert(moved, at: delta < 0 ? neighbourPosition : neighbourPosition + 1)
            return without
        }

        /// Favourites with an added-at time first, newest first (ties keep `order`), then the rest in `order`.
        static func newestFirst(_ order: [String], addedAt: [String: Int64]) -> [String] {
            let timed = order.enumerated().compactMap { entry -> (offset: Int, key: String, ms: Int64)? in
                guard let ms = addedAt[entry.element] else { return nil }
                return (entry.offset, entry.element, ms)
            }
            let sorted = timed.sorted { lhs, rhs in lhs.ms == rhs.ms ? lhs.offset < rhs.offset : lhs.ms > rhs.ms }
            return sorted.map(\.key) + order.filter { addedAt[$0] == nil }
        }
    }
}
