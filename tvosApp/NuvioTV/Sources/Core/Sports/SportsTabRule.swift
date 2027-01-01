import Foundation

/// When the Sports tab is there. Providers play no part: the schedule is of use without one.
enum SportsTabRule {
    /// Whether the tab has its title in the Streaming Home top bar. False: only its symbol, as the bar gets too wide with both
    /// Live TV and Sports in it. To be decided on the TV.
    static let showsTitleInStreamingBar = false

    /// `showsLiveTV`: the profile shows Live TV. `glassLiveTV`: its "Nuvio Home Live TV" switch.
    static func isShown(showsLiveTV: Bool, glassLiveTV: Bool) -> Bool {
        showsLiveTV && glassLiveTV
    }
}
