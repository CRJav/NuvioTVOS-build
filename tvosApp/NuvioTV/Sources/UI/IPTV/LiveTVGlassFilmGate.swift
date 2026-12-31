import UIKit

/// 2.5 T6: whether a video is open. No film refresh starts by itself while one is; one started by hand does, and one
/// already running goes on.
@MainActor enum LiveTVGlassFilmGate {
    static var isVideoOpen: Bool {
        isVideoOpen(
            hasPlayerSession: PlaybackWakeLock.isHeld,
            keepsScreenOn: UIApplication.shared.isIdleTimerDisabled,
            hasCorner: LiveTVGlassMultiviewCorner.shared.isShowing,
            hasPreview: LiveTVGlassPreview.current?.isChannelOpen == true
        )
    }

    /// `hasPlayerSession`: paused and Picture in Picture too. `keepsScreenOn`: the full Multiview screens, which have no
    /// player session. `hasCorner`: asked by itself, as a corner that only waits to reconnect lets the screen sleep.
    nonisolated static func isVideoOpen(
        hasPlayerSession: Bool,
        keepsScreenOn: Bool,
        hasCorner: Bool,
        hasPreview: Bool
    ) -> Bool {
        hasPlayerSession || keepsScreenOn || hasCorner || hasPreview
    }
}
