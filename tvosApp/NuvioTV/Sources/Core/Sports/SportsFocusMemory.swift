import Foundation

/// Remembers the highlight of the page while something covers it, so that it can be given back afterwards.
///
/// The screen must pass what holds after the same view update: when the highlight is lost because the page was covered, both
/// changes arrive in one update, in either order, and `noteFocus` gets `isReachable: false` in both. A highlight lost in an
/// update BEFORE the cover cannot be told from a viewer who went to the top bar or the sidebar; it counts as that, as pulling
/// the viewer back is the worse mistake. A page is reachable while its tab is selected, it is enabled, the app is in front and
/// neither a player nor a window is over it.
struct SportsFocusMemory {
    private var key: SportsFocusKey?
    private var isClaiming = false
    private(set) var isReachable = false

    /// The highlight moved to `key`, or out of the page (nil).
    mutating func noteFocus(_ key: SportsFocusKey?, isReachable: Bool) {
        if key != nil || (isReachable && !isClaiming) { self.key = key }
    }

    /// The page moves the highlight to `key` itself. Until `endClaim` a lost highlight is tvOS dropping that, not the viewer
    /// leaving: a player that opens meanwhile then still gives it back to `key`.
    mutating func beginClaim(_ key: SportsFocusKey) {
        self.key = key
        isClaiming = true
    }

    /// `focus`: where the highlight is after the claim.
    mutating func endClaim(focus: SportsFocusKey?) {
        guard isClaiming else { return }
        isClaiming = false
        key = focus
    }

    /// Whether the highlight is on `key`, or will be given back to it once the page is reachable again.
    func holds(_ key: SportsFocusKey) -> Bool { self.key == key }

    /// The key to claim when the page is reachable again, if the highlight was in the page when it was covered; else nil.
    mutating func noteReachable(_ isReachable: Bool) -> SportsFocusKey? {
        let isBack = isReachable && !self.isReachable
        self.isReachable = isReachable
        if !isReachable { isClaiming = false }
        return isBack ? key : nil
    }

    /// The tab was left: whoever comes back does so along the bar or from the sidebar, where the highlight then stays.
    mutating func forget() {
        key = nil
        isClaiming = false
    }
}
