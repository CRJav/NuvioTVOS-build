import SwiftUI
import UIKit

// The glass live player's channel zap (2.3 T6; P/ = app/src/main/java/com/nuvio/tv/ui/screens/player/ at f017f4c63):
// Up/Down while the overlay is hidden or the error screen shows (Android `P/PlayerScreen.kt:1613-1660`, `:2233-2242`),
// the name banner (`P/LiveTvPlayerOverlay.kt:725-749`) and the mini guide (`P/LiveTvPlayerExtras.kt:75-260`).
// Only the glass player (switch on) reaches any of it.

// MARK: - Rules

/// Pure zap rules (Android `livetv-core/.../LiveTvTimeshift.kt:51-55` clampChannelIndex; the target walk of
/// `P/PlayerViewModelLiveOverlay.kt:589-634` switchLiveChannel). No wrap anywhere.
enum LiveTVGlassZapRules {
    /// Clamps at either end, never wraps. `current` unchanged when `size` is 0 or `current` is out of range.
    static func clampChannelIndex(_ current: Int, size: Int, delta: Int) -> Int {
        if size <= 0 { return current }
        if current < 0 || current >= size { return current }
        return min(max(current + delta, 0), size - 1)
    }

    /// The index a press plays: one step from `current`, then on past locked channels the same way. Nil = nothing
    /// to do (no list, no index, at an end, or nothing unlocked onwards: Android puts the index back and stays).
    static func zapTarget(current: Int?, size: Int, delta: Int, isLocked: (Int) -> Bool) -> Int? {
        guard size > 0, let current, current >= 0 else { return nil }
        let next = clampChannelIndex(current, size: size, delta: delta)
        if next == current { return nil }
        var index = next
        while isLocked(index) {
            let further = clampChannelIndex(index, size: size, delta: delta)
            if further == index { return nil }
            index = further
        }
        return index
    }
}

// MARK: - Up/Down press recogniser (C0015)

/// Held key cadence: first repeat after 0.4 s, then every 0.05 s. Android's own key repeat (AOSP Android 11+
/// ViewConfiguration DEFAULT_LONG_PRESS_TIMEOUT 400 ms, KEY_REPEAT_DELAY 50 ms, synthesised by InputDispatcher;
/// research R2.3-013), each repeat going through the same key handler. Device-unverified.
enum LiveTVGlassZapCadence {
    static let firstRepeat: TimeInterval = 0.4
    static let repeatInterval: TimeInterval = 0.05
}

/// Recognises an Up or Down press (continuous, C0015): began at key-down, changed, ended or cancelled with it. Its
/// delegate (the installer's host) lets it receive the press only while the zap gate holds.
final class LiveTVGlassZapPressRecognizer: UIGestureRecognizer {
    /// -1 for Up, +1 for Down.
    var onBegan: ((Int) -> Void)?
    var onFinished: (() -> Void)?
    /// Set when the delegate let this recogniser receive a press; cleared at reset (as 2.2.1 T34).
    var consumeLatched = false
    private weak var press: UIPress?

    static func delta(of press: UIPress) -> Int? {
        switch press.type {
        case .upArrow: return -1
        case .downArrow: return 1
        default: break
        }
        switch press.key?.keyCode {
        case .keyboardUpArrow?: return -1
        case .keyboardDownArrow?: return 1
        default: return nil
        }
    }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedPressTypes = [
            NSNumber(value: UIPress.PressType.upArrow.rawValue),
            NSNumber(value: UIPress.PressType.downArrow.rawValue)
        ]
        allowedTouchTypes = []
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesBegan(presses, with: event)
        guard press == nil, let arrow = presses.first(where: { Self.delta(of: $0) != nil }),
              let delta = Self.delta(of: arrow) else { return }
        press = arrow
        state = .began
        onBegan?(delta)
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesChanged(presses, with: event)
        guard let press, presses.contains(press) else { return }
        state = .changed
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesEnded(presses, with: event)
        guard let press, presses.contains(press) else {
            if press == nil, state == .possible { state = .failed } // as 2.2.1 T34: no press taken, do not keep others waiting
            return
        }
        state = .ended
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesCancelled(presses, with: event)
        guard let press, presses.contains(press) else {
            if press == nil, state == .possible { state = .failed } // as 2.2.1 T34
            return
        }
        state = .cancelled
    }

    override func reset() {
        super.reset()
        if press != nil { onFinished?() }
        press = nil
        consumeLatched = false
    }
}

