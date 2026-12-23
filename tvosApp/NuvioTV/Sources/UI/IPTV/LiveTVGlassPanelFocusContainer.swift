import SwiftUI
import UIKit

/// Hosts a glass panel so Left at its edge stays in it (2.4 T28 F8: Left in the search panel reached the sidebar).
/// The Left layers of `LiveTVGlassGuideFocusBoundary` (C0012, C0015): a Left tap recogniser gated in `shouldReceive`,
/// `presses*` swallows, and a `shouldUpdateFocus` veto on a Left move leaving the host. Left does nothing here.
/// The environment and Back do not cross the hosting controller: re-apply them on `content` (C0012).
/// 2.4 T39 (G2): the same layers for Up behind a second gate, `consumesUp` (default off: other users unchanged).
struct LiveTVGlassPanelLeftContainer<Content: View>: UIViewControllerRepresentable {
    private let content: Content
    private let consumesLeft: () -> Bool
    /// 2.4 T39 (G2): Up stays in the panel while this is true.
    private let consumesUp: () -> Bool

    init(
        consumesLeft: @escaping () -> Bool,
        consumesUp: @escaping () -> Bool = { false },
        @ViewBuilder content: () -> Content
    ) {
        self.content = content()
        self.consumesLeft = consumesLeft
        self.consumesUp = consumesUp
    }

    func makeUIViewController(context: Context) -> LiveTVGlassPanelLeftHostingController<Content> {
        LiveTVGlassPanelLeftHostingController(rootView: content, consumesLeft: consumesLeft, consumesUp: consumesUp)
    }

    func updateUIViewController(_ controller: LiveTVGlassPanelLeftHostingController<Content>, context: Context) {
        controller.update(rootView: content, consumesLeft: consumesLeft, consumesUp: consumesUp)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiViewController: LiveTVGlassPanelLeftHostingController<Content>,
        context: Context
    ) -> CGSize? {
        uiViewController.sizeThatFits(in: CGSize(
            width: proposal.width ?? UIView.layoutFittingExpandedSize.width,
            height: proposal.height ?? UIView.layoutFittingExpandedSize.height
        ))
    }
}

final class LiveTVGlassPanelLeftHostingController<Content: View>: UIHostingController<Content>, UIGestureRecognizerDelegate {
    private var consumesLeft: () -> Bool
    private var consumingLeftPress = false
    private var leftPressRecognizer: UITapGestureRecognizer?
    /// 2.4 T39 (G2): the Up gate and its swallowed press.
    private var consumesUp: () -> Bool
    private var consumingUpPress = false

    init(rootView: Content, consumesLeft: @escaping () -> Bool, consumesUp: @escaping () -> Bool = { false }) {
        self.consumesLeft = consumesLeft
        self.consumesUp = consumesUp
        super.init(rootView: rootView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = false

        // Takes Left before the sidebar can (C0012); recognition does nothing.
        let recognizer = UITapGestureRecognizer(target: nil, action: nil)
        // 2.4 T39 (G2): and Up, per press kind in `shouldReceive`.
        recognizer.allowedPressTypes = [
            NSNumber(value: UIPress.PressType.leftArrow.rawValue),
            NSNumber(value: UIPress.PressType.upArrow.rawValue),
        ]
        recognizer.allowedTouchTypes = []
        recognizer.delaysTouchesBegan = true
        recognizer.delaysTouchesEnded = true
        recognizer.cancelsTouchesInView = true
        recognizer.delegate = self
        leftPressRecognizer = recognizer
        view.addGestureRecognizer(recognizer)
    }

    func update(rootView: Content, consumesLeft: @escaping () -> Bool, consumesUp: @escaping () -> Bool = { false }) {
        self.consumesLeft = consumesLeft
        self.consumesUp = consumesUp
        self.rootView = rootView
    }

    private var shouldConsumeLeft: Bool {
        guard consumesLeft() else { return false }
        return isHostedFocusItem(viewIfLoaded?.window?.windowScene?.focusSystem?.focusedItem)
    }

    /// 2.4 T39 (G2): Up is swallowed only while gated and focus is in the panel.
    private var shouldConsumeUp: Bool {
        guard consumesUp() else { return false }
        return isHostedFocusItem(viewIfLoaded?.window?.windowScene?.focusSystem?.focusedItem)
    }

    // Swipes: a Left move from a hosted item to one outside (the sidebar) is refused.
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        let previousIsHosted = isHostedFocusItem(context.previouslyFocusedItem)
            || context.previouslyFocusedView.map { isHostedView($0) } == true
        let nextIsHosted = isHostedFocusItem(context.nextFocusedItem)
            || context.nextFocusedView.map { isHostedView($0) } == true
        if context.focusHeading.contains(.left), previousIsHosted, !nextIsHosted, consumesLeft() {
            return false
        }
        // 2.4 T39 (G2): an Up move leaving the panel is refused while `consumesUp`.
        if context.focusHeading.contains(.up), previousIsHosted, !nextIsHosted, consumesUp() {
            return false
        }
        return super.shouldUpdateFocus(in: context)
    }

