import Foundation

extension SportsLeague {
    /// ESPN's own id of each soccer league, from `leagues[0].id` of its scoreboard (read 2026-11-15).
    public static let soccerESPNIDs: [String: String] = [
        "soccer/usa.1": "770", "soccer/mex.1": "760", "soccer/eng.1": "700", "soccer/eng.2": "3914",
        "soccer/esp.1": "740", "soccer/ita.1": "730", "soccer/ger.1": "720", "soccer/fra.1": "710",
        "soccer/por.1": "715", "soccer/ned.1": "725", "soccer/sco.1": "735", "soccer/bel.1": "3901",
        "soccer/tur.1": "3946", "soccer/uefa.champions": "775", "soccer/uefa.europa": "776",
        "soccer/uefa.europa.conf": "20296", "soccer/bra.1": "630", "soccer/arg.1": "745",
        "soccer/col.1": "650", "soccer/chi.1": "640", "soccer/uru.1": "680", "soccer/per.1": "670",
        "soccer/ecu.1": "660", "soccer/par.1": "3934", "soccer/conmebol.libertadores": "783",
        "soccer/conmebol.sudamericana": "5454",
    ]

    private static let soccerKeysByESPNID = Dictionary(
        soccerESPNIDs.map { ($0.value, $0.key) },
        uniquingKeysWith: { first, _ in first }
    )

    /// The key of the soccer league with this ESPN id; nil when it is not one of ours.
    public static func soccerLeagueKey(forESPNID id: String) -> String? {
        soccerKeysByESPNID[id]
    }

    /// The soccer leagues, starred ones first, otherwise in the order of `all`.
    public static func soccerLeagues(starred: Set<String>) -> [SportsLeague] {
        let soccer = all.filter { $0.kind == .soccer }
        return soccer.filter { starred.contains($0.key) } + soccer.filter { !starred.contains($0.key) }
    }
}

/// The games of one soccer league.
public struct SoccerLeagueGroup: Hashable, Sendable {
    public let league: SportsLeague
    public let isStarred: Bool
    public let games: [SportsGame]

    public init(league: SportsLeague, isStarred: Bool, games: [SportsGame]) {
        self.league = league
        self.isStarred = isStarred
        self.games = games
    }
}

extension Array where Element == SportsGame {
    /// The games by soccer league, starred leagues first. Leagues without games are left out.
    public func groupedBySoccerLeague(starred: Set<String>) -> [SoccerLeagueGroup] {
        let games = Dictionary(grouping: self, by: \.leagueKey)
        return SportsLeague.soccerLeagues(starred: starred).compactMap { league in
            games[league.key].map {
                SoccerLeagueGroup(league: league, isStarred: starred.contains(league.key), games: $0.sortedByStart())
            }
        }
    }
}

/// The row of league pills on the Fútbol page.
public enum SoccerLeagueRow {
    /// The key of the "All leagues" pill.
    public static let allLeaguesKey = "all_leagues"

    /// The league the Teams button opens: the one last highlighted in the row, else the chosen one.
    /// Nil means none, and the page asks to choose one.
    public static func teamsLeague(lastHighlighted: String?, selected: String?) -> String? {
        lastHighlighted ?? selected
    }

    /// The pill that gets the focus when it comes back to the row: the last focused one, else the selected
    /// league, else "All leagues". When that one is not in `visibleKeys` (left to right) the left-most
    /// visible pill; nil while the row is empty.
    public static func returnKey(lastFocused: String?, selected: String?, visibleKeys: [String]) -> String? {
        let wanted = lastFocused ?? selected ?? allLeaguesKey
        return visibleKeys.contains(wanted) ? wanted : visibleKeys.first
    }
}
