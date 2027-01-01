import Foundation
import SportsCore

/// Games and channels for the tests of the channel rules.
enum SportsChannelSamples {
    static func team(
        _ name: String, _ short: String, location: String? = nil, abbreviation: String? = nil, isHome: Bool = false
    ) -> SportsCompetitor {
        SportsCompetitor(teamID: name, name: name, shortName: short, abbreviation: abbreviation, isHome: isHome, location: location)
    }

    /// A team of a professional league: its place and its nickname.
    static func pro(_ location: String, _ nickname: String) -> SportsCompetitor {
        team("\(location) \(nickname)", nickname, location: location)
    }

    /// A college team.
    static func school(_ location: String, _ nickname: String, short: String? = nil, abbreviation: String? = nil) -> SportsCompetitor {
        team("\(location) \(nickname)", short ?? location, location: location, abbreviation: abbreviation)
    }

    static func game(
        _ leagueKey: String, _ away: SportsCompetitor?, _ home: SportsCompetitor?, on broadcasts: [String] = [],
        title: String = "game", sessionCode: String? = nil, start: Date = Date(timeIntervalSince1970: 0),
        state: SportsGameState = .scheduled
    ) -> SportsGame {
        SportsGame(
            id: "g", eventID: "g", leagueKey: leagueKey, title: title, start: start, state: state,
            competitors: [away, home].compactMap { $0 }, broadcasts: broadcasts, sessionCode: sessionCode
        )
    }

    static func channel(
        _ key: String, _ name: String, _ title: String? = nil, _ subtitle: String? = nil, provider: String = "alpha"
    ) -> SportsChannelCandidate<String> {
        SportsChannelCandidate(key: key, providerID: provider, channelName: name, programmeTitle: title, programmeSubtitle: subtitle)
    }
}

extension Sequence where Element == SportsChannelMatch<String> {
    var keys: [String] { map(\.key) }
    var sureKeys: [String] { filter(\.isSure).map(\.key) }
    var namedKeys: [String] { filter(\.isNamed).map(\.key) }
}
