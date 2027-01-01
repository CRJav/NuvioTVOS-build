import Foundation
import SportsCore

/// The Sports settings of a profile, read at one moment.
struct SportsSettings: Hashable, Sendable {
    var followedTeams: [FollowedSportsTeam] = []
    /// Poster keys.
    var starredSports: Set<String> = []
    /// League keys.
    var starredSoccerLeagues: Set<String> = []
    var showsScoreSpoilers = false
    var choosesChannelOnClick = false
    /// Source ids as last ordered; `providerOrder(for:)` fits them to the providers there are.
    var providerOrder: [String] = []
    var homeCity = ""

    /// The providers in the viewer's order, then those added since in the order given (that of the provider list).
    /// A removed provider is left out.
    func providerOrder(for sourceIDs: [String]) -> [String] {
        let stored = providerOrder.filter(sourceIDs.contains)
        return stored + sourceIDs.filter { !stored.contains($0) }
    }

    /// The order with `id` one place up (-1) or down (1); nil at that end, or when there is no such provider.
    func providerOrder(for sourceIDs: [String], moving id: String, by step: Int) -> [String]? {
        var order = providerOrder(for: sourceIDs)
        guard let from = order.firstIndex(of: id), order.indices.contains(from + step) else { return nil }
        order.swapAt(from, from + step)
        return order
    }
}

/// The Sports settings in the profile's suite, under the keys of `LiveTVGlassStores` (which forgets them with the profile).
/// An empty or default value removes its key. A setter that changes something posts `didChange` once; any other does nothing.
struct SportsSettingsStore {
    /// Object: the profile id (String). `SportsSessionMemory` posts it too. Posted on the thread of the change.
    static let didChange = Notification.Name("SportsSettingsDidChange")

    let defaults: UserDefaults
    let profileID: String

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
        self.profileID = profileID
    }

    func load() -> SportsSettings {
        SportsSettings(
            followedTeams: followedTeams,
            starredSports: starredSports,
            starredSoccerLeagues: starredSoccerLeagues,
            showsScoreSpoilers: showsScoreSpoilers,
            choosesChannelOnClick: choosesChannelOnClick,
            providerOrder: storedProviderOrder,
            homeCity: homeCity
        )
    }

    var followedTeams: [FollowedSportsTeam] {
        [FollowedSportsTeam](storedText: defaults.string(forKey: LiveTVGlassStores.sportsFollowedTeamsKey))
    }

    var starredSports: Set<String> { Set(list(LiveTVGlassStores.sportsStarredSportsKey)) }

    var starredSoccerLeagues: Set<String> { Set(list(LiveTVGlassStores.sportsStarredSoccerLeaguesKey)) }

    var showsScoreSpoilers: Bool { defaults.object(forKey: LiveTVGlassStores.sportsShowScoreSpoilersKey) as? Bool ?? false }

    /// Off unlike Android, where a click opens the list of channels first.
    var choosesChannelOnClick: Bool {
        defaults.object(forKey: LiveTVGlassStores.sportsChooseChannelOnClickKey) as? Bool ?? false
    }

    var homeCity: String { defaults.string(forKey: LiveTVGlassStores.sportsHomeCityKey) ?? "" }

    /// `SportsSettings.providerOrder(for:)` of what is stored now.
    func providerOrder(for sourceIDs: [String]) -> [String] {
        SportsSettings(providerOrder: storedProviderOrder).providerOrder(for: sourceIDs)
    }

    func setFollowedTeams(_ teams: [FollowedSportsTeam]) {
        guard teams != followedTeams else { return }
        store(teams.isEmpty ? nil : teams.storedText, LiveTVGlassStores.sportsFollowedTeamsKey)
    }

    func setStarredSports(_ keys: Set<String>) {
        guard keys != starredSports else { return }
        storeList(keys.sorted(), LiveTVGlassStores.sportsStarredSportsKey)
    }

    func setStarredSoccerLeagues(_ keys: Set<String>) {
        guard keys != starredSoccerLeagues else { return }
        storeList(keys.sorted(), LiveTVGlassStores.sportsStarredSoccerLeaguesKey)
    }

    func setShowsScoreSpoilers(_ on: Bool) {
        guard on != showsScoreSpoilers else { return }
        store(on ? true : nil, LiveTVGlassStores.sportsShowScoreSpoilersKey)
    }

    func setChoosesChannelOnClick(_ on: Bool) {
        guard on != choosesChannelOnClick else { return }
        store(on ? true : nil, LiveTVGlassStores.sportsChooseChannelOnClickKey)
    }

    /// An empty order goes back to that of the provider list.
    func setProviderOrder(_ sourceIDs: [String]) {
        var seen = Set<String>()
        let order = sourceIDs.filter { seen.insert($0).inserted }
        guard order != storedProviderOrder else { return }
        storeList(order, LiveTVGlassStores.sportsProviderOrderKey)
    }

    func setHomeCity(_ city: String) {
        let city = city.trimmingCharacters(in: .whitespacesAndNewlines)
        guard city != homeCity else { return }
        store(city.isEmpty ? nil : city, LiveTVGlassStores.sportsHomeCityKey)
    }

    private var storedProviderOrder: [String] { list(LiveTVGlassStores.sportsProviderOrderKey) }

    private func list(_ key: String) -> [String] {
        LiveTVGlassStores.loadJSON([String].self, key: key, defaults: defaults) ?? []
    }

    private func storeList(_ list: [String], _ key: String) {
        LiveTVGlassStores.saveJSON(list, isEmpty: list.isEmpty, key: key, defaults: defaults)
        postChange()
    }

    private func store(_ value: Any?, _ key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        postChange()
    }

    private func postChange() {
        NotificationCenter.default.post(name: Self.didChange, object: profileID)
    }
}
