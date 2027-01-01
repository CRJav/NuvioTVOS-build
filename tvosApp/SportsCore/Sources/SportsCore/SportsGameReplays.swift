import Foundation

/// Finding the replay of a game among the films of a provider.
public enum SportsGameReplays {
    /// One film in a replay folder of the game's league. `id` is whatever the caller finds the film by.
    public struct Candidate<ID> {
        public let id: ID
        public let title: String
        public let folderName: String
        public let rank: SportsReplayRank

        public init(id: ID, title: String, folderName: String, rank: SportsReplayRank) {
            self.id = id
            self.title = title
            self.folderName = folderName
            self.rank = rank
        }
    }

    /// The league as replay titles and folders write it; nil for a league without replays.
    public static func leagueCode(forLeagueKey key: String) -> String? {
        switch key {
        case "football/nfl": "NFL"
        case "basketball/nba": "NBA"
        case "baseball/mlb": "MLB"
        case "hockey/nhl": "NHL"
        default: nil
        }
    }

    /// The best replay of `game`: one of its exact day before one a day off, then a title with a date before one
    /// without, then the best rank, then the order given. A title without a date counts as the exact day.
    ///
    /// Ask one provider after the other in the viewer's order and stop at the first hit, as Android does.
    public static func best<ID>(for game: SportsGame, among candidates: [Candidate<ID>]) -> Candidate<ID>? {
        guard let code = leagueCode(forLeagueKey: game.leagueKey), game.competitors.count == 2 else { return nil }
        let day = SportsDay(game.start, in: SportsDay.feedZone)
        let sides = game.competitors.map { [$0.name, $0.shortName] }

        var best: (candidate: Candidate<ID>, daysOff: Int, isDateless: Bool)?
        for candidate in candidates {
            guard let title = SportsReplayTitle(candidate.title), title.matches(
                folderName: candidate.folderName, leagueCode: code, gameDay: day, teamA: sides[0], teamB: sides[1],
                week: game.week, seasonType: game.seasonType, isFinished: game.state == .finished
            ) else { continue }
            let found = (candidate: candidate, daysOff: title.daysOff(from: day), isDateless: title.day == nil)
            guard let current = best else {
                best = found
                continue
            }
            let isBetter = if found.daysOff != current.daysOff {
                found.daysOff < current.daysOff
            } else if found.isDateless != current.isDateless {
                current.isDateless
            } else {
                found.candidate.rank < current.candidate.rank
            }
            if isBetter { best = found }
        }
        return best?.candidate
    }
}

extension SportsGameReplays.Candidate: Equatable where ID: Equatable {}
extension SportsGameReplays.Candidate: Hashable where ID: Hashable {}
extension SportsGameReplays.Candidate: Sendable where ID: Sendable {}

/// The title of a game replay, in one of three forms:
/// `NFL 2026-11-02 A vs B`, `NFL W12 A vs B 29 11 1080p HDTV - 2026` (day, month, year), `NFL W12 A vs B 1080p`.
struct SportsReplayTitle: Hashable {
    let league: String
    /// Nil only in the third form.
    let day: SportsDay?
    let teamA: String
    let teamB: String
    /// Nil only in the first form.
    let week: Int?

    init(league: String, day: SportsDay?, teamA: String, teamB: String, week: Int? = nil) {
        self.league = league
        self.day = day
        self.teamA = teamA
        self.teamB = teamB
        self.week = week
    }

    /// Nil for any other form, and for a date that does not exist.
    init?(_ title: String) {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = text.wholeMatch(of: Self.dateFirst)?.output {
            guard let day = Self.day(match.2, match.3, match.4) else { return nil }
            self.init(league: String(match.1), day: day, teamA: Self.trimmed(match.5), teamB: Self.trimmed(match.6))
        } else if let match = text.wholeMatch(of: Self.weekWithDate)?.output {
            guard let day = Self.day(match.7, match.6, match.5) else { return nil }
            self.init(
                league: String(match.1), day: day, teamA: Self.trimmed(match.3), teamB: Self.trimmed(match.4), week: Int(match.2)
            )
        } else if let match = text.wholeMatch(of: Self.weekOnly)?.output {
            let teamA = Self.trimmed(match.3)
            let teamB = match.4.split(whereSeparator: \.isWhitespace).prefix { !Self.isTag($0) }.joined(separator: " ")
            guard !teamA.isEmpty, !teamB.isEmpty else { return nil }
            self.init(league: String(match.1), day: nil, teamA: teamA, teamB: teamB, week: Int(match.2))
        } else {
            return nil
        }
    }

