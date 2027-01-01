import Foundation
import SportsCore

/// What the line under the header says about the content of the page.
enum SportsStatusLine: Equatable, Sendable {
    enum Failure: Sendable {
        case schedule, teams
    }

    static let maxNames = 3

    case none
    case updating
    case updated(Date)
    /// `more` counts the failures beside `names`, those without a name included; with no names it is all of them.
    case partial(names: [String], more: Int, scoresAt: Date?)
    case failed(Failure)

    init(status: SportsReadStatus, isLoading: Bool, isTeamList: Bool) {
        if isLoading {
            self = .updating
        } else if status.hasNothing {
            self = .failed(isTeamList ? .teams : .schedule)
        } else if status.isPartial {
            var names: [String] = []
            var unnamed = 0
            for source in status.failedSources {
                if let name = Self.name(of: source) {
                    if !names.contains(name) { names.append(name) }
                } else {
                    unnamed += 1
                }
            }
            let shown = Array(names.prefix(Self.maxNames))
            self = .partial(names: shown, more: names.count - shown.count + unnamed, scoresAt: status.scoresReadAt)
        } else if let readAt = status.scoresReadAt {
            self = .updated(readAt)
        } else {
            self = .none
        }
    }

    /// Of a team its own name; a league followed as a whole is a team too, with the league's name.
    private static func name(of source: SportsReadSource) -> String? {
        switch source {
        case .league(let key): return leagueName(key)
        case .team(let team): return team.name
        case .soccer: return SportsPoster.poster(forKey: "futbol")?.title
        case .poster(let key): return SportsPoster.poster(forKey: key)?.title
        }
    }

    /// Nil for a league that neither My Teams nor a poster knows: its key is nothing to show.
    private static func leagueName(_ key: String) -> String? {
        SportsLeague.league(forKey: key)?.displayName ?? SportsPoster.all.first { $0.leagueKeys.contains(key) }?.title
    }
}
