import Foundation

/// 2.5 T6: which providers' films must not be asked for with `get_vod_categories` and `get_vod_streams`: those with a
/// prepared list, and the recording server, which would build its whole answer in memory.
enum LiveTVGlassFilmServers {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hasReadLogin = false

    /// Remembers the server of the saved recording login, once per process. Any thread; a second caller waits until the
    /// first is done. Only for a profile with the Live TV switch on. False when the login could not be read: which server
    /// is the recording server is not known then, so no server may be asked for its films.
    static func rememberSavedLogin() -> Bool {
        lock.withLock {
            if !hasReadLogin {
                hasReadLogin = rememberLogin(in: LiveTVGlassDvrKeychainStorage(), servers: IPTVFilmServerStore())
            }
            return hasReadLogin
        }
    }

    /// False when the Keychain could not be read: worth another try later.
    static func rememberLogin(in storage: LiveTVGlassDvrLoginStorage, servers: IPTVFilmServerStore) -> Bool {
        do {
            guard let data = try storage.read() else { return true }
            if let login = try? JSONDecoder().decode(LiveTVGlassDvrLogin.self, from: data) {
                servers.rememberRecordingServer(login.serverUrl)
            }
            return true
        } catch {
            return false
        }
    }

    /// Home's and Search's rule (`IPTVVODLibraryIndex`). With the switch off it answers before it reads anything else.
    static func skipsFilms(
        of source: IPTVSource,
        profileID: String,
        servers: IPTVFilmServerStore = .init(),
        rememberLogin: () -> Bool = rememberSavedLogin
    ) -> Bool {
        guard LiveTVGlassSwitch.isOn(profileID: profileID), source.kind == .xtream else { return false }
        guard rememberLogin() else { return true }
        return !route(of: source, servers: servers).mayAskServer
    }

    static func route(of source: IPTVSource, servers: IPTVFilmServerStore) -> IPTVFilmRoute {
        IPTVFilmRoute.route(
            kind: source.kind,
            server: source.playlistURL,
            address: servers.address(forServer: source.playlistURL),
            recordingServer: servers.recordingServer
        )
    }
}
