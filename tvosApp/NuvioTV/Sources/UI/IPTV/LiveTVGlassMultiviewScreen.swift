import SwiftUI
import UIKit
import Combine
import AetherEngine

// 2.4 T2: the glass Multiview screen (Android `ui/screens/multiview/MultiviewScreen.kt` at f017f4c63), shown from the
// glass player's Multiview button when Live TV glass is on. One UIKit view controller owns one
// `LiveTVGlassMultiviewController`; the grid is one focusable view that takes the arrows itself (C0015 recogniser).
// Points = Android dp x 2 (sp x 2), as `LiveTVGlassPlayerOverlay.swift:7`. No corner (T5).
// 2.4 T4: tile failure words and "Reconnecting…" (`LiveTVGlassMultiviewFailure.swift`).
// 2.4 T3: the channel picker and the tile menu (`LiveTVGlassMultiviewPicker.swift`) and Exit Multiview to the player.
// 2.4 T5: "Shrink to corner" hands the controller to `LiveTVGlassMultiviewCorner` (`LiveTVGlassMultiviewCorner.swift`).

/// The SwiftUI host (as `IPTVMultiviewView.swift:8-36`).
struct LiveTVGlassMultiviewScreen: UIViewControllerRepresentable {
    let context: IPTVMultiviewLaunchContext
    let onExit: () -> Void
    /// 2.4 T3: "Exit Multiview" on a tile that can play (Android `onFullScreen`).
    let onFullScreen: (LiveTVGlassMultiviewController.FullScreenStart) -> Void
    /// 2.4 T5: "Shrink to corner" (Android `onMinimizeToGuide`).
    let onMinimize: () -> Void

    func makeUIViewController(context uiContext: Context) -> LiveTVGlassMultiviewViewController {
        LiveTVGlassMultiviewViewController(
            launchContext: self.context,
            onExit: onExit,
            onFullScreen: onFullScreen,
            onMinimize: onMinimize
        )
    }

    func updateUIViewController(_ uiViewController: LiveTVGlassMultiviewViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: LiveTVGlassMultiviewViewController, coordinator: Void) {
        uiViewController.ensureStoppedOnDismantle()
    }
}

/// Android `MultiviewScreen.kt:1013-1022` constants, in points.
private enum LiveTVGlassMultiviewMetrics {
    /// `MULTIVIEW_TILE_GAP` 4 dp; rows use it in 16:9 proportion (`:857`).
    static let tileGap: CGFloat = 8
    static let gridMarginHorizontal: CGFloat = 16 // 8 dp
    static let gridMarginVertical: CGFloat = 9    // 4.5 dp
    /// `MULTIVIEW_CONTROLS_HIDE_MS`.
    static let controlsHideSeconds: TimeInterval = 5
    static let pictureCornerRadius: CGFloat = 24  // NuvioTheme.radii.md 12 dp
    static let selectedBorderWidth: CGFloat = 6   // 3 dp
    static let logoSize: CGFloat = 36             // 18 dp
    static let controlsPadding: CGFloat = 24      // 12 dp
    static let controlsSpacing: CGFloat = 16      // spacing.sm 8 dp
    static let layoutIconSpacing: CGFloat = 8     // spacing.xs 4 dp
    static let layoutIconSize: CGFloat = 112      // 56 dp
    static let layoutIconInset: CGFloat = 12      // 6 dp
    static let layoutIconCornerRadius: CGFloat = 16 // radii.sm 8 dp
    static let layoutIconTileCornerRadius: CGFloat = 6 // 3 dp
    static let focusedScale: CGFloat = 1.03       // LiveTVGlassTokens.focusedScale
    static let errorColor = UIColor(red: 0xCF / 255.0, green: 0x66 / 255.0, blue: 0x79 / 255.0, alpha: 1) // LiveTVGlassTokens.error
    static let cardColor = UIColor(white: 0.12, alpha: 0.92) // NuvioTheme BackgroundCard
    static let focusedFill = UIColor.white.withAlphaComponent(0.92) // LiveTVGlassTokens.focusedFill
    static let selectedLayoutColor = UIColor.white.withAlphaComponent(0.90) // LiveTVGlassTokens.accent
}

// MARK: - Menu observer (2.4 T57 (G1))

