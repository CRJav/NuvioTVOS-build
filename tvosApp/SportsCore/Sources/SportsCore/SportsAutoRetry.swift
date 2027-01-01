import Foundation

/// What happens when the channel opened for a game fails to play. One value serves one press.
public struct SportsAutoRetry<Key: Hashable> {
    public enum Failure: Hashable, Sendable {
        /// The provider has no free stream left: none of its channels will play.
        case inUse
        case other
    }

    /// How many channels are opened for one press before the error shows.
    public static var maxChannels: Int { 3 }

    private var failedKeys: Set<Key>
    /// Providers that had no free stream during this press.
    public private(set) var closedProviderIDs: Set<String> = []
    private var openedChannels = 1

    /// - Parameter failedEarlier: channels that failed before this press; they are not tried again.
    public init(failedEarlier: Set<Key> = []) {
        failedKeys = failedEarlier
    }

    /// The channel to open after `failed`: the best sure one that has not failed, of a provider that is not closed.
    /// One that is not sure is never opened, it may show another game. Nil when none is left or `maxChannels` were open.
    public mutating func next(
        in matches: [SportsChannelMatch<Key>], after failed: SportsChannelMatch<Key>, because failure: Failure
    ) -> SportsChannelMatch<Key>? {
        failedKeys.insert(failed.key)
        if failure == .inUse { closedProviderIDs.insert(failed.providerID) }
        guard openedChannels < Self.maxChannels else { return nil }
        let next = matches.first { $0.isSure && !failedKeys.contains($0.key) && !isClosed(providerID: $0.providerID) }
        if next != nil { openedChannels += 1 }
        return next
    }

    /// No channel of this provider is opened any more. For a copy the player took by itself: its provider need not be that of
    /// the channel given to `next`.
    public mutating func close(providerID: String) {
        closedProviderIDs.insert(providerID)
    }

    /// Whether the provider was in use during this press. Other copies of a channel must not be tried there either.
    public func isClosed(providerID: String) -> Bool {
        closedProviderIDs.contains(providerID)
    }
}

extension SportsAutoRetry: Sendable where Key: Sendable {}
