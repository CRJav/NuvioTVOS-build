import Foundation
import Observation
import SportsCore

/// The app's side of opening a channel for a game, or a stand-in in tests.
@MainActor protocol SportsPlaybackHost: AnyObject {
    /// Whether a channel or window may open now: the app is in front, this profile is active, its Live TV switch is on, the
    /// Sports tab is selected and nothing is over it. Read again after every wait, also right after `SportsScreenModel.window`
    /// was closed, so it must go by the model's window and not by what is still on its way off the screen.
    var mayOpen: Bool { get }
    /// Ends the streams that would take the one `option` needs.
    func endOtherStreams(for option: SportsChannelOption)
    /// Nil when the channel has no stream.
    func resolve(_ option: SportsChannelOption) async throws -> SportsPlayerChannel?
    /// Ends Picture in Picture, unless it plays this address.
    func endPictureInPicture(unless url: URL)
    /// Returns when the providers have noticed the streams that ended.
    func waitForStops() async
    /// `game` is for the player, which asks it when the channel fails.
    func open(_ channel: SportsPlayerChannel, option: SportsChannelOption, game: any SportsPlayerQuestion)

    /// For the window of a finished game.
    var endedSources: SportsEndedSources { get }
    /// Ends every other stream, Picture in Picture too.
    func endOtherStreams()
    /// What plays `choice`, named `title`; nil when there is none. Reads the place of a replay only now, after Picture in
    /// Picture noted its own.
    func film(for choice: SportsEndedChoice, title: String) async throws -> SportsFilm?
    func open(_ film: SportsFilm)
}

/// What happens when a game or a fight replay is pressed: one press is one operation, and only one runs. After every wait it goes
/// on only while it is still the current one and the host allows it, so nothing opens late.
@MainActor @Observable
final class SportsGameOpener {
    /// The game whose channels are looked up or opened, or `SportsReplay.placeKey` of the fight replay that is opened.
    private(set) var findingGameID: String?
    /// The channel or film of the last press had no stream.
    private(set) var hasPlaybackError = false

    /// Weak: it belongs to the screen, which must keep it. Without one nothing opens.
    @ObservationIgnored weak var host: (any SportsPlaybackHost)?
    /// Set by `SportsScreenModel`, which owns the window.
    @ObservationIgnored var showWindow: @MainActor (SportsWindow) -> Void = { _ in }
    @ObservationIgnored var closeWindow: @MainActor () -> Void = {}
    /// A recording was scheduled from the window.
    @ObservationIgnored var scheduled: @MainActor (SportsRecordingNotice) -> Void = { _ in }

    @ObservationIgnored private let data: SportsData
    @ObservationIgnored private let channels: SportsChannels
    @ObservationIgnored private let recorder: any SportsRecorder
    @ObservationIgnored private let memory: SportsSessionMemory
    @ObservationIgnored private let now: @Sendable () -> Date

    @ObservationIgnored private var task: Task<Void, Never>?
    /// Goes up with every operation and every stop, so that a late answer is known as one.
    @ObservationIgnored private var operation = 0

    init(
        data: SportsData, channels: SportsChannels, recorder: any SportsRecorder, memory: SportsSessionMemory = .shared,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.data = data
        self.channels = channels
        self.recorder = recorder
        self.memory = memory
        self.now = now
    }

    var isRunning: Bool { findingGameID != nil }
}

// MARK: - What the viewer does

extension SportsGameOpener {
    /// OK on a game. `key` is its card, where the highlight returns to after a window.
    func press(_ game: SportsGame, key: SportsFocusKey) {
        find(game, key: key, isHeld: false)
    }

    /// OK held on a game: always shows its channels.
    func hold(_ game: SportsGame, key: SportsFocusKey) {
        find(game, key: key, isHeld: true)
    }

    /// A channel picked in the window of a game.
    func choose(_ option: SportsChannelOption, in chooser: SportsChooser) {
        memory.chooseChannel(option.id, gameID: chooser.game.id, profileID: data.profileID)
        closeWindow()
        start(chooser.game.id) { opener, operation in
            await opener.play(option, of: chooser.options, for: chooser.game, operation)
        }
    }

    /// Something found for a finished game, picked in its window. `title` is the name it gets in the player.
    func play(_ choice: SportsEndedChoice, of ended: SportsEndedGame, title: String) {
        closeWindow()
        start(ended.game.id) { opener, operation in
            await opener.play(choice, title: title, operation)
        }
    }

