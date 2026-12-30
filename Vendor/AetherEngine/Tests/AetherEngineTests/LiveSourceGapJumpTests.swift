import Combine
import Foundation
import Testing
@testable import AetherEngine

/// Nuvio host patch: `skipsLiveSourceGaps` on the real engine and player, over the made-up streams of
/// `LiveSourceGapMeasurementTests`. What cannot be tried on the machine (no session, no picture, not as much
/// or as little ready as the case needs) is cancelled with the reason, so the run lists it as skipped by
/// name. Every line it prints starts with `SOURCE-GAP JUMP`. The options leave the release's own catch-up off.
@Suite("Source gap jump", .serialized, .timeLimit(.minutes(10)))
@MainActor
struct LiveSourceGapJumpTests {
    /// How long a case goes on after the picture has passed the gap, so that a second jump is seen too.
    private nonisolated static let watchAfterGap = 12.0

    // One test per case and not one with arguments, as in `LiveSourceGapMeasurementTests`.
    @Test("Source gap jump 6 s, full screen, much ready")
    func fullScreenMuchReady() async throws { try await jumps("full screen, 6 s, much", .fullScreen) }

    @Test("Source gap jump 6 s, guide preview, much ready")
    func previewMuchReady() async throws { try await jumps("guide preview, 6 s, much", .guidePreview) }

    @Test("Source gap jump 6 s, handed from the preview to full screen during the seek")
    func previewToFullScreenDuringTheSeek() async throws {
        try await jumps("guide preview, 6 s, much, to full screen", .guidePreview, handOver: .toFullScreen)
    }

    @Test("Source gap jump 6 s, handed from full screen to the preview during the seek")
    func fullScreenToPreviewDuringTheSeek() async throws {
        try await jumps("full screen, 6 s, much, to the preview", .fullScreen, handOver: .toPreview)
    }

    @Test("Source gap jump 6 s, full screen, little ready: no jump")
    func littleReady() async throws {
        let name = "full screen, 6 s, little"
        let result = try await play(name, .littleReady(gap: 6), .fullScreen, on: true)
        if let ready = result.ready, ready >= LiveSourceGapJump.leastReadySeconds {
            try Self.notTried(name, "\(Self.text(ready)) s were ready at the gap, not little")
        }
        #expect(result.jumps.isEmpty)
    }

    @Test("Source gap jump 8 s, full screen, much ready: off, then on, with the same pieces")
    func offThenOn() async throws {
        let stream = LiveGapStream.muchReady(gap: 8)
        let off = try await play("full screen, 8 s, much, off", stream, .fullScreen, on: false)
        #expect(off.jumps.isEmpty)
        #expect(!off.wasInside)
        let name = "full screen, 8 s, much, on"
        let on = try await play(name, stream, .fullScreen, on: true)

        let common = min(off.durations.count, on.durations.count)
        let differing = (0..<common).filter { abs(off.durations[$0] - on.durations[$0]) > 0.001 }
        #expect(differing.isEmpty, "pieces that differ in length")
        let both = off.starts.keys.filter { $0 < common && on.starts[$0] != nil }.sorted()
        let moved = both.filter { abs(off.starts[$0]! - on.starts[$0]!) > 0.001 }
        #expect(moved.isEmpty, "pieces that differ in their start")
        let places = both.compactMap { off.starts[$0] }
        Self.say("PIECES common=\(common) compared=\(both.count) "
            + "from=\(places.first.map(Self.text) ?? "none") to=\(places.last.map(Self.text) ?? "none")")
        #expect((places.first ?? .infinity) < stream.gapStart && (places.last ?? 0) >= stream.gapEnd - 0.1,
                "the compared pieces cover the gap")

