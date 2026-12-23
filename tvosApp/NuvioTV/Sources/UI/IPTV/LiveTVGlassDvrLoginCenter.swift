import Combine
import CryptoKit
import Foundation

// The one owner of the saved Dispatcharr recording login (2.4 T7): Android `LiveTvDvrRepository`'s login, auto-delete
// and refresh parts (`A/livetv/data/dvr/LiveTvDvrRepository.kt` at f017f4c63, `:111,150-232,300-361,455-466,486-495`).
// Every write to `LiveTVGlassDvrLoginStore` goes through here and posts `.liveTVGlassDvrLoginDidChange` (C0013).
// Nothing writes or calls the network while the profile's Live TV switch is off. Never logs a credential.

extension Notification.Name {
    /// Posted on main, object nil (the login is device-wide), after every successful save, rule change and removal.
    static let liveTVGlassDvrLoginDidChange = Notification.Name("nuvio.tv.livetv.glass.dvrLoginDidChange")
}

@MainActor
final class LiveTVGlassDvrLoginCenter: ObservableObject {
    static let shared = LiveTVGlassDvrLoginCenter()

    /// Android `AUTO_DELETE_INTERVAL_MS` (`:111`): the saved rule runs on its own at most this often.
    static let autoDeleteIntervalMs: Int64 = 6 * 60 * 60_000

    @Published private(set) var login: LiveTVGlassDvrLogin?

    /// The saved rule; keep forever without a login.
    var autoDeleteRule: LiveTVGlassDvrAutoDeleteRule { login?.rule ?? .keepForever }

    /// One client per login (Android `cachedClient`); the key is a SHA-256 digest, never the password in clear.
    private var cachedClient: (key: String, client: LiveTVGlassDvrClient)?
    /// Android `lastAutoDeleteEpochMs`; read and set only inside a serialized pass.
    private var lastAutoDeleteEpochMs: Int64 = 0
    /// The last queued auto-delete pass (Android `autoDeleteMutex`): each pass waits for the one before it.
    private var autoDeleteTail: Task<Void, Never>?
    private var loginObserver: AnyCancellable?