    // Kept, not made anew for each title: a pattern is compiled at its first use.
    private static let dateFirst = #/(\S+)\s+(\d{4})-(\d{2})-(\d{2})\s+(.+?)\s+vs\s+(.+)/#.asciiOnlyDigits()
    private static let weekWithDate =
        #/(\S+)\s+W(\d{1,2})\s+(.+?)\s+vs\s+(.+?)\s+(\d{1,2})\s+(\d{1,2})(?=\s).*?\s-\s*(\d{4})/#.asciiOnlyDigits()
    private static let weekOnly = #/(\S+)\s+W(\d{1,2})\s+(.+?)\s+vs\s+(.+)/#.asciiOnlyDigits()

    private static func trimmed(_ text: Substring) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func day(_ year: Substring, _ month: Substring, _ day: Substring) -> SportsDay? {
        guard let year = Int(year), let month = Int(month), let day = Int(day) else { return nil }
        let read = SportsDay(year: year, month: month, day: day)
        // February 31 would count as March 3.
        return read.adding(days: 0) == read ? read : nil
    }

    private static let tagWords: Set<String> = [
        "hdtv", "web", "web-dl", "webrip", "hd", "fhd", "uhd", "4k", "sd", "h264", "h265", "x264", "x265", "hevc", "aac",
    ]

    /// Whether the word is no part of a team's name any more: a number, a resolution, `[...]`, `-`, a quality.
    private static func isTag(_ word: Substring) -> Bool {
        let text = word.lowercased()
        let number = text.hasSuffix("p") || text.hasSuffix("i") ? text.dropLast() : ""
        return text.allSatisfy(\.isASCIIDigit)
            || ((3...4).contains(number.count) && number.allSatisfy(\.isASCIIDigit))
            || text.hasPrefix("[") || text == "-" || tagWords.contains(text)
    }
}

// MARK: - The game of a title

extension SportsReplayTitle {
    /// Days between the title's date and `gameDay`; 0 without a date.
    func daysOff(from gameDay: SportsDay) -> Int {
        day.map { abs($0.days(until: gameDay)) } ?? 0
    }

    /// Whether the film is the replay of a game: in a replay folder, of the same league, at most `maxDaysOff` days
    /// away, with both teams in either order. A title with a week needs the finished regular season game of that
    /// week; ESPN counts the weeks of the playoffs from 1 again. A season type that is not known is let through.
    func matches(
        folderName: String,
        leagueCode: String,
        gameDay: SportsDay,
        teamA namesA: [String],
        teamB namesB: [String],
        maxDaysOff: Int = 1,
        week gameWeek: Int? = nil,
        seasonType: Int? = nil,
        isFinished: Bool = false
    ) -> Bool {
        guard league.sportsNormalized == leagueCode.sportsNormalized, daysOff(from: gameDay) <= maxDaysOff else { return false }
        if let week {
            guard isFinished, seasonType == nil || seasonType == 2, gameWeek == week else { return false }
        }
        guard SportsReplayFolder(name: folderName).isReplayFolder else { return false }
        let (a, b) = (SportsReplayTeamName(teamA), SportsReplayTeamName(teamB))
        return a.isTeam(in: namesA) && b.isTeam(in: namesB) || a.isTeam(in: namesB) && b.isTeam(in: namesA)
    }
}

/// A team's name as city and nickname ("Los Angeles", "Clippers").
private struct SportsReplayTeamName: Equatable {
    let city: [Substring]
    let nickname: Substring?

    init(_ name: String) {
        let words = name.sportsNormalized.sportsWords
        city = words.dropLast()
        nickname = words.last
    }

    func isTeam(in names: [String]) -> Bool {
        nickname != nil && names.contains { isSameTeam(as: SportsReplayTeamName($0)) }
    }

    /// The same name, or the same nickname and a city that shares a word or is the other's initials ("LA").
    /// The nickname alone is not enough: two teams can share its last word.
    private func isSameTeam(as other: SportsReplayTeamName) -> Bool {
        if self == other { return true }
        guard nickname == other.nickname, !city.isEmpty, !other.city.isEmpty else { return false }
        return !Set(city).isDisjoint(with: other.city)
            || Self.isInitials(city, of: other.city)
            || Self.isInitials(other.city, of: city)
    }

    private static func isInitials(_ short: [Substring], of long: [Substring]) -> Bool {
        short.count == 1 && long.count > 1 && String(long.compactMap(\.first)) == short[0]
    }
}
