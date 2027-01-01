import Foundation

/// When something is read again, and how far the pages look.
public enum SportsReadRules {
    /// Team schedules, team lists, fight calendars and days without a game that is on.
    public static let scheduleAge: TimeInterval = 60 * 60
    /// A day with an active game. Under `pageStep`, so that every step of a page gets new scores.
    public static let activeAge: TimeInterval = 55
    /// TheSportsDB's free key refuses after about 15 requests in a row.
    public static let eventsAge: TimeInterval = 6 * 60 * 60
    /// How long TheSportsDB is not asked again after it failed.
    public static let eventsFailurePause: TimeInterval = 15 * 60
    /// An open page with an active game loads again this long after its last load began.
    public static let pageStep: TimeInterval = 60
    /// Any other open page does after this.
    public static let pageAge: TimeInterval = 60 * 60
    /// A kept answer nobody asked for in this time is dropped.
    public static let unusedAge: TimeInterval = 6 * 60 * 60
    /// From the first prelim to the end of the main event.
    static let cardLength: TimeInterval = 12 * 60 * 60
    /// How far back the fight page looks for cards.
    public static let recentCardsAge: TimeInterval = 7 * 24 * 60 * 60
    /// How many cards to come the fight page shows.
    public static let maxUpcomingCards = 6

    /// Whether something of `date` is out of date. A date in the future is: the Apple TV's clock can be set back,
    /// and the answer would else be kept until the clock has caught up.
    public static func isDue(_ date: Date, age: TimeInterval, now: Date) -> Bool {
        !now.isWithin(age, after: date)
    }

    /// Every scoreboard day `yyyyMMdd` (US Eastern) from that of `first` through that of `last`.
    public static func feedDays(from first: Date, through last: Date) -> [String] {
        var day = SportsDay(first, in: SportsDay.feedZone)
        let end = SportsDay(last, in: SportsDay.feedZone)
        var days: [String] = []
        while day <= end {
            days.append(day.feedText)
            day = day.adding(days: 1)
        }
        return days
    }

    /// The league of a fight poster that ESPN has no feed of; nil for every other poster.
    public static func eventLeague(forPosterKey key: String) -> TheSportsDBFeed.League? {
        switch key {
        case "boxing": .boxing
        case "wwe": .wrestling
        default: nil
        }
    }
}

extension SportsGame {
    /// How long after its start a game that ESPN still calls scheduled may be on.
    private static let lateStart: TimeInterval = 6 * 60 * 60

    /// Whether its score can change any minute: it is on, or starts about now.
    public func isActive(now: Date) -> Bool {
        switch state {
        case .live: true
        case .scheduled: (-Self.lateStart * 1000...Self.playLead * 1000).contains(start.milliseconds(since: now))
        case .finished, .postponed, .cancelled: false
        }
    }

    /// The scoreboard day `yyyyMMdd` that lists this game.
    public var feedDay: String {
        SportsDay(start, in: SportsDay.feedZone).feedText
    }
}

extension Array where Element == SportsGame {
    /// The game a poster names: the first one that is on, else the next to start.
    public var nextGame: SportsGame? {
        first { $0.state == .live } ?? filter { $0.state == .scheduled }.min { $0.start < $1.start }
    }
}

extension FightCalendarEntry {
    /// ESPN's calendar does not say when a card has ended.
    public func isOver(now: Date) -> Bool {
        now.milliseconds(since: start) >= SportsReadRules.cardLength * 1000
    }
}

/// The channels that failed to play for a game. They are not chosen by themselves for half an hour.
public struct SportsFailedPicks<Key: Hashable> {
    public static var maxAge: TimeInterval { 30 * 60 }

    private struct Place: Hashable {
        let profileID: String
        let gameID: String
    }

    private var failedAt: [Place: [Key: Date]] = [:]

    public init() {}

    public mutating func mark(_ key: Key, forGame gameID: String, profileID: String, now: Date) {
        failedAt[Place(profileID: profileID, gameID: gameID), default: [:]][key] = now
    }

    public func failed(forGame gameID: String, profileID: String, now: Date) -> Set<Key> {
        let keys = failedAt[Place(profileID: profileID, gameID: gameID)] ?? [:]
        return Set(keys.filter { now.isWithin(Self.maxAge, after: $0.value) }.keys)
    }

    /// The viewer chose the channel again: it gets another try.
    public mutating func forgive(_ key: Key, forGame gameID: String, profileID: String) {
        failedAt[Place(profileID: profileID, gameID: gameID)]?[key] = nil
    }

    /// Forgets a game, for example after it ended.
    public mutating func clear(gameID: String, profileID: String) {
        failedAt[Place(profileID: profileID, gameID: gameID)] = nil
    }

    public mutating func forget(profileID: String) {
        failedAt = failedAt.filter { $0.key.profileID != profileID }
    }
}

extension SportsFailedPicks: Sendable where Key: Sendable {}
