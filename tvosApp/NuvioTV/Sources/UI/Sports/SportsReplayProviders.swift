import Foundation
import SportsCore

extension SportsScreenModel {
    convenience init(profileID: String, loadedCache: IPTVLiveView.LoadedCache) {
        self.init(
            data: SportsData(profileID: profileID, fightReplays: { categories in
                // Made for every read, so that it has the providers as they are then. Reads the Keychain.
                let reader = await Task.detached(priority: .userInitiated) { SportsReplayReader(profileID: profileID) }.value
                return (try? await reader.fightReplays(categories)) ?? []
            }),
            channels: SportsChannels(profileID: profileID, loadedCache: loadedCache),
            recorder: SportsCenterRecorder(profileID: profileID)
        )
    }
}

/// The app's side of `SportsReplayReader`: the profile's providers and the Xtream client.
extension SportsReplayReader {
    /// The providers as they are now; none with the profile's Live TV switch off or when the list can't be read. Any thread.
    init(profileID: String, client: IPTVXtreamClient = IPTVXtreamClient()) {
        let sources = Self.sources(profileID: profileID)
        let replays = LiveTVGlassReplaysStore(profileID: profileID)
        var accounts: [UUID: IPTVXtreamCredentials] = [:]
        for source in sources { accounts[source.id] = Self.credentials(of: source) }
        self.init(
            providers: sources.map { source in
                let isOn = replays?.isOn(sourceID: source.id) != false
                return SportsReplayProvider(
                    id: source.id, name: source.name, server: accounts[source.id]?.server,
                    replays: source.kind != .xtream ? .none : isOn ? .on : .off
                )
            },
            listFolders: { [accounts] id in
                guard let account = accounts[id] else { throw IPTVXtreamError.invalidConfiguration }
                return try await client.loadVODFolders(credentials: account).map { (id: $0.id, name: $0.name) }
            },
            listFilms: { [accounts] id, folderID in
                guard let account = accounts[id] else { throw IPTVXtreamError.invalidConfiguration }
                do {
                    return try await client.loadVODFolderFilms(credentials: account, folderID: folderID).map {
                        SportsReplayFilm(
                            streamID: $0.streamID, title: $0.name, containerExtension: $0.containerExtension, added: $0.added
                        )
                    }
                } catch IPTVXtreamError.tooLarge {
                    throw SportsReplayFolderTooLarge()
                }
            },
            log: { PlaybackDiagnosticLogStore.shared.append(source: "Sports", message: $0) }
        )
    }

    /// Nil for a provider that isn't an Xtream account.
    static func credentials(of source: IPTVSource) -> IPTVXtreamCredentials? {
        guard source.kind == .xtream, let server = URL(string: source.playlistURL),
              let username = source.username, let password = source.password else { return nil }
        return IPTVXtreamCredentials(
            server: server, username: username, password: password, output: source.xtreamOutput, userAgent: source.customUserAgent
        )
    }

    /// Every provider that is turned on, of any kind, in the viewer's order.
    private static func sources(profileID: String) -> [IPTVSource] {
        guard LiveTVGlassSwitch.isOn(profileID: profileID),
              let sources = try? IPTVSourceStore().load(profileID: profileID).filter(\.isEnabled) else { return [] }
        let ids = sources.map(\.id.uuidString)
        let order = SportsSettingsStore(profileID: profileID)?.providerOrder(for: ids) ?? ids
        return order.compactMap { id in sources.first { $0.id.uuidString == id } }
    }
}
