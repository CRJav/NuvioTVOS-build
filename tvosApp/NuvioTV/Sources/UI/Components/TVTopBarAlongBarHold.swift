import Combine
import UIKit

/// A tab reached by moving along the Streaming Home top bar keeps the highlight in the bar (2.4 T51, root
/// 2026-12-22): while held, Home's first-card claim and Live TV's entry claims stand down; Down or Select moves
/// focus out of the bar natively, which releases the hold (`released`). Set only from `streamingTabs`' selection
/// with Streaming Home on, so with the switch off `isHeld` is always false and `released` never fires. Main thread only.
/// 2.4 T56 (device check 4 fault 1): where nothing below the bar is focusable (Live TV with no folder) a press moves
/// nothing natively, so window recognisers for Down, Select and a swipe down send `entryPressed`.
/// 2.4 T67 (review 12, 2 and 4): they receive a press only while `entryByPress` (Streaming Home on, the glass Live TV
/// tab shown) and a tab item has focus (was: while held, which one entry clears, so a Menu press back to the bar left
/// Down and Select dead). Down and Select act at key-down, so a held press enters too. Switch off: never set.
/// 2.4.1 T21 (build 111, fault 1): when it holds is `TVTopBarHoldRule`, now also for a moment with nothing focused; a claim
/// asks `holdsBack`, which logs it.
@MainActor
enum TVTopBarAlongBarHold {
    private static var rule = TVTopBarHoldRule()
    private static var observer: NSObjectProtocol?
    static let released = PassthroughSubject<Void, Never>()
    /// Down, Select or a swipe down on the Live TV tab (2.4 T56, T67); the screen claims its entry focus if it has none.
    static let entryPressed = PassthroughSubject<Void, Never>()
    private static var entryTarget: EntryPressTarget?
    /// 2.4 T67: Streaming Home on and the glass Live TV tab shown.
    private static var entryByPress = false
    private static weak var entryRecognizer: EntryPressRecognizer?

    /// 2.4 T67: from the tab view, at its first render and on each change. Does nothing more when `on` is false.
    static func setEntryByPress(_ on: Bool) {
        entryByPress = on
        guard on else { return }
        installObserverIfNeeded()
        installRecognizersIfNeeded()
    }

    /// 2.4 T67: the Down or Select that began on the Live TV tab is still down.
    static var entryPressIsDown: Bool { entryRecognizer?.isHoldingPress ?? false }

    /// 2.4 T67: focus is in the bar now (tab items and the profile icon).
    static var isFocusInBar: Bool { isInTabBar(focusedItem()) }

    /// 2.4 T78 (device check 5 new fault 1): when focus last came into the bar from outside it; only read by a log line.
    private static var enteredBarAt: TimeInterval?
    static var secondsSinceFocusEnteredBar: TimeInterval? {
        enteredBarAt.map { ProcessInfo.processInfo.systemUptime - $0 }
    }

    /// 2.4 T67: read at key-down (`shouldReceive`) and again when a recogniser acts. The profile icon keeps its Select.
    fileprivate static var acceptsEntryPress: Bool {
        guard entryByPress else { return false }
        let item = focusedItem()
        return isInTabBar(item) && !(item is TVTopBarNonTabItem)
    }

    /// The bar's selection changed: held when focus is in the bar (a move along it).
    static func noteSelection() {
        installObserverIfNeeded()
        installRecognizersIfNeeded()
        rule.noteTabChange(focus: currentFocus())
        // 2.4 review 11 C11-7: in Export Diagnostics, why a tab kept or took the highlight.
        PlaybackDiagnosticLogStore.shared.append(source: "TopBarHold", message: "selection held=\(rule.held)")
    }

    /// 2.4.1 T21: also for at most 0.8 s with nothing focused (was: only with focus in the bar).
    static var isHeld: Bool {
        guard rule.held else { return false }
        return rule.isHeld(focus: currentFocus(), now: ProcessInfo.processInfo.systemUptime)
    }

    /// 2.4.1 T21: asked by a screen that is about to claim focus: true means stand down. One line in Export Diagnostics for
    /// each claim made or held back, with where the focus was. `once`: for a claim read on every render.
    static func holdsBack(_ claim: String, once: Bool = false) -> Bool {
        guard rule.tabChanged else { return false }
        let focus = currentFocus()
        let now = ProcessInfo.processInfo.systemUptime
        let heldBack = rule.isHeld(focus: focus, now: now)
        if heldBack { rule.noteHeldBack(claim) }
        if let line = rule.claimLine(claim, heldBack: heldBack, focus: focus, now: now, once: once) {
            PlaybackDiagnosticLogStore.shared.append(source: "TopBarHold", message: line)
        }
        return heldBack
    }

    /// 2.4.1 T24: Live TV's one more try after its last was held back; true once per tab change.
    static func takeLateRetry() -> Bool { rule.takeLateRetry() }

    /// 2.4.1 T24: asked by a page that was just left: its claim was held back and the highlight stayed in the bar. Always
    /// false with Streaming Home off.
    static func takeEndedVisitHeldBack(_ claim: String) -> Bool { rule.takeEndedVisitHeldBack(claim) }

