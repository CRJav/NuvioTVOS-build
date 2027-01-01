import Foundation
import SportsCore
@testable import NuvioTV

/// 2.6 T9: stands in for the app's side of opening a channel. It notes every call and can hold `resolve` and `waitForStops` open.
/// A held call does not hear of a cancelled task, so that it answers late.
@MainActor final class SportsPlaybackHostFake: SportsPlaybackHost {
    struct NoStream: Error {}
    enum Answer { case stream, empty, failure }

    var mayOpen = true
    /// `end a`, `resolve a`, `pip a`, `wait`, `open a`: channels by their name.
    private(set) var calls: [String] = []
    /// By channel name; a stream for any other.
    var answers: [String: Answer] = [:]
    /// `resolve` or `wait`.
    var held: Set<String> = []
    private(set) var game: (any SportsPlayerQuestion)?
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var opened: [String] { calls.filter { $0.hasPrefix("open ") } }
    var isHolding: Bool { !waiting.isEmpty }

    func release() {
        held = []
        let waiting = waiting
        self.waiting = []
        for call in waiting { call.resume() }
    }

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

    private func hold(_ name: String) async {
        guard held.contains(name) else { return }
        await withCheckedContinuation { waiting.append($0) }
    }
}
