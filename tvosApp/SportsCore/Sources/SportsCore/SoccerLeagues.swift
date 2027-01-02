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

    /// The number of each league's logo at ESPN, which is not its id: from `leagues[0].logos` of its scoreboard. Each picture was
    /// looked at on 2027-01-02. By hand: no answer the app reads holds them.
    public static let soccerLogoNumbers: [String: Int] = [
        "soccer/usa.1": 19, "soccer/mex.1": 22, "soccer/eng.1": 23, "soccer/eng.2": 24,
        "soccer/esp.1": 15, "soccer/ita.1": 12, "soccer/ger.1": 10, "soccer/fra.1": 9,
        "soccer/por.1": 14, "soccer/ned.1": 11, "soccer/sco.1": 45, "soccer/bel.1": 6,
        "soccer/tur.1": 18, "soccer/uefa.champions": 2, "soccer/uefa.europa": 2310,
        "soccer/uefa.europa.conf": 20296, "soccer/bra.1": 85, "soccer/arg.1": 1,
        "soccer/col.1": 1543, "soccer/chi.1": 86, "soccer/uru.1": 1592, "soccer/per.1": 1813,
        "soccer/ecu.1": 1944, "soccer/par.1": 1892, "soccer/conmebol.libertadores": 58,
        "soccer/conmebol.sudamericana": 1208,
    ]

    /// The logo of a soccer league; nil for a league not in the table, which shows a ball.
    public static func soccerLogoURL(forKey key: String) -> URL? {
        soccerLogoNumbers[key].flatMap { URL(string: "https://a.espncdn.com/i/leaguelogos/soccer/500/\($0).png") }
    }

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

/// A cell of the soccer fixtures, which stand in two columns with a league in each.
public struct SoccerFixtureCell: Identifiable, Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        case heading(SportsLeague, isStarred: Bool)
        case game(SportsGame)
        /// Keeps the place of a game or league that is not there.
        case blank
    }

    /// Of a game the game's own id, so that it stays the same cell when it moves.
    public let id: String
    public let content: Content
}

extension Array where Element == SoccerLeagueGroup {
    /// The leagues in pairs, side by side, as cells for two columns in reading order: the two headings, then the games row by
    /// row. Every pair fills whole rows.
    public func sideBySide() -> [SoccerFixtureCell] {
        stride(from: 0, to: count, by: 2).flatMap { first in
            let pair = [self[first], first + 1 < count ? self[first + 1] : nil]
            let rows = pair.map { $0?.games.count ?? 0 }.max() ?? 0
            return (-1..<rows).flatMap { row in
                pair.enumerated().map { column, group in
                    if let group, row < 0 {
                        return SoccerFixtureCell(
                            id: "heading_\(group.league.key)", content: .heading(group.league, isStarred: group.isStarred)
                        )
                    }
                    if let group, row < group.games.count {
                        return SoccerFixtureCell(id: group.games[row].id, content: .game(group.games[row]))
                    }
                    return SoccerFixtureCell(id: "blank_\(self[first].league.key)_\(row)_\(column)", content: .blank)
                }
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
