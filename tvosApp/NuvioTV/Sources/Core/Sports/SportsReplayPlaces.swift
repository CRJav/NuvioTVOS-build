import Foundation

/// Where a replay was left. Seconds.
struct SportsReplayPlace: Codable, Hashable, Sendable {
    let position: Double
    let duration: Double
    let date: Date
}

/// Where this profile left its replays, by `SportsReplay.placeKey`. In the profile's suite only, not synced.
struct SportsReplayPlaces {
    private static let maxCount = 50
    private static let finishedShare = 0.9
    private static let shortestPosition = 10.0

    let defaults: UserDefaults

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
    }

    func place(for key: String) -> SportsReplayPlace? { load()[key] }

    /// Close to the end forgets the place; the first seconds change nothing.
    func note(_ key: String, position: Double, duration: Double, now: Date) {
        guard position.isFinite, duration.isFinite, position > 0, duration > 0 else { return }
        var places = load()
        if position >= duration * Self.finishedShare {
            guard places.removeValue(forKey: key) != nil else { return }
        } else {
            guard position >= Self.shortestPosition else { return }
            places[key] = SportsReplayPlace(position: position, duration: duration, date: now)
        }
        // The key decides between equal dates, so that the same ones always stay.
        let newest = places.sorted { ($0.value.date, $0.key) > ($1.value.date, $1.key) }.prefix(Self.maxCount)
        LiveTVGlassStores.saveJSON(
            Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) }), isEmpty: newest.isEmpty,
            key: LiveTVGlassStores.sportsReplayPlacesKey, defaults: defaults
        )
    }

    private func load() -> [String: SportsReplayPlace] {
        LiveTVGlassStores.loadJSON(
            [String: SportsReplayPlace].self, key: LiveTVGlassStores.sportsReplayPlacesKey, defaults: defaults
        ) ?? [:]
    }
}
