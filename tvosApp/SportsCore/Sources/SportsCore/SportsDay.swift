import Foundation

/// A calendar day without a time or a zone.
public struct SportsDay: Hashable, Comparable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The day `date` falls on in `zone`.
    public init(_ date: Date, in zone: TimeZone) {
        let parts = Self.calendar(in: zone).dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 0, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// The zone of ESPN's scoreboard days, whatever the zone of the viewer.
    public static let feedZone = TimeZone(identifier: "America/New_York") ?? .gmt

    /// ESPN's form of a day, `yyyyMMdd`.
    public var feedText: String {
        Self.padded(year, to: 4) + Self.padded(month, to: 2) + Self.padded(day, to: 2)
    }

    /// The first moment of the day in `zone` (not always 00:00 where clocks change at midnight).
    public func start(in zone: TimeZone) -> Date {
        Self.calendar(in: zone).startOfDay(for: noon(in: zone))
    }

    public func adding(days: Int) -> SportsDay {
        let noon = noon(in: .gmt)
        return SportsDay(Self.calendar(in: .gmt).date(byAdding: .day, value: days, to: noon) ?? noon, in: .gmt)
    }

    /// Calendar days from this day to `other`; negative when `other` is earlier.
    public func days(until other: SportsDay) -> Int {
        let parts = Self.calendar(in: .gmt).dateComponents([.day], from: noon(in: .gmt), to: other.noon(in: .gmt))
        return parts.day ?? 0
    }

    public static func < (lhs: SportsDay, rhs: SportsDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    /// Noon exists on every day in every zone; midnight does not.
    private func noon(in zone: TimeZone) -> Date {
        let parts = DateComponents(year: year, month: month, day: day, hour: 12)
        return Self.calendar(in: zone).date(from: parts) ?? .distantPast
    }

    private static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private static func padded(_ number: Int, to length: Int) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(0, length - digits.count)) + digits
    }
}

/// The games of one day.
public struct SportsDayGroup: Hashable, Sendable {
    public let day: SportsDay
    public let games: [SportsGame]

    public init(day: SportsDay, games: [SportsGame]) {
        self.day = day
        self.games = games
    }
}

/// What the heading above a day says.
public enum SportsDayHeading: Hashable, Sendable {
    case today
    case tomorrow
    case other(SportsDay)

    public init(day: SportsDay, now: Date, zone: TimeZone) {
        let today = SportsDay(now, in: zone)
        switch day {
        case today: self = .today
        case today.adding(days: 1): self = .tomorrow
        default: self = .other(day)
        }
    }
}

/// How far away a game is.
public enum SportsRelativeBadge: Hashable, Sendable {
    /// Whole minutes, 0 to 59.
    case minutes(Int)
    case today
    case tomorrow
    case days(Int)

    /// Under an hour counts minutes (rounded down, 0 once started), anything else the days in `zone`.
    /// `dayOnly`: the start time is not known, so never minutes.
    public init(start: Date, now: Date, zone: TimeZone, dayOnly: Bool) {
        let minutes = max(0, start.milliseconds(since: now) / 60_000)
        if !dayOnly, minutes < 60 {
            self = .minutes(Int(minutes))
            return
        }
        let days = SportsDay(now, in: zone).days(until: SportsDay(start, in: zone))
        switch days {
        case ...0: self = .today
        case 1: self = .tomorrow
        default: self = .days(days)
        }
    }
}

extension Date {
    /// Whole milliseconds, so the rounding of `Date`'s seconds never moves a limit.
    func milliseconds(since other: Date) -> Double {
        (timeIntervalSince(other) * 1000).rounded()
    }
}
