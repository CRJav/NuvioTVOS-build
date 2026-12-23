import SwiftUI
import UIKit
import Combine
import AetherEngine

// 2.4 T5: the glass Multiview corner window (Android `A/ui/screens/livetv/LiveTvScreen.kt:705-790`
// `MultiviewCornerWindow`, `MultiviewController.kt:775-788` `minimizeToGuide` / `restoreFullScreen`). "Shrink to corner"
// hands the live controller to `LiveTVGlassMultiviewCorner.shared`, which keeps it (and every tile's stream) while the
// glass Live TV screen draws the tiles small over the guide. Back ends it, any full-screen play ends it first, and the
// channel menu's "Add to Multiview" gives the same controller back to a new Multiview screen. Points = dp x 2.
// The pure part runs locally per C0007; the window is UIKit in a `UIViewRepresentable`.

// MARK: - PURE BEGIN

/// Android `MultiviewController.kt:1283` `CornerTileStatus`: the corner window's short status line for a tile.
enum LiveTVGlassMultiviewCornerStatus: Equatable {
    case none
    case reconnecting
    case ended
    case notPlaying
}

enum LiveTVGlassMultiviewCornerRules {
    /// Android `MultiviewController.kt:1289-1306` `cornerTileStatus`, in its order: a missing URL, a retry wait, an HTTP
    /// answer, a playback error, then the live status. Busy connections and "out of decoders" are `notPlaying`.
    static func cornerTileStatus(
        urlMissing: Bool,
        liveStatus: LiveTVGlassMultiviewTileLiveStatus,
        httpStatus: Int?,
        decoderError: Bool,
        failed: Bool
    ) -> LiveTVGlassMultiviewCornerStatus {
        if urlMissing { return .ended }
        // Android build 18 item 14 (R3): a tile waiting to try again is not dead.
        if liveStatus == .retryWait { return .reconnecting }
        if let httpStatus {
            return LiveTVGlassMultiviewFailureRules.isConnectionsBusyResponse(httpStatus: httpStatus, responseBody: nil)
                ? .notPlaying : .ended
        }
        if failed { return decoderError ? .notPlaying : .ended }
        if liveStatus == .ended { return .ended }
        if liveStatus == .reconnecting { return .reconnecting }
        return .none
    }

    /// Android `MultiviewController.kt:1323-1325` `multiviewTileOnSlowRetry`: a tile on the 5-minute cadence, while it
    /// waits and while a round's tries run; the screen-hold leaves it out.
    static func isOnSlowRetry(liveStatus: LiveTVGlassMultiviewTileLiveStatus, slowRetry: Bool) -> Bool {
        slowRetry && (liveStatus == .retryWait || liveStatus == .reconnecting)
    }

    /// Android `MultiviewController.kt:1315-1316` `multiviewKeepsScreenOn`: a tile playing, starting or reconnecting
    /// holds the screen on; no tiles: false. The caller drops slow-retry tiles first (`isOnSlowRetry`).
    static func keepsScreenOn(_ statuses: [LiveTVGlassMultiviewCornerStatus]) -> Bool {
        statuses.contains { $0 == .none || $0 == .reconnecting }
    }
}

// MARK: - PURE END

extension LiveTVGlassMultiviewController.Tile {
    /// The corner status of this tile; `urlMissing` / `failed` derived as `LiveTVGlassMultiviewTileView.update`.
    var cornerStatus: LiveTVGlassMultiviewCornerStatus {
        var failed = false
        if case .failed = status { failed = true }
        var urlMissing = url == nil
        if case .unresolved = status { urlMissing = true }
        return LiveTVGlassMultiviewCornerRules.cornerTileStatus(
            urlMissing: urlMissing,
            liveStatus: liveStatus,
            httpStatus: httpStatus,
            decoderError: decoderError,
            failed: failed
        )
    }
}

// MARK: - Holder

