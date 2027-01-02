import Foundation

/// A channel that may show a game, with the programme it has on at `SportsGame.guideMoment(now:)`.
public struct SportsChannelCandidate<Key: Hashable> {
    public let key: Key
    public let providerID: String
    public let channelName: String
    public let programmeTitle: String?
    public let programmeSubtitle: String?

    public init(
        key: Key, providerID: String, channelName: String, programmeTitle: String? = nil, programmeSubtitle: String? = nil
    ) {
        self.key = key
        self.providerID = providerID
        self.channelName = channelName
        self.programmeTitle = programmeTitle
        self.programmeSubtitle = programmeSubtitle
    }
}

extension SportsChannelCandidate: Equatable, Hashable {}
extension SportsChannelCandidate: Sendable where Key: Sendable {}

/// Why a channel is on the list of a game.
public enum SportsMatchReason: Hashable, Sendable, CaseIterable {
    /// Its programme names the game.
    case guide
    /// Its own name names the game.
    case channelName
    /// It is a channel of a network that shows the game.
    case network
    /// It is the first provider's copy of a network with one feed, whose guide says "Live: College Football" or the
    /// like; its name holds no service with many games, and no other copy shows another game.
    case providerNetwork
}

/// A channel found for a game.
public struct SportsChannelMatch<Key: Hashable> {
    public let key: Key
    public let providerID: String
    public let channelName: String
    public let reasons: Set<SportsMatchReason>
    public let score: Int
    /// The network of the game this channel belongs to, as ESPN names it.
    public let network: String?
    /// Whether guide and name hold nothing better than the places of the teams ("Dallas at Houston").
    public let namesOnlyPlaces: Bool
    /// Whether this is a professional game on a service that shows many at the same time, or on a channel whose name holds
    /// such a service beside the network ("ESPN | ESPN+ 041", but not "ESPN UNLTD 307: ABC: ..."). There two places do not tell
    /// which one is meant; for a school the place is its usual name.
    public let isOneOfManyGames: Bool
    /// Whether guide or name may as well mean another game: "Hilltop Otters at Herons". Such a channel is listed
    /// behind all others, never sure.
    public let isUnclear: Bool

    public init(
        key: Key,
        providerID: String,
        channelName: String,
        reasons: Set<SportsMatchReason>,
        score: Int,
        network: String? = nil,
        namesOnlyPlaces: Bool = false,
        isOneOfManyGames: Bool = false,
        isUnclear: Bool = false
    ) {
        self.key = key
        self.providerID = providerID
        self.channelName = channelName
        self.reasons = reasons
        self.score = score
        self.network = network
        self.namesOnlyPlaces = namesOnlyPlaces
        self.isOneOfManyGames = isOneOfManyGames
        self.isUnclear = isUnclear
    }

    /// Whether the channel itself names the game: good enough to record. Places alone fit the games of several
    /// leagues, so they count only on a network of this game, and not for a professional one where
    /// the name holds a service that shows many at once.
    public var isNamed: Bool {
        guard !isUnclear, reasons.contains(.guide) || reasons.contains(.channelName) else { return false }
        return !namesOnlyPlaces || (network != nil && !isOneOfManyGames)
    }

    /// Whether the channel may play without asking.
    public var isSure: Bool {
        isNamed || (reasons.contains(.providerNetwork) && !isUnclear)
    }
}

extension SportsChannelMatch: Equatable, Hashable {}
extension SportsChannelMatch: Sendable where Key: Sendable {}

// MARK: - Pressing a game

public enum SportsPressAction: Hashable, Sendable {
    /// Start `bestSureMatch()`.
    case play
    /// Show the list of channels.
    case choose
}

extension Sequence {
    /// The channel a press may start without asking.
    public func bestSureMatch<Key>() -> SportsChannelMatch<Key>? where Element == SportsChannelMatch<Key> {
        first(where: \.isSure)
    }

    /// What a press does once the channels are known. A viewer who chooses on click is asked as soon as more than
    /// one channel is sure; without a sure one everybody is asked.
    public func pressAction<Key>(choosesChannelOnClick: Bool) -> SportsPressAction where Element == SportsChannelMatch<Key> {
        switch lazy.filter(\.isSure).prefix(2).count {
        case 0: .choose
        case 1: .play
        default: choosesChannelOnClick ? .choose : .play
        }
    }
}

/// What pressing a game leads to.
public enum SportsPressResult<Key: Hashable> {
    /// The game is over: no channel shows it any more.
    case ended
    case play(Key)
    /// Show the list of channels.
    case choose
}

extension SportsPressResult: Equatable, Hashable {}
extension SportsPressResult: Sendable where Key: Sendable {}

extension SportsGame {
    /// What a press on this game does once its channels are known.
    /// - Parameters:
    ///   - isHeld: the viewer held OK to see the channels.
    ///   - chosen: the channel the viewer chose for this game before.
    ///   - failed: channels that did not play for this game a short while ago.
    public func press<Key>(
        matches: [SportsChannelMatch<Key>], isHeld: Bool, now: Date, chosen: Key?, failed: Set<Key>, choosesChannelOnClick: Bool
    ) -> SportsPressResult<Key> {
        if state == .finished { return .ended }
        guard !isHeld, mayPlayNow(now: now) else { return .choose }
        let playable = matches.filter { !failed.contains($0.key) }
        // Chosen by hand, so it need not be a sure one, and the viewer is not asked again.
        if let chosen, playable.contains(where: { $0.key == chosen }) { return .play(chosen) }
        guard playable.pressAction(choosesChannelOnClick: choosesChannelOnClick) == .play,
              let best = playable.bestSureMatch() else { return .choose }
        return .play(best.key)
    }

    /// The moment the guide is read for: now while the game is on, else a little after its start, when a show before
    /// the game is over.
    public func guideMoment(now: Date) -> Date {
        state == .live ? now : start.addingTimeInterval(10 * 60)
    }
}
