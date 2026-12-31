import Foundation

/// 2.5 T9: the id a film played from the Library keeps its place under.
enum IPTVFilmProgress {
    /// The id the film's page ends up with for "tmdb:<n>" (`CinemetaCatalogRepository.getMetadata`): its IMDb id, or
    /// "tmdb:<n>" itself when none came within `longestWait`. The page and the player read and save under that id, so
    /// either finds the other's place. Nil without a usable TMDB id: then nothing is resumed or saved.
    static func contentID(
        tmdbID: String?,
        longestWait: TimeInterval = 5,
        resolve: @escaping @Sendable (Int) async -> String? = {
            await CinemetaCatalogRepository.resolveImdbFromTmdb(tmdbId: $0, type: "movie")
        }
    ) async -> String? {
        guard let number = usableNumber(tmdbID) else { return nil }
        let imdbID = await IPTVFilmStreams.answer(within: longestWait) { await resolve(number) }
        return imdbID.flatMap(NuvioMeta.canonicalImdbID(from:)) ?? pageID(tmdbID: tmdbID)
    }

    /// "tmdb:<n>", which opens the film's page. Nil without a usable TMDB id.
    static func pageID(tmdbID: String?) -> String? { usableNumber(tmdbID).map { "tmdb:\($0)" } }

    private static func usableNumber(_ tmdbID: String?) -> Int? {
        tmdbID.flatMap { Int(IPTVFilmText.trimmed($0)) }.flatMap { $0 > 0 ? $0 : nil }
    }
}
