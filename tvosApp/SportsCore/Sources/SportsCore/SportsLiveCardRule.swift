import Foundation

/// Which live game the large card of the start page shows.
public enum SportsLiveCardRule {
    /// How many games are asked for a sure channel at most.
    public static let maxAsked = 5

    /// Every game that is on, each once, the best first: games of followed teams, then those of a starred sport or a starred
    /// soccer league (the two count the same), then by the order of the posters as shown, by start and by id.
    /// - Parameters:
    ///   - games: the games of each poster, by its key. Those of a fight poster never count, a racing session does.
    ///   - starredSports: poster keys.
    ///   - starredSoccer: league keys.
    public static func candidates(
        in games: [String: [SportsGame]], followed: [FollowedSportsTeam], starredSports: Set<String>, starredSoccer: Set<String>
    ) -> [SportsGame] {
        struct Entry {
            let game: SportsGame
            /// The lower the better, the first difference counts.
            let ranks: [Int]
        }
        var seen = Set<String>()
        var entries: [Entry] = []
        for (place, poster) in SportsPoster.ordered(starred: starredSports).enumerated() where poster.page != .fight {
            for game in games[poster.key] ?? [] where game.state == .live && seen.insert(game.id).inserted {
                let isStarred = isStarred(game, posterKey: poster.key, starredSports: starredSports, starredSoccer: starredSoccer)
                entries.append(Entry(game: game, ranks: [game.isFollowed(in: followed) ? 0 : 1, isStarred ? 0 : 1, place]))
            }
        }
        return entries.sorted { lhs, rhs in
            if lhs.ranks != rhs.ranks { return lhs.ranks.lexicographicallyPrecedes(rhs.ranks) }
            return (lhs.game.start, lhs.game.id) < (rhs.game.start, rhs.game.id)
        }
        .map(\.game)
    }

    /// Whether the card shows a star: a followed team plays in the game, or its sport or its soccer league is starred.
    public static func hasStar(
        _ game: SportsGame, followed: [FollowedSportsTeam], starredSports: Set<String>, starredSoccer: Set<String>
    ) -> Bool {
        let posterKey = SportsPoster.poster(forLeagueKey: game.leagueKey)?.key
        return game.isFollowed(in: followed)
            || isStarred(game, posterKey: posterKey, starredSports: starredSports, starredSoccer: starredSoccer)
    }

    private static func isStarred(
        _ game: SportsGame, posterKey: String?, starredSports: Set<String>, starredSoccer: Set<String>
    ) -> Bool {
        posterKey.map(starredSports.contains) == true || starredSoccer.contains(game.leagueKey)
    }

    /// The first of `candidates` with a sure channel, asked one at a time; the games after it are not asked. When none of the
    /// first `maxAsked` has one it is the first candidate; nil only without candidates.
    public static func choice(
        among candidates: [SportsGame], hasSureChannel: (SportsGame) async throws -> Bool
    ) async rethrows -> SportsGame? {
        for game in candidates.prefix(maxAsked) {
            if try await hasSureChannel(game) { return game }
        }
        return candidates.first
    }
}
