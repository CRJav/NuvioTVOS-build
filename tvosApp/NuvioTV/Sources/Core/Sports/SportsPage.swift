import Foundation
import SportsCore

/// A page of the Sports tab as the viewer sees it. Fights are sports too.
enum SportsPage: Hashable, Sendable {
    case start
    case myTeams
    case sport(posterKey: String)
}

enum SportsHeaderButton: Hashable, Sendable, CaseIterable {
    case myTeams, liveTV, settings, refresh
}

/// What can have the highlight on a page.
enum SportsFocusKey: Hashable, Sendable {
    case header(SportsHeaderButton)
    /// A poster of the start page, by its key.
    case poster(String)
    /// Any row or card of a page.
    case item(String)
}

extension SportsPage {
    /// Where the highlight goes on the start page when the viewer comes back from this page.
    var returnKey: SportsFocusKey? {
        switch self {
        case .start: return nil
        case .myTeams: return .header(.myTeams)
        case .sport(let posterKey): return .poster(posterKey)
        }
    }

    /// What is read for the page when it opens.
    var dataPage: SportsDataPage {
        switch self {
        case .start: return .start
        case .myTeams: return .myTeams
        case .sport(let posterKey):
            switch SportsPoster.poster(forKey: posterKey)?.page {
            case .teamLeague, .racing: return .league(posterKey: posterKey, filter: .all)
            case .soccer: return .soccer(filter: .all)
            case .fight: return .fight(posterKey: posterKey)
            case nil: return .start
            }
        }
    }
}
