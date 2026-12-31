import Foundation

/// 2.5 T9: the id a film played from the Library keeps its place under. No caller yet: the Library's film cards (T10) use it.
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
        guard let number = tmdbID.flatMap({ Int(IPTVFilmText.trimmed($0)) }), number > 0 else { return nil }
        let imdbID = await IPTVFilmStreams.answer(within: longestWait) { await resolve(number) }
        return imdbID.flatMap(NuvioMeta.canonicalImdbID(from:)) ?? "tmdb:\(number)"
    }
}
