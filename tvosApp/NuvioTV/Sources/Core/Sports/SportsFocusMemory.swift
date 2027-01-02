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

/// Watches the highlight for a second after the page moved it to a key, and says when to move it there again: when it is not
/// there and the viewer did nothing. Whatever the viewer does ends the watch. Without a key it only notes where the highlight is.
struct SportsFocusReturn {
    enum Place: Equatable {
        case wanted
        case page(SportsFocusKey)
        case bar
        /// The sidebar, or a player or window that is still closing.
        case outside
        case nothing
    }

    enum ViewerMove: String {
        case key, ok
        /// A move of the highlight with a direction, so also a swipe. Those of tvOS and of the app have none.
        case direction
    }

    enum Step: Equatable {
        case wait, claimAgain, stop
    }

    static let duration: TimeInterval = 1
    /// The last one only follows a claim at the end of the second.
    static let lookTimes: [TimeInterval] = [0.1, 0.25, 0.4, 0.55, 0.7, 0.85, duration, 1.25]
    private static let maxClaimsAgain = 2
    /// A claim has this long to land.
    private static let landingTime: TimeInterval = 0.25

    let wanted: SportsFocusKey?
    private(set) var claimsAgain = 0
    private var hasLanded = false
    /// Nil once it landed: a highlight taken away after that needs no wait.
    private var claimedAt: TimeInterval? = 0
    private var places: [(time: TimeInterval, place: Place)] = []
    private var viewerMove: ViewerMove?
    private var isCovered = false

    init(wanted: SportsFocusKey?) {
        self.wanted = wanted
    }

    /// `time`: since the first claim. `viewerMove`: what the viewer did since then.
    mutating func look(at time: TimeInterval, place: Place, viewerMove: ViewerMove?, isReachable: Bool) -> Step {
        places.append((time, place))
        self.viewerMove = viewerMove
        isCovered = !isReachable
        guard isReachable, viewerMove == nil else { return .stop }
        if place == .wanted {
            hasLanded = true
            claimedAt = nil
            return .wait
        }
        guard wanted != nil, time <= Self.duration, claimsAgain < Self.maxClaimsAgain else { return .wait }
        // Before it landed, the bar or sidebar is where tvOS put a claim it dropped. Afterwards nobody is pulled out of them.
        if hasLanded, place == .bar || place == .outside { return .wait }
        if let claimedAt, time - claimedAt < Self.landingTime { return .wait }
        claimsAgain += 1
        claimedAt = time
        return .claimAgain
    }

    /// For Export Diagnostics: kinds of places only, never the name or id of a game, team, league or channel.
    /// `wasCut`: the page was covered or left, or another claim took over, before the watch was over.
    func line(wasCut: Bool) -> String {
        let looks = places.map { String(format: "%.2f:", $0.time) + Self.name(of: $0.place) }
        let end: String
        if isCovered { end = "covered" } else if viewerMove != nil { end = "viewer" } else if wasCut { end = "cut" } else {
            end = places.last?.place == .wanted ? "stayed" : "elsewhere"
        }
        return "return wanted=\(wanted?.kind ?? "none") looks=\(looks.joined(separator: ",")) again=\(claimsAgain)"
            + " viewer=\(viewerMove?.rawValue ?? "no") end=\(end)"
    }

    private static func name(of place: Place) -> String {
        switch place {
        case .wanted: return "wanted"
        case .page(let key): return key.kind
        case .bar: return "bar"
        case .outside: return "outside"
        case .nothing: return "nothing"
        }
    }
}

private extension SportsFocusKey {
    var kind: String {
        switch self {
        case .header: return "header"
        case .liveCard: return "liveCard"
        case .poster: return "poster"
        case .item: return "item"
        case .allSports: return "allSports"
        case .sport: return "sport"
        case .tab: return "tab"
        case .filter: return "filter"
        case .soccerLeague: return "league"
        case .team: return "team"
        case .fightCategory: return "fightCategory"
        }
    }
}