/// Keeps the minimized Multiview controller (Android `MultiviewState.minimized`). Non-nil `controller` = the corner
/// window shows. A restore moves it to a pending slot that only the next Multiview screen takes.
@MainActor
final class LiveTVGlassMultiviewCorner: ObservableObject {
    static let shared = LiveTVGlassMultiviewCorner()

    /// The minimized session; non-nil while the corner window shows.
    @Published private(set) var controller: LiveTVGlassMultiviewController?
    var isShowing: Bool { controller != nil }

    /// The guide's "Add to Multiview" restore, taken once by the next Multiview screen (`takeForRestore`).
    private var pendingRestore: LiveTVGlassMultiviewController?
    private var stateWatch: AnyCancellable?
    private var lifecycle = Set<AnyCancellable>()
    /// Android `LiveTvScreen.kt:358` `releasedInBackground`.
    private var releasedInBackground = false

    private init() {
        // Android `LiveTvScreen.kt:357-378`: the corner's own Home-and-return, only while it shows (the Multiview
        // screen's observer is gone meanwhile). Pattern of `LiveTVGlassMultiviewScreen.swift:153-169`.
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, let controller = self.controller else { return }
                controller.releaseForBackground()
                self.releasedInBackground = true
            }
            .store(in: &lifecycle)
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.releasedInBackground else { return }
                self.releasedInBackground = false
                // 2.4 T14 (R1-3): the owner and its switch are checked before the reconnect.
                self.endIfOwnerInactive()
                self.controller?.reconnectAllForBackground()
            }
            .store(in: &lifecycle)
        // 2.4 T14 (R1-3): the session belongs to the profile it began in: the active profile changing, or that
        // profile's Live TV switch turning off, ends it (and a pending restore).
        for name in [
            ProfileSettings.activeProfileChangedNotification,
            ProfileSettings.settingsChangedNotification,
            UserDefaults.didChangeNotification
        ] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.endIfOwnerInactive() }
                .store(in: &lifecycle)
        }
    }

    /// 2.4 T14 (R1-3): ends the corner session and a pending restore whose owner is no longer active with the switch on.
    func endIfOwnerInactive() {
        if let pending = pendingRestore, !pending.ownerIsActive {
            pendingRestore = nil
            pending.releaseAll()
        }
        if let controller, !controller.ownerIsActive {
            endFromCorner()
        }
    }

    /// Android `MultiviewController.kt:775-778` `minimizeToGuide`: a no-op with no tile open.
    func minimize(_ controller: LiveTVGlassMultiviewController) {
        guard !controller.state.isEmpty else { return }
        pendingRestore = nil
        releasedInBackground = false
        self.controller = controller
        stateWatch = controller.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.controllerChanged() }
        controllerChanged()
    }

    /// Android `MultiviewController.kt:786-788` `restoreFullScreen`, guide side: the corner closes without releasing
    /// anything and the controller waits for the next Multiview screen. false when the corner was not showing.
    @discardableResult
    func beginRestore() -> Bool {
        guard let controller else { return false }
        stateWatch = nil
        releasedInBackground = false
        pendingRestore = controller
        self.controller = nil
        return true
    }

    /// The pending restore's controller (the Multiview screen's init), taken once; nil after a plain open.
    func takeForRestore() -> LiveTVGlassMultiviewController? {
        let taken = pendingRestore
        pendingRestore = nil
        return taken
    }

    /// Android `LiveTvViewModel.kt:2605-2609` `endMultiviewFromCorner`: a no-op unless showing; every tile released.
    /// Returns the session's first channel (read before `releaseAll` clears it), for the guide's focus.
    @discardableResult
    func endFromCorner() -> IPTVBaseChannel? {
        guard let controller else { return nil }
        let origin = controller.sessionOrigin
        stateWatch = nil
        releasedInBackground = false
        controller.releaseAll()
        self.controller = nil
        UIApplication.shared.isIdleTimerDisabled = false
        return origin
    }

    /// Android `LiveTvScreen.kt:330` (the corner shows only with tiles) and `:719-728` (`ScreenOnHold`).
    private func controllerChanged() {
        guard let controller else { return }
        if controller.state.isEmpty {
            endFromCorner()
            return
        }
        UIApplication.shared.isIdleTimerDisabled = Self.keepsScreenOn(controller.orderedTiles)
    }

    /// Android `LiveTvScreen.kt:719-726`: slow-retry tiles left out, then `multiviewKeepsScreenOn`.
    static func keepsScreenOn(_ tiles: [LiveTVGlassMultiviewController.Tile]) -> Bool {
        LiveTVGlassMultiviewCornerRules.keepsScreenOn(
            tiles
                .filter { !LiveTVGlassMultiviewCornerRules.isOnSlowRetry(liveStatus: $0.liveStatus, slowRetry: $0.slowRetry) }
                .map(\.cornerStatus)
        )
    }
}

