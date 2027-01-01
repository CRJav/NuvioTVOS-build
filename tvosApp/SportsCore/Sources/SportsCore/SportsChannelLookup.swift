import Foundation

extension Array {
    /// What the list of channels offers: every sure match, and others up to `limit` in all; of the unclear ones as many
    /// again, so that neither kind pushes the other out. The matches are ranked.
    public func offeredMatches<Key>(limit: Int = 30) -> [SportsChannelMatch<Key>] where Element == SportsChannelMatch<Key> {
        var left = Swift.max(limit, count(where: \.isSure)), unclearLeft = limit
        return filter { match in
            if match.isUnclear { unclearLeft -= 1 } else { left -= 1 }
            return (match.isUnclear ? unclearLeft : left) >= 0
        }
    }
}

/// The answers of the last lookups, so that a game asked for again is not searched again at once.
///
/// `Revision` stands for all an answer depends on (the channels, the locks, the order of the providers, the home
/// city, ...): an answer of another revision is out of date.
public struct SportsKeptLookups<Revision: Equatable, Answer> {
    public static var maxAge: TimeInterval { 30 }

    private struct Place: Hashable {
        let profileID: String
        let gameID: String
    }

    private var kept: [Place: (answer: Answer, revision: Revision, date: Date)] = [:]

    public init() {}

    public func answer(forGame gameID: String, profileID: String, revision: Revision, now: Date) -> Answer? {
        guard let entry = kept[Place(profileID: profileID, gameID: gameID)], entry.revision == revision,
              Self.isFresh(entry.date, now) else { return nil }
        return entry.answer
    }

    public mutating func keep(_ answer: Answer, forGame gameID: String, profileID: String, revision: Revision, now: Date) {
        kept = kept.filter { Self.isFresh($0.value.date, now) }
        kept[Place(profileID: profileID, gameID: gameID)] = (answer, revision, now)
    }

    /// Forgets a game in every profile, after one of its channels failed.
    public mutating func forget(gameID: String) {
        kept = kept.filter { $0.key.gameID != gameID }
    }

    private static func isFresh(_ date: Date, _ now: Date) -> Bool {
        now.isWithin(maxAge, after: date)
    }
}

/// When the channels are loaded again because no sure one was found for a game.
public struct SportsReloadPauses {
    /// How long a lookup waits for the new channels. After that it goes on with what it has, and the load finishes by itself.
    public static let maxWait: TimeInterval = 8
    /// One load for all games in this time.
    static let pause: TimeInterval = 2 * 60
    /// A game it did not help waits this long.
    static let pauseAfterNoHelp: TimeInterval = 20 * 60

    private var lastReload: Date?
    private var noHelp: [String: Date] = [:]

    public init() {}

    /// Whether to load the channels now, for a game without a sure one. A yes counts as the load of the next two minutes.
    public mutating func startsReload(for game: SportsGame, now: Date) -> Bool {
        guard game.mayPlayNow(now: now) else { return false }
        if let date = noHelp[game.id], now.isWithin(Self.pauseAfterNoHelp, after: date) { return false }
        if let lastReload, now.isWithin(Self.pause, after: lastReload) { return false }
        lastReload = now
        return true
    }

    /// Notes what came of it. `foundSure` is false too when no provider was due for a load; a load that took longer
    /// than `maxWait` is not noted.
    public mutating func finishedReload(forGame gameID: String, foundSure: Bool, now: Date) {
        noHelp = noHelp.filter { now.isWithin(Self.pauseAfterNoHelp, after: $0.value) }
        noHelp[gameID] = foundSure ? nil : now
    }
}

extension Date {
    /// Less than `seconds` after `date`. A date in the future, from a clock that was set back, is not within.
    func isWithin(_ seconds: TimeInterval, after date: Date) -> Bool {
        (0..<seconds).contains(timeIntervalSince(date))
    }
}