/// 2.4 T57 (G1): observes Menu presses on the Multiview's view: `onBegan` at key-down, `onEnded` at its end or
/// cancel. Never recognises, cancels or delays anything (pattern: `LiveTVGlassHeldPressRecognizer`), so every Menu
/// handler (UIKit `pressesBegan`, SwiftUI `.onExitCommand`) still sees the press.
final class LiveTVGlassMultiviewMenuObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onBegan: (() -> Void)?
    var onEnded: (() -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = []
        allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        delegate = self
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesBegan(presses, with: event)
        if presses.contains(where: { $0.type == .menu }) { onBegan?() }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesEnded(presses, with: event)
        if presses.contains(where: { $0.type == .menu }) { onEnded?() }
        state = .failed
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesCancelled(presses, with: event)
        if presses.contains(where: { $0.type == .menu }) { onEnded?() }
        state = .failed
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

// MARK: - View controller

final class LiveTVGlassMultiviewViewController: UIViewController, UIGestureRecognizerDelegate {
    private typealias Metrics = LiveTVGlassMultiviewMetrics

    private let launchContext: IPTVMultiviewLaunchContext
    private let onExitCallback: () -> Void
    private let onFullScreenCallback: (LiveTVGlassMultiviewController.FullScreenStart) -> Void
    private let onMinimizeCallback: () -> Void
    private let controller: LiveTVGlassMultiviewController
    /// 2.4 T5: the controller came back from the corner window (its tiles already play).
    private let restored: Bool
    private let showCountryPrefix: Bool

    private let gridView = LiveTVGlassMultiviewGridView()
    private let controlsRow = UIStackView()
    private var addChannelButton: LiveTVGlassMultiviewTextButton?
    private var layoutIcons: [LiveTVGlassMultiviewLayoutKind: LiveTVGlassMultiviewLayoutIcon] = [:]
    /// Tile count and layout kind the controls row was built for.
    private var controlsSignature: (count: Int, kind: LiveTVGlassMultiviewLayoutKind)?
    private var tileViews: [Int: LiveTVGlassMultiviewTileView] = [:]
    /// Android `:332-338` on-now titles, re-read only when a tile's channel changes.
    private var programmeTitles: [Int: (channelID: String, title: String?)] = [:]
    private var arrowRecognizer: LiveTVGlassTopRowPressRecognizer?

    private var cancellables = Set<AnyCancellable>()
    private var entryTask: Task<Void, Never>?
    private var controlsHideWork: DispatchWorkItem?
    /// Android `:166` `leaving`: set the instant an exit starts, so nothing navigates twice.
    private var leaving = false
    /// A first tile has been added; an empty state after this exits.
    private var started = false
    /// Android `:350` `controlsShown`.
    private var controlsShown = false
    /// The next focus update goes to the controls (else the grid).
    private var focusWantsControls = false
    /// 2.4 T75: the item Left or Right stepped to; nil = `controlsFocusTarget()`'s own rule.
    private weak var steppedControl: UIView?
    /// Android `:249` `releasedInBackground`.
    private var releasedInBackground = false
    /// 2.4 T3: the open picker or tile menu (one at a time), hosted over the grid.
    private var panelHost: UIViewController?
    /// 2.4 T57 (G1): set at a Menu press's key-down (the observer) when a panel or the controls were up, and by every
    /// handler that closed one for it; while it holds (`menuPressKeepsMultiview`) no other handler of that press ends
    /// Multiview. The next Menu began recomputes it (C10-3: a second Menu after the close leaves).
    private var menuKeepsMultiview = false // was: exitCommandClosedPanelUptime, 0.5 s (2.4 T39)
    /// 2.4 T57 (G1): when that Menu press ended; nil while it is down.
    private var menuPressEndedUptime: TimeInterval?
    /// 2.4 T57 (G1): the Multiview while it is on screen (Live TV switch on); the app root's exit command asks it.
    private static weak var active: LiveTVGlassMultiviewViewController?
    private var menuObserver: LiveTVGlassMultiviewMenuObserver?
    /// The open picker's state; nil while no picker is open.
    private var pickerModel: LiveTVGlassMultiviewPickerModel?
    /// Android `onPickChannel`'s resolve: a new pick cancels the old.
    private var pickTask: Task<Void, Never>?
    /// 2.4 T14 (R1-4): bumped when Home cancels the entry and pick work; a late completion of either is dropped.
    private var taskGeneration = 0
    /// 2.4 T14 (R1-4): Home cancelled the launch channel's resolve; the return starts it again.
    private var entryCancelledInBackground = false
    /// A Select press began on the focused grid; its release opens the tile menu (Android `:621-631`).
    private var selectBeganOnGrid = false
    /// 2.4 T5: Android `leavingForMinimize`: the corner window holds the controller, so the dismantle releases nothing.
    private var minimized = false

    init(
        launchContext: IPTVMultiviewLaunchContext,
        onExit: @escaping () -> Void,
        onFullScreen: @escaping (LiveTVGlassMultiviewController.FullScreenStart) -> Void,
        onMinimize: @escaping () -> Void
    ) {
        self.launchContext = launchContext
        self.onExitCallback = onExit
        self.onFullScreenCallback = onFullScreen
        self.onMinimizeCallback = onMinimize
        // 2.4 T5 (Android `MultiviewController.kt:786-788` `restoreFullScreen`): the guide's restore left the corner's
        // controller pending; a plain open finds none and starts a new session.
        if let restoredController = LiveTVGlassMultiviewCorner.shared.takeForRestore() {
            self.controller = restoredController
            self.restored = true
        } else {
            self.controller = LiveTVGlassMultiviewController()
            self.restored = false
        }
        let profileID = ProfileSettings.activeProfileID
        self.showCountryPrefix = profileID.flatMap { LiveTVGlassDisplayOptions(profileID: $0) }?.load().showCountryPrefix ?? true
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        // Android `ScreenOnHold` (`:704-714`): the screen stays on while Multiview shows.
        UIApplication.shared.isIdleTimerDisabled = true

        view.addSubview(gridView)

        controlsRow.axis = .horizontal
        controlsRow.alignment = .center
        controlsRow.spacing = Metrics.layoutIconSpacing
        controlsRow.translatesAutoresizingMaskIntoConstraints = false
        controlsRow.isHidden = true
        view.addSubview(controlsRow)
        NSLayoutConstraint.activate([
            controlsRow.topAnchor.constraint(equalTo: view.topAnchor, constant: Metrics.controlsPadding),
            controlsRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.controlsPadding)
        ])

        // C0015: the grid's and the controls' arrows (2.4 T75: was only Up/Down there) are the screen's at press began,
        // before the engine moves.
        let recognizer = LiveTVGlassTopRowPressRecognizer(target: nil, action: nil)
        recognizer.onBegan = { [weak self] press in
            self?.handleArrow(press)
        }
        recognizer.delegate = self
        arrowRecognizer = recognizer
        view.addGestureRecognizer(recognizer)

        // 2.4 T57 (G1): each Menu press's rule is fixed at key-down, before any handler closes a panel.
        Self.active = self
        let observer = LiveTVGlassMultiviewMenuObserver(target: nil, action: nil)
        observer.onBegan = { [weak self] in
            guard let self else { return }
            self.menuKeepsMultiview = self.panelHost != nil || self.controlsShown
            self.menuPressEndedUptime = nil
        }
        observer.onEnded = { [weak self] in
            self?.menuPressEndedUptime = ProcessInfo.processInfo.systemUptime
        }
        menuObserver = observer
        view.addGestureRecognizer(observer)

        controller.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.render() }
            .store(in: &cancellables)

        // Android `:243-270` (C0028): Home releases every tile's stream but keeps the session; return reopens it once.
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !self.leaving else { return }
                // 2.4 T14 (R1-4): a pending entry or pick opens nothing while the app is away.
                self.taskGeneration += 1
                if self.entryTask != nil { self.entryCancelledInBackground = true }
                self.entryTask?.cancel()
                self.entryTask = nil
                self.pickTask?.cancel()
                self.pickTask = nil
                self.controller.releaseForBackground()
                self.releasedInBackground = true
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.releasedInBackground else { return }
                self.releasedInBackground = false
                self.controller.reconnectAllForBackground()
                if self.entryCancelledInBackground, !self.leaving {
                    self.entryCancelledInBackground = false
                    self.startSession()
                }
            }
            .store(in: &cancellables)

        startSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutGrid()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let panelHost {
            return [panelHost.view]
        }
        if focusWantsControls, controlsShown, let target = controlsFocusTarget() {
            return [target]
        }
        return [gridView]
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        // A move inside the controls is a key in them: the 5 s restart (Android `:743` `controlsKeyAt`).
        if controlsShown, let next = context.nextFocusedView, isControl(next) {
            restartControlsTimer()
        }
    }

    /// Called by the representable's dismantle: every tile is released and the idle timer is given back.
    func ensureStoppedOnDismantle() {
        leaving = true
        entryTask?.cancel()
        entryTask = nil
        pickTask?.cancel()
        pickTask = nil
        controlsHideWork?.cancel()
        controlsHideWork = nil
        cancellables.removeAll()
        // 2.4 T5: shrunk to the corner: the tiles keep playing there and the corner holds the screen on.
        guard !minimized else { return }
        controller.releaseAll()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: - Entry

    /// Tile 1: the player's handed engine, else the launch channel resolved through the bridge (Android `:619-620`).
    private func startSession() {
        // 2.4 T5: back from the corner: every tile already plays; the controls as `didStart`, never the prompt.
        if restored {
            started = true
            render()
            if controller.state.tileIDs.count < LiveTVGlassMultiviewLayout.maxTiles {
                showControls()
            } else {
                focusGrid()
            }
            return
        }
        if let session = launchContext.adoptedSession {
            launchContext.adoptedSession = nil
            guard controller.adopt(session, promptForNextTile: true) != nil else {
                exitToLiveTv()
                return
            }
            didStart()
            return
        }
        guard let channel = launchContext.initialChannel else {
            exitToLiveTv()
            return
        }
        // 2.4 T3: the guide's add staged its resolved stream (Android's guide add sets no prompt).
        if let stream = controller.takeInitialStream(for: channel) {
            guard controller.add(stream, promptForNextTile: false) != nil else {
                exitToLiveTv()
                return
            }
            didStart()
            return
        }
        let entryGeneration = taskGeneration
        entryTask = Task { @MainActor [weak self] in
            let bridge = IPTVLivePlaybackBridge.shared
            let stream = await bridge.resolve(
                channel: channel,
                backupIndex: bridge.currentBackupIndex,
                addonAttempt: bridge.currentAddonAttempt
            )
            guard let self, !Task.isCancelled, !self.leaving, self.taskGeneration == entryGeneration else { return }
            self.entryTask = nil
            guard let stream, self.controller.add(stream, promptForNextTile: true) != nil else {
                self.exitToLiveTv()
                return
            }
            self.didStart()
        }
    }

    private func didStart() {
        started = true
        // Android `:225-231`: the player's Multiview button opens the picker for tile 2, once; consumed either way.
        let prompt = controller.state.promptForNextTile
        controller.consumePromptForNextTile()
        render()
        if prompt {
            openPicker(replacing: nil)
            return
        }
        // Android `:350`: the controls show on entry while fewer than 6 channels, focus on "Add channel".
        if controller.state.tileIDs.count < LiveTVGlassMultiviewLayout.maxTiles {
            showControls()
        } else {
            focusGrid()
        }
    }

    // MARK: - Exit

    /// Android `:173-178` `exitToLiveTv`: every tile released, then the screen leaves, once.
    private func exitToLiveTv() {
        guard !leaving else { return }
        leaving = true
        entryTask?.cancel()
        entryTask = nil
        pickTask?.cancel()
        pickTask = nil
        controlsHideWork?.cancel()
        controlsHideWork = nil
        controller.releaseAll()
        let onExit = onExitCallback
        // Never inside a SwiftUI update (an entry that resolved nothing runs from viewDidLoad).
        DispatchQueue.main.async { onExit() }
    }

    /// Android `:182-208` `goFullScreen`: the tile's channel goes to the full-screen player and Multiview ends; false
    /// (nothing changed) when the tile cannot play.
    @discardableResult
    private func goFullScreen(_ id: Int) -> Bool {
        guard !leaving, let start = controller.endForFullScreen(id) else { return false }
        leaving = true
        entryTask?.cancel()
        entryTask = nil
        pickTask?.cancel()
        pickTask = nil
        controlsHideWork?.cancel()
        controlsHideWork = nil
        UIApplication.shared.isIdleTimerDisabled = false
        let onFullScreen = onFullScreenCallback
        DispatchQueue.main.async { onFullScreen(start) }
        return true
    }

    /// Android `:381-397`: Back hides the controls when shown, else ends Multiview.
    private func handleBack() {
        guard !leaving else { return }
        if controlsShown {
            menuKeepsMultiview = true // 2.4 T57 (G1)
            hideControls()
        } else {
            exitToLiveTv()
        }
    }

    /// 2.4 T57 (G1): this Menu press began on a panel or the controls; valid until it ends + 0.3 s.
    private var menuPressKeepsMultiview: Bool {
        menuKeepsMultiview && (menuPressEndedUptime.map { ProcessInfo.processInfo.systemUptime - $0 < 0.3 } ?? true)
    }

    /// 2.4 T57 (G1): the app root's exit command (`NuvioTVApp` `dismissOverlay`, `.liveMultiview`) asks first; true =
    /// the press was Multiview's (a panel or the controls closed, now or by another handler), so the root does nothing.
    /// False (no Multiview on screen: Live TV switch off) keeps the root's old path.
    static func claimRootExitCommand() -> Bool {
        active?.claimExitCommand() ?? false
    }

    private func claimExitCommand() -> Bool {
        guard !leaving else { return false }
        if panelHost != nil {
            menuKeepsMultiview = true
            closePanel()
            return true
        }
        if controlsShown {
            menuKeepsMultiview = true
            hideControls()
            return true
        }
        // 2.4 T66 (review 12, 1): last (was first): the rule is also true for controls no handler has hidden yet.
        return menuPressKeepsMultiview
    }

    // MARK: - Remote keys (UIKit Menu pattern, `IPTVMultiviewView.swift:365-400`)

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if controlsShown, controlsHoldFocus() {
            restartControlsTimer()
        }
        if presses.contains(where: { $0.type == .menu }) {
            // Back closes an open picker or tile menu first.
            if panelHost != nil {
                menuKeepsMultiview = true // 2.4 T57 (G1)
                closePanel()
            } else if controlsShown {
                // 2.4 T66 (review 12, 1): before the rule, which key-down already set for the shown controls.
                handleBack()
            } else if menuPressKeepsMultiview {
                // 2.4 T57 (G1): this press began on a panel or the controls, which another handler already closed.
                // was: exitCommandClosedPanelUptime, 0.5 s (2.4 T39)
            } else {
                handleBack()
            }
            return
        }
        if presses.contains(where: { $0.type == .select }) {
            selectBeganOnGrid = gridView.isFocused && panelHost == nil && !leaving
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .menu }) {
            return
        }
        // Select on the grid opens the tile menu on the release of a press that began there, so the release cannot
        // click the menu's first row (Android `:621-631`).
        if presses.contains(where: { $0.type == .select }), selectBeganOnGrid {
            selectBeganOnGrid = false
            if gridView.isFocused, panelHost == nil, !leaving {
                openTileMenu()
            }
        }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) {
            selectBeganOnGrid = false
        }
        super.pressesCancelled(presses, with: event)
    }

    /// The recogniser's press (`shouldTake` held): grid arrows move the selection (Android `:675-702`); in the controls,
    /// Down hides them and Up is consumed (`:742-752`), Left and Right step through the row (2.4 T75).
    private func handleArrow(_ press: UIPress) {
        guard !leaving, let direction = Self.direction(of: press) else { return }
        if !gridView.isFocused {
            restartControlsTimer()
            switch direction {
            case .down: hideControls()
            case .left, .right: stepControls(direction)
            case .up: break
            }
            return
        }
        let ids = controller.state.tileIDs
        let rects = controller.state.rects
        let selectedIndex = controller.state.selectedTileID.flatMap { ids.firstIndex(of: $0) } ?? 0
        let nextIndex = LiveTVGlassMultiviewLayout.navigate(rects: rects, currentIndex: selectedIndex, direction: direction)
        if nextIndex == selectedIndex {
            // Nothing lies that way inside the grid: Up shows the controls; the other directions do nothing.
            if direction == .up {
                if controlsShown { focusControls() } else { showControls() }
            }
            return
        }
        if ids.indices.contains(nextIndex) {
            controller.select(ids[nextIndex])
        }
    }

    /// 2.4 T75: moves focus one item along the controls row, in the order on screen; its ends hold. Left to the focus
    /// engine, the press went to the full-screen grid under the row (device check 5, new fault 6).
    private func stepControls(_ direction: LiveTVGlassMultiviewDirection) {
        // The buttons only: the "holds up to 6 channels" line is no `UIControl`.
        let items = controlsRow.arrangedSubviews.filter { $0 is UIControl }.sorted { $0.center.x < $1.center.x }
        guard let current = items.firstIndex(where: { $0.isFocused }),
              let next = LiveTVGlassMultiviewLayout.controlsStep(
                  itemCount: items.count, currentIndex: current, direction: direction
              ) else { return }
        steppedControl = items[next]
        focusWantsControls = true
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private static func direction(of press: UIPress) -> LiveTVGlassMultiviewDirection? {
        switch press.type {
        case .upArrow: return .up
        case .downArrow: return .down
        case .leftArrow: return .left
        case .rightArrow: return .right
        default: break
        }
        switch press.key?.keyCode {
        case .keyboardUpArrow?: return .up
        case .keyboardDownArrow?: return .down
        case .keyboardLeftArrow?: return .left
        case .keyboardRightArrow?: return .right
        default: return nil
        }
    }

    /// The recogniser takes a press: any arrow while the grid or a control is focused.
    private func shouldTake(_ press: UIPress) -> Bool {
        guard !leaving, Self.direction(of: press) != nil else { return false }
        // 2.4 T75: was only Up and Down in the controls; Left and Right then reached the engine, which chose the grid.
        return gridView.isFocused || (controlsShown && controlsHoldFocus())
    }

    private var recognizerGate: Bool {
        !leaving && (gridView.isFocused || (controlsShown && controlsHoldFocus()))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        guard gestureRecognizer === arrowRecognizer else { return false }
        let receives = shouldTake(press)
        if receives { arrowRecognizer?.consumeLatched = true } // latch for the failure requirement (2.2.2 T2)
        return receives
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === arrowRecognizer else { return false }
        // As the guide's top row: never fail itself or the window held-press recogniser.
        // 2.4 T57 (G1): nor the Menu observer.
        if otherGestureRecognizer === arrowRecognizer || otherGestureRecognizer is LiveTVGlassHeldPressRecognizer
            || otherGestureRecognizer === menuObserver {
            return false
        }
        return (arrowRecognizer?.consumeLatched ?? false) || recognizerGate
    }

    // MARK: - Controls (Android `:345-380`, `:736-772`)

    private func showControls() {
        guard !leaving else { return }
        controlsShown = true
        rebuildControlsIfNeeded()
        controlsRow.isHidden = false
        restartControlsTimer()
        // The row was just shown; its buttons take focus on the next turn (Android waits one frame).
        DispatchQueue.main.async { [weak self] in
            guard let self, self.controlsShown else { return }
            self.focusControls()
        }
    }

    /// Focus goes to the grid first, then the row goes (Android `:353-356`).
    private func hideControls() {
        controlsHideWork?.cancel()
        controlsHideWork = nil
        controlsShown = false
        focusGrid()
        controlsRow.isHidden = true
        focusGrid()
    }

    /// "Add channel", else (6 channels) the current layout icon, else the grid (Android `:358-363`).
    private func focusControls() {
        steppedControl = nil
        focusWantsControls = true
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func focusGrid() {
        steppedControl = nil
        focusWantsControls = false
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func controlsFocusTarget() -> UIView? {
        // A rebuild of the row drops the stepped item.
        if let steppedControl, isControl(steppedControl) { return steppedControl }
        if controller.state.tileIDs.count < LiveTVGlassMultiviewLayout.maxTiles, let addChannelButton {
            return addChannelButton
        }
        return layoutIcons[controller.state.layoutKind]
    }

    private func restartControlsTimer() {
        controlsHideWork?.cancel()
        guard controlsShown else {
            controlsHideWork = nil
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.controlsShown else { return }
            self.hideControls()
        }
        controlsHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Metrics.controlsHideSeconds, execute: work)
    }

    private func isControl(_ view: UIView) -> Bool {
        view.isDescendant(of: controlsRow)
    }

    private func controlsHoldFocus() -> Bool {
        controlsRow.arrangedSubviews.contains { $0.isFocused }
    }

    /// The row: "Add channel" or the full line, then one icon per offered layout (Android `:755-771`, `:1052-1066`).
    private func rebuildControlsIfNeeded() {
        let count = controller.state.tileIDs.count
        let kind = controller.state.layoutKind
        if let signature = controlsSignature, signature.count == count {
            if signature.kind != kind {
                controlsSignature = (count, kind)
                for (iconKind, icon) in layoutIcons { icon.isCurrent = iconKind == kind }
            }
            return
        }
        let hadFocus = controlsShown && controlsHoldFocus()
        controlsSignature = (count, kind)
        controlsRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        addChannelButton = nil
        layoutIcons = [:]

        let first: UIView
        if count < LiveTVGlassMultiviewLayout.maxTiles {
            let button = LiveTVGlassMultiviewTextButton(
                title: L10n.string("multiview_add_channel", fallback: "Add channel")
            )
            button.addAction(UIAction { [weak self] _ in
                self?.openPicker(replacing: nil)
            }, for: .primaryActionTriggered)
            addChannelButton = button
            first = button
        } else {
            let label = UILabel()
            label.text = L10n.string("multiview_full", fallback: "Multiview holds up to 6 channels")
            label.font = .systemFont(ofSize: 24, weight: .medium) // labelMedium 12 sp
            label.textColor = UIColor.white.withAlphaComponent(0.70) // muted
            first = LiveTVGlassMultiviewPaddedView(content: label, horizontal: 24, vertical: 16)
        }
        controlsRow.addArrangedSubview(first)
        controlsRow.setCustomSpacing(Metrics.controlsSpacing, after: first)
        for offered in LiveTVGlassMultiviewLayout.availableKinds(tileCount: count) {
            let icon = LiveTVGlassMultiviewLayoutIcon(tileCount: count, kind: offered)
            icon.isCurrent = offered == kind
            icon.addAction(UIAction { [weak self] _ in
                self?.restartControlsTimer()
                self?.controller.selectLayout(offered)
            }, for: .primaryActionTriggered)
            layoutIcons[offered] = icon
            controlsRow.addArrangedSubview(icon)
        }
        if hadFocus { focusControls() }
    }

    // MARK: - Picker and tile menu (2.4 T3, Android `:440-511`, `:779-834`)

    /// Android `openPickerToAdd` / `openPickerToReplace`: the controls hide while a panel is open (`:377-378`).
    private func openPicker(replacing tileID: Int?) {
        guard !leaving else { return }
        let model = LiveTVGlassMultiviewPickerModel(
            replaceTileID: tileID,
            defaults: LiveTVGlassMultiviewChannelSource.shared.defaultChannels(origin: controller.sessionOrigin)
        )
        let panel = LiveTVGlassMultiviewPickerPanel(
            model: model,
            showCountryPrefix: showCountryPrefix,
            existingTileID: { [weak self] channel in
                self?.controller.existingTileID(for: channel)
            },
            onPick: { [weak self] channel in
                self?.pick(channel)
            },
            // 2.4 T39 (G1): Menu on the picker (SwiftUI's exit command) closes only the picker.
            onClose: { [weak self] in
                self?.closePanelFromExitCommand() // 2.4 T57 (G1): was closePickerFromExitCommand
            }
        )
        presentPanel(UIHostingController(rootView: panel))
        pickerModel = model
    }

    /// Android `onPickChannel` (`:469-511`) and `onSelectExistingTile`: a marked row selects its tile; another row
    /// resolves, and a failure keeps the picker open with the red line. 2.6.1 T5: so does a provider without a free
    /// connection, asked beside the address and before any tile changes.
    private func pick(_ channel: IPTVBaseChannel) {
        guard !leaving, let picker = pickerModel else { return }
        if let existing = controller.existingTileID(for: channel) {
            controller.select(existing)
            closePanel()
            return
        }
        pickTask?.cancel()
        let pickGeneration = taskGeneration
        let sourceID = channel.sourceID
        let profileID = controller.ownerProfileID
        let replacedTileID = picker.replaceTileID
        pickTask = Task { @MainActor [weak self] in
            async let count = LiveTVGlassFreeConnection.count(sourceID: sourceID, profileID: profileID)
            let stream = await IPTVLivePlaybackBridge.shared.resolve(channel: channel, backupIndex: 0, addonAttempt: 0)
            var hasFreeConnection = true
            if stream != nil {
                let first = await count
                hasFreeConnection = await LiveTVGlassFreeConnection.mayOpenOneMore(
                    sourceID: sourceID, profileID: profileID, first: first,
                    own: { [weak self] in
                        self?.controller.ownStreams(sourceID: sourceID, replacing: replacedTileID) ?? .init()
                    }
                )
            }
            guard let self else { return }
            guard !Task.isCancelled, !self.leaving, self.taskGeneration == pickGeneration else {
                // 2.4 T20 (R3-4): a pick cancelled by Home (no newer pick started) says so; the picker stays open.
                if !self.leaving, self.pickTask == nil, self.pickerModel === picker {
                    picker.message = L10n.format("multiview_could_not_open", fallback: "Could not open %1$s", channel.name)
                }
                return
            }
            self.pickTask = nil
            guard let stream else {
                picker.message = L10n.format("multiview_could_not_open", fallback: "Could not open %1$s", channel.name)
                return
            }
            guard hasFreeConnection else {
                picker.message = LiveTVGlassFreeConnection.refusal(providerName: channel.sourceName)
                return
            }
            LiveTVGlassMultiviewChannelSource.shared.recordRecent(channel)
            if let target = picker.replaceTileID {
                self.controller.replace(tileID: target, with: stream)
            } else {
                self.controller.add(stream)
            }
            if self.pickerModel === picker { self.closePanel() }
        }
    }

    /// Android `MultiviewTileMenuDialog` for the selected tile (else the first).
    private func openTileMenu() {
        guard !leaving, let id = controller.state.selectedTileID ?? controller.state.tileIDs.first,
              let tile = controller.tiles[id] else { return }
        let panel = LiveTVGlassMultiviewTileMenuPanel(
            title: LiveTVGlassChannelName.display(name: tile.channel.name, showCountryPrefix: showCountryPrefix),
            canAddChannel: controller.state.tileIDs.count < LiveTVGlassMultiviewLayout.maxTiles,
            onAction: { [weak self] action in
                self?.tileMenuAction(action, tileID: id)
            },
            // 2.4 T57 (G1): Menu on the tile menu (SwiftUI's exit command) closes only the menu, like the picker.
            onClose: { [weak self] in
                self?.closePanelFromExitCommand()
            }
        )
        presentPanel(UIHostingController(rootView: panel))
    }

    /// Android `:785-803`: every row closes the menu first.
    private func tileMenuAction(_ action: LiveTVGlassMultiviewTileMenuPanel.Action, tileID id: Int) {
        closePanel()
        guard !leaving else { return }
        switch action {
        case .makeLarge:
            controller.makeLarge(id)
        case .replaceChannel:
            openPicker(replacing: id)
        case .addChannel:
            openPicker(replacing: nil)
        case .remove:
            // Android `:452-461` `onRemoveTile`: the last tile is an explicit exit.
            if controller.state.tileIDs.count <= 1 {
                exitToLiveTv()
            } else {
                controller.remove(id)
            }
        case .shrinkToCorner:
            minimizeToGuide()
        case .exit:
            // Android build 29 item 3: plays the tile full screen, else ends Multiview.
            if !goFullScreen(id) { exitToLiveTv() }
        }
    }

    /// Android `MultiviewScreen.kt:213-219` `minimizeToGuide`: leaves for the guide without releasing; the corner
    /// window (`LiveTVGlassMultiviewCorner`) keeps the controller and its tiles.
    private func minimizeToGuide() {
        guard !leaving else { return }
        leaving = true
        entryTask?.cancel()
        entryTask = nil
        pickTask?.cancel()
        pickTask = nil
        controlsHideWork?.cancel()
        controlsHideWork = nil
        let corner = LiveTVGlassMultiviewCorner.shared
        corner.minimize(controller)
        // A no-op minimize (no tile) leaves the controller to the dismantle's release.
        minimized = corner.controller === controller
        let onMinimize = onMinimizeCallback
        DispatchQueue.main.async { onMinimize() }
    }

    /// One panel over the grid; the grid is not focusable under it.
    private func presentPanel(_ host: UIViewController) {
        if panelHost != nil { removePanel() }
        controlsHideWork?.cancel()
        controlsHideWork = nil
        controlsShown = false
        controlsRow.isHidden = true
        focusWantsControls = false
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        panelHost = host
        gridView.isFocusable = false
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// 2.4 T39 (G1): the picker's `.onExitCommand`; records the close so `pressesBegan` does not end Multiview on it.
    /// 2.4 T57 (G1): and the tile menu's; marks the press (`menuKeepsMultiview`), was the T39 uptime stamp.
    private func closePanelFromExitCommand() {
        guard panelHost != nil else { return }
        menuKeepsMultiview = true
        closePanel()
    }

    /// Closes the open panel; focus goes back to the grid. 2.6.1 T13: a pick that still waits for the address or the
    /// provider's count ends with its picker, else it would add or replace a tile after Menu.
    private func closePanel() {
        guard panelHost != nil else { return }
        pickTask?.cancel()
        pickTask = nil
        removePanel()
        focusGrid()
    }

    private func removePanel() {
        guard let host = panelHost else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        panelHost = nil
        pickerModel = nil
        gridView.isFocusable = true
    }

    // MARK: - Render

    private func render() {
        guard !leaving else { return }
        // Android `:452-461` / B1: the last tile removed, or every tile dropped on return, ends Multiview.
        if started, controller.state.isEmpty {
            exitToLiveTv()
            return
        }
        if controlsShown { rebuildControlsIfNeeded() }
        let selected = controller.state.selectedTileID
        let liveIDs = Set(controller.state.tileIDs)
        for (id, tileView) in tileViews where !liveIDs.contains(id) {
            tileView.removeFromSuperview()
            tileViews[id] = nil
            programmeTitles[id] = nil
        }
        for tile in controller.orderedTiles {
            let tileView: LiveTVGlassMultiviewTileView
            if let existing = tileViews[tile.id] {
                tileView = existing
            } else {
                tileView = LiveTVGlassMultiviewTileView()
                tileViews[tile.id] = tileView
                gridView.addSubview(tileView)
            }
            tileView.update(
                tile: tile,
                playerView: controller.playerView(for: tile.id),
                displayName: LiveTVGlassChannelName.display(name: tile.channel.name, showCountryPrefix: showCountryPrefix),
                programmeTitle: programmeTitle(for: tile),
                isSelected: tile.id == selected
            )
        }
        layoutGrid()
    }

    /// The on-now title (Android `:332-338`), nil when there is no guide data.
    private func programmeTitle(for tile: LiveTVGlassMultiviewController.Tile) -> String? {
        if let cached = programmeTitles[tile.id], cached.channelID == tile.channel.id {
            return cached.title
        }
        let now = Date()
        let title = IPTVLivePlaybackBridge.shared.programmes(for: tile.channel)
            .first { $0.start <= now && now < $0.end }?.title
        programmeTitles[tile.id] = (tile.channel.id, title)
        return title
    }

    /// Tiles by `state.rects` inside the grid margins; each picture is the 16:9 fit of its cell minus the gap (`:851-866`).
    private func layoutGrid() {
        let bounds = view.bounds
        gridView.frame = bounds.insetBy(dx: Metrics.gridMarginHorizontal, dy: Metrics.gridMarginVertical)
        let width = gridView.bounds.width
        let height = gridView.bounds.height
        let rects = controller.state.rects
        for (index, id) in controller.state.tileIDs.enumerated() {
            guard let tileView = tileViews[id], rects.indices.contains(index) else { continue }
            let rect = rects[index]
            let cell = CGRect(
                x: width * CGFloat(rect.left),
                y: height * CGFloat(rect.top),
                width: width * CGFloat(rect.width),
                height: height * CGFloat(rect.height)
            )
            let picture = LiveTVGlassMultiviewLayout.pictureSize(
                cellWidth: Double(cell.width - Metrics.tileGap),
                cellHeight: Double(cell.height - Metrics.tileGap * 9 / 16)
            )
            let size = CGSize(width: CGFloat(picture.width), height: CGFloat(picture.height))
            tileView.frame = CGRect(
                x: cell.midX - size.width / 2,
                y: cell.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
        }
    }
}

// MARK: - Grid

/// The one focusable grid (Android `:673-674` `focusRequester` + `focusable`); it draws nothing for focus.
final class LiveTVGlassMultiviewGridView: UIView {
    /// 2.4 T3: false while a picker or tile menu is open over it.
    var isFocusable = true

    override var canBecomeFocused: Bool { isFocusable }
}

// MARK: - Tile (Android `MultiviewScreen.kt:841-974`)

final class LiveTVGlassMultiviewTileView: UIView {
    private typealias Metrics = LiveTVGlassMultiviewMetrics

    private let playerHost = UIView()
    private weak var hostedPlayerView: AetherPlayerView?
    private let statusLabel = UILabel()
    private let strip = UIStackView()
    private let logoContainer = UIView()
    private let logoImageView = UIImageView()
    private let letterLabel = UILabel()
    private let nameLabel = UILabel()
    private let programmeLabel = UILabel()
    private let borderView = UIView()
    private var currentLogoURL: URL?
    private var logoTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        layer.cornerRadius = Metrics.pictureCornerRadius
        layer.cornerCurve = .continuous
        clipsToBounds = true
        isUserInteractionEnabled = false

        playerHost.backgroundColor = .clear
        playerHost.frame = bounds
        playerHost.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(playerHost)

        statusLabel.font = .systemFont(ofSize: 24) // bodySmall 12 sp
        statusLabel.textColor = Metrics.errorColor
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(statusLabel)

        // The bottom-left strip: logo + name, then the on-now title (`:921-956`).
        logoContainer.backgroundColor = UIColor(white: 0.2, alpha: 1) // SurfaceVariant
        logoContainer.layer.cornerRadius = Metrics.logoSize / 2
        logoContainer.clipsToBounds = true
        logoContainer.translatesAutoresizingMaskIntoConstraints = false
        logoImageView.contentMode = .scaleAspectFit
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        logoContainer.addSubview(logoImageView)
        letterLabel.font = .systemFont(ofSize: 22, weight: .medium) // labelSmall 11 sp
        letterLabel.textColor = .white
        letterLabel.textAlignment = .center
        letterLabel.translatesAutoresizingMaskIntoConstraints = false
        logoContainer.addSubview(letterLabel)

        nameLabel.font = .systemFont(ofSize: 24, weight: .medium) // labelMedium 12 sp
        nameLabel.textColor = .white
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.numberOfLines = 1
        programmeLabel.font = .systemFont(ofSize: 22, weight: .medium) // labelSmall 11 sp
        programmeLabel.textColor = UIColor.white.withAlphaComponent(0.8)
        programmeLabel.lineBreakMode = .byTruncatingTail
        programmeLabel.numberOfLines = 1

        let nameRow = UIStackView(arrangedSubviews: [logoContainer, nameLabel])
        nameRow.axis = .horizontal
        nameRow.alignment = .center
        nameRow.spacing = 8 // spacing.xs 4 dp

        strip.axis = .vertical
        strip.alignment = .leading
        strip.addArrangedSubview(nameRow)
        strip.addArrangedSubview(programmeLabel)
        strip.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        strip.isLayoutMarginsRelativeArrangement = true
        strip.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16) // xxs, sm
        strip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(strip)

        // The selected frame, drawn last over the video on the picture's edge (`:958-961`).
        borderView.layer.borderColor = UIColor.white.cgColor
        borderView.layer.borderWidth = Metrics.selectedBorderWidth
        borderView.layer.cornerRadius = Metrics.pictureCornerRadius
        borderView.layer.cornerCurve = .continuous
        borderView.isHidden = true
        borderView.frame = bounds
        borderView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(borderView)

        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            logoContainer.widthAnchor.constraint(equalToConstant: Metrics.logoSize),
            logoContainer.heightAnchor.constraint(equalToConstant: Metrics.logoSize),
            logoImageView.leadingAnchor.constraint(equalTo: logoContainer.leadingAnchor),
            logoImageView.trailingAnchor.constraint(equalTo: logoContainer.trailingAnchor),
            logoImageView.topAnchor.constraint(equalTo: logoContainer.topAnchor),
            logoImageView.bottomAnchor.constraint(equalTo: logoContainer.bottomAnchor),
            letterLabel.centerXAnchor.constraint(equalTo: logoContainer.centerXAnchor),
            letterLabel.centerYAnchor.constraint(equalTo: logoContainer.centerYAnchor),
            strip.leadingAnchor.constraint(equalTo: leadingAnchor),
            strip.bottomAnchor.constraint(equalTo: bottomAnchor),
            strip.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerHost.frame = bounds
        hostedPlayerView?.frame = playerHost.bounds
        borderView.frame = bounds
    }

    func update(
        tile: LiveTVGlassMultiviewController.Tile,
        playerView: AetherPlayerView?,
        displayName: String,
        programmeTitle: String?,
        isSelected: Bool
    ) {
        // Android `MultiviewScreen.kt:878-932`: the tile's text in Android's order, else the video, with
        // "Reconnecting…" (white) over it while a try runs.
        var failed = false
        if case .failed = tile.status { failed = true }
        var urlMissing = tile.url == nil
        if case .unresolved = tile.status { urlMissing = true }
        let text = LiveTVGlassMultiviewTileText.choose(
            urlMissing: urlMissing,
            liveStatus: tile.liveStatus,
            drewPicture: tile.drewPicture,
            slowRetry: tile.slowRetry,
            httpStatus: tile.httpStatus,
            decoderError: tile.decoderError,
            failed: failed
        )
        let sourceName = tile.channel.sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let errorText = text?.words(providerName: sourceName.isEmpty ? "Live TV" : tile.channel.sourceName)
        let reconnecting = errorText == nil && tile.liveStatus == .reconnecting
        statusLabel.text = errorText
            ?? (reconnecting ? L10n.string("live_stream_reconnecting", fallback: "Reconnecting…") : nil)
        statusLabel.textColor = errorText != nil ? Metrics.errorColor : .white
        statusLabel.isHidden = statusLabel.text == nil
        host(errorText == nil ? playerView : nil)

        nameLabel.text = displayName
        if let programmeTitle, !programmeTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            programmeLabel.text = programmeTitle
            programmeLabel.isHidden = false
        } else {
            programmeLabel.text = nil
            programmeLabel.isHidden = true
        }
        letterLabel.text = tile.channel.name.first.map { String($0).uppercased() } ?? "?"
        setLogo(tile.channel.logoURL)
        borderView.isHidden = !isSelected
        bringSubviewToFront(borderView)
    }

    /// The pane's own view fills the picture (Android `AndroidView` with `RESIZE_MODE_FIT`; the controller sets the fit).
    private func host(_ playerView: AetherPlayerView?) {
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

    /// Logo, else the name's first letter (Android `:1024-1035`; loading as `IPTVMultiviewView.swift:1570-1595`).
    private func setLogo(_ url: URL?) {
        guard url != currentLogoURL else { return }
        logoTask?.cancel()
        logoTask = nil
        currentLogoURL = url
        logoImageView.image = nil
        letterLabel.isHidden = false
        guard let url else { return }
        logoTask = Task { @MainActor [weak self] in
            let image = await IPTVLogoImageCache.shared.loadImage(for: url, maxPixelSize: 72)
            guard !Task.isCancelled, let self, self.currentLogoURL == url, let image else { return }
            self.logoImageView.image = image
            self.letterLabel.isHidden = true
        }
    }
}

// MARK: - Controls

/// Android `MultiviewTopBarButton` (`:1146-1165`): a card with one label; white fill and black text when focused.
final class LiveTVGlassMultiviewTextButton: UIButton {
    private typealias Metrics = LiveTVGlassMultiviewMetrics
    private let label = UILabel()

    init(title: String) {
        super.init(frame: .zero)
        backgroundColor = Metrics.cardColor
        layer.cornerRadius = Metrics.layoutIconCornerRadius
        layer.cornerCurve = .continuous
        label.text = title
        label.font = .systemFont(ofSize: 28, weight: .semibold) // labelLarge 14 sp
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24), // spacing.md 12 dp
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 16), // spacing.sm 8 dp
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = isFocused
        coordinator.addCoordinatedAnimations({
            self.backgroundColor = focused ? Metrics.focusedFill : Metrics.cardColor
            self.label.textColor = focused ? .black : .white
            self.transform = focused ? CGAffineTransform(scaleX: Metrics.focusedScale, y: Metrics.focusedScale) : .identity
        }, completion: nil)
    }
}

