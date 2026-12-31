import AetherEngine
import XCTest
@testable import NuvioTV

/// 2.5 T3: who switches the engine's step over a lost stretch on, and that nobody else keeps it. A test here has no stream, so
/// the seek itself is not tried: a hand-over in the middle of it is in the engine's `LiveSourceGapJumpTests`.
@MainActor
final class LiveTVGlassGapJumpTests: XCTestCase {
    private typealias Jump = LiveTVGlassGapJump

    private let url = URL(string: "http://127.0.0.1:9/live/42.ts")!

    private func returned(_ engine: AetherEngine) -> IPTVLivePreviewHandoffStore.ReturnSession {
        .init(channelID: "ch-42", engine: engine, url: url, headers: [:], probe: nil, startedAt: Date())
    }

    private func request(live: Bool, glass: Bool) -> PlaybackLoadRequest {
        PlaybackLoadRequest(
            videoURL: url, cacheProfile: .auto, assMode: .off, isLiveStream: live, autoplay: true, liveTVGlassAetherOnly: glass
        )
    }

    // MARK: - The decision

    func testOnlyTheGlassPlayerAndTheGuidePreviewJump() {
        XCTAssertEqual(Jump.Place.allCases.filter { Jump.isOn($0, enabled: true) }, [.glassPlayer, .glassPreview])
    }

    func testTheConstantSwitchesBothOff() throws {
        XCTAssertEqual(Jump.Place.allCases.filter { Jump.isOn($0, enabled: false) }, [])
        let engine = try AetherEngine()
        for place in [Jump.Place.glassPlayer, .glassPreview] {
            Jump.apply(place, to: engine, enabled: true)
            XCTAssertTrue(engine.skipsLiveSourceGaps)
            Jump.apply(place, to: engine, enabled: false)
            XCTAssertFalse(engine.skipsLiveSourceGaps)
        }
    }

    func testWhatThePlayerPlays() {
        XCTAssertEqual(Jump.playerPlace(isGlassPlayer: true, isLive: true), .glassPlayer)
        XCTAssertEqual(Jump.playerPlace(isGlassPlayer: true, isLive: false), .otherPlayback) // a recording
        XCTAssertEqual(Jump.playerPlace(isGlassPlayer: false, isLive: true), .otherPlayback) // the switch is off
        XCTAssertEqual(Jump.playerPlace(isGlassPlayer: false, isLive: false), .otherPlayback) // a film
    }

    // MARK: - The guide preview

    func testThePreviewIsOnFromItsFirstOpenThroughAnotherChannelAndARetry() throws {
        let preview = LiveTVGlassPreview()
        defer { preview.stop(release: true) }
        let controller = try XCTUnwrap(preview.openController())
        XCTAssertEqual(controller.engine.skipsLiveSourceGaps, Jump.isEnabled)
        // `stop()` right after each load: the load never gets to the network.
        controller.load(url: url, headers: [:], channelID: "ch-42", onFirstFrame: {})
        XCTAssertEqual(controller.engine.skipsLiveSourceGaps, Jump.isEnabled)
        controller.load(url: url, headers: [:], channelID: "ch-42", onFirstFrame: {}) // a refusal retry loads the same again
        XCTAssertEqual(controller.engine.skipsLiveSourceGaps, Jump.isEnabled)
        controller.stop()
        XCTAssertEqual(controller.engine.skipsLiveSourceGaps, Jump.isEnabled)

        let next = try XCTUnwrap(preview.openController()) // another channel
        XCTAssertTrue(next === controller)
        next.load(url: url, headers: [:], channelID: "ch-43", onFirstFrame: {})
        next.stop()
        XCTAssertEqual(next.engine.skipsLiveSourceGaps, Jump.isEnabled)
    }

