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

enum SportsPageTab: Hashable, Sendable {
    case fixtures, teams
}

/// What is chosen on the page of a sport. Every visit begins with the default.
struct SportsPageChoice: Hashable, Sendable {
    var tab = SportsPageTab.fixtures
    var filter = SportsFixtureFilter.all
    /// The key of the chosen soccer league; nil means all.
    var soccerLeague: String?
    /// The league pill highlighted last, `SoccerLeagueRow.allLeaguesKey` included.
    var highlightedSoccerLeague: String?
    /// On a fight page; nil means all.
    var fightCategory: FightCategory?
}

/// What can have the highlight on a page.
enum SportsFocusKey: Hashable, Sendable {
    case header(SportsHeaderButton)
    /// The live game above the posters. One key for every game, so that the highlight stays when the game changes.
    case liveCard
    /// A poster of the start page, by its key.
    case poster(String)
    /// Any row or card of a page.
    case item(String)
    /// The pill that goes back to the start page.
    case allSports
    /// The pill of a sport, by its poster's key.
    case sport(String)
    case tab(SportsPageTab)
    case filter(SportsFixtureFilter)
    /// A league pill of the soccer page, by its league key or `SoccerLeagueRow.allLeaguesKey`.
    case soccerLeague(String)
    /// A team of the Teams tab, by its id.
    case team(String)
    /// A category pill of a fight page; nil is the one for all.
    case fightCategory(FightCategory?)
}

/// The rows of pills of a sport's page that the highlight enters on one chosen pill.
enum SportsEntryRow {
    case sports
    /// Only on the soccer page.
    case leagues
}

extension SportsFocusKey {
    /// The row straight above the pill with this key on the page of a sport; nil where none is, and for what is no pill.
    func entryRowAbove(isSoccer: Bool) -> SportsEntryRow? {
        switch self {
        case .tab, .filter: return isSoccer ? .leagues : .sports
        case .soccerLeague, .fightCategory: return .sports
        default: return nil
        }
    }
}

/// The items of a fight page. Their prefixes keep them apart from each other and from the id of any game.
extension SportsFocusKey {
    static func fightCard(_ card: FightCard) -> SportsFocusKey {
        .item("fight-card:\(card.leagueKey):\(Int(card.start.timeIntervalSince1970)):\(card.name)")
    }

    static func fightEvent(_ event: TheSportsDBFeed.Event) -> SportsFocusKey {
        .item("fight-event:\(event.start.map { String(Int($0.timeIntervalSince1970)) } ?? "-"):\(event.title)")
    }

    static func fightReplay(_ replay: SportsFightReplay) -> SportsFocusKey {
        .item("fight-replay:\(replay.id.replay.placeKey)")
    }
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

    /// Racing and fights have no Teams tab.
    var hasTeams: Bool {
        guard case .sport(let posterKey) = self else { return false }
        switch SportsPoster.poster(forKey: posterKey)?.page {
        case .teamLeague, .soccer: return true
        case .racing, .fight, nil: return false
        }
    }

    /// What is read for the page; nil while the Teams tab of soccer has no league. Only the page of a league or of soccer
    /// goes by `choice`.
    func dataPage(for choice: SportsPageChoice) -> SportsDataPage? {
        switch self {
        case .start: return .start
        case .myTeams: return .myTeams
        case .sport(let posterKey):
            let poster = SportsPoster.poster(forKey: posterKey)
            let showsTeams = hasTeams && choice.tab == .teams
            switch poster?.page {
            case .teamLeague where showsTeams: return poster?.leagueKeys.first.map { .teams(leagueKey: $0) }
            case .soccer where showsTeams: return choice.soccerLeague.map { .teams(leagueKey: $0) }
            case .teamLeague, .racing: return .league(posterKey: posterKey, filter: choice.filter)
            case .soccer: return .soccer(filter: choice.filter)
            case .fight: return .fight(posterKey: posterKey)
            case nil: return .start
            }
        }
    }
}

/// What stands in the place of a list.
enum SportsEmptyList: Hashable, Sendable {
    /// The list itself, or nothing: then the status line names what could not be read.
    case nothing
    case loading
    /// Everything was read, and there is none.
    case noneHere

    init(hasContent: Bool, isLoading: Bool, status: SportsReadStatus) {
        if hasContent {
            self = .nothing
        } else if isLoading {
            self = .loading
        } else {
            self = status.isComplete ? .noneHere : .nothing
        }
    }
}
