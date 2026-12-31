import Foundation

/// Where this Apple TV finds the prepared film list of a server. Both values stay on this device, for all profiles: they
/// are never synced.
struct IPTVFilmServerStore {
    static let addressesKey = "nuvio.tv.livetv.films.addresses.v1"
    static let recordingServerKey = "nuvio.tv.livetv.films.recordingServer.v1"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// The folder of the server's film list, or nil when none was typed in.
    func address(forServer server: String) -> String? {
        LiveTVGlassDvr.normalizeServerUrl(server).flatMap { addresses[$0] }
    }

    /// A blank text removes the entry. False when the server or the text is unreadable; nothing changes then.
    func setAddress(_ typed: String?, forServer server: String) -> Bool {
        guard let key = LiveTVGlassDvr.normalizeServerUrl(server) else { return false }
        var all = addresses
        if IPTVFilmText.isBlank(typed ?? "") {
            all[key] = nil
        } else {
            guard let address = IPTVFilmAddress.normalized(typed ?? "") else { return false }
            all[key] = address
        }
        guard let data = try? JSONEncoder().encode(all) else { return false }
        defaults.set(data, forKey: Self.addressesKey)
        return true
    }

    /// The server of the recording login. Kept after the login is gone: its films still must not be asked for directly.
    func rememberRecordingServer(_ server: String) {
        guard let server = LiveTVGlassDvr.normalizeServerUrl(server) else { return }
        defaults.set(server, forKey: Self.recordingServerKey)
    }

    var recordingServer: String? { defaults.string(forKey: Self.recordingServerKey) }

    private var addresses: [String: String] {
        defaults.data(forKey: Self.addressesKey)
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }
}

/// The address of a prepared film list: a folder with two files in it.
enum IPTVFilmAddress {
    static let listName = "movies-v1.json.gz"
    static let companionName = "movies-tmdb-v1.json.gz"

    /// The folder of a typed address, without a slash at the end. Http when no scheme was typed. Nil when it is unreadable,
    /// not http(s), or has a user or a password in it.
    static func normalized(_ typed: String) -> String? {
        let text = IPTVFilmText.trimmed(typed)
        guard !text.isEmpty,
              var parts = URLComponents(string: text.contains("://") ? text : "http://\(text)"),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty, !host.contains("%"), !host.contains(where: \.isWhitespace),
              parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = scheme
        parts.query = nil
        parts.fragment = nil
        var path = parts.percentEncodedPath
        if path.lowercased().hasSuffix(".json.gz") {
            path = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
        }
        while path.hasSuffix("/") { path.removeLast() }
        parts.percentEncodedPath = path
        return parts.string
    }

    static func files(folder: String) -> (list: URL, companion: URL)? {
        guard let folder = normalized(folder),
              let list = URL(string: "\(folder)/\(listName)"),
              let companion = URL(string: "\(folder)/\(companionName)") else { return nil }
        return (list, companion)
    }
}

/// Where a provider's films come from.
enum IPTVFilmRoute: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Not an Xtream provider: it has no film list.
    case none
    /// The prepared list in this folder.
    case list(folder: String)
    /// The recording server, but no address for its list yet. It is never asked itself: it would have to build its whole
    /// answer in memory.
    case noAddress
    /// The server's own `get_vod_streams`.
    case serverList

    static func route(
        kind: IPTVSource.Kind,
        server: String,
        address: String?,
        recordingServer: String?
    ) -> IPTVFilmRoute {
        guard kind == .xtream else { return .none }
        if let address { return .list(folder: address) }
        if let host = host(of: server), host == recordingServer.flatMap(host(of:)) { return .noAddress }
        return .serverList
    }

    var mayAskServer: Bool { self == .serverList }

    /// Never shows the address.
    var description: String {
        switch self {
        case .none: return "none"
        case .list: return "list"
        case .noAddress: return "noAddress"
        case .serverList: return "serverList"
        }
    }

    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }

    /// Port and scheme do not matter: it is the same machine.
    private static func host(of server: String) -> Substring? {
        guard let hostAndPort = LiveTVGlassSourcesMatching.serverHostPort(server),
              let colon = hostAndPort.lastIndex(of: ":") else { return nil }
        return hostAndPort[..<colon]
    }
}
