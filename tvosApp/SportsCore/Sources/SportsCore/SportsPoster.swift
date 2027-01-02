import Foundation

public enum SportsPosterIcon: Hashable, Sendable {
    case soccer, football, basketball, baseball, hockey, racing, boxing, mma, wrestling
}

/// The kind of page a poster opens.
public enum SportsPosterPage: Hashable, Sendable {
    case teamLeague, soccer, racing, fight
}

/// One poster on the start page of the Sports tab.
public struct SportsPoster: Hashable, Sendable {
    /// Starred posters are stored under it.
    public let key: String
    public let title: String
    public let icon: SportsPosterIcon
    public let page: SportsPosterPage
    /// ESPN's league keys; empty for a sport ESPN has no feed of.
    public let leagueKeys: [String]

    public init(key: String, title: String, icon: SportsPosterIcon, page: SportsPosterPage, leagueKeys: [String]) {
        self.key = key
        self.title = title
        self.icon = icon
        self.page = page
        self.leagueKeys = leagueKeys
    }
}

extension SportsPoster {
    /// Every poster, in the order of the start page.
    public static let all: [SportsPoster] = [
        SportsPoster(
            key: "futbol", title: "Fútbol", icon: .soccer, page: .soccer,
            leagueKeys: SportsLeague.all.filter { $0.kind == .soccer }.map(\.key)
        ),
        SportsPoster(key: "nfl", title: "NFL", icon: .football, page: .teamLeague, leagueKeys: ["football/nfl"]),
        SportsPoster(
            key: "cfb", title: "College Football", icon: .football, page: .teamLeague,
            leagueKeys: ["football/college-football"]
        ),
        SportsPoster(key: "nba", title: "NBA", icon: .basketball, page: .teamLeague, leagueKeys: ["basketball/nba"]),
        SportsPoster(key: "mlb", title: "MLB", icon: .baseball, page: .teamLeague, leagueKeys: ["baseball/mlb"]),
        SportsPoster(key: "nhl", title: "NHL", icon: .hockey, page: .teamLeague, leagueKeys: ["hockey/nhl"]),
        SportsPoster(key: "f1", title: "F1", icon: .racing, page: .racing, leagueKeys: ["racing/f1"]),
        SportsPoster(key: "boxing", title: "Boxing", icon: .boxing, page: .fight, leagueKeys: []),
        SportsPoster(key: "mma", title: "MMA / Muay Thai", icon: .mma, page: .fight, leagueKeys: ["mma/ufc", "mma/pfl"]),
        SportsPoster(key: "wwe", title: "WWE", icon: .wrestling, page: .fight, leagueKeys: []),
    ]

    public static func poster(forKey key: String) -> SportsPoster? {
        all.first { $0.key == key }
    }

    /// The poster a league belongs to.
    public static func poster(forLeagueKey key: String) -> SportsPoster? {
        all.first { $0.leagueKeys.contains(key) }
    }

    /// Every poster, starred ones first, otherwise in the order of `all`.
    public static func ordered(starred: Set<String>) -> [SportsPoster] {
        all.filter { starred.contains($0.key) } + all.filter { !starred.contains($0.key) }
    }
}

/// One logo on a poster.
public struct SportsPosterLogo: Hashable, Sendable {
    /// The pictures the app brings along.
    public enum Asset: Hashable, Sendable, CaseIterable {
        case nfl, nba, mlb, nhl, f1, wwe, worldCup, cfp, ufc, pfl, glove
    }

    public let asset: Asset
    /// The height in units of 2 points on a 1920x1080 screen. The logo area of a poster is 75 high.
    public let height: Int
    /// Drawn on a white circle of that height, the picture at 72 % of it.
    public let hasPlate: Bool

    public init(_ asset: Asset, height: Int, hasPlate: Bool = false) {
        self.asset = asset
        self.height = height
        self.hasPlate = hasPlate
    }

    /// The logos of each poster, left to right. Two logos stand 7 units apart.
    public static let byPosterKey: [String: [SportsPosterLogo]] = [
        "futbol": [SportsPosterLogo(.worldCup, height: 75, hasPlate: true)],
        "nfl": [SportsPosterLogo(.nfl, height: 70)],
        "cfb": [SportsPosterLogo(.cfp, height: 85)],
        "nba": [SportsPosterLogo(.nba, height: 75)],
        "mlb": [SportsPosterLogo(.mlb, height: 60)],
        "nhl": [SportsPosterLogo(.nhl, height: 70)],
        "f1": [SportsPosterLogo(.f1, height: 55)],
        "boxing": [SportsPosterLogo(.glove, height: 70)],
        "mma": [SportsPosterLogo(.ufc, height: 56, hasPlate: true), SportsPosterLogo(.pfl, height: 50)],
        "wwe": [SportsPosterLogo(.wwe, height: 65)],
    ]

    public static func logos(forPosterKey key: String) -> [SportsPosterLogo] {
        byPosterKey[key] ?? []
    }
}
