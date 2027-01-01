/// What can be highlighted in the window with the channels of a game, and where the highlight goes.
enum SportsChooserRow: Hashable, Sendable {
    /// "Record this game".
    case record
    /// A channel to record, by `SportsChannelOption.id`.
    case candidate(String)
    /// Ends "Record this game", not the window.
    case cancel
    /// A channel to play, by `SportsChannelOption.id`.
    case channel(String)
    case done

    /// When the window opens, and when "Record this game" is back at its start.
    static func start(isOffered: Bool, channels: [SportsChannelOption]) -> SportsChooserRow {
        if isOffered { return .record }
        return channels.first.map { .channel($0.id) } ?? .done
    }

    /// After a step of "Record this game": its first control, and never a channel to play while it goes on. Nil: the highlight
    /// stays, or the question places it itself.
    static func after(
        _ old: SportsGameRecording.Step, _ new: SportsGameRecording.Step, candidates: [SportsChannelOption],
        isOffered: Bool, channels: [SportsChannelOption]
    ) -> SportsChooserRow? {
        switch new {
        case .idle:
            return start(isOffered: isOffered, channels: channels)
        case .searching, .noListing, .message:
            return .cancel
        case .submitting where old == .choosing:
            // On the picked row, which is still there.
            return nil
        case .choosing, .submitting:
            // A single channel has no row.
            guard candidates.count > 1 else { return .cancel }
            return .candidate(candidates[0].id)
        case .asking:
            return nil
        }
    }
}
