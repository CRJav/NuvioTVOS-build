import Foundation

/// What a source group is, for the order of the source list with "Nuvio Home Live TV" on (2.5 T8, R986).
enum StreamSourceKind: Int, Sendable {
    case aioStreams, downloads, networkShares, jellyfin, emby, plex, providerFilms, iptvPortal, addon
    /// Plugins and anything unknown: behind the libraries like `addon`, but never in AIOStreams' place.
    case other
}

/// The group a source came from. Set only on lists handed on with the Live TV switch on (`StreamSourceOrder.stamped`).
/// Never stored: an add-on's group id holds its address.
struct StreamOrigin: Equatable, Sendable {
    let groupID: String
    let kind: StreamSourceKind
    /// Its group's place in the source list.
    let place: Int
}

/// The one order of the source list, its buttons and the player's own list with "Nuvio Home Live TV" on. Automatic play
/// reads the repository's order instead, which this never changes.
enum StreamSourceOrder {
    static let portalGroupID = "local.iptv.vod"
    private static let providerPrefix = portalGroupID + "."

    /// The group of one provider's films.
    static func providerGroupID(_ sourceID: UUID) -> String { providerPrefix + sourceID.uuidString.lowercased() }

    /// Whether a group holds copies from a Live TV provider: its films, or "IPTV Portal".
    static func isProviderGroup(_ groupID: String) -> Bool {
        groupID == portalGroupID || groupID.hasPrefix(providerPrefix)
    }

    /// Whether an add-on is AIOStreams, by its manifest. Its address is never looked at.
    static func isAIOStreams(manifestID: String, manifestName: String?) -> Bool {
        [manifestID, manifestName ?? ""].contains { $0.range(of: "aiostreams", options: .caseInsensitive) != nil }
    }

    static func kind(of group: AddonStreamGroup) -> StreamSourceKind {
        if group.isAIOStreams { return .aioStreams }
        switch group.addonId {
        case "local.downloads": return .downloads
        case "local.smb": return .networkShares
        case "local.jellyfin": return .jellyfin
        case "local.emby": return .emby
        case "local.plex": return .plex
        case portalGroupID: return .iptvPortal
        case let id where id.hasPrefix(providerPrefix): return .providerFilms
        case let id where id.hasPrefix("addon:"): return .addon
        default: return .other
        }
    }

    /// AIOStreams (the first add-on when there is none), the viewer's libraries, the providers, then the rest in the order given.
    static func ordered(_ groups: [AddonStreamGroup]) -> [AddonStreamGroup] {
        order(of: groups).map { groups[$0] }
    }

    /// The same groups in the same order, each source with its origin.
    static func stamped(_ groups: [AddonStreamGroup]) -> [AddonStreamGroup] {
        var result = groups
        for (place, index) in order(of: groups).enumerated() {
            let origin = StreamOrigin(groupID: groups[index].addonId, kind: kind(of: groups[index]), place: place)
            for stream in result[index].streams.indices { result[index].streams[stream].origin = origin }
        }
        return result
    }

    /// A flat list of stamped sources, cut into its groups in list order. Sources without an origin come last.
    static func sections(_ streams: [NuvioStream]) -> [[NuvioStream]] {
        Dictionary(grouping: streams) { $0.origin?.place ?? Int.max }
            .sorted { $0.key < $1.key }
            .map(\.value)
    }

    private static func order(of groups: [AddonStreamGroup]) -> [Int] {
        let kinds = groups.map(kind)
        let lead = kinds.contains(.aioStreams) ? nil : kinds.firstIndex(of: .addon)
        let ranks = kinds.indices.map { index -> Int in
            if index == lead { return StreamSourceKind.aioStreams.rawValue }
            return min(kinds[index].rawValue, StreamSourceKind.addon.rawValue)
        }
        return groups.indices.sorted { (ranks[$0], $0) < (ranks[$1], $1) }
    }
}
