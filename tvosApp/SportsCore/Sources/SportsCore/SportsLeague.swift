import Foundation

/// How a league is followed and shown.
public enum SportsLeagueKind: Hashable, Sendable {
    /// A US league of teams (NFL, NBA, college football, ...).
    case usTeam
    case soccer
    /// A series without teams to pick, followed as a whole.
    case racing
}

/// One league the Sports tab offers in My Teams.
public struct SportsLeague: Hashable, Sendable {
    /// ESPN's `<sport>/<league>` path, for example `soccer/eng.1`. Followed teams are stored under it.
    public let key: String
    public let displayName: String
    public let kind: SportsLeagueKind

    public init(key: String, displayName: String, kind: SportsLeagueKind) {
        self.key = key
        self.displayName = displayName
        self.kind = kind
    }

    /// The part of the key before the first "/"; the whole key when it has none.
    public var sport: String {
        String(key.prefix { $0 != "/" })
    }

    /// The part of the key after the first "/"; the whole key when it has none.
    public var slug: String {
        guard let slash = key.firstIndex(of: "/") else { return key }
        return String(key[key.index(after: slash)...])
    }
}

extension SportsLeague {
    /// Stands in for a team id when a whole league is followed (Formula 1 has no teams to pick).
    public static let wholeLeagueTeamID = "*"

    /// Every league on offer, in the order My Teams lists them.
    public static let all: [SportsLeague] = [
        SportsLeague(key: "football/nfl", displayName: "NFL", kind: .usTeam),
        SportsLeague(key: "basketball/nba", displayName: "NBA", kind: .usTeam),
        SportsLeague(key: "baseball/mlb", displayName: "MLB", kind: .usTeam),
        SportsLeague(key: "hockey/nhl", displayName: "NHL", kind: .usTeam),
        SportsLeague(key: "football/college-football", displayName: "College Football", kind: .usTeam),
        SportsLeague(key: "soccer/usa.1", displayName: "MLS", kind: .soccer),
        SportsLeague(key: "soccer/mex.1", displayName: "Liga MX", kind: .soccer),
        SportsLeague(key: "soccer/eng.1", displayName: "Premier League", kind: .soccer),
        SportsLeague(key: "soccer/eng.2", displayName: "Championship", kind: .soccer),
        SportsLeague(key: "soccer/esp.1", displayName: "LaLiga", kind: .soccer),
        SportsLeague(key: "soccer/ita.1", displayName: "Serie A", kind: .soccer),
        SportsLeague(key: "soccer/ger.1", displayName: "Bundesliga", kind: .soccer),
        SportsLeague(key: "soccer/fra.1", displayName: "Ligue 1", kind: .soccer),
        SportsLeague(key: "soccer/por.1", displayName: "Primeira Liga", kind: .soccer),
        SportsLeague(key: "soccer/ned.1", displayName: "Eredivisie", kind: .soccer),
        SportsLeague(key: "soccer/sco.1", displayName: "Scottish Premiership", kind: .soccer),
        SportsLeague(key: "soccer/bel.1", displayName: "Belgian Pro League", kind: .soccer),
        SportsLeague(key: "soccer/tur.1", displayName: "Süper Lig", kind: .soccer),
        SportsLeague(key: "soccer/uefa.champions", displayName: "Champions League", kind: .soccer),
        SportsLeague(key: "soccer/uefa.europa", displayName: "Europa League", kind: .soccer),
        SportsLeague(key: "soccer/uefa.europa.conf", displayName: "Conference League", kind: .soccer),
        SportsLeague(key: "soccer/bra.1", displayName: "Brasileirão", kind: .soccer),
        SportsLeague(key: "soccer/arg.1", displayName: "Liga Profesional (Argentina)", kind: .soccer),
        SportsLeague(key: "soccer/col.1", displayName: "Liga BetPlay (Colombia)", kind: .soccer),
        SportsLeague(key: "soccer/chi.1", displayName: "Primera División (Chile)", kind: .soccer),
        SportsLeague(key: "soccer/uru.1", displayName: "Primera División (Uruguay)", kind: .soccer),
        SportsLeague(key: "soccer/per.1", displayName: "Liga 1 (Peru)", kind: .soccer),
        SportsLeague(key: "soccer/ecu.1", displayName: "LigaPro (Ecuador)", kind: .soccer),
        SportsLeague(key: "soccer/par.1", displayName: "Primera División (Paraguay)", kind: .soccer),
        SportsLeague(key: "soccer/conmebol.libertadores", displayName: "Copa Libertadores", kind: .soccer),
        SportsLeague(key: "soccer/conmebol.sudamericana", displayName: "Copa Sudamericana", kind: .soccer),
        SportsLeague(key: "racing/f1", displayName: "Formula 1", kind: .racing),
    ]

    /// The league stored under `key`, or nil when it is not on offer.
    public static func league(forKey key: String) -> SportsLeague? {
        all.first { $0.key == key }
    }
}