/// Zero-size host that installs `LiveTVGlassZapPressRecognizer` on its window: `onStep(delta, false)` at key-down and
/// `onStep(delta, true)` on every held repeat (`LiveTVGlassZapCadence`), each while `gate` holds. Stands down under the reminder prompt, as
/// `RemoteSeekPressCatcher` does.
struct LiveTVGlassZapKeyInstaller: UIViewRepresentable {
    let gate: () -> Bool
    let onStep: (Int, Bool) -> Void // (delta, isRepeat)

    func makeUIView(context: Context) -> HostView {
        let view = HostView(frame: .zero)
        apply(to: view, promptUp: context.environment.liveTVGlassReminderPromptUp)
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        apply(to: uiView, promptUp: context.environment.liveTVGlassReminderPromptUp)
    }

    static func dismantleUIView(_ uiView: HostView, coordinator: ()) {
        uiView.uninstall()
    }

    private func apply(to view: HostView, promptUp: Bool) {
        let gate = self.gate
        view.gate = { !promptUp && gate() }
        view.onStep = onStep
    }

    final class HostView: UIView, UIGestureRecognizerDelegate {
        var gate: () -> Bool = { false }
        var onStep: (Int, Bool) -> Void = { _, _ in }
        private let recognizer = LiveTVGlassZapPressRecognizer(target: nil, action: nil)
        private weak var installedWindow: UIWindow?
        private var repeatTimer: Timer?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            recognizer.delegate = self
            recognizer.onBegan = { [weak self] delta in
                self?.begin(delta)
            }
            recognizer.onFinished = { [weak self] in
                self?.stopRepeating()
            }
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard installedWindow !== window else { return }
            uninstall()
            if let window {
                window.addGestureRecognizer(recognizer)
                installedWindow = window
            }
        }

        func uninstall() {
            stopRepeating()
            installedWindow?.removeGestureRecognizer(recognizer)
            installedWindow = nil
        }

        /// Acts at key-down (Android acts on ACTION_DOWN), then repeats while held; each repeat re-reads the gate.
        private func begin(_ delta: Int) {
            stopRepeating()
            onStep(delta, false)
            repeatTimer = Timer.scheduledTimer(withTimeInterval: LiveTVGlassZapCadence.firstRepeat, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.step(delta)
                self.repeatTimer = Timer.scheduledTimer(
                    withTimeInterval: LiveTVGlassZapCadence.repeatInterval,
                    repeats: true
                ) { [weak self] _ in
                    self?.step(delta)
                }
            }
        }

        private func step(_ delta: Int) {
            guard gate() else { return }
            onStep(delta, true)
        }

        private func stopRepeating() {
            repeatTimer?.invalidate()
            repeatTimer = nil
        }

        // MARK: UIGestureRecognizerDelegate

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
            let receives = gate()
            if receives { recognizer.consumeLatched = true }
            return receives
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        /// While a taken press is down, the other recognisers (the window's Up/Down taps) wait on this one, which
        /// never fails then, so they never act on it. The held-Select recogniser is exempt (C0015).
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard gestureRecognizer === recognizer, otherGestureRecognizer !== recognizer else { return false }
            if otherGestureRecognizer is LiveTVGlassHeldSelectRecognizer { return false }
            return recognizer.consumeLatched
        }
    }
}

// MARK: - Name banner

/// Android `LiveChannelSwitchBanner` (`P/LiveTvPlayerOverlay.kt:725-749`) placed as `P/PlayerScreen.kt:2383-2397`:
/// top-leading, padding xl start and top, fade 150 ms; BackgroundElevated fill, radius sm, padding lg/sm,
/// titleMedium TextPrimary, one line. Points = Android dp x 2.
struct LiveTVGlassChannelBanner: View {
    let name: String?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let name, !name.allSatisfy(\.isWhitespace) {
                Text(name)
                    .font(ZapMetrics.titleMedium)
                    .foregroundStyle(ZapMetrics.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, LiveTVGlassTokens.spacingLG)
                    .padding(.vertical, LiveTVGlassTokens.spacingSM)
                    .background(
                        RoundedRectangle(cornerRadius: ZapMetrics.radiusSM)
                            .fill(ZapMetrics.backgroundElevated)
                    )
                    .padding(.leading, LiveTVGlassTokens.spacingXL)
                    .padding(.top, LiveTVGlassTokens.spacingXL)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeInOut(duration: 0.15), value: name)
        .allowsHitTesting(false)
    }
}

