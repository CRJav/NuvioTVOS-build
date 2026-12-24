import Foundation

/// 2.4 T79 (device check 5, old fault 3): words for a Home folder whose catalogs failed because the profile has no
/// TMDB API key. Only with Streaming Home on; every other failure keeps the words it had. Built from
/// `CollectionFolderFailureLog`'s fixed words, never from an error's own text.
enum CollectionFolderFailureWords {
    enum Reason: Equatable {
        /// Every failed catalog is a TMDB one with no key set.
        case tmdbKeyMissing
        /// Some failed for the missing key, others for something else.
        case mixed
        /// Nothing failed for the missing key.
        case other
    }

    static var title: String {
        L10n.string("collection_tmdb_key_missing_title", fallback: "TMDB key missing")
    }

    /// The key's place: SettingsCategory.integrations, its "TMDB" row, the "TMDB API Key" field.
    static var place: String {
        L10n.string("collection_tmdb_key_missing_place", fallback: "Add it in Settings → Integrations → TMDB.")
    }

    static var mixedNote: String {
        L10n.string(
            "collection_tmdb_key_missing_mixed",
            fallback: "Some catalogs also need a TMDB key. Add it in Settings → Integrations → TMDB."
        )
    }

    /// Title and place as one text, for the screens that have no title of their own.
    static var line: String { "\(title). \(place)" }

    /// `errorKind` is `CollectionFolderFailureLog.errorKind`'s word. A missing Trakt Client ID has the same word, so
    /// the source decides.
    static func isTmdbKeyMissing(source: NuvioCollectionSource, errorKind: String?) -> Bool {
        source.normalizedProvider == "tmdb" && errorKind == CollectionFolderFailureLog.serviceKeyMissing
    }

    /// `errorKinds` is keyed by the source's index in `sources`; a source with no entry did not fail.
    static func reason(sources: [NuvioCollectionSource], errorKinds: [Int: String]) -> Reason {
        let missing = errorKinds.filter { index, kind in
            sources.indices.contains(index) && isTmdbKeyMissing(source: sources[index], errorKind: kind)
        }.count
        if missing == 0 { return .other }
        return missing == errorKinds.count ? .tmdbKeyMissing : .mixed
    }

    /// The Home-engine folder's error screen: `title` nil keeps "Catalog failed". `otherWords` is what it says today.
    static func screen(
        reason: Reason, streamingHomeActive: Bool, otherWords: String
    ) -> (title: String?, message: String) {
        guard streamingHomeActive else { return (nil, otherWords) }
        switch reason {
        case .tmdbKeyMissing: return (title, place)
        case .mixed: return (nil, "\(otherWords) \(mixedNote)")
        case .other: return (nil, otherWords)
        }
    }

    /// The grid folder's one message. `messages` are the failures' own texts by source index; the first one is what
    /// it says today, and in a mix the first that is not about the key is kept.
    static func gridMessage(
        sources: [NuvioCollectionSource],
        messages: [Int: String],
        errorKinds: [Int: String],
        streamingHomeActive: Bool
    ) -> String? {
        let ordered = sources.indices.filter { messages[$0] != nil }
        guard let first = ordered.first, let firstMessage = messages[first] else { return nil }
        guard streamingHomeActive else { return firstMessage }
        switch reason(sources: sources, errorKinds: errorKinds) {
        case .tmdbKeyMissing:
            return line
        case .mixed:
            let other = ordered.first { !isTmdbKeyMissing(source: sources[$0], errorKind: errorKinds[$0]) }
            return "\(other.flatMap { messages[$0] } ?? firstMessage) \(mixedNote)"
        case .other:
            return firstMessage
        }
    }
}
