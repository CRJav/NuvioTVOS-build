import Foundation
import SportsCore

/// What Sports remembers of each profile until the app ends: the channel chosen for a game, the channels that failed for it and
/// the games whose final score was shown. Any thread, as profiles are removed from any.
/// A channel is named by `IPTVFavoritesStore.key(sourceID:channelID:)`.
final class SportsSessionMemory: @unchecked Sendable {
    static let shared = SportsSessionMemory()

    private let lock = NSLock()
    /// By profile, then by game.
    private var chosen: [String: [String: String]] = [:]
    private var failed = SportsFailedPicks<String>()
    private var shown: [String: Set<String>] = [:]

    func chosenChannel(gameID: String, profileID: String) -> String? {
        lock.withLock { chosen[profileID]?[gameID] }
    }

    /// The viewer chose `channel`: an earlier failure of it is forgiven.
    func chooseChannel(_ channel: String, gameID: String, profileID: String) {
        lock.withLock {
            chosen[profileID, default: [:]][gameID] = channel
            failed.forgive(channel, forGame: gameID, profileID: profileID)
        }
    }

    /// `channel` did not play: it is no longer the chosen one, and is skipped for half an hour.
    func markFailed(_ channel: String, gameID: String, profileID: String, now: Date) {
        lock.withLock {
            if chosen[profileID]?[gameID] == channel { chosen[profileID]?[gameID] = nil }
            failed.mark(channel, forGame: gameID, profileID: profileID, now: now)
        }
    }

    func failedChannels(gameID: String, profileID: String, now: Date) -> Set<String> {
        lock.withLock { failed.failed(forGame: gameID, profileID: profileID, now: now) }
    }

    /// The game is over: its failed channels no longer matter.
    func clearFailedChannels(gameID: String, profileID: String) {
        lock.withLock { failed.clear(gameID: gameID, profileID: profileID) }
    }

    func shownGameIDs(profileID: String) -> Set<String> {
        lock.withLock { shown[profileID] ?? [] }
    }

    /// The viewer asked for the final score of this game.
    func showFinalScore(gameID: String, profileID: String) {
        let isNew = lock.withLock { shown[profileID, default: []].insert(gameID).inserted }
        if isNew { NotificationCenter.default.post(name: SportsSettingsStore.didChange, object: profileID) }
    }

    /// A profile was deleted. Its id can be used again, so nothing of it may stay. Its settings are gone by now too: the
    /// notice makes an open `SportsData` of that id forget both.
    func removeProfile(_ profileID: String) {
        lock.withLock {
            chosen[profileID] = nil
            shown[profileID] = nil
            failed.forget(profileID: profileID)
        }
        NotificationCenter.default.post(name: SportsSettingsStore.didChange, object: profileID)
    }
}