// MARK: - Mini guide

/// Android `LiveMiniGuidePanel` (`P/LiveTvPlayerExtras.kt:75-260`): the lower 0.45 of the screen, a clear-to-black
/// gradient, the hint, one row per channel of the list the channel was started from (name with the country prefix
/// per the setting, the programme on now or "No programme information", a 3 dp progress bar). Focus starts on the
/// playing row. Select on a row switches channel (`switchLiveTVGlassChannel(toIndex:)`); Back, Left and a held
/// Select close it. Programmes come from the bridge's guide (Android reads the stored guide per provider).
struct LiveTVGlassMiniGuidePanel: View {
    @ObservedObject var viewModel: PlayerViewModel

    @FocusState private var focusedIndex: Int?
    @State private var showCountryPrefix = true
    @State private var now = Date()

    private var rows: [IPTVBaseChannel] { viewModel.liveTVGlass?.channelList ?? [] }
    private var playingIndex: Int? { viewModel.liveTVGlassChannelIndex }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                panel(width: proxy.size.width)
                    .frame(width: proxy.size.width, height: proxy.size.height * 0.45, alignment: .bottomLeading)
            }
        }
        .ignoresSafeArea()
        .transition(.opacity)
        .onExitCommand { viewModel.closeLiveTVGlassMiniGuide() }
        .onMoveCommand { direction in
            // Android isLiveMiniGuideKey: Left closes it too.
            if direction == .left { viewModel.closeLiveTVGlassMiniGuide() }
        }
        .onAppear {
            now = Date()
            let profileID = ProfileSettings.activeProfileID
            showCountryPrefix = profileID.flatMap { LiveTVGlassDisplayOptions(profileID: $0) }?.load().showCountryPrefix ?? true
        }
    }

    /// Android Row weights 0.4 / 0.6 over the row's content width (panel padding, row padding, the md gap off).
    private func panel(width: CGFloat) -> some View {
        let contentWidth = max(
            width - 2 * LiveTVGlassTokens.spacingXL - 2 * ZapMetrics.rowPaddingH - LiveTVGlassTokens.spacingMD,
            0
        )
        return VStack(alignment: .leading, spacing: LiveTVGlassTokens.spacingXS) {
            Text(L10n.string(
                "live_mini_guide_hint",
                fallback: "Up and Down to choose \u{00B7} Select to watch \u{00B7} Back to close"
            ))
            .font(ZapMetrics.labelMedium)
            .foregroundStyle(ZapMetrics.textHint)
            ScrollViewReader { reader in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: LiveTVGlassTokens.spacingXS) {
                        // Keyed by position, as Android: a channel listed twice keeps two rows.
                        ForEach(Array(rows.indices), id: \.self) { index in
                            row(index, contentWidth: contentWidth)
                                .id(index)
                        }
                    }
                    .padding(.vertical, LiveTVGlassTokens.spacingXS)
                }
                .focusSection()
                .task {
                    // Android `:117-132`: after 32 ms, the playing row; once more after 120 ms if it did not hold.
                    guard !rows.isEmpty else { return }
                    let start = min(max(playingIndex ?? 0, 0), rows.count - 1)
                    try? await Task.sleep(nanoseconds: 32_000_000)
                    guard !Task.isCancelled else { return }
                    reader.scrollTo(max(start - 1, 0), anchor: .top)
                    focusedIndex = start
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard !Task.isCancelled, focusedIndex == nil else { return }
                    reader.scrollTo(max(start - 1, 0), anchor: .top)
                    focusedIndex = start
                }
            }
        }
        .padding(.horizontal, LiveTVGlassTokens.spacingXL)
        .padding(.vertical, LiveTVGlassTokens.spacingMD)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background(
            LinearGradient(
                colors: [.clear, Color.black.opacity(0.88), Color.black.opacity(0.94)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    /// Android `LiveMiniGuideRowCard` (`:202-275`): playing row SurfaceVariant 0.85, others BackgroundCard 0.6,
    /// radius md, padding 14/8 dp; name titleSmall weight 0.4; programme bodySmall and the 3 dp bar weight 0.6.
    private func row(_ index: Int, contentWidth: CGFloat) -> some View {
        let channel = rows[index]
        let focused = focusedIndex == index
        let isPlaying = index == playingIndex
        let programme = IPTVChannelGuideLookup.currentProgramme(
            in: IPTVLivePlaybackBridge.shared.programmes(for: channel),
            at: now
        )
        return Button {
            // C0009: the release of the held Select that opened the guide is not a row press.
            guard !viewModel.liveTVGlassSelectHoldDown else { return }
            viewModel.selectLiveTVGlassMiniGuideRow(index)
        } label: {
            HStack(alignment: .center, spacing: LiveTVGlassTokens.spacingMD) {
                Text(LiveTVGlassChannelName.display(name: channel.name, showCountryPrefix: showCountryPrefix))
                    .font(LiveTVGlassTokens.titleSmall)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: contentWidth * 0.4, alignment: .leading)
                VStack(alignment: .leading, spacing: ZapMetrics.programmeSpacing) {
                    Text(programme?.title ?? L10n.string("live_overlay_no_programme", fallback: "No programme information"))
                        .font(LiveTVGlassTokens.bodySmall)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let programme {
                        progressBar(programme)
                    }
                }
                .frame(width: contentWidth * 0.6, alignment: .leading)
            }
            .foregroundStyle(focused ? LiveTVGlassTokens.focusedContent : ZapMetrics.textPrimary)
            .padding(.horizontal, ZapMetrics.rowPaddingH)
            .padding(.vertical, ZapMetrics.rowPaddingV)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: LiveTVGlassTokens.cellCornerRadius)
                    .fill(focused
                          ? LiveTVGlassTokens.focusedFill
                          : (isPlaying ? ZapMetrics.surfaceVariant.opacity(0.85) : ZapMetrics.backgroundCard.opacity(0.6)))
            )
        }
        .buttonStyle(ZapPlainButtonStyle())
        .focused($focusedIndex, equals: index)
    }

    /// Android `programmeProgressFraction` bar: 3 dp, radius 2 dp, white 0.2 track, Secondary fill.
    private func progressBar(_ programme: IPTVProgramme) -> some View {
        let total = programme.end.timeIntervalSince(programme.start)
        let fraction = total > 0 ? min(max(now.timeIntervalSince(programme.start) / total, 0), 1) : 0
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.2))
                Rectangle()
                    .fill(ZapMetrics.secondary)
                    .frame(width: proxy.size.width * fraction)
            }
        }
        .frame(height: ZapMetrics.progressHeight)
        .clipShape(RoundedRectangle(cornerRadius: ZapMetrics.progressRadius))
    }
}

