import Foundation
import SportsCore

/// A recording on the recording server, as the search for a finished game sees it. Without its title, which can give the score away.
struct SportsRecording: Hashable, Sendable {
    enum Status: Sendable { case completed, recording, other }

    let id: Int64
    /// The number the server gives the channel.
    let channelID: Int64
    let start: Date
    let end: Date
    let status: Status
    /// Where the server has it, without the address.
    let path: String

    /// Whether it can be played and was running when the game began.
    func holdsStart(of game: SportsGame) -> Bool {
        status != .other && start <= game.start && game.start <= end
    }
}

/// A channel whose archive still has the game. The channel alone: its option also has the guide's title of the game.
struct SportsPlayFromStart: Equatable, Sendable {
    /// Longer than almost any game.
    private static let length: TimeInterval = 4 * 3600

    let channel: IPTVBaseChannel
    let start: Date
    let end: Date

    /// The first of `options` on a network of the game whose own archive reaches back to its start.
    init?(game: SportsGame, options: [SportsChannelOption], now: Date) {
        let end = min(game.start + Self.length, now)
        guard !game.broadcasts.isEmpty, game.start < end else { return nil }
        let option = options.first {
            $0.match.network != nil && LiveTVGlassCatchup.isInArchive(
                start: game.start.timeIntervalSince1970, stop: end.timeIntervalSince1970, now: now.timeIntervalSince1970,
                days: LiveTVGlassCatchup.archiveDays($0.channel)
            )
        }
        guard let option else { return nil }
        channel = option.channel
        start = game.start
        self.end = end
    }
}

/// Something found for a finished game that can be played.
enum SportsEndedChoice: Equatable, Sendable {
    case recording(SportsRecording)
    case replay(SportsReplay)
    case playFromStart(SportsPlayFromStart)

    var row: SportsEndedRow {
        switch self {
        case .recording: return .recording
        case .replay: return .replay
        case .playFromStart: return .playFromStart
        }
    }
}

/// What the window of a finished game asks the app. What can't be read counts as nothing.
struct SportsEndedSources: Sendable {
    /// `IPTVSource.id.uuidString` of the providers whose channels the recording server has.
    let recordableProviderIDs: @MainActor @Sendable () async -> Set<String>
    let recordings: @MainActor @Sendable () async -> [SportsRecording]
    /// `SportsRecording.channelID` of a channel.
    let recordingChannelID: @MainActor @Sendable (IPTVBaseChannel) async -> Int64?
    let replay: @MainActor @Sendable (SportsGame) async -> SportsReplay?
}
