import Foundation

/// What the glass player asks when it would show an error on a channel that Sports opened for a game (2.6 T9). One object
/// serves one press. Only Sports sets it (`LiveTVGlassPlayerSession.setGame`); without it the player does what it always did.
@MainActor protocol SportsPlayerQuestion: AnyObject {
    /// Providers (`IPTVSource.id.uuidString`) that had no free stream during this press. None of their channels is opened
    /// any more, and the player opens none of their copies.
    var closedProviderIDs: Set<String> { get }

    /// The player gave up on the copy of `providerID` after its own retries and copies; `isInUse`: that provider has no free
    /// stream. Asks for the game's score first. The caller cancels its task when the viewer does something else meanwhile.
    func next(afterFailureAt providerID: String, isInUse: Bool) async -> SportsPlayerStep
}

enum SportsPlayerStep {
    /// Open this channel instead.
    case open(SportsPlayerChannel)
    /// The game is over: no further channel. The score only if it may be seen.
    case ended(finalScore: String?)
    /// Nothing left: show the error.
    case giveUp
}

struct SportsPlayerChannel {
    let stream: IPTVResolvedLiveStream
    /// As the channel is shown.
    let name: String
    /// Right before the stream opens: makes the live bridge and the lock check those of this channel.
    let willOpen: @MainActor () -> Void
}
