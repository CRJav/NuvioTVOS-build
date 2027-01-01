import Foundation

/// The filters of a league page.
public enum SportsFixtureFilter: Hashable, Sendable, CaseIterable {
    case all
    case live
    case today
    case tomorrow
    case thisWeek
    case recent

    /// The days `yyyyMMdd` to ask ESPN for: every US Eastern day that overlaps the filter's days in `zone`.
    /// `live` and `all` also take the Eastern day of 6 hours ago, for a game that started before midnight and is still on.
    public func feedDays(now: Date, zone: TimeZone) -> [String] {
        let today = SportsDay(now, in: zone)
        let (first, end) = switch self {
        case .live, .today: (today, today.adding(days: 1))
        case .tomorrow: (today.adding(days: 1), today.adding(days: 2))
        case .thisWeek, .all: (today, today.adding(days: 7))
        case .recent: (today.adding(days: -7), today)
        }
        var day = SportsDay(first.start(in: zone), in: SportsDay.feedZone)
        let last = SportsDay(end.start(in: zone).addingTimeInterval(-0.001), in: SportsDay.feedZone)
        // At most 9 Eastern days overlap 7 days.
        var days: [SportsDay] = []
        while day <= last, days.count < 9 {
            days.append(day)
            day = day.adding(days: 1)
        }
        if self == .live || self == .all {
            let back = SportsDay(now.addingTimeInterval(-6 * 3600), in: SportsDay.feedZone)
            if !days.contains(back) { days.insert(back, at: 0) }
        }
        return days.map(\.feedText)
    }

    /// The first answer of `pick` over `days`, asked one day at a time; the days after it are not asked.
    public static func firstAnswer<Answer>(
        over days: [String],
        pick: (String) async throws -> Answer?
    ) async rethrows -> Answer? {
        for day in days {
            if let answer = try await pick(day) { return answer }
        }
        return nil
    }
}

extension Array where Element == SportsGame {
    /// The games `filter` shows, by start; `recent` newest first. A week is today and the 6 days after it.
    public func filtered(by filter: SportsFixtureFilter, now: Date, zone: TimeZone) -> [SportsGame] {
        let today = SportsDay(now, in: zone)
        let tomorrow = today.adding(days: 1)
        let week = today...today.adding(days: 6)
        let past = today.adding(days: -7)..<today
        let games = self.filter { game in
            let day = SportsDay(game.start, in: zone)
            return switch filter {
            case .all: game.state == .live || week.contains(day)
            case .live: game.state == .live
            case .today: day == today
            case .tomorrow: day == tomorrow
            case .thisWeek: week.contains(day)
            case .recent: game.state == .finished && past.contains(day)
            }
        }
        return games.sortedByStart(newestFirst: filter == .recent)
    }
}