    private init() {
        login = LiveTVGlassDvrLoginStore.load()
        loginObserver = NotificationCenter.default.publisher(for: .liveTVGlassDvrLoginDidChange)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            }
    }

    /// Re-reads the saved login from the store.
    func reload() {
        let stored = LiveTVGlassDvrLoginStore.load()
        if stored != login { login = stored }
    }

    // MARK: - Login (Android `:209-225`)

    /// Android `checkAndSaveLogin` (`:209-220`): checks token, Admin level and the recordings list, and saves only
    /// when every check passed. A failure leaves any saved login untouched.
    func checkAndSave(
        serverAddress: String,
        username: String,
        password: String,
        profileID: String?,
        nowEpochMs: Int64
    ) async -> Result<LiveTVGlassDvrLoginCheck, LiveTVGlassDvrError> {
        guard let serverUrl = LiveTVGlassDvr.normalizeServerUrl(serverAddress) else { return .failure(.invalidServerUrl) }
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return .failure(.switchOff) }
        let user = LiveTVGlassDvr.trimmed(username)
        let candidateLogin = LiveTVGlassDvrLogin(serverUrl: serverUrl, username: user, password: password, verifiedAtEpochMs: nowEpochMs)
        let candidate = LiveTVGlassDvrClient(login: candidateLogin, profileID: profileID)
        let result = await candidate.verifyAdminLogin()
        guard case .success = result else { return result }
        do {
            try LiveTVGlassDvrLoginStore.save(candidateLogin, profileID: profileID)
        } catch LiveTVGlassDvrLoginStoreError.switchOff {
            return .failure(.switchOff)
        } catch {
            return .failure(.storeFailed)
        }
        cachedClient = (Self.clientKey(serverUrl: serverUrl, username: user, password: password, profileID: profileID), candidate)
        reload()
        postChange()
        return result
    }

    /// Android `removeLogin` (`:222-225`): local only, no server call. Switch off or a Keychain failure: nothing changes.
    func removeLogin(profileID: String?) {
        do {
            try LiveTVGlassDvrLoginStore.clear(profileID: profileID)
        } catch {
            return
        }
        cachedClient = nil
        login = nil
        postChange()
    }

    /// Android `setAutoDeleteRule` (`:304`). Switch off, no login or a Keychain failure: nothing changes.
    func setAutoDeleteRule(_ rule: LiveTVGlassDvrAutoDeleteRule, profileID: String?) {
        guard login != nil else { return }
        do {
            try LiveTVGlassDvrLoginStore.setAutoDeleteRule(rule, profileID: profileID)
        } catch {
            return
        }
        reload()
        postChange()
    }

    // MARK: - Server calls (Android `:227-228,307-311,455-456`)

    func listRecordings(profileID: String?) async -> Result<[LiveTVGlassDvrRecording], LiveTVGlassDvrError> {
        await withClient(profileID: profileID) { await $0.listRecordings() }
    }

    /// Android `recordingFolder` (`:307-311`): where Dispatcharr writes recordings, read from their file paths.
    func recordingFolder(profileID: String?) async -> Result<String?, LiveTVGlassDvrError> {
        await listRecordings(profileID: profileID).map { LiveTVGlassDvr.recordingFolder($0) }
    }

    /// Android `refreshFromProvider` (`:455-456`): Dispatcharr's `POST /api/m3u/refresh/`.
    func refreshFromProvider(profileID: String?) async -> Result<String, LiveTVGlassDvrError> {
        await withClient(profileID: profileID) { await $0.refreshAllPlaylists() }
    }

    // MARK: - Auto-delete (Android `:313-361`)

    /// Android `applyAutoDelete` (`:327-330`): applies `rule` now (Settings' confirmation, before the rule is saved).
    /// Returns how many this pass deleted; a recording already gone is not counted and a failed delete is skipped.
    /// Fails only when the list can't be read.
    func applyAutoDelete(rule: LiveTVGlassDvrAutoDeleteRule, profileID: String?, nowEpochMs: Int64) async -> Result<Int, LiveTVGlassDvrError> {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return .failure(.switchOff) }
        return await serializedAutoDelete { center in
            center.lastAutoDeleteEpochMs = nowEpochMs
            return await center.autoDeleteLocked(rule: rule, profileID: profileID, nowEpochMs: nowEpochMs)
        }
    }

    /// Android `applyAutoDeleteIfDue` (`:337-343`): the saved rule, at most once per `autoDeleteIntervalMs`, when
    /// Live TV opens. A second caller waits for the running pass, then sees its timestamp and does nothing.
    func applyAutoDeleteIfDue(profileID: String?, nowEpochMs: Int64) async {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return }
        _ = await serializedAutoDelete { center -> Result<Int, LiveTVGlassDvrError> in
            guard nowEpochMs - center.lastAutoDeleteEpochMs >= Self.autoDeleteIntervalMs else { return .success(0) }
            center.lastAutoDeleteEpochMs = nowEpochMs
            return await center.autoDeleteLocked(rule: center.autoDeleteRule, profileID: profileID, nowEpochMs: nowEpochMs)
        }
    }

    /// Android `autoDeleteLocked` (`:346-361`): keep forever or no login -> 0 with no network call.
    /// 2.4 T14 (R1-10): the whole pass uses one client and its login identity; a login, server or profile change
    /// (or the switch going off) stops it before the next delete, so no id from one server is deleted on another.
    private func autoDeleteLocked(rule: LiveTVGlassDvrAutoDeleteRule, profileID: String?, nowEpochMs: Int64) async -> Result<Int, LiveTVGlassDvrError> {
        if rule == .keepForever { return .success(0) }
        guard let pass = boundClient(profileID: profileID) else { return .success(0) }
        let recordings: [LiveTVGlassDvrRecording]
        switch await pass.client.listRecordings() {
        case .failure(let error): return .failure(error)
        case .success(let list): recordings = list
        }
        var deleted = 0
        for recording in LiveTVGlassDvr.recordingsToAutoDelete(recordings, rule: rule, nowEpochMs: nowEpochMs) {
            guard LiveTVGlassSwitch.isOn(profileID: profileID), clientIdentity(profileID: profileID) == pass.key else { break }
            let result = await pass.client.deleteRecordingReportingGone(recording.id)
            if case .success(true) = result { deleted += 1 }
        }
        return .success(deleted)
    }

    /// Runs `body` after every pass queued before it has finished (main-actor stand-in for Android's `Mutex`).
    private func serializedAutoDelete(
        _ body: @escaping @MainActor (LiveTVGlassDvrLoginCenter) async -> Result<Int, LiveTVGlassDvrError>
    ) async -> Result<Int, LiveTVGlassDvrError> {
        let previous = autoDeleteTail
        let pass = Task { @MainActor () -> Result<Int, LiveTVGlassDvrError> in
            await previous?.value
            return await body(self)
        }
        autoDeleteTail = Task { _ = await pass.value }
        return await pass.value
    }

    // MARK: - Client (Android `:486-495`)

    /// No saved login -> `.authFailed`; the client is reused while server, username, password and profile match.
    func withClient<T: Sendable>(
        profileID: String?,
        _ block: (LiveTVGlassDvrClient) async -> Result<T, LiveTVGlassDvrError>
    ) async -> Result<T, LiveTVGlassDvrError> {
        guard let bound = boundClient(profileID: profileID) else { return .failure(.authFailed) }
        return await block(bound.client)
    }

    /// The saved login's client for `profileID` (cached, else made and cached) with its identity key; nil without a
    /// login. 2.4 T14 (R1-10): a caller that spans awaits keeps the key and compares it with `clientIdentity`.
    private func boundClient(profileID: String?) -> (key: String, client: LiveTVGlassDvrClient)? {
        guard let key = clientIdentity(profileID: profileID), let login else { return nil }
        if let cachedClient, cachedClient.key == key { return cachedClient }
        let client = LiveTVGlassDvrClient(login: login, profileID: profileID)
        cachedClient = (key, client)
        return (key, client)
    }

    /// The identity a client is bound to: the saved login's server, username, password and the profile, as an opaque
    /// digest (never the password in clear); nil without a login. Equal identities = the same server and login.
    func clientIdentity(profileID: String?) -> String? {
        guard let login else { return nil }
        return Self.clientKey(serverUrl: login.serverUrl, username: login.username, password: login.password, profileID: profileID)
    }

    /// SHA-256 of the login's fields and the profile (a client checks its own profile's switch); never the password in clear.
    private static func clientKey(serverUrl: String, username: String, password: String, profileID: String?) -> String {
        let text = [serverUrl, username, password, profileID ?? ""].joined(separator: "\u{0}")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func postChange() {
        NotificationCenter.default.post(name: .liveTVGlassDvrLoginDidChange, object: nil)
    }

    // MARK: - Providers (Android `:150-195`)

    /// Android `suggestedServerAddress` (`:172-195`): the login dialog's server placeholder. The first Xtream source's
    /// normalized playlist URL, or an M3U source whose normalized playlist URL exists and whose sample stream URL has a
    /// Dispatcharr channel uuid. Nil when none. Reads the lineup cache: call off main.
    nonisolated static func suggestedServerAddress(profileID: String, sources: [IPTVSource]) -> String? {
        for source in sources {
            switch source.kind {
            case .xtream:
                if let normalized = LiveTVGlassDvr.normalizeServerUrl(source.playlistURL) { return normalized }
            case .m3u:
                guard let normalized = LiveTVGlassDvr.normalizeServerUrl(source.playlistURL),
                      let sample = sampleStreamURL(profileID: profileID, source: source),
                      LiveTVGlassDvr.channelUuid(fromStreamURL: sample) != nil else { continue }
                return normalized
            case .stalker, .addon:
                continue
            }
        }
        return nil
    }

    /// Android `channelDao.firstChannelWithStreamUrl`: the first cached channel's stream URL, nil without a cached lineup.
    nonisolated static func sampleStreamURL(profileID: String, source: IPTVSource) -> String? {
        IPTVLineupDiskCache.shared.loadLineup(profileID: profileID, source: source)?.snapshot.channels.first?.streamURL.absoluteString
    }

    /// Android `observeRecordableProviderIds` (`:153-167`) for one read: `LiveTVGlassDvrGate` with the cached sample URL.
    nonisolated static func recordableProviderIDs(profileID: String, sources: [IPTVSource], login: LiveTVGlassDvrLogin?) -> Set<UUID> {
        LiveTVGlassDvrGate.recordableProviderIDs(profileID: profileID, sources: sources, login: login) { source in
            sampleStreamURL(profileID: profileID, source: source)
        }
    }
}
