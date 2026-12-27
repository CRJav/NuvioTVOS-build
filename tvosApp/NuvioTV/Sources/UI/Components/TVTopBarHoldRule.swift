import Foundation

/// When a tab reached along the Streaming Home top bar keeps the highlight (2.4.1 T21); `TVTopBarAlongBarHold` feeds it.
/// tvOS can report no focus at all for a moment during the tab change. The hold used to be off in that moment, so the
/// screen's own claims took the highlight out of the bar. Now it stays on with nothing focused for `noFocusLimit`,
/// once per tab change: counted from the first time it is asked and finds no focus, and not started again when focus
/// comes back in between. After that a claim may rescue a highlight that did not come back.
struct TVTopBarHoldRule {
    /// Where UIKit's focus is.
    enum Focus: String {
        case bar, none, elsewhere
    }

    /// Longer than Live TV's second try (0.35 s), shorter than its third (1.0 s), which is the rescue
    /// (`LiveTVGlassScreen.scheduleFocusReclaim`).
    static let noFocusLimit: TimeInterval = 0.8

    /// After Live TV's last try was held back with nothing focused: by then the limit is over, whenever it started.
    static let lateRetryDelay: TimeInterval = noFocusLimit + 0.05

    private(set) var held = false
    /// A tab change was seen: false for the whole run with Streaming Home off, so nothing is logged then.
    private(set) var tabChanged = false
    private var noFocusSince: TimeInterval?
    private var writtenLines: Set<String> = []
    private var lateRetryTaken = false
    private var claimsHeldBack: Set<String> = []
    /// Claims held back in the visit that the last tab change ended, when the highlight was still in the bar then.
    private var endedVisitClaimsHeldBack: Set<String> = []

    /// The bar's selection changed: held when focus is in the bar (a move along it).
    mutating func noteTabChange(focus: Focus) {
        let endedVisit = focus == .bar ? claimsHeldBack : []
        self = TVTopBarHoldRule()
        endedVisitClaimsHeldBack = endedVisit
        tabChanged = true
        held = focus == .bar
    }

    /// Focus went into the screen.
    mutating func release() {
        held = false
    }

    mutating func isHeld(focus: Focus, now: TimeInterval) -> Bool {
        guard held else { return false }
        switch focus {
        case .bar:
            return true
        case .elsewhere:
            return false
        case .none:
            let since = noFocusSince ?? now
            noFocusSince = since
            return now - since < Self.noFocusLimit
        }
    }

    /// True once per tab change.
    mutating func takeLateRetry() -> Bool {
        guard !lateRetryTaken else { return false }
        lateRetryTaken = true
        return true
    }

    mutating func noteHeldBack(_ claim: String) {
        claimsHeldBack.insert(claim)
    }

    /// For the page just left, once: its claim was held back and the highlight never left the bar.
    mutating func takeEndedVisitHeldBack(_ claim: String) -> Bool {
        endedVisitClaimsHeldBack.remove(claim) != nil
    }

    /// The log line for a claim, nil when there is none to write. `once`: for a claim asked again on every render, one
    /// line per tab change for each outcome and place of the focus.
    mutating func claimLine(_ claim: String, heldBack: Bool, focus: Focus, now: TimeInterval, once: Bool) -> String? {
        guard tabChanged else { return nil }
        let line = "claim=\(claim) \(heldBack ? "heldBack" : "made") focus=\(focus.rawValue)"
        if once, !writtenLines.insert(line).inserted { return nil }
        guard let noFocusSince else { return line }
        return line + String(format: " sinceNoFocus=%.2fs", now - noFocusSince)
    }
}