    func testThePreviewIsOnWithAnEngineBackFromThePlayerAndFromMultiview() throws {
        for before in [Jump.Place.glassPlayer, .multiview] {
            let engine = try AetherEngine()
            Jump.apply(before, to: engine)
            let preview = LiveTVGlassPreview()
            preview.adopt(returned(engine), providerName: "My TV", channel: nil, model: nil)
            XCTAssertTrue(preview.controller?.engine === engine)
            XCTAssertEqual(engine.skipsLiveSourceGaps, Jump.isEnabled, before.rawValue)
            preview.stop(release: true)
        }
    }

    func testThePreviewWithTheSwitchOffStaysOff() throws {
        let controller = try XCTUnwrap(IPTVInlineAetherPreviewController())
        XCTAssertFalse(controller.engine.skipsLiveSourceGaps)
        controller.load(url: url, headers: [:], channelID: "ch-42", onFirstFrame: {})
        controller.stop()
        XCTAssertFalse(controller.engine.skipsLiveSourceGaps)

        let adopted = IPTVInlineAetherPreviewController(
            adopting: try AetherEngine(), probe: nil, channelID: "ch-42", onError: {}
        )
        XCTAssertFalse(adopted.engine.skipsLiveSourceGaps)
        adopted.stop()
    }

    // MARK: - The player and Multiview

