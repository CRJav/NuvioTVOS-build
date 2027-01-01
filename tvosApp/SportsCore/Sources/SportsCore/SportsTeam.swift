import Foundation

/// A team as ESPN's team list gives it.
public struct SportsTeam: Hashable, Sendable {
    public let leagueKey: String
    public let id: String
    public let name: String
    public let shortName: String
    public let abbreviation: String?
    public let logoURL: String?

    public init(
        leagueKey: String,
        id: String,
        name: String,
        shortName: String,
        abbreviation: String?,
        logoURL: String?
    ) {
        self.leagueKey = leagueKey
        self.id = id
        self.name = name
        self.shortName = shortName
        self.abbreviation = abbreviation
        self.logoURL = logoURL
    }
}

/// A team in My Teams.
public struct FollowedSportsTeam: Hashable, Sendable {
    public let leagueKey: String
    /// `SportsLeague.wholeLeagueTeamID` for a league followed as a whole.
    public let teamID: String
    public let name: String
    public let logoURL: String?

    public init(leagueKey: String, teamID: String, name: String, logoURL: String?) {
        self.leagueKey = leagueKey
        self.teamID = teamID
        self.name = name
        self.logoURL = logoURL
    }

    /// The same league and id. Name and logo can change between two fetches.
    public func isSameTeam(as other: FollowedSportsTeam) -> Bool {
        leagueKey == other.leagueKey && teamID == other.teamID
    }
}

extension Array where Element == FollowedSportsTeam {
    /// Reads the stored text. An unreadable text is an empty list; a team stored twice counts once.
    public init(storedText: String?) {
        let rows = storedText.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [Any] ?? []
        var teams: [FollowedSportsTeam] = []
        for row in rows.compactMap({ SportsJSONObject($0) }) {
            guard let league = row.text("league"), let id = row.text("id") else { continue }
            let team = FollowedSportsTeam(
                leagueKey: league,
                teamID: id,
                name: row.text("name") ?? id,
                logoURL: row.text("logo")
            )
            if !teams.contains(where: { $0.isSameTeam(as: team) }) { teams.append(team) }
        }
        self = teams
    }

    /// The text to store, in the format the Android app uses.
    public var storedText: String {
        let rows = map { team in
            var row = ["league": team.leagueKey, "id": team.teamID, "name": team.name]
            row["logo"] = team.logoURL
            return row
        }
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? JSONSerialization.data(withJSONObject: rows, options: options) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Adds `team`, or removes it when it is already there.
    public func toggling(_ team: FollowedSportsTeam) -> [FollowedSportsTeam] {
        contains { $0.isSameTeam(as: team) } ? filter { !$0.isSameTeam(as: team) } : self + [team]
    }
}
