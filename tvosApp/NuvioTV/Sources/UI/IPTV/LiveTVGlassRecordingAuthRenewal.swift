import Foundation
import Combine
import AetherEngine

/// 2.4 T19 (review 2 R2-2): renews a glass DVR recording's `Authorization` header while it plays. The header handed
/// to the player at Play (`LiveTVGlassRecordingsModel.play`) can be up to 25 of its 30 minutes old; Android's
/// interceptor adds a current one per request instead. Here the engine reports a refused header set
/// (`AetherEngine.sourceAuthorizationRefused`, AE#792); this asks the saved login for a new value
/// (`authorizationValueAfterRejection`), rechecks the switch and the recording URL rule, and hands the set over with
/// `updateRequestHeaders` (a replace, so the other headers are kept), reloading at the playhead when the session fixed
/// its headers at load.
///
/// Only for an untracked session whose URL passes `LiveTVGlassDvrClient.isRecordingURL` against the saved login and
/// that carries `Authorization`, with the switch on; `make` returns nil for every other session. Header values are
/// never logged.
@MainActor
final class LiveTVGlassRecordingAuthRenewal {
    private static let logSource = "LiveTVGlassDvr"
    private static let authorizationKey = "Authorization"

    private let url: URL
    private let profileID: String?
    private weak var engine: AetherEngine?
    private var headers: [String: String]
    /// 2.4 T20 (R3-1): replaceable so a view model that adopts a parked renewal after PiP rebinds it to itself.
    var onHeadersRenewed: @MainActor ([String: String]) -> Void
    private var subscription: AnyCancellable?
    private var renewalTask: Task<Void, Never>?
    /// 2.4 T20 (R3-1): the renewal of a session kept through PiP after its view model was released; one at most.
    private static var parked: LiveTVGlassRecordingAuthRenewal?

    /// 2.4 T20 (R3-1): the header set as last renewed (the Play-time set until the first renewal).
    var currentHeaders: [String: String] { headers }

    /// 2.4 T20 (R3-1/R3-3): identity of the engine this renewal listens to; nil once that engine is gone.
    var engineIdentity: ObjectIdentifier? { engine.map(ObjectIdentifier.init) }

    /// 2.4 T20 (R3-3): true when `make` would return a renewal for this session given an Aether engine.
    static func isEligible(url: URL, headers: [String: String], isUntrackedPlayback: Bool, profileID: String?) -> Bool {
        isUntrackedPlayback
            && headers[authorizationKey] != nil
            && LiveTVGlassSwitch.isOn(profileID: profileID)
            && LiveTVGlassDvrClient.isRecordingURL(url, serverUrl: LiveTVGlassDvrLoginCenter.shared.login?.serverUrl)
    }

    /// 2.4 T20 (R3-1): keeps `renewal` alive while PiP plays without a view model; an older parked one is cancelled.
    static func park(_ renewal: LiveTVGlassRecordingAuthRenewal) {
        if let older = parked, older !== renewal { older.cancel() }
        parked = renewal
    }

    /// 2.4 T22 (R4-2): the PiP session ended without restore; a parked renewal is cancelled and dropped. No-op when
    /// nothing is parked (every session but a glass DVR recording in PiP).
    static func discardParked() {
        guard let renewal = parked else { return }
        parked = nil
        renewal.cancel()
    }

    /// 2.4 T20 (R3-1): the parked renewal when it listens to `engine`; else cancels it and returns nil.
    static func takeParked(for engine: AetherEngine?) -> LiveTVGlassRecordingAuthRenewal? {
        guard let renewal = parked else { return nil }
        parked = nil
        guard let engine, renewal.engineIdentity == ObjectIdentifier(engine) else {
            renewal.cancel()
            return nil
        }
        return renewal
    }

    /// 2.4 T20 (R3-3): cancels this renewal and returns one for `engine` with the same session and current headers
    /// (nil when `engine` is nil or the session no longer qualifies).
    func rebound(to engine: AetherEngine?) -> LiveTVGlassRecordingAuthRenewal? {
        cancel()
        return Self.make(
            url: url, headers: headers, isUntrackedPlayback: true, profileID: profileID,
            engine: engine, onHeadersRenewed: onHeadersRenewed
        )
    }