/// Focus drawn by the label itself (as the overlay's buttons).
private struct ZapPlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// Android theme values not in `LiveTVGlassTokens` (WHITE theme, Android's default). Points = dp x 2.
private enum ZapMetrics {
    static let radiusSM: CGFloat = 16            // Android ShapeTokens.kt sm 8dp
    static let rowPaddingH: CGFloat = 28         // Android LiveTvPlayerExtras.kt row 14dp
    static let rowPaddingV: CGFloat = 16         // Android LiveTvPlayerExtras.kt row 8dp
    static let programmeSpacing: CGFloat = 8     // Android LiveTvPlayerExtras.kt 4dp
    static let progressHeight: CGFloat = 6       // Android LiveTvPlayerExtras.kt 3dp
    static let progressRadius: CGFloat = 4       // Android LiveTvPlayerExtras.kt 2dp
    static let titleMedium = Font.system(size: 32, weight: .medium)   // Android Type.kt titleMedium 16sp
    static let labelMedium = Font.system(size: 24, weight: .medium)   // Android Type.kt labelMedium 12sp
    static let textPrimary = Color.white                                // Android Color.kt:131 white
    static let textHint = Color(red: 0xFA / 255.0, green: 0xCC / 255.0, blue: 0x15 / 255.0) // PrimitiveTokens.kt:44 hintYellow
    static let secondary = Color(red: 0xF5 / 255.0, green: 0xF5 / 255.0, blue: 0xF5 / 255.0)  // ThemeColors.kt:85 neutral100
    static let backgroundElevated = Color(red: 0x1A / 255.0, green: 0x1A / 255.0, blue: 0x1A / 255.0) // neutral900
    static let backgroundCard = Color(red: 0x22 / 255.0, green: 0x22 / 255.0, blue: 0x22 / 255.0) // ThemeColors.kt:91 neutral850
    static let surfaceVariant = Color(red: 0x2D / 255.0, green: 0x2D / 255.0, blue: 0x2D / 255.0) // ThemeColors.kt:20 neutral800
}
