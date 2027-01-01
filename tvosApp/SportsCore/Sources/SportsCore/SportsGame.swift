import Foundation

public enum SportsGameState: Hashable, Sendable, CaseIterable {
    case scheduled
    case live
    case finished
    case postponed
    case cancelled
}

/// One side of a game.
///
/// `score`, `winner` and `record` give the result away, so they are internal: outside this package a score
/// is only readable through `SportsGame.result(_:)`, which asks `SportsScoreVisibility` first.
public struct SportsCompetitor: Hashable, Sendable {
    public let teamID: String
    public let name: String
    public let shortName: String
    public let abbreviation: String?
    public let logoURL: String?
    public let isHome: Bool
    /// The place alone, without the team's nickname. College short names are abbreviated, this is not.
    public let location: String?
    /// The team's colours as `#rrggbb`.
    public let color: String?
    public let alternateColor: String?
    /// The poll rank, 1 to 25, of a ranked college team.
    public let rank: Int?

    var score: String?
    var winner: Bool?
    /// The season record ("10-2"). ESPN already counts the finished game in it.
    var record: String?

    public init(
        teamID: String,
        name: String,
        shortName: String,
        abbreviation: String? = nil,
        logoURL: String? = nil,
        isHome: Bool,
        score: String? = nil,
        winner: Bool? = nil,
        location: String? = nil,
        color: String? = nil,
        alternateColor: String? = nil,
        rank: Int? = nil,
        record: String? = nil
    ) {
        self.teamID = teamID
        self.name = name
        self.shortName = shortName
        self.abbreviation = abbreviation
        self.logoURL = logoURL
        self.isHome = isHome
        self.score = score
        self.winner = winner
        self.location = location
        self.color = color
        self.alternateColor = alternateColor
        self.rank = rank
        self.record = record
    }
}

/// One game, or one session of a race weekend.
///
/// `statusDetail`, `period`, `clockSeconds` and `displayClock` give the result away ("Final/OT"), so they are
/// internal: outside this package they are only readable through `result(_:)` and `status(_:)`.
public struct SportsGame: Hashable, Sendable {
    /// ESPN's competition id (the event id when it has none). Rows of the same game are merged by it.
    public internal(set) var id: String
    /// ESPN's event id (the competition id when it has none), for addresses. All sessions of a race weekend share it.
    public internal(set) var eventID: String
    public internal(set) var leagueKey: String
    /// The competition as ESPN names it ("Premier League").
    public let competitionName: String?
    /// "Away at Home", or the name of the Grand Prix.
    public internal(set) var title: String
    public internal(set) var start: Date
    /// False while ESPN only knows the day.
    public let isTimeConfirmed: Bool
    public internal(set) var state: SportsGameState
    /// Away first, then home; empty for racing.
    public internal(set) var competitors: [SportsCompetitor]
    /// US networks as ESPN names them, in its order, each once.
    public internal(set) var broadcasts: [String]
    /// Racing only: `FP1`, `Qual`, `Race`, ...
    public let sessionCode: String?
    /// 1 preseason, 2 regular season, 3 postseason (US leagues).
    public let seasonType: Int?
    public let week: Int?

    /// ESPN's short status ("2:07 - 3rd", "Final/OT").
    var statusDetail: String?
    var period: Int?
    var clockSeconds: Int?
    /// The clock as ESPN shows it ("3:48", "52'").
    var displayClock: String?

    public init(
        id: String,
        eventID: String,
        leagueKey: String,
        competitionName: String? = nil,
        title: String,
        start: Date,
        isTimeConfirmed: Bool = true,
        state: SportsGameState,
        statusDetail: String? = nil,
        competitors: [SportsCompetitor] = [],
        broadcasts: [String] = [],
        sessionCode: String? = nil,
        period: Int? = nil,
        clockSeconds: Int? = nil,
        displayClock: String? = nil,
        seasonType: Int? = nil,
        week: Int? = nil
    ) {
        self.id = id
        self.eventID = eventID
        self.leagueKey = leagueKey
        self.competitionName = competitionName
        self.title = title
        self.start = start
        self.isTimeConfirmed = isTimeConfirmed
        self.state = state
        self.statusDetail = statusDetail
        self.competitors = competitors
        self.broadcasts = broadcasts
        self.sessionCode = sessionCode
        self.period = period
        self.clockSeconds = clockSeconds
        self.displayClock = displayClock
        self.seasonType = seasonType
        self.week = week
    }
}

extension SportsGame {
    /// The `seasonType` of playoff games.
    public static let postseasonType = 3

    /// How long before its start a game may already be played.
    public static let playLead: TimeInterval = 15 * 60

    /// Whether the state is worth fetching again before the game is opened: it is on, or about to start.
    public func needsFreshStatus(now: Date) -> Bool {
        mayPlayNow(now: now)
    }

    /// Whether pressing the game may start a channel at once: it is on, or starts within `playLead`. The channel of
    /// any other game shows something else right now.
    public func mayPlayNow(now: Date) -> Bool {
        switch state {
        case .live: true
        case .scheduled: start.milliseconds(since: now) <= Self.playLead * 1000
        case .finished, .postponed, .cancelled: false
        }
    }

    /// The game to act on after that fetch: the fresh one, or this one when the fetch failed.
    public func afterFreshRead(_ fresh: SportsGame?) -> SportsGame {
        fresh ?? self
    }

    /// Whether one of `teams` plays in this game.
    ///
    /// A soccer club has the same id in every competition, so soccer matches by id alone. Elsewhere two
    /// leagues use the same id for different teams, so the league has to match too.
    public func isFollowed(in teams: some Sequence<FollowedSportsTeam>) -> Bool {
        let isSoccer = leagueKey.hasPrefix("soccer/")
        return teams.contains { team in
            if team.teamID == SportsLeague.wholeLeagueTeamID { return team.leagueKey == leagueKey }
            guard team.leagueKey == leagueKey || (isSoccer && team.leagueKey.hasPrefix("soccer/")) else { return false }
            return competitors.contains { $0.teamID == team.teamID }
        }
    }
}

extension SportsCompetitor {
    /// `#rrggbb` (or `rrggbb`) as `0xFFrrggbb`; nil for anything else.
    public static func colorValue(hex: String?) -> UInt32? {
        guard let hex else { return nil }
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : hex[...]
        guard digits.utf8.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return UInt32(digits, radix: 16).map { 0xFF00_0000 | $0 }
    }

    /// The share of games won of a record `W-L` or `W-L-T`, a tie counting half; nil when unreadable or without games.
    static func winPercentage(record: String?) -> Double? {
        let parts = (record ?? "").split(separator: "-", omittingEmptySubsequences: false)
        // Int32 keeps the sums below far from overflowing.
        let numbers = parts.compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }.map(Double.init)
        guard (2...3).contains(parts.count), numbers.count == parts.count, numbers.allSatisfy({ $0 >= 0 }) else { return nil }
        let games = numbers.reduce(0, +)
        let ties = numbers.count == 3 ? numbers[2] : 0
        return games > 0 ? (numbers[0] + 0.5 * ties) / games : nil
    }
}
