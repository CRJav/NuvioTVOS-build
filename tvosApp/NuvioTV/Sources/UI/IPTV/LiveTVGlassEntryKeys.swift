import UIKit

/// Counts the key-downs of the remote that move the highlight (2.4 T85, review 13, 7). In the top bar a claim tvOS dropped
/// and a viewer who pressed Menu look the same: focus is in the bar. A key-down is what tells them apart, so
/// `LiveTVGlassScreen.confirmLanding` compares `count` with its value at the claim. Select and Play/Pause are left out
/// (they act on the focused item), and so are touches: a resting finger is not a move. Main thread only.
@MainActor
enum LiveTVGlassEntryKeys {
    static let pressTypes: [UIPress.PressType] = [
        .menu, .upArrow, .downArrow, .leftArrow, .rightArrow, .pageUp, .pageDown,
    ]

    private(set) static var count = 0
    private static weak var recognizer: LiveTVGlassEntryKeyRecognizer?

    /// Once per window; called with each checked claim, so never with Streaming Home off.
    static func install(on window: UIWindow?) {
        guard let window, recognizer?.view !== window else { return }
        if let old = recognizer { old.view?.removeGestureRecognizer(old) }
        let new = LiveTVGlassEntryKeyRecognizer(target: nil, action: nil)
        window.addGestureRecognizer(new)
        recognizer = new
    }

    fileprivate static func noteKeyDown() { count &+= 1 }
}

/// Sees the key-down and fails at once, as `ActivityGestureRecognizer` (AmbientMode.swift) does on the same window: it
/// takes, delays and cancels nothing, so Menu and the focus engine work as without it.
private final class LiveTVGlassEntryKeyRecognizer: UIGestureRecognizer {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedPressTypes = LiveTVGlassEntryKeys.pressTypes.map { NSNumber(value: $0.rawValue) }
        allowedTouchTypes = []
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        LiveTVGlassEntryKeys.noteKeyDown()
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
