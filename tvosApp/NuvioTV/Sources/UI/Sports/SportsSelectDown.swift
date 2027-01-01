import SwiftUI
import UIKit

/// Tells when OK goes down, before any button acts on it. Zero-size; it puts its recogniser on the window it is in.
struct SportsSelectDownInstaller: UIViewRepresentable {
    let onDown: () -> Void

    func makeUIView(context: Context) -> HostView {
        let view = HostView(frame: .zero)
        view.onDown = onDown
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        uiView.onDown = onDown
    }

    static func dismantleUIView(_ uiView: HostView, coordinator: ()) {
        uiView.uninstall()
    }

    final class HostView: UIView {
        var onDown: () -> Void = {}
        private let recognizer = SportsSelectDownRecognizer(target: nil, action: nil)
        private weak var installedWindow: UIWindow?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            recognizer.onDown = { [weak self] in self?.onDown() }
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard installedWindow !== window else { return }
            uninstall()
            window?.addGestureRecognizer(recognizer)
            installedWindow = window
        }

        func uninstall() {
            installedWindow?.removeGestureRecognizer(recognizer)
            installedWindow = nil
        }
    }
}

/// Fails at once, as `LiveTVGlassEntryKeyRecognizer`: it takes, delays and cancels nothing.
private final class SportsSelectDownRecognizer: UIGestureRecognizer {
    var onDown: () -> Void = {}

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        allowedTouchTypes = []
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        onDown()
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
