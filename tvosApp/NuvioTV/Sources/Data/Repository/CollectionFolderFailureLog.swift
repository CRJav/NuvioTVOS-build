import Foundation

/// 2.4 T63 (device check 4 fault 3): why a Home folder's catalogs failed, as one line per load in the log Export
/// Diagnostics carries. Only with Streaming Home on. The line is built from fixed words, counts and status numbers;
/// an error's own text is never used (it can hold an add-on address, a catalog id or a server message).
enum CollectionFolderFailureLog {
    private static let logSource = "HomeFolder"
    /// `userInfo` key of the HTTP status on `AddonHTTPCache`'s `URLError(.badServerResponse)`.
    static let httpStatusKey = "NuvioHTTPStatus"
    /// `errorKind` of a missing TMDB API key or Trakt Client ID; `CollectionFolderFailureWords` reads it (2.4 T79).
    static let serviceKeyMissing = "serviceKeyMissing"

    /// Streaming Home on for the profile whose stored settings these are (read, never written).
    static func isActive(settings: UserDefaults) -> Bool {
        StreamingHome.isActive(
            enabled: settings.object(forKey: SettingsKey.streamingHome) as? Bool ?? false,
            homeLayout: settings.string(forKey: SettingsKey.homeLayout) ?? "Modern"
        )
    }

    /// The error `AddonHTTPCache` throws for a non-2xx answer: same type, code and text as before, plus the status.
    static func badServerResponse(_ response: URLResponse?) -> URLError {
        guard let http = response as? HTTPURLResponse else { return URLError(.badServerResponse) }
        return URLError(.badServerResponse, userInfo: [httpStatusKey: http.statusCode])
    }

    static func sourceKind(_ source: NuvioCollectionSource) -> String {
        let provider = source.normalizedProvider
        return ["addon", "tmdb", "trakt", "mdblist", "jellyfin"].contains(provider) ? provider : "other"
    }

    /// `httpCode=` rather than `http=`: the player's HTTP error counter must not pick these lines up.
    static func errorKind(_ error: Error) -> String {
        if let error = error as? CollectionSourceError {
            switch error {
            case .invalidAddonSource, .missingTmdbID, .missingTraktListID, .missingMdbListSource, .invalidJellyfinSource:
                return "sourceIncomplete"
            case .missingTmdbAPIKey, .missingTraktClientID:
                return serviceKeyMissing
            case .unavailableJellyfinServer:
                return "serverNotConnected"
            case .staleJellyfinSource:
                return "serverChanged"
            case .unsupportedProvider:
                return "unsupported"
            case .requestFailed(_, let status):
                return "httpCode=\(status)"
            case .invalidResponse(let provider):
                // CatalogRepository.browseCatalog uses this case, with a sentence, for an add-on it can't find.
                return ["TMDB", "Trakt", "MDBList", "Jellyfin"].contains(provider) ? "unreadable" : "addonNotInstalled"
            }
        }
        if let error = error as? JellyfinClient.ClientError {
            return error.status.map { "httpCode=\($0)" } ?? "serverError"
        }
        if error is JellyfinClient.RateLimitedError { return "rateLimited(429/503)" }
        if error is DecodingError { return "unreadable" }
        if error is CancellationError { return "cancelled" }
        if let error = error as? URLError {
            if let status = (error as NSError).userInfo[httpStatusKey] as? Int { return "httpCode=\(status)" }
            return "network(\(error.code.rawValue))"
        }
        return "other(\(String(describing: type(of: error))))"
    }

    /// One line for one load, or nothing when no source failed and the settings did not change.
    /// `errorKinds` is keyed by the source's index in `sources`.
    static func note(
        at step: String,
        sources: [NuvioCollectionSource],
        errorKinds: [Int: String],
        settingsChanged: Bool = false,
        settings: UserDefaults
    ) {
        guard settingsChanged || !errorKinds.isEmpty, isActive(settings: settings) else { return }
        var counts: [String: Int] = [:]
        for (index, kind) in errorKinds where sources.indices.contains(index) {
            counts["\(sourceKind(sources[index])):\(kind)", default: 0] += 1
        }
        let failed = counts.sorted { $0.key < $1.key }.map { "\($0.key) x\($0.value)" }.joined(separator: ", ")
        PlaybackDiagnosticLogStore.shared.append(
            source: logSource,
            message: "folder \(step) case=\(settingsChanged ? "settingsChanged" : "sourceFailed") "
                + "failed=\(errorKinds.count)/\(sources.count) [\(failed)]"
        )
    }
}