    // Remote and hardware-keyboard Left never reach `super` while gated.
    // 2.4 T39 (G2): Up is swallowed the same way while `consumesUp`; each kind keeps its own flag.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var remaining = presses
        if remaining.contains(where: { isLeftPress($0) }), shouldConsumeLeft {
            consumingLeftPress = true
            remaining = excludingLeft(from: remaining)
        }
        if remaining.contains(where: { isUpPress($0) }), shouldConsumeUp {
            consumingUpPress = true
            remaining = excludingUp(from: remaining)
        }
        if remaining.count == presses.count {
            super.pressesBegan(presses, with: event)
        } else if !remaining.isEmpty {
            super.pressesBegan(remaining, with: event)
        }
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var remaining = presses
        if consumingLeftPress, remaining.contains(where: { isLeftPress($0) }) {
            remaining = excludingLeft(from: remaining)
        }
        if consumingUpPress, remaining.contains(where: { isUpPress($0) }) {
            remaining = excludingUp(from: remaining)
        }
        if remaining.count == presses.count {
            super.pressesChanged(presses, with: event)
        } else if !remaining.isEmpty {
            super.pressesChanged(remaining, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var remaining = presses
        if consumingLeftPress, remaining.contains(where: { isLeftPress($0) }) {
            consumingLeftPress = false
            remaining = excludingLeft(from: remaining)
        }
        if consumingUpPress, remaining.contains(where: { isUpPress($0) }) {
            consumingUpPress = false
            remaining = excludingUp(from: remaining)
        }
        if remaining.count == presses.count {
            super.pressesEnded(presses, with: event)
        } else if !remaining.isEmpty {
            super.pressesEnded(remaining, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var remaining = presses
        if consumingLeftPress, remaining.contains(where: { isLeftPress($0) }) {
            consumingLeftPress = false
            remaining = excludingLeft(from: remaining)
        }
        if consumingUpPress, remaining.contains(where: { isUpPress($0) }) {
            consumingUpPress = false
            remaining = excludingUp(from: remaining)
        }
        if remaining.count == presses.count {
            super.pressesCancelled(presses, with: event)
        } else if !remaining.isEmpty {
            super.pressesCancelled(remaining, with: event)
        }
    }

    private func isHostedView(_ candidate: UIView) -> Bool {
        guard let hostedView = viewIfLoaded else { return false }
        return candidate === hostedView || candidate.isDescendant(of: hostedView)
    }

    private func isHostedFocusItem(_ candidate: UIFocusItem?) -> Bool {
        guard let candidate else { return false }
        var environment: any UIFocusEnvironment = candidate
        while true {
            if environment === self { return true }
            guard let parent = environment.parentFocusEnvironment else { return false }
            environment = parent
        }
    }

    private func excludingLeft(from presses: Set<UIPress>) -> Set<UIPress> {
        Set(presses.filter { !isLeftPress($0) })
    }

    private func isLeftPress(_ press: UIPress) -> Bool {
        press.type == .leftArrow || press.key?.keyCode == .keyboardLeftArrow
    }

    /// 2.4 T39 (G2).
    private func excludingUp(from presses: Set<UIPress>) -> Set<UIPress> {
        Set(presses.filter { !isUpPress($0) })
    }

    /// 2.4 T39 (G2): remote Up or hardware-keyboard Up.
    private func isUpPress(_ press: UIPress) -> Bool {
        press.type == .upArrow || press.key?.keyCode == .keyboardUpArrow
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        guard gestureRecognizer === leftPressRecognizer else { return false }
        // 2.4 T39 (G2): per press kind, each behind its own gate.
        if isLeftPress(press) { return shouldConsumeLeft }
        if isUpPress(press) { return shouldConsumeUp }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === leftPressRecognizer,
              otherGestureRecognizer !== leftPressRecognizer,
              shouldConsumeLeft || shouldConsumeUp else { return false }  // 2.4 T39 (G2): or Up gated
        return true
    }
}
