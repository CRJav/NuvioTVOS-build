import Combine
import UIKit

/// A tab reached by moving along the Streaming Home top bar keeps the highlight in the bar (2.4 T51, root
/// 2026-12-22): while held, Home's first-card claim and Live TV's entry claims stand down; Down or Select moves
/// focus out of the bar natively, which releases the hold (`released`). Set only from `streamingTabs`' selection
/// with Streaming Home on, so with the switch off `isHeld` is always false and `released` never fires. Main thread only.
@MainActor
enum TVTopBarAlongBarHold {
    private static var held = false
    private static var observer: NSObjectProtocol?
    static let released = PassthroughSubject<Void, Never>()

    /// The bar's selection changed: held when focus is in the bar (a move along it).
    static func noteSelection() {
        installObserverIfNeeded()
        held = isInTabBar(focusedItem())
        // 2.4 review 11 C11-7: in Export Diagnostics, why a tab kept or took the highlight.
        PlaybackDiagnosticLogStore.shared.append(source: "TopBarHold", message: "selection held=\(held)")
    }

    static var isHeld: Bool {
        held && isInTabBar(focusedItem())
    }

    /// queue nil: runs synchronously on the posting main thread, so the release lands before the next render.
    private static func installObserverIfNeeded() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIFocusSystem.didUpdateNotification, object: nil, queue: nil
        ) { note in
            let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            let next = context?.nextFocusedItem
            MainActor.assumeIsolated {
                guard held, next != nil, !isInTabBar(next) else { return }
                held = false
                PlaybackDiagnosticLogStore.shared.append(source: "TopBarHold", message: "released")
                released.send(())
            }
        }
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
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) else { return nil }
        return UIFocusSystem.focusSystem(for: window)?.focusedItem
    }
}
