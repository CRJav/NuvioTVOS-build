import Foundation
import Observation
import SportsCore

/// The window of a finished game: what of it can be watched, each shown as soon as it is found. Never a live channel.
@MainActor @Observable
final class SportsEndedGame {
    /// The channels serve both play from start and the recording.
    private enum Search: CaseIterable { case channels, replay }

    let game: SportsGame
    private(set) var recording: SportsRecording?
    private(set) var replay: SportsReplay?
    private(set) var playFromStart: SportsPlayFromStart?
    /// The searches without an answer, also while they are paused.
    private var open = Set(Search.allCases)

    @ObservationIgnored private var tasks: [Search: Task<Void, Never>] = [:]
    /// Once looked up. A pause during the search for the recording does not look them up again.
    @ObservationIgnored private var options: [SportsChannelOption]?
    @ObservationIgnored private let channels: SportsChannels
    @ObservationIgnored private let sources: SportsEndedSources
    @ObservationIgnored private let now: @Sendable () -> Date

    /// Looks for nothing before `resume()`.
    init(game: SportsGame, channels: SportsChannels, sources: SportsEndedSources, now: @escaping @Sendable () -> Date) {
        self.game = game
        self.channels = channels
        self.sources = sources
        self.now = now
    }

    /// More may come.
    var isLooking: Bool { !open.isEmpty }

    /// What was found, in the order of the rows.
    var choices: [SportsEndedChoice] {
        [
            recording.map(SportsEndedChoice.recording), replay.map(SportsEndedChoice.replay),
            playFromStart.map(SportsEndedChoice.playFromStart),
        ].compactMap { $0 }
    }

    /// Whether the score is hidden and there is one to show.
    func offersFinalScore(_ visibility: SportsScoreVisibility) -> Bool {
        !visibility.showsScore(of: game) && game.finalScoreText(SportsScoreVisibility(showsAllScores: true)) != nil
    }
}

extension SportsEndedGame: Equatable {
    nonisolated static func == (one: SportsEndedGame, other: SportsEndedGame) -> Bool { one === other }
}

// MARK: - Searches

extension SportsEndedGame {
    /// Starts every search that has no answer and isn't running.
    func resume() {
        for search in Search.allCases where open.contains(search) && tasks[search] == nil {
            tasks[search] = Task {
                switch search {
                case .channels: await searchChannels()
                case .replay: await searchReplay()
                }
                // A paused one stays open.
                guard !Task.isCancelled else { return }
                tasks[search] = nil
                open.remove(search)
            }
        }
    }

    func pause() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
    }

    /// The window was closed: nothing starts again.
    func stop() {
        pause()
        open = []
    }

    private func searchChannels() async {
        if options == nil {
            let answer = await channels.lookup(game)
            guard !Task.isCancelled else { return }
            options = answer.options
            playFromStart = SportsPlayFromStart(game: game, options: answer.options, now: now())
        }
        let found = await findRecording(options ?? [])
        if !Task.isCancelled { recording = found }
    }

    private func searchReplay() async {
        let found = await sources.replay(game)
        if !Task.isCancelled { replay = found }
    }

    /// The recording of the best channel that has one. The server is asked only if it can have one of these channels.
    private func findRecording(_ options: [SportsChannelOption]) async -> SportsRecording? {
        guard !options.isEmpty else { return nil }
        let providerIDs = await sources.recordableProviderIDs()
        let recordable = options.filter { providerIDs.contains($0.match.providerID) }
        guard !Task.isCancelled, !recordable.isEmpty else { return nil }
        let recordings = await sources.recordings().filter { $0.holdsStart(of: game) }
        guard !recordings.isEmpty else { return nil }
        for option in recordable {
            guard !Task.isCancelled else { return nil }
            guard let channelID = await sources.recordingChannelID(option.channel) else { continue }
            if let recording = recordings.first(where: { $0.channelID == channelID }) { return recording }
        }
        return nil
    }
}