        try Self.requireMuchReady(name, on)
        #expect(on.jumps.count == 1)
    }

    private func jumps(_ name: String, _ player: LiveGapPlayer, handOver: HandOver? = nil) async throws {
        let stream = LiveGapStream.muchReady(gap: 6)
        let result = try await play(name, stream, player, on: true, handOver: handOver)
        try Self.requireMuchReady(name, result)
        if handOver != nil, !result.jumps.isEmpty, result.handedOverInSeek != true {
            try Self.notTried(name, "the seek was over before the hand-over")
        }
        #expect(result.jumps.count == 1)
        let jump = try #require(result.jumps.first)
        #expect(jump.event.target >= stream.gapEnd)
        let passed = try #require(result.passedGapAt, "the picture never got past the gap")
        #expect(passed - jump.at <= 2, "longest look \(Self.text(result.longestLook)) s")
        #expect(!result.insideAtEnd)
        #expect(result.playingAtEnd)
    }

    private enum HandOver { case toFullScreen, toPreview }

    /// The app's hand-over of a running engine, begun the moment the jump's seek is under way. The same calls in the same
    /// order as `detachForFullscreenHandoff` / `adoptRunningLiveSession`, or `detachForLivePreviewReturn` / the preview's
    /// `init(adopting:)`, without what depends on the TV.
    @MainActor
    private final class HandingOver {
        private let from = AetherPlayerView()
        private let to = AetherPlayerView()
        private var report: AnyCancellable?
        /// Whether the seek was still running when the first owner let go; nil without a jump.
        private(set) var wasSeeking: Bool?

        func arm(_ engine: AetherEngine, _ direction: HandOver, gapStart: Double) {
            engine.bind(view: from)
            report = engine.seekEvents.sink { [weak self, weak engine] event in
                guard event.outcome == .began, event.departure == nil, event.target >= gapStart else { return }
                Task { @MainActor [weak self, weak engine] in
                    guard let self, let engine, self.wasSeeking == nil else { return }
                    self.wasSeeking = engine.state == .seeking
                    engine.unbind(view: self.from)
                    if direction == .toPreview, engine.state != .playing { engine.play() }
                    await Task.yield() // the new owner takes it a turn later
                    engine.skipsLiveSourceGaps = true
                    engine.bind(view: self.to)
                    if engine.state != .playing { engine.play() }
                    if direction == .toFullScreen { engine.setRate(1) }
                }
            }
        }
    }

    private struct Result {
        /// The engine's own seeks to a place in or after the gap. One before it places a new item.
        var jumps: [PictureWatch.Seek]
        /// Seconds finished after the gap when the picture reached it.
        var ready: Double?
        var passedGapAt: Double?
        var longestLook: Double
        var wasInside: Bool
        var insideAtEnd: Bool
        var playingAtEnd: Bool
        var handedOverInSeek: Bool?
        /// By piece number. The starts are those seen while the piece was still held.
        var durations: [Double]
        var starts: [Int: Double]
    }

    /// Looks at the session beside `LiveGapSession.play`.
    @MainActor
    private final class Notes {
        var wasInside = false
        var starts: [Int: Double] = [:]

        func look(_ engine: AetherEngine) {
            if engine.isInsideLiveSourceGap { wasInside = true }
            guard let provider = engine.nativeVideoSession?.provider,
                  var place = provider.residentCeilingOutputSeconds() else { return }
            // From the newest piece back to the first one already noted.
            while let piece = provider.thumbnailSegment(atSeconds: place - 0.01), starts[piece.index] == nil {
                starts[piece.index] = piece.startSeconds
                place = piece.startSeconds
            }
        }
    }

    private func play(_ name: String, _ stream: LiveGapStream, _ player: LiveGapPlayer,
                      on: Bool, handOver: HandOver? = nil) async throws -> Result {
        let session: LiveGapSession
        let handing = HandingOver()
        do {
            session = try await LiveGapSession.open(stream, options: player.options,
                                                    prepare: { engine in
                engine.skipsLiveSourceGaps = on
                if let handOver { handing.arm(engine, handOver, gapStart: stream.gapStart) }
            })
        } catch let reason as LiveGapNotPlayable {
            try Self.notTried(name, reason.text)
        }
        defer { session.close() }
        let (engine, watch, notes) = (session.engine, session.watch, Notes())
        let looks = Task { @MainActor in
            while !Task.isCancelled {
                notes.look(engine)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        await session.play(secondsAfterGap: Self.watchAfterGap)
        looks.cancel()
        guard watch.picture != nil else { try Self.notTried(name, "the player handed out no picture") }
        guard let reached = watch.reachedGap else { try Self.notTried(name, "the picture never reached the gap") }

        let provider = engine.nativeVideoSession?.provider
        let result = Result(
            jumps: watch.seeks.filter {
                $0.cause == "engine" && $0.event.outcome == .began && $0.event.target >= stream.gapStart
            },
            ready: reached.newest.map { $0 - stream.gapEnd }, passedGapAt: watch.passedGapAt,
            longestLook: watch.longestLook, wasInside: notes.wasInside,
            insideAtEnd: engine.isInsideLiveSourceGap,
            playingAtEnd: engine.state == .playing,
            handedOverInSeek: handing.wasSeeking,
            durations: provider.map { held in (0..<held.segmentCount).map { held.segmentDuration(at: $0) } } ?? [],
            starts: notes.starts)
        Self.say("RESULT \(name): gap=\(Self.text(stream.gapStart))..\(Self.text(stream.gapEnd)) "
            + "ready=\(result.ready.map(Self.text) ?? "unknown") jumps=\(result.jumps.count) "
            + "wasInside=\(result.wasInside) insideAtEnd=\(result.insideAtEnd) playingAtEnd=\(result.playingAtEnd) "
            + "handedOverInSeek=\(result.handedOverInSeek.map(String.init) ?? "-") "
            + "longestLook=\(Self.text(result.longestLook)) pieces=\(result.durations.count)")
        for jump in result.jumps {
            Self.say("SEEK \(name): picture=\(jump.picture.map(Self.text) ?? "none") "
                + "target=\(Self.text(jump.event.target)) "
                + "pictureAfterGapIn=\(result.passedGapAt.map { Self.text($0 - jump.at) } ?? "never")")
        }
        return result
    }

    private static func requireMuchReady(_ name: String, _ result: Result) throws {
        guard let ready = result.ready else { try notTried(name, "how much was ready is not known") }
        if ready < LiveSourceGapJump.leastReadySeconds {
            try notTried(name, "only \(text(ready)) s were ready at the gap")
        }
    }

    private static func notTried(_ name: String, _ reason: String) throws -> Never {
        say("NOT TRIED \(name): \(reason)")
        try Test.cancel("Source gap jump \(name) not tried on this machine: \(reason)")
    }

    private nonisolated static func text(_ value: Double) -> String { String(format: "%.2f", value) }

    private nonisolated static func say(_ line: String) {
        print("SOURCE-GAP JUMP \(line)")
        fflush(nil)
    }
}
