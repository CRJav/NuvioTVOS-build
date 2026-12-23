import SwiftUI
import AetherEngine

/// 2.3 T11: "Show FPS Counter" (Android `P/LiveTvPlayerExtras.kt:286-325` `LiveFpsCounterHost`; P/ =
/// app/src/main/java/com/nuvio/tv/ui/screens/player/). "%1$d fps", monospace 12sp white on black 60%, radius 6dp,
/// padding 8x4dp (points = dp x 2). Sampled every second for 20 s after the channel starts; a change of channel
/// restarts the 20 s (`C/LiveTvDisplayOptions.kt:128-131`). Drawn only for the glass live player (the switch on),
/// whatever the overlay does, and only while no error shows (Android `active = liveOverlayActive && error == null`).
/// Android counts rendered output buffers (`videoDecoderCounters`); AetherEngine exposes no such counter, so the
/// number is per route (`LiveTVGlassFpsRules.framesPerSecond`; D-line in docs/live-tv-tvos.md).
struct LiveTVGlassPlayerFpsCounter: View {
    @ObservedObject var viewModel: PlayerViewModel

    @State private var fps: Int? = nil
    @State private var shown = true

    /// Android `channelKey = providerId to streamId`.
    private var channelKey: String? {
        guard let context = viewModel.liveTVGlass else { return nil }
        return "\(context.providerID.uuidString)|\(context.channelID)"
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear
            if shown, let value = fps {
                Text(L10n.format("live_fps_counter", fallback: "%1$d fps", value))
                    .font(.system(size: 24, design: .monospaced))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.trailing, LiveTVGlassTokens.spacingXL)
                    .padding(.bottom, LiveTVGlassTokens.spacingXL)
            }
        }
        .allowsHitTesting(false)
        .task(id: channelKey) {
            await run()
        }
    }

    /// Android's `LaunchedEffect(channelKey)` loop.
    @MainActor
    private func run() async {
        fps = nil
        shown = true
        guard channelKey != nil else { return }
        let profileID = ProfileSettings.activeProfileID
        guard profileID.flatMap({ LiveTVGlassDisplayOptions(profileID: $0) })?.load().showFpsCounter == true else {
            shown = false
            return
        }
        let startedAt = Date()
        while !Task.isCancelled {
            guard LiveTVGlassFpsRules.isVisible(elapsedSeconds: Date().timeIntervalSince(startedAt)) else {
                shown = false
                return
            }
            if let engine = viewModel.aetherController?.engine,
               let value = LiveTVGlassFpsRules.framesPerSecond(engine: engine) {
                fps = value
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }
}

enum LiveTVGlassFpsRules {
    /// Android `LIVE_FPS_COUNTER_SHOW_MS = 20_000L`, half-open window (`C/LiveTvDisplayOptions.kt:128-131`).
    static let showSeconds: TimeInterval = 20

    static func isVisible(elapsedSeconds: TimeInterval) -> Bool {
        elapsedSeconds >= 0 && elapsedSeconds < showSeconds
    }

    /// The frames AetherEngine plays, rounded, per route; nil (nothing shown) where there is no count.
    ///  - `.software`: `liveTelemetry.observedFps` (frames enqueued per second, `LiveTelemetrySampler.swift:346-356`;
    ///    nil until two 1 Hz samples, as Android shows nothing until two readings).
    ///  - `.loopback`, `.remoteBypass`: AVPlayer's video track `currentVideoFrameRate` through `currentAVPlayer`
    ///    (0 while paused or frozen; as `AetherEngine.swift:9193-9196` reads it); nil until an item exists.
    ///  - `.audio`, `.none`: no count, nil.
    @MainActor
    static func framesPerSecond(engine: AetherEngine) -> Int? {
        switch engine.videoRoute {
        case .software:
            guard let observed = engine.liveTelemetry?.observedFps, observed.isFinite, observed >= 0 else { return nil }
            return Int(observed.rounded())
        case .loopback, .remoteBypass:
            guard let item = engine.currentAVPlayer?.currentItem else { return nil }
            let rate = item.tracks.lazy.map(\.currentVideoFrameRate).first { $0 > 0 } ?? 0
            return Int(Double(rate).rounded())
        case .audio, .none:
            return nil
        }
    }
}