    private func handedToThePlayer(_ engine: AetherEngine, glass: Bool) throws -> AetherPlaybackController {
        IPTVLivePreviewHandoffStore.shared.stage(
            .init(engine: engine, url: url, headers: [:], probe: nil, startedAt: Date())
        )
        defer { IPTVLivePreviewHandoffStore.shared.discard() }
        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { PlayerEngineSetting.aether.settingsRawValue }
        )
        coordinator.load(request(live: true, glass: glass))
        XCTAssertTrue(coordinator.didAdoptRunningLiveSession)
        return try XCTUnwrap(coordinator.aetherController)
    }

    func testFullScreenIsOnWithTheEngineOfThePreviewOrOfMultiview() throws {
        for before in [Jump.Place.glassPreview, .multiview] {
            let engine = try AetherEngine()
            Jump.apply(before, to: engine)
            let controller = try handedToThePlayer(engine, glass: true)
            XCTAssertTrue(controller.engine === engine)
            XCTAssertEqual(engine.skipsLiveSourceGaps, Jump.isEnabled, before.rawValue)
            controller.destroyPlayer()
        }
    }

    func testThePlayerWithTheSwitchOffTakesAnEngineOverAsOff() throws {
        let engine = try AetherEngine()
        Jump.apply(.glassPreview, to: engine)
        let controller = try handedToThePlayer(engine, glass: false)
        XCTAssertFalse(engine.skipsLiveSourceGaps)
        controller.destroyPlayer()
    }

    /// One player, one engine: what it plays next never keeps the value of what it played before.
    func testEveryLoadOfThePlayerWritesTheValue() throws {
        let controller = try XCTUnwrap(AetherPlaybackController())
        let engine = controller.engine
        let loads = [(true, true), (false, false), (true, true), (true, false), (true, true), (false, true)]
        for (index, (live, glass)) in loads.enumerated() {
            controller.load(request(live: live, glass: glass), generation: UInt64(index + 1))
            XCTAssertEqual(engine.skipsLiveSourceGaps, live && glass && Jump.isEnabled, "load \(index)")
        }
        controller.destroyPlayer()
    }

    func testMultiviewIsOff() throws {
        XCTAssertEqual(IPTVMultiviewPanePlayer()?.engine.skipsLiveSourceGaps, false)
        let engine = try AetherEngine()
        Jump.apply(.glassPlayer, to: engine)
        Jump.apply(.multiview, to: engine)
        XCTAssertFalse(engine.skipsLiveSourceGaps)
    }

    // MARK: - What the viewer sees of the jump

    /// The engine says `.seeking` during the jump: still playing for the glass player, so no bar, no card and no sign.
    func testTheSeekOfAJumpShowsNothing() throws {
        let controller = try handedToThePlayer(try AetherEngine(), glass: true)
        controller.applyPhase(.seeking, engineIsBuffering: false)
        XCTAssertTrue(PlayerViewModel.keepsPlayingThroughSeek(isLoading: controller.isPlayerLoading, previous: .playing))
        XCTAssertTrue(LiveTVGlassEnginePause().standsStillByItself(
            enginePaused: false, appWantsPlay: true, item: nil, itemReady: true
        ))
        XCTAssertEqual(
            PlayerStatusOverlayPolicy.resolve(
                hasErrorDiagnostic: false, hasPendingLivePreviewHandoff: false, status: .playing,
                isLoadingOverlayVisible: false, hasRenderedFirstFrame: true, hasRebufferProgress: true
            ),
            .hidden
        )
        controller.destroyPlayer()
    }

    /// The 3 s rule for a frozen picture, asked once a second. The jump moves the clock 8 s at once.
    private func reportOfTheFrozenPictureRule(_ later: [(frames: Int64, position: Int64, playing: Bool)]) -> Int64? {
        let detector = LiveTVGlassVideoStallDetector()
        var now: Int64 = 0
        var frames: Int64 = 0
        for _ in 0..<10 {
            now += 1_000
            frames += 25
            XCTAssertNil(detector.sample(nowMs: now, renderedFrames: frames, positionMs: now, playing: true))
        }
        for one in later {
            now += 1_000
            if let stalled = detector.sample(
                nowMs: now, renderedFrames: frames + one.frames, positionMs: 10_000 + one.position, playing: one.playing
            ) { return stalled }
        }
        return nil
    }

    func testTheFrozenPictureRuleDoesNotReconnectDuringAJump() {
        // The look falls into the seek.
        XCTAssertNil(reportOfTheFrozenPictureRule([
            (0, 8_000, false), (0, 8_000, false), (25, 9_000, true), (50, 10_000, true), (75, 11_000, true),
        ]))
        // The seek is over between two looks; the picture starts a look later.
        XCTAssertNil(reportOfTheFrozenPictureRule([
            (0, 9_000, true), (0, 10_000, true), (25, 11_000, true), (50, 12_000, true),
        ]))
        // No jump: the clock runs on into the hole and the picture stands. As before, the rule reports it.
        XCTAssertNotNil(reportOfTheFrozenPictureRule([
            (0, 1_000, true), (0, 2_000, true), (0, 3_000, true), (0, 4_000, true),
        ]))
    }

    // MARK: - Export Diagnostics

    func testTheTraceSaysWhatBecameOfAGapAndWhere() throws {
        let jumped = "live source gap from 146.163s resume=152.186s length=6.02s ready=14.10s; jumping to 152.196s"
        XCTAssertEqual(
            LiveTVGlassTraceDetail.event(engineLine: "[AetherEngine] " + jumped, place: "player"),
            "eng-gap \(jumped) place=player"
        )
        let stayed = "live source gap from 146.163s resume=152.186s length=6.02s ready=2.10s; not jumped: too little ready"
        XCTAssertEqual(
            LiveTVGlassTraceDetail.event(engineLine: "[AetherEngine] " + stayed, place: "preview"),
            "eng-gap \(stayed) place=preview"
        )
        // The other kinds do not say it.
        XCTAssertEqual(
            LiveTVGlassTraceDetail.event(engineLine: "[NativeAVPlayerHost] #42 didPlayToEndTime", place: "player"),
            "eng-end #42 didPlayToEndTime"
        )

        let engine = try AetherEngine()
        Jump.apply(.glassPreview, to: engine, enabled: true)
        XCTAssertEqual(Jump.tracePlace, "preview")
        Jump.apply(.glassPlayer, to: engine, enabled: true)
        XCTAssertEqual(Jump.tracePlace, "player")
        Jump.apply(.otherPlayback, to: engine, enabled: true) // a film's load does not rename a running preview
        XCTAssertEqual(Jump.tracePlace, "player")
    }
}
