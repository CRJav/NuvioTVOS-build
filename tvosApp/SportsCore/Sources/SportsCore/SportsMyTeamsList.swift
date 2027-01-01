import Foundation

/// A row of My Teams.
public struct SportsMyTeamsRow: Identifiable, Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        /// The heading of a day. In the upcoming part and in Recent.
        case day(SportsDay)
        /// The title above the results of the days before today.
        case recentTitle
        case game(SportsGame)
    }

    /// Of a game the game's own id, so that it stays the same row when it moves to Recent.
    public let id: String
    public let content: Content
}

extension Array where Element == SportsGame {
    /// The list of My Teams: the days from today on with any game that is still on, earliest first; then, if there are any, the
    /// results of the days before today, newest first.
    public func myTeamsRows(now: Date, zone: TimeZone) -> [SportsMyTeamsRow] {
        let today = SportsDay(now, in: zone).start(in: zone)
        let since = SportsMyTeamsWindow.range(now: now, zone: zone).lowerBound
        let recent = recentFinished(since: since, before: today).groupedByDay(in: zone, newestFirst: true)
        let upcoming = self.upcoming(from: today).sortedByStart().groupedByDay(in: zone)
        let title = recent.isEmpty ? [] : [SportsMyTeamsRow(id: "recent", content: .recentTitle)]
        return upcoming.flatMap { $0.rows(part: "day") } + title + recent.flatMap { $0.rows(part: "recent") }
    }
}

private extension SportsDayGroup {
    /// `part` tells the two headings apart that a day can have.
    func rows(part: String) -> [SportsMyTeamsRow] {
        [SportsMyTeamsRow(id: "\(part)_\(day.feedText)", content: .day(day))]
            + games.map { SportsMyTeamsRow(id: $0.id, content: .game($0)) }
    }
}
