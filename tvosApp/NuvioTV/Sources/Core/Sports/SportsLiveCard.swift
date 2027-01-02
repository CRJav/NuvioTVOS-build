import Foundation
import Observation
import SportsCore

/// The large card with a live game on the start page. It chooses from the games the posters brought and asks the feeds for
/// nothing itself. A game it shows stays until it is over, whatever else starts.
@MainActor @Observable
final class SportsLiveCard {
    /// How long a choice waits in all: for the other posters and the channels, and then for the poster of its game.
    private static let maxWait: TimeInterval = 4
    private static let waitStep: TimeInterval = 0.5

    private(set) var game: SportsGame? {
        didSet { data.largeCardGameID = game?.id }
    }
    /// The channel a press would start at once; nil when it would show the list, or while it is not known yet.
    private(set) var channel: SportsChannelOption?

    /// Set by the screen: the card has the highlight, or gets it back after a player or window. A game that ends stays as long.
    @ObservationIgnored var isHeld = false {
        didSet { if oldValue, !isHeld { update() } }
    }

    @ObservationIgnored private let data: SportsData
    @ObservationIgnored private let channels: SportsChannels
    @ObservationIgnored private let memory: SportsSessionMemory
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: SportsFeedReader.Sleep

    @ObservationIgnored private var choosing: Task<Void, Never>?
    @ObservationIgnored private var lookup: Task<Void, Never>?
    /// Goes up with every run and every end of one, so that a late answer is known as one.
    @ObservationIgnored private var run = 0

    /// `sleep` waits between two looks at what is still loading; tests pass their own.
    init(
        data: SportsData, channels: SportsChannels, memory: SportsSessionMemory = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping SportsFeedReader.Sleep = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) {
        self.data = data
        self.channels = channels
        self.memory = memory
        self.now = now
        self.sleep = sleep
    }

    deinit {
        choosing?.cancel()
        lookup?.cancel()
    }
}

// MARK: - What changes it

extension SportsLiveCard {
    /// Something it depends on may have changed: the games, the settings, or whether the start page is read at all.
    func update() {
        guard data.isStartPageRead else { return stop() }
        let candidates = candidates
        if let shown = game {
            if let fresh = candidates.first(where: { $0.id == shown.id }) {
                show(fresh)
                // One that runs already goes on: the posters land in quick succession.
                if lookup == nil { lookUpChannel(of: fresh) }
                return
            }
            stop()
            if channel != nil { channel = nil }
            if isHeld {
                if let over = value(ofGame: shown.id) { show(over) }
                return
            }
            game = nil
        }
        if candidates.isEmpty {
            stop()
        } else if choosing == nil {
            choose()
        }
    }

    /// The start page is no longer read. What is shown stays.
    func stop() {
        run += 1
        choosing?.cancel()
        choosing = nil
        lookup?.cancel()
        lookup = nil
        // A choice that ends here had named its game already.
        data.largeCardGameID = game?.id
    }

    private var candidates: [SportsGame] {
        let settings = data.settings
        return SportsLiveCardRule.candidates(
            in: data.posters.mapValues(\.games), followed: settings.followedTeams,
            starredSports: settings.starredSports, starredSoccer: settings.starredSoccerLeagues
        )
    }

    /// As the posters have it, in whatever state.
    private func value(ofGame id: String) -> SportsGame? {
        data.posters.values.lazy.flatMap(\.games).first { $0.id == id }
    }

    private func show(_ game: SportsGame) {
        if self.game != game { self.game = game }
    }

    private func show(_ channel: SportsChannelOption?) {
        if self.channel != channel { self.channel = channel }
    }
}

// MARK: - Choosing a game

extension SportsLiveCard {
    private func choose() {
        run += 1
        let run = run
        choosing = Task { [weak self] in await self?.choose(run) }
    }

    private func isCurrent(_ run: Int) -> Bool { run == self.run && !Task.isCancelled }

    private func choose(_ run: Int) async {
        let began = now()
        await wait(run, since: began) { !self.data.hasLandedAllGames || self.channels.isFirstLoadRunning }
        guard isCurrent(run) else { return }
        while true {
            var found: [String: [SportsChannelOption]] = [:]
            let choice = await SportsLiveCardRule.choice(among: candidates) { game in
                guard self.isCurrent(run), let options = await self.channels.options(for: game) else { return false }
                found[game.id] = options
                return self.channel(for: game, of: options, choosesChannelOnClick: false) != nil
            }
            guard isCurrent(run) else { return }
            // The profile's switch can go off without a word.
            guard data.isStartPageRead, let choice else { return stop() }
            // So that the poster goes from this game to the next one in one step, when the card appears.
            data.prepareLargeCard(gameID: choice.id)
            await wait(run, since: began) { self.data.isPreparingLargeCard }
            guard isCurrent(run) else { return }
            // It can have ended meanwhile.
            guard let game = candidates.first(where: { $0.id == choice.id }) else { continue }
            choosing = nil
            show(game)
            show(channel(for: game, of: found[game.id] ?? []))
            return
        }
    }

    /// Until `isLoading` is false, or `maxWait` after `began`, the start of the choice.
    private func wait(_ run: Int, since began: Date, while isLoading: () -> Bool) async {
        while isCurrent(run), isLoading() {
            let left = min(Self.maxWait, Self.maxWait - now().timeIntervalSince(began))
            guard left > 0 else { return }
            try? await sleep(min(Self.waitStep, left))
        }
    }
}

// MARK: - Its channel

extension SportsLiveCard {
    /// The one shown stays until the answer is there.
    private func lookUpChannel(of game: SportsGame) {
        run += 1
        let run = run
        lookup = Task { [weak self, channels] in
            let options = await channels.options(for: game)
            guard let self, self.isCurrent(run) else { return }
            self.lookup = nil
            guard let options, let shown = self.game else { return }
            self.show(self.channel(for: shown, of: options))
        }
    }

    /// The channel a press on `game` starts without asking.
    private func channel(
        for game: SportsGame, of options: [SportsChannelOption], choosesChannelOnClick: Bool? = nil
    ) -> SportsChannelOption? {
        let now = now()
        let result = game.press(
            matches: options.map(\.match), isHeld: false, now: now,
            chosen: memory.chosenChannel(gameID: game.id, profileID: data.profileID),
            failed: memory.failedChannels(gameID: game.id, profileID: data.profileID, now: now),
            choosesChannelOnClick: choosesChannelOnClick ?? data.settings.choosesChannelOnClick
        )
        guard case .play(let key) = result else { return nil }
        return options.first { $0.id == key }
    }
}
