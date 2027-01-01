import Foundation
import SportsCore
@testable import NuvioTV

/// 2.6 T9: stands in for the app's side of opening a channel. It notes every call and can hold `resolve` and `waitForStops` open.
/// A held call does not hear of a cancelled task, so that it answers late.
@MainActor final class SportsPlaybackHostFake: SportsPlaybackHost {
    struct NoStream: Error {}
    enum Answer { case stream, empty, failure }

    var mayOpen = true
    /// `end a`, `resolve a`, `pip a`, `wait`, `open a`: channels by their name. For a finished game `end all`, `film`, `wait`,
    /// `open film`.
    private(set) var calls: [String] = []
    /// By channel name; a stream for any other.
    var answers: [String: Answer] = [:]
    /// `resolve`, `wait`, `film`, or one of `questions`.
    var held: Set<String> = []
    private(set) var game: (any SportsPlayerQuestion)?
    private var waiting: [(name: String, call: CheckedContinuation<Void, Never>)] = []

    /// What the window of a finished game asked: `providers`, `recordings`, `number a`, `replay`.
    private(set) var questions: [String] = []
    var recordableProviderIDs: Set<String> = []
    var recordings: [SportsRecording] = []
    /// The recording server's numbers by channel name.
    var numbers: [String: Int64] = [:]
    var replay: SportsReplay?
    var places: SportsReplayPlaces?
    var filmAnswer = Answer.stream
    private(set) var film: SportsFilm?

    var opened: [String] { calls.filter { $0.hasPrefix("open ") } }
    var isHolding: Bool { !waiting.isEmpty }

    func release() {
        held = []
        let waiting = waiting
        self.waiting = []
        for call in waiting { call.call.resume() }
    }

    /// Lets only `name` go on.
    func release(_ name: String) {
        held.remove(name)
        let released = waiting.filter { $0.name == name }
        waiting.removeAll { $0.name == name }
        for call in released { call.call.resume() }
    }

    func isHolding(_ name: String) -> Bool { waiting.contains { $0.name == name } }

    func endOtherStreams(for option: SportsChannelOption) { calls.append("end \(option.channel.name)") }

    func resolve(_ option: SportsChannelOption) async throws -> SportsPlayerChannel? {
        let channel = option.channel
        calls.append("resolve \(channel.name)")
        await hold("resolve")
        switch answers[channel.name] ?? .stream {
        case .empty: return nil
        case .failure: throw NoStream()
        case .stream:
            let stream = IPTVResolvedLiveStream(
                url: channel.streamURL!, headers: [:], channel: channel, backupIndex: 0, addonAttempt: 0, backupLabel: nil,
                programmes: []
            )
            return SportsPlayerChannel(stream: stream, name: channel.name, willOpen: {})
        }
    }

    func endPictureInPicture(unless url: URL) { calls.append("pip \(url.lastPathComponent)") }

    func waitForStops() async {
        calls.append("wait")
        await hold("wait")
    }

    func open(_ channel: SportsPlayerChannel, option: SportsChannelOption, game: any SportsPlayerQuestion) {
        calls.append("open \(channel.name)")
        self.game = game
    }

    // MARK: A finished game

    var endedSources: SportsEndedSources {
        SportsEndedSources(
            recordableProviderIDs: {
                await self.ask("providers")
                return self.recordableProviderIDs
            },
            recordings: {
                await self.ask("recordings")
                return self.recordings
            },
            recordingChannelID: { channel in
                await self.ask("number \(channel.name)")
                return self.numbers[channel.name]
            },
            replay: { _ in
                await self.ask("replay")
                return self.replay
            }
        )
    }

    func endOtherStreams() { calls.append("end all") }

    func film(for choice: SportsEndedChoice, title: String) async throws -> SportsFilm? {
        calls.append("film")
        await hold("film")
        switch filmAnswer {
        case .empty: return nil
        case .failure: throw NoStream()
        case .stream: break
        }
        let url = URL(string: "http://192.0.2.1/film")!
        switch choice {
        case .recording(let recording): return .recording(recording, title: title, url: url, headers: ["A": "b"])
        case .replay(let replay): return .replay(replay, title: title, url: url, headers: [:], places: places)
        case .playFromStart(let found): return .playFromStart(found, title: title, url: url, headers: [:])
        }
    }

    func open(_ film: SportsFilm) {
        calls.append("open film")
        self.film = film
    }

    private func ask(_ question: String) async {
        questions.append(question)
        await hold(question)
    }

    private func hold(_ name: String) async {
        guard held.contains(name) else { return }
        await withCheckedContinuation { waiting.append((name, $0)) }
    }
}
