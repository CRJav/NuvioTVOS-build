import Foundation

/// The time span of My Teams.
public enum SportsMyTeamsWindow {
    /// How many days before today the recent results reach back.
    public static let recentDays = 7
    /// Today and the days after it, in days.
    public static let upcomingDays = 8

    /// From the start of the day 7 days ago up to the start of the day 8 days ahead.
    public static func range(now: Date, zone: TimeZone) -> Range<Date> {
        let today = SportsDay(now, in: zone)
        return today.adding(days: -recentDays).start(in: zone)..<today.adding(days: upcomingDays).start(in: zone)
    }
}

extension Array where Element == SportsGame {
    /// These games (schedules) with the rows of `fresh` (a scoreboard) in place of their own, by game id.
    /// A fresh row without networks keeps the ones known before.
    public func merged(with fresh: [SportsGame]) -> [SportsGame] {
        var games: [SportsGame] = []
        var positions: [String: Int] = [:]
        func put(_ game: SportsGame) {
            if let position = positions[game.id] {
                games[position] = game
            } else {
                positions[game.id] = games.count
                games.append(game)
            }
        }
        forEach(put)
        for var game in fresh {
            if game.broadcasts.isEmpty, let position = positions[game.id] {
                game.broadcasts = games[position].broadcasts
            }
            put(game)
        }
        return games.sortedByStart()
    }

    /// Games that start in `window`, and any that is still on.
    public func inWindow(_ window: Range<Date>) -> [SportsGame] {
        filter { window.contains($0.start) || $0.state == .live }.sortedByStart()
    }

    /// Finished games that started from `since` up to `before`, newest first. My Teams passes the start of
    /// today as `before`: a game of today stays in the list of upcoming games after it ended.
    public func recentFinished(since: Date, before: Date) -> [SportsGame] {
        filter { $0.state == .finished && $0.start >= since && $0.start < before }.sortedByStart(newestFirst: true)
    }

    /// Games from `todayStart` on, and any that is still on. An older one that never finished is left out.
    public func upcoming(from todayStart: Date) -> [SportsGame] {
        filter { $0.start >= todayStart || $0.state == .live }
    }

    /// The games by day in `zone`, oldest or newest day first. Inside a day they keep their order.
    public func groupedByDay(in zone: TimeZone, newestFirst: Bool = false) -> [SportsDayGroup] {
        let groups = Dictionary(grouping: self) { SportsDay($0.start, in: zone) }
            .map { SportsDayGroup(day: $0.key, games: $0.value) }
        return groups.sorted { newestFirst ? $0.day > $1.day : $0.day < $1.day }
    }
}