// MARK: - Window

/// The SwiftUI host of the corner window; fills the screen (the window sits bottom-right inside it).
struct LiveTVGlassMultiviewCornerWindow: UIViewRepresentable {
    let controller: LiveTVGlassMultiviewController

    func makeUIView(context: Context) -> LiveTVGlassMultiviewCornerView {
        let view = LiveTVGlassMultiviewCornerView()
        view.attach(controller)
        return view
    }

    func updateUIView(_ uiView: LiveTVGlassMultiviewCornerView, context: Context) {
        uiView.attach(controller)
    }

    static func dismantleUIView(_ uiView: LiveTVGlassMultiviewCornerView, coordinator: Void) {
        uiView.detach()
    }
}

/// Android `LiveTvScreen.kt:705-790` constants, in points.
private enum LiveTVGlassMultiviewCornerMetrics {
    static let margin: CGFloat = 48          // 24 dp
    static let widthFraction: CGFloat = 0.30
    static let cornerRadius: CGFloat = 24    // NuvioTheme.radii.md 12 dp
    static let tileInset: CGFloat = 2        // 1 dp
    static let statusFontSize: CGFloat = 20  // 10 sp
    static let statusPadding: CGFloat = 4    // 2 dp
}

/// The corner window: video only, no label, border or focus (Android `:725-788`).
final class LiveTVGlassMultiviewCornerView: UIView {
    private typealias Metrics = LiveTVGlassMultiviewCornerMetrics

    private let windowView = UIView()
    private var tileViews: [Int: LiveTVGlassMultiviewCornerTileView] = [:]
    private var controller: LiveTVGlassMultiviewController?
    private var subscription: AnyCancellable?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        windowView.backgroundColor = .black
        windowView.layer.cornerRadius = Metrics.cornerRadius
        windowView.isUserInteractionEnabled = false
        addSubview(windowView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFocused: Bool { false }

    /// Shows `controller`'s tiles, re-rendering on each change (as `LiveTVGlassMultiviewScreen.swift:144-147`).
    func attach(_ controller: LiveTVGlassMultiviewController) {
        guard self.controller !== controller else { return }
        detach()
        self.controller = controller
        subscription = controller.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.render() }
        render()
    }

    /// Lets go of every player view still hosted here (a restored Multiview screen may already have taken it).
    func detach() {
        subscription = nil
        controller = nil
        for tileView in tileViews.values {
            tileView.host(nil)
            tileView.removeFromSuperview()
        }
        tileViews = [:]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutWindow()
    }

    private func render() {
        guard let controller else { return }
        let liveIDs = Set(controller.state.tileIDs)
        for (id, tileView) in tileViews where !liveIDs.contains(id) {
            tileView.host(nil)
            tileView.removeFromSuperview()
            tileViews[id] = nil
        }
        for tile in controller.orderedTiles {
            let tileView: LiveTVGlassMultiviewCornerTileView
            if let existing = tileViews[tile.id] {
                tileView = existing
            } else {
                tileView = LiveTVGlassMultiviewCornerTileView()
                tileViews[tile.id] = tileView
                windowView.addSubview(tileView)
            }
            tileView.update(status: tile.cornerStatus, playerView: controller.playerView(for: tile.id))
        }
        layoutWindow()
    }

