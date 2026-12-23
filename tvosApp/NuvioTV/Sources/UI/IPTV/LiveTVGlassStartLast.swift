import SwiftUI
import Combine

/// "Start on the last channel" (2.2.1 T7; Android LiveTvStartOnLastChannel.kt:28-120): once per launch, after the
/// reminder centre's first check and any app notice, the root hands Live TV a start request; the glass model plays
/// the newest recent channel full screen (its folder as the player's channel list) or reports nothing to play.
/// Back from that player, or nothing to play, returns to the tab shown before. A link or Top Shelf action
/// (`cancel`) or a due reminder skips it; a profile switch never restarts it. Behind `LiveTVGlassSwitch`: the
/// driver draws nothing with the switch off, so nothing here is claimed, requested or returned.
@MainActor
final class LiveTVGlassStartLast {
    static let shared = LiveTVGlassStartLast()

    /// Android claimed / cancelled: one start per process, none after a cancel.
    private var claimed = false
    private var cancelled = false
    /// The request handed to Live TV, waiting for the glass model's finished load.
    private var pendingStart = false
    /// The tab shown before the start.
    private var returnTab: TVTab?
    /// The start's player is shown (`playerShown`); its Back returns to `returnTab`.
    private var playerUp = false

    /// Sent with a request: a glass screen already shown consumes it (no tab change to trigger it).
    let startRequested = PassthroughSubject<Void, Never>()
    /// The newest recent channel is gone, hidden or locked: the root returns to `returnTab`.
    let nothingToPlay = PassthroughSubject<Void, Never>()

    private init() {}

    /// Claimed or cancelled: nothing more to decide this launch.
    var isDecided: Bool { claimed || cancelled }

    /// Android cancel(): a link, a Top Shelf action or a due reminder. A request not yet consumed is dropped.
    func cancel() {
        cancelled = true
        pendingStart = false
    }

    /// Android claim(): true once per process, never after `cancel`.
    func claim() -> Bool {
        guard !claimed, !cancelled else { return false }
        claimed = true
        return true
    }

    /// The root's hand-off: remembers the tab and leaves the request for Live TV.
    func request(returnTab: TVTab) {
        self.returnTab = returnTab
        pendingStart = true
        startRequested.send()
    }

    /// The glass model takes the request (once).
    func takePendingStart() -> Bool {
        guard pendingStart else { return false }
        pendingStart = false
        return true
    }

    /// The glass screen presented the start's player.
    func playerShown() {
        playerUp = true
    }

    /// The glass model found nothing to play.
    func reportNothingToPlay() {
        nothingToPlay.send()
    }

    /// Nothing to play: the remembered tab, once.
    func takeReturnTab() -> TVTab? {
        let tab = returnTab
        returnTab = nil
        playerUp = false
        return tab
    }

    /// Back from a Live TV player: the remembered tab, once, only when it is the start's player.
    func takePlayerReturnTab() -> TVTab? {
        guard playerUp else { return nil }
        return takeReturnTab()
    }
}

/// The root's child (ContentView's ZStack): decides the start once the screen is ready (settled, no app notice up)
/// and the reminder centre's first check ran; a due reminder then cancels it. Nothing with the switch off.
struct LiveTVGlassStartLastDriver: View {
    /// Settled screen and no app notice (banner or its details) up.
    let ready: Bool
    /// The root's start: checks the setting, Live TV and a source, then requests and selects Live TV.
    let onStart: () -> Void
    /// Nothing to play: the root returns to the remembered tab.
    let onNothingToPlay: () -> Void

    @AppStorage(LiveTVGlassSwitch.storageKey) private var on = LiveTVGlassSwitch.defaultValue
    @ObservedObject private var center = LiveTVGlassReminderCenter.shared

    var body: some View {
        if on {
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onAppear { decide() }
                .onChange(of: ready) { _, _ in decide() }
                .onChange(of: center.firstCheckDone) { _, _ in decide() }
                .onReceive(LiveTVGlassStartLast.shared.nothingToPlay) { _ in onNothingToPlay() }
        }
    }

    private func decide() {
        let startLast = LiveTVGlassStartLast.shared
        guard ready, center.firstCheckDone, !startLast.isDecided else { return }
        if center.due != nil {
            startLast.cancel()
            return
        }
        guard startLast.claim() else { return }
        onStart()
    }
}

/// 2.3 T10: Recently Watched written outside the glass model (a Home row start, a backup's first frame; Android
/// `liveTvRepository.recordRecentlyWatched`). Same store and newest-first rule as `LiveTVGlassModel.recordRecent`;
/// the model reloads on `settingsDataDidChange`.
@MainActor
enum LiveTVGlassRecents {
    static func record(key: String, profileID: String) {
        guard !profileID.isEmpty else { return }
        let recent = IPTVRecentChannelStore(defaults: ProfileSettings.store(for: profileID))
        guard recent.load() != key else { return }
        recent.save(key)
        NotificationCenter.default.post(name: LiveTVGlassStores.settingsDataDidChange, object: profileID)
    }
}
