import AetherEngine
import Foundation

/// A film copy of a Live TV provider that is being played, read from its address alone.
struct IPTVFilmPlayedCopy: Equatable, Sendable {
    let sourceID: UUID
    let providerName: String
    let filmID: String
    /// The copy asked for (`IPTVFilmCopies.address`); nil for a film without copies.
    let accountID: Int?
    let copyStreamID: String?

    /// Nil for any other address, and always with the switch off (`eligibleSources` is empty then). The address holds the
    /// login: never log it.
    static func of(_ address: String, profileID: String? = ProfileSettings.activeProfileID) -> Self? {
        // First, so that no other film reads the providers.
        guard address.contains("/movie/"), let profileID, !profileID.isEmpty else { return nil }
        return match(address, in: LiveTVGlassFilmRefresher.eligibleSources(profileID: profileID).compactMap { source in
            guard let server = URL(string: source.playlistURL),
                  let username = source.username, let password = source.password else { return nil }
            return (source.id, source.name, IPTVXtreamCredentials(server: server, username: username, password: password))
        })
    }

    /// The address is built again for each provider, so it is recognised exactly as `vodURL` writes it.
    static func match(_ address: String, in providers: [(id: UUID, name: String, credentials: IPTVXtreamCredentials)]) -> Self? {
        let base = String(address.prefix { $0 != "?" })
        guard let file = base.split(separator: "/").last, let dot = file.firstIndex(of: ".") else { return nil }
        let filmID = String(file[..<dot]), containerExtension = String(file[file.index(after: dot)...])
        guard let provider = providers.first(where: {
            IPTVXtreamClient.vodURL(credentials: $0.credentials, streamID: filmID, containerExtension: containerExtension)?
                .absoluteString == base
        }) else { return nil }
        let query = URLComponents(string: address)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        return Self(
            sourceID: provider.id, providerName: provider.name, filmID: filmID,
            accountID: value("m3u_account_id").flatMap { Int($0) }, copyStreamID: value("stream_id")
        )
    }
}

/// How the playing film was started. Android `autoSelectedSourceUrl` (`P/PlayerRuntimeController.kt:280`) the other way
/// round: what the viewer picked is noted, everything else is automatic.
@MainActor
final class IPTVFilmStart {
    enum Kind: Equatable, Sendable {
        case automatic
        case picked
        /// Started from the provider's own film list in the Library.
        case library
        /// A recording, a replay or a play from start that Sports opened: the player shows and asks for no other name.
        case game
    }

    static let shared = IPTVFilmStart()

    private var noted: (url: String, kind: Kind)?
    private var playing: (url: String, kind: Kind)?

    /// For the next start only.
    func note(_ url: String, as kind: Kind) { noted = (url, kind) }

    func started(_ url: String) {
        playing = (url, noted?.url == url ? noted?.kind ?? .automatic : .automatic)
        noted = nil
    }

    func kind(of url: String) -> Kind { playing?.url == url ? playing?.kind ?? .automatic : .automatic }

    /// True when a failure ends there and no other source starts.
    nonisolated static func stopsAtFailure(kind: Kind, isProviderCopy: Bool) -> Bool {
        switch kind {
        case .automatic: return false
        case .picked: return isProviderCopy
        case .library, .game: return true
        }
    }

    /// True while our own live stream, stopped at `lastStop`, may still hold the provider's connection.
    nonisolated static func waitsForLiveClose(lastStop: TimeInterval?, now: TimeInterval, pending: Int) -> Bool {
        guard let lastStop else { return false }
        let step = LiveTVGlassStreamSettle.step(
            elapsed: now - lastStop, pending: pending, minimumSeconds: LiveTVGlassStreamSettle.serverCloseSeconds
        )
        if case .wait = step { return true }
        return false
    }
}

/// Android's words for a provider's film that fails; nil when Android has none (the app's ordinary error then shows).
enum IPTVFilmErrorWords {
    static func message(info: PlaybackErrorInfo?, providerName: String) -> String? {
        guard let info else { return nil }
        if let status = LiveTVGlassOpenFailureKind.httpStatus(kind: info.kind, underlyingCode: info.underlyingCode) {
            return httpErrorMessage(status: status, providerName: providerName)
        }
        return nothingAnswered(info) ? unreachable(providerName) : nil
    }

    /// The player's error screen with one of the sentences. `.hostingProvider` keeps its "Other Sources" button.
    static func diagnostic(_ sentence: String, httpStatus: Int?) -> PlaybackErrorDiagnostic {
        PlaybackErrorDiagnostic(
            origin: .hostingProvider,
            badgeText: "PROVIDER ERROR",
            badgeIconName: "server.rack",
            title: sentence,
            message: "",
            suggestedAction: "",
            technicalDetails: nil,
            host: nil,
            httpStatusCode: httpStatus
        )
    }

    /// For a film the engine wraps its reader's own error (`AVIOReaderError.noResponse`, `.requestTimeout`) and not a URL
    /// error, so only the message tells.
    private static func nothingAnswered(_ info: PlaybackErrorInfo) -> Bool {
        let kind = LiveTVGlassOpenFailureKind.of(
            kind: info.kind, underlyingDomain: info.underlyingDomain, underlyingCode: info.underlyingCode
        )
        if kind == .noAnswer { return true }
        return info.kind == .sourceOpenFailed
            && ["No response from server", "Request timed out"].contains { info.message.contains($0) }
    }

    private static func httpErrorMessage(status: Int, providerName: String) -> String {
        switch LiveTVGlassDispatcharrError.classify(httpStatusCode: status, responseBody: nil) {
        case .connectionsInUse:
            return L10n.format(
                "iptv_vod_error_connections_in_use",
                fallback: "All connections for %1$s are in use. Stop another stream and try again.",
                providerName
            )
        case .authFailed:
            return L10n.format(
                "iptv_vod_error_auth_failed",
                fallback: "%1$s rejected this login. Check the username and password in Settings.",
                providerName
            )
        case .streamNotFound:
            return L10n.format(
                "iptv_vod_error_stream_not_found",
                fallback: "%1$s has no copy at this id. Try reloading the playlist.",
                providerName
            )
        case .userStreamLimit:
            return L10n.string(
                "iptv_vod_error_user_stream_limit",
                fallback: "You are already watching the maximum number of streams for this login."
            )
        case .unreachable, .noPicture:
            // Only without a status, never here.
            return unreachable(providerName)
        case .other(let code):
            return L10n.format(
                "iptv_vod_error_other",
                fallback: "%1$s returned an error (HTTP %2$d). Try again in a moment.",
                providerName, code ?? status
            )
        }
    }

    private static func unreachable(_ providerName: String) -> String {
        L10n.format(
            "iptv_vod_error_unreachable",
            fallback: "Could not reach %1$s. Check the network connection and try again.",
            providerName
        )
    }
}