    /// A renewal for this session, or nil when it is not a glass DVR recording (switch-off identity).
    static func make(
        url: URL,
        headers: [String: String],
        isUntrackedPlayback: Bool,
        profileID: String?,
        engine: AetherEngine?,
        onHeadersRenewed: @escaping @MainActor ([String: String]) -> Void
    ) -> LiveTVGlassRecordingAuthRenewal? {
        // 2.4 T20 (R3-1): a new renewal ends a parked one (its PiP session was not restored).
        if let older = parked {
            older.cancel()
            parked = nil
        }
        guard let engine,
              isEligible(url: url, headers: headers, isUntrackedPlayback: isUntrackedPlayback, profileID: profileID)
        else { return nil }
        let renewal = LiveTVGlassRecordingAuthRenewal(
            url: url, profileID: profileID, engine: engine, headers: headers, onHeadersRenewed: onHeadersRenewed
        )
        renewal.subscription = engine.sourceAuthorizationRefused
            .receive(on: DispatchQueue.main)
            .sink { [weak renewal] status in
                MainActor.assumeIsolated { renewal?.handleRefusal(status: status) }
            }
        return renewal
    }

    private init(
        url: URL,
        profileID: String?,
        engine: AetherEngine,
        headers: [String: String],
        onHeadersRenewed: @escaping @MainActor ([String: String]) -> Void
    ) {
        self.url = url
        self.profileID = profileID
        self.engine = engine
        self.headers = headers
        self.onHeadersRenewed = onHeadersRenewed
    }

    /// Stops listening and drops a renewal in flight (player stop, shutdown, a new load).
    func cancel() {
        subscription?.cancel()
        subscription = nil
        renewalTask?.cancel()
        renewalTask = nil
    }

    private func handleRefusal(status: Int) {
        PlaybackDiagnosticLogStore.shared.append(source: Self.logSource, message: "recording auth refused http=\(status) renewing")
        renewalTask?.cancel()
        renewalTask = Task { @MainActor [weak self] in
            await self?.renew()
        }
    }

    private func renew() async {
        guard let rejected = headers[Self.authorizationKey] else { return }
        let url = self.url
        let profileID = self.profileID
        let result = await LiveTVGlassDvrLoginCenter.shared.withClient(profileID: profileID) {
            client -> Result<String, LiveTVGlassDvrError> in
            guard LiveTVGlassDvrClient.isRecordingURL(url, serverUrl: client.serverBaseUrl) else {
                return .failure(.invalidServerUrl)
            }
            return await client.authorizationValueAfterRejection(rejected)
        }
        guard !Task.isCancelled, let engine else { return }
        guard case .success(let value) = result else {
            PlaybackDiagnosticLogStore.shared.append(source: Self.logSource, message: "recording auth renewal failed")
            return
        }
        // The switch or the saved login may have changed during the login: recheck both before the header exists.
        guard LiveTVGlassSwitch.isOn(profileID: profileID),
              LiveTVGlassDvrClient.isRecordingURL(url, serverUrl: LiveTVGlassDvrLoginCenter.shared.login?.serverUrl)
        else {
            PlaybackDiagnosticLogStore.shared.append(source: Self.logSource, message: "recording auth renewal dropped switch-or-url")
            return
        }
        var renewed = headers
        renewed[Self.authorizationKey] = value
        headers = renewed
        onHeadersRenewed(renewed)
        let outcome = engine.updateRequestHeaders(renewed)
        PlaybackDiagnosticLogStore.shared.append(source: Self.logSource, message: "recording auth renewed outcome=\(outcome)")
        if outcome == .installedForNextRebuild {
            do {
                try await engine.reloadAtCurrentPosition()
            } catch {
                PlaybackDiagnosticLogStore.shared.append(source: Self.logSource, message: "recording auth reload failed")
            }
        }
    }
}
