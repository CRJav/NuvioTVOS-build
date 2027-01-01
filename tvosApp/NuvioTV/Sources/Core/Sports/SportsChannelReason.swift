import SportsCore

/// The one reason the chooser gives for a channel: the surest it has.
enum SportsChannelReason: Equatable, Sendable {
    case guide
    case channelName
    /// Nil: the network has no name to show.
    case providerNetwork(String?)
    case network(String?)

    init(_ match: SportsChannelMatch<String>) {
        if match.reasons.contains(.guide) {
            self = .guide
        } else if match.reasons.contains(.channelName) {
            self = .channelName
        } else if match.reasons.contains(.providerNetwork) {
            self = .providerNetwork(match.network)
        } else {
            self = .network(match.network)
        }
    }
}