    /// Bottom-right, 0.30 of the screen's width at 16:9; tiles by `state.rects`, each cell inset 1 dp (Android `:710-741`).
    private func layoutWindow() {
        let width = bounds.width * Metrics.widthFraction
        let height = width * 9 / 16
        windowView.frame = CGRect(
            x: bounds.width - Metrics.margin - width,
            y: bounds.height - Metrics.margin - height,
            width: width,
            height: height
        )
        guard let controller else { return }
        let rects = controller.state.rects
        for (index, id) in controller.state.tileIDs.enumerated() {
            guard let tileView = tileViews[id], rects.indices.contains(index) else { continue }
            let rect = rects[index]
            tileView.frame = CGRect(
                x: width * CGFloat(rect.left),
                y: height * CGFloat(rect.top),
                width: width * CGFloat(rect.width),
                height: height * CGFloat(rect.height)
            ).insetBy(dx: Metrics.tileInset, dy: Metrics.tileInset)
        }
    }
}

/// One corner tile: the pane's own view filling it, and the short status line centred over it (Android `:742-785`).
final class LiveTVGlassMultiviewCornerTileView: UIView {
    private typealias Metrics = LiveTVGlassMultiviewCornerMetrics

    private let playerHost = UIView()
    private let statusBackground = UIView()
    private let statusLabel = UILabel()
    private var hostedPlayerView: AetherPlayerView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        playerHost.isUserInteractionEnabled = false
        addSubview(playerHost)
        statusBackground.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        statusBackground.isHidden = true
        addSubview(statusBackground)
        statusLabel.font = .systemFont(ofSize: Metrics.statusFontSize)
        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail
        statusBackground.addSubview(statusLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFocused: Bool { false }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerHost.frame = bounds
        hostedPlayerView?.frame = playerHost.bounds
        guard !statusBackground.isHidden else { return }
        let padding = Metrics.statusPadding
        let maxWidth = max(bounds.width - padding * 2, 0)
        let fitted = statusLabel.sizeThatFits(CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        let labelSize = CGSize(width: min(ceil(fitted.width), maxWidth), height: ceil(fitted.height))
        let boxSize = CGSize(width: labelSize.width + padding * 2, height: labelSize.height + padding * 2)
        statusBackground.frame = CGRect(
            x: (bounds.width - boxSize.width) / 2,
            y: (bounds.height - boxSize.height) / 2,
            width: boxSize.width,
            height: boxSize.height
        )
        statusLabel.frame = CGRect(x: padding, y: padding, width: labelSize.width, height: labelSize.height)
    }

    func update(status: LiveTVGlassMultiviewCornerStatus, playerView: AetherPlayerView?) {
        let text: String?
        switch status {
        case .reconnecting:
            text = L10n.string("live_stream_reconnecting", fallback: "Reconnecting…")
        case .ended:
            text = L10n.string("multiview_corner_tile_ended", fallback: "Stream ended")
        case .notPlaying:
            text = L10n.string("multiview_corner_tile_not_playing", fallback: "Not playing")
        case .none:
            text = nil
        }
        statusLabel.text = text
        statusBackground.isHidden = text == nil
        host(playerView)
        bringSubviewToFront(statusBackground)
        setNeedsLayout()
    }

    /// Reparents the pane's view as `LiveTVGlassMultiviewTileView.host`; only a view still hosted here is removed.
    func host(_ playerView: AetherPlayerView?) {
        guard hostedPlayerView !== playerView else { return }
        if let hostedPlayerView, hostedPlayerView.superview === playerHost {
            hostedPlayerView.removeFromSuperview()
        }
        hostedPlayerView = playerView
        guard let playerView else { return }
        playerView.removeFromSuperview()
        playerView.frame = playerHost.bounds
        playerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        playerHost.addSubview(playerView)
    }
}
