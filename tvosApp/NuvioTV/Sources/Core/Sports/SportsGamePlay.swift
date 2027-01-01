import Foundation
import SportsCore

/// A game whose channel is open in the player: finds the next one when that fails. Made for each opening. It does not ask
/// `SportsPlaybackHost.mayOpen`, as the player itself is over the tab; the player cancels the task instead.
@MainActor final class SportsGamePlay: SportsPlayerQuestion {
    private var game: SportsGame
    private let options: [SportsChannelOption]
    private var opened: SportsChannelOption
    private var retry: SportsAutoRetry<String>

    private let data: SportsData
    private let channels: SportsChannels
    private let memory: SportsSessionMemory
    /// Not weak: the player can outlive the screen it was opened from.
    private let host: any SportsPlaybackHost
    private let now: @Sendable () -> Date

    /// - Parameter options: all channels of the game, the best first.
    init(
        game: SportsGame, options: [SportsChannelOption], opened: SportsChannelOption, data: SportsData, channels: SportsChannels,
        memory: SportsSessionMemory, host: any SportsPlaybackHost, now: @escaping @Sendable () -> Date
    ) {
        self.game = game
        self.options = options
        self.opened = opened
        self.data = data
        self.channels = channels
        self.memory = memory
        self.host = host
        self.now = now
        retry = SportsAutoRetry(
            failedEarlier: memory.failedChannels(gameID: game.id, profileID: data.profileID, now: now())
        )
    }

    var closedProviderIDs: Set<String> { retry.closedProviderIDs }

    /// The ids of the channels offered for the game.
    var channelIDs: Set<String> { Set(options.map(\.channel.id)) }

    func next(afterFailureAt providerID: String, isInUse: Bool) async -> SportsPlayerStep {
        guard !Task.isCancelled else { return .giveUp }
        if isInUse {
            // A provider without a free stream says nothing about the channel.
            retry.close(providerID: providerID)
        } else {
            markFailed(opened)
        }

        game = game.afterFreshRead(await data.freshGame(game))
        guard !Task.isCancelled else { return .giveUp }
        if game.state == .finished {
            memory.clearFailedChannels(gameID: game.id, profileID: data.profileID)
            return .ended(finalScore: game.finalScoreText(data.visibility))
        }
        return await openNext()
    }

    private func openNext() async -> SportsPlayerStep {
        var last = opened
        // `.other`: a provider in use is closed already, and it need not be the one of `last`.
        while let match = retry.next(in: options.map(\.match), after: last.match, because: .other),
              let option = options.first(where: { $0.id == match.key }) {
            let channel = try? await host.resolve(option)
            guard !Task.isCancelled else { return .giveUp }
            if let channel {
                // Only when it opens: the player drops the answer when the app left the front meanwhile.
                return .open(SportsPlayerChannel(stream: channel.stream, name: channel.name) { [weak self] in
                    self?.opened = option
                    channel.willOpen()
                })
            }
            markFailed(option)
            last = option
        }
        return .giveUp
    }

    private func markFailed(_ option: SportsChannelOption) {
        memory.markFailed(option.id, gameID: game.id, profileID: data.profileID, now: now())
        channels.forget(gameID: game.id)
    }
}