    /// OK on a fight replay. `title` is the name it gets in the player; the provider's own can give the result away.
    func play(_ replay: SportsReplay, title: String) {
        // The same replay again: its operation goes on.
        guard findingGameID != replay.placeKey, host?.mayOpen == true else { return }
        start(replay.placeKey) { opener, operation in
            await opener.play(.replay(replay), title: title, operation)
        }
    }

    /// For this game and profile only.
    func showFinalScore(of ended: SportsEndedGame) {
        memory.showFinalScore(gameID: ended.game.id, profileID: data.profileID)
    }

    /// The page or the tab was left.
    func clearError() {
        if hasPlaybackError { hasPlaybackError = false }
    }

    func stop() {
        operation += 1
        task?.cancel()
        task = nil
        if findingGameID != nil { findingGameID = nil }
    }
}

// MARK: - One operation

extension SportsGameOpener {
    private func find(_ game: SportsGame, key: SportsFocusKey, isHeld: Bool) {
        // The same game again: its operation goes on.
        guard findingGameID != game.id, host?.mayOpen == true else { return }
        start(game.id) { opener, operation in
            await opener.lookUp(game, key: key, isHeld: isHeld, operation)
        }
    }

    private func start(_ id: String, _ steps: @escaping @MainActor (SportsGameOpener, Int) async -> Void) {
        stop()
        clearError()
        findingGameID = id
        let operation = operation
        task = Task {
            await steps(self, operation)
            if operation == self.operation { stop() }
        }
    }

    /// Asked after every wait.
    private func mayGoOn(_ operation: Int) -> Bool {
        operation == self.operation && !Task.isCancelled && host?.mayOpen == true
    }

    private func lookUp(_ pressed: SportsGame, key: SportsFocusKey, isHeld: Bool, _ operation: Int) async {
        var game = pressed
        if pressed.needsFreshStatus(now: now()) {
            game = pressed.afterFreshRead(await data.freshGame(pressed))
            guard mayGoOn(operation) else { return }
        }
        // Before the lookup, which can take seconds.
        guard game.state != .finished else { return showEnd(of: game, pressed: pressed, key: key, operation) }

        let answer = await channels.lookup(game)
        guard mayGoOn(operation) else { return }
        let result = game.press(
            matches: answer.options.map(\.match), isHeld: isHeld, now: now(),
            chosen: memory.chosenChannel(gameID: game.id, profileID: data.profileID),
            failed: memory.failedChannels(gameID: game.id, profileID: data.profileID, now: now()),
            choosesChannelOnClick: data.settings.choosesChannelOnClick
        )
        switch result {
        case .ended:
            showEnd(of: game, pressed: pressed, key: key, operation)
        case .choose:
            showWindow(.channels(SportsChooser(
                game: game, options: answer.options, openerKey: key, isComplete: answer.isComplete,
                recording: SportsGameRecording(game: game, channels: channels, recorder: recorder) { [weak self] in
                    self?.scheduled($0)
                }
            )))
        case .play(let channel):
            guard let option = answer.options.first(where: { $0.id == channel }) else { return }
            await play(option, of: answer.options, for: game, operation)
        }
    }

    private func showEnd(of game: SportsGame, pressed: SportsGame, key: SportsFocusKey, _ operation: Int) {
        guard mayGoOn(operation), let host else { return }
        let ended = SportsEndedGame(game: game, channels: channels, sources: host.endedSources, now: now)
        showWindow(.ended(ended, openerKey: key))
        ended.resume()
        // The page still shows it as running.
        if pressed.state != .finished { data.refresh() }
    }

    private func play(
        _ option: SportsChannelOption, of options: [SportsChannelOption], for game: SportsGame, _ operation: Int
    ) async {
        guard mayGoOn(operation), let host else { return }
        host.endOtherStreams(for: option)
        let channel = try? await host.resolve(option)
        guard mayGoOn(operation) else { return }
        guard let channel else {
            memory.markFailed(option.id, gameID: game.id, profileID: data.profileID, now: now())
            channels.forget(gameID: game.id)
            hasPlaybackError = true
            return
        }
        host.endPictureInPicture(unless: channel.stream.url)
        await host.waitForStops()
        guard mayGoOn(operation) else { return }
        host.open(channel, option: option, game: SportsGamePlay(
            game: game, options: options, opened: option, data: data, channels: channels, memory: memory, host: host, now: now
        ))
    }

    private func play(_ choice: SportsEndedChoice, title: String, _ operation: Int) async {
        guard mayGoOn(operation), let host else { return }
        host.endOtherStreams()
        let film = try? await host.film(for: choice, title: title)
        guard mayGoOn(operation) else { return }
        guard let film else {
            hasPlaybackError = true
            return
        }
        await host.waitForStops()
        guard mayGoOn(operation) else { return }
        host.open(film)
    }
}