    /// 2.4.1 T21: Streaming Home is off: nothing is held and no claim is logged.
    static func forget() {
        rule = TVTopBarHoldRule()
    }

    private static func currentFocus() -> TVTopBarHoldRule.Focus {
        guard let item = focusedItem() else { return .none }
        return isInTabBar(item) ? .bar : .elsewhere
    }

    /// queue nil: runs synchronously on the posting main thread, so the release lands before the next render.
    private static func installObserverIfNeeded() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIFocusSystem.didUpdateNotification, object: nil, queue: nil
        ) { note in
            let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            let next = context?.nextFocusedItem
            let previous = context?.previouslyFocusedItem
            MainActor.assumeIsolated {
                if isInTabBar(next), !isInTabBar(previous) { enteredBarAt = ProcessInfo.processInfo.systemUptime }
                // 2.4 T67: Live TV shown at launch, before the window was key.
                if entryByPress, entryTarget == nil { installRecognizersIfNeeded() }
                guard rule.held, next != nil, !isInTabBar(next) else { return }
                rule.release()
                PlaybackDiagnosticLogStore.shared.append(source: "TopBarHold", message: "released")
                released.send(())
            }
        }
    }

    /// 2.4 T56: once, on the key window; they never cancel or delay touches and recognise beside everything else.
    private static func installRecognizersIfNeeded() {
        guard entryTarget == nil, let window = keyWindow() else { return }
        let target = EntryPressTarget()
        entryTarget = target
        // 2.4 T67 (review 12, 4): one continuous recogniser (was two taps, which act at release and fail on a hold).
        let press = EntryPressRecognizer(target: nil, action: nil)
        entryRecognizer = press
        let swipe = UISwipeGestureRecognizer(target: target, action: #selector(EntryPressTarget.swipedDown))
        swipe.direction = .down
        swipe.allowedPressTypes = []
        swipe.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        for recognizer in [press, swipe] as [UIGestureRecognizer] {
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = target
            window.addGestureRecognizer(recognizer)
        }
    }

    /// A native move may already have left the bar by the time the swipe fires: re-checked here.
    fileprivate static func noteEntryPress(_ kind: String) {
        guard acceptsEntryPress else { return }
        PlaybackDiagnosticLogStore.shared.append(source: "TopBarHold", message: "entry=\(kind)")
        entryPressed.send(())
    }

    /// Walks the focus environment chain: covers SwiftUI's non-view items and the bar's leading/trailing
    /// accessory views (the profile placeholder, NativeTopBarClock.swift).
    private static func isInTabBar(_ item: UIFocusItem?) -> Bool {
        var environment: UIFocusEnvironment? = item
        while let current = environment {
            if current is UITabBar { return true }
            environment = current.parentFocusEnvironment
        }
        return false
    }

    /// The key window's focused item (as LiveTVGlassScreen.swift keyWindowFocusedItem).
    private static func focusedItem() -> UIFocusItem? {
        guard let window = keyWindow() else { return nil }
        return UIFocusSystem.focusSystem(for: window)?.focusedItem
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }
}

/// A focusable item inside the bar that is not a tab (the profile icon): its presses are its own (2.4 T67).
protocol TVTopBarNonTabItem: AnyObject {}

/// Down or Select from the bar (2.4 T67), after `LiveTVGlassGuideUpPressRecognizer` (C0015): began at key-down, where it
/// acts once, then changed, ended or cancelled with that press. Unlike that one it takes nothing: it cancels and delays
/// no press, so the focus engine and the tab item still get it.
private final class EntryPressRecognizer: UIGestureRecognizer {
    private weak var press: UIPress?

    var isHoldingPress: Bool { press != nil }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        let pressTypes: [UIPress.PressType] = [.downArrow, .select]
        allowedPressTypes = pressTypes.map { NSNumber(value: $0.rawValue) }
        allowedTouchTypes = []
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesBegan(presses, with: event)
        guard press == nil, let first = presses.first(where: { $0.type == .downArrow || $0.type == .select }) else { return }
        press = first
        state = .began
        TVTopBarAlongBarHold.noteEntryPress(first.type == .select ? "select" : "down")
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesChanged(presses, with: event)
        guard let press, presses.contains(press) else { return }
        state = .changed
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesEnded(presses, with: event)
        finish(presses, as: .ended)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesCancelled(presses, with: event)
        finish(presses, as: .cancelled)
    }

    override func reset() {
        super.reset()
        press = nil
    }

    private func finish(_ presses: Set<UIPress>, as end: UIGestureRecognizer.State) {
        guard let press, presses.contains(press) else {
            if press == nil, state == .possible { state = .failed } // no press taken: do not stay possible (2.2.1 T34)
            return
        }
        state = end
    }
}

/// The recognisers' delegate and the swipe's target (2.4 T56): they receive presses and touches only while
/// `acceptsEntryPress` (2.4 T67; was: while held).
private final class EntryPressTarget: NSObject, UIGestureRecognizerDelegate {
    @objc func swipedDown() { MainActor.assumeIsolated { TVTopBarAlongBarHold.noteEntryPress("swipe") } }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        MainActor.assumeIsolated { TVTopBarAlongBarHold.acceptsEntryPress }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        MainActor.assumeIsolated { TVTopBarAlongBarHold.acceptsEntryPress }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