/// Android `MultiviewLayoutIcon` (`:1083-1141`): the layout's own `tileRects` (largeIndex 0) drawn small; fill alpha by area.
final class LiveTVGlassMultiviewLayoutIcon: UIButton {
    private typealias Metrics = LiveTVGlassMultiviewMetrics
    private let rects: [LiveTVGlassMultiviewTileRect]
    private var miniTiles: [UIView] = []

    /// The current layout: a border that focus does not hide (`:1112-1117`).
    var isCurrent = false {
        didSet { applyAppearance() }
    }

    init(tileCount: Int, kind: LiveTVGlassMultiviewLayoutKind) {
        rects = LiveTVGlassMultiviewLayout.tileRects(tileCount: tileCount, kind: kind, largeIndex: 0)
        super.init(frame: .zero)
        layer.cornerRadius = Metrics.layoutIconCornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = 4 // 2 dp
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Metrics.layoutIconSize),
            heightAnchor.constraint(equalToConstant: Metrics.layoutIconSize)
        ])
        for _ in rects {
            let mini = UIView()
            mini.isUserInteractionEnabled = false
            mini.layer.cornerRadius = Metrics.layoutIconTileCornerRadius
            mini.layer.cornerCurve = .continuous
            mini.layer.borderWidth = 4 // 2 dp
            addSubview(mini)
            miniTiles.append(mini)
        }
        isAccessibilityElement = true
        accessibilityLabel = Self.name(of: kind)
        applyAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func name(of kind: LiveTVGlassMultiviewLayoutKind) -> String {
        switch kind {
        case .equal: return L10n.string("multiview_layout_equal", fallback: "Equal size tiles")
        case .oneLarge: return L10n.string("multiview_layout_one_large", fallback: "One large tile, the rest small")
        case .centreLarge:
            return L10n.string("multiview_layout_centre_large", fallback: "One large tile in the centre, the rest around it")
        case .grid: return L10n.string("multiview_layout_grid", fallback: "Even grid")
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = bounds.insetBy(dx: Metrics.layoutIconInset, dy: Metrics.layoutIconInset)
        for (rect, mini) in zip(rects, miniTiles) {
            mini.frame = CGRect(
                x: area.minX + area.width * CGFloat(rect.left),
                y: area.minY + area.height * CGFloat(rect.top),
                width: area.width * CGFloat(rect.width),
                height: area.height * CGFloat(rect.height)
            ).insetBy(dx: 2, dy: 2) // 1 dp
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations({ self.applyAppearance() }, completion: nil)
    }

    private func applyAppearance() {
        let focused = isFocused
        backgroundColor = focused ? Metrics.focusedFill : Metrics.cardColor
        layer.borderColor = (isCurrent ? Metrics.selectedLayoutColor : UIColor.clear).cgColor
        transform = focused ? CGAffineTransform(scaleX: Metrics.focusedScale, y: Metrics.focusedScale) : .identity
        // White on a focused fill becomes black; else the secondary text colour.
        let tint = focused ? UIColor.black : UIColor.white.withAlphaComponent(0.70)
        for (rect, mini) in zip(rects, miniTiles) {
            let alpha = min(0.15 + CGFloat(rect.width * rect.height) * 0.85, 1)
            mini.layer.borderColor = tint.cgColor
            mini.backgroundColor = tint.withAlphaComponent(alpha)
        }
    }
}

/// A non-focusable view with padding around one label (the "Multiview holds up to 6 channels" line, `:1169-1180`).
final class LiveTVGlassMultiviewPaddedView: UIView {
    init(content: UIView, horizontal: CGFloat, vertical: CGFloat) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontal),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontal),
            content.topAnchor.constraint(equalTo: topAnchor, constant: vertical),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vertical)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
