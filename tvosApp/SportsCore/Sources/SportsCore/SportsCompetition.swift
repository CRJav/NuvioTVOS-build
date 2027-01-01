import Foundation

/// What a league's games have in common, and how a text shows that it is about another competition.
struct SportsCompetition {
    /// The first part of the league's key ("football").
    let sport: String
    let isCollege: Bool
    let isWomens: Bool
    let isSoccer: Bool
    let isAmericanSoccer: Bool
    private let isNWSL: Bool

    init(leagueKey: String) {
        let league = SportsLeague(key: leagueKey, displayName: "", kind: .usTeam)
        let slug = league.slug
        sport = league.sport
        // ESPN puts the gender first: "mens-college-basketball".
        isCollege = ["college-", "mens-college-", "womens-college-"].contains(where: slug.hasPrefix)
        isNWSL = slug.contains("nwsl")
        isWomens = slug.hasPrefix("womens-") || slug == "wnba" || isNWSL
        isSoccer = sport == "soccer"
        isAmericanSoccer = isSoccer && slug.hasPrefix("usa.")
    }

    /// Whether a text belongs to another competition: another sport, the other gender, or college against professional.
    func isRuledOut(by title: SportsTitle) -> Bool {
        isOtherLevel(title) || isOtherSport(title) || isOtherGender(title)
    }

    /// Whether a text carries the tag of this league, where teams are called by their place alone. Elsewhere a tag
    /// makes a place no surer.
    func isTagged(in title: SportsTitle) -> Bool {
        if isCollege { return title.words.contains(where: Self.isCollegeWord) }
        return isAmericanSoccer && title.words.contains(isNWSL ? "nwsl" : "mls")
    }

    /// Words of titles and the sports they can stand for. "Sky Sports Football" is soccer.
    static let sportWords: [Substring: Set<String>] = [
        "nfl": ["football"], "ncaaf": ["football"], "cfb": ["football"], "football": ["football", "soccer"],
        "nba": ["basketball"], "wnba": ["basketball"], "ncaab": ["basketball"], "cbb": ["basketball"],
        "basketball": ["basketball"], "nhl": ["hockey"], "hockey": ["hockey"], "mlb": ["baseball"], "baseball": ["baseball"],
        "mls": ["soccer"], "epl": ["soccer"], "soccer": ["soccer"], "ufc": ["mma"], "volleyball": ["volleyball"],
        "softball": ["softball"], "lacrosse": ["lacrosse"], "tennis": ["tennis"], "wrestling": ["wrestling"],
    ]

    /// Whether the text has sport words and none fits.
    private func isOtherSport(_ title: SportsTitle) -> Bool {
        let named = title.words.compactMap { Self.sportWords[$0] }
        return !named.isEmpty && !named.contains { $0.contains(sport) }
    }

    /// Whether the text is marked for the other gender only: "(W)", "Women's", "WNBA", "(M)", "Men's".
    private func isOtherGender(_ title: SportsTitle) -> Bool {
        let hasBracket = title.text.contains("(")
        let women = title.words.contains { ["women", "womens", "wnba", "nwsl"].contains($0) }
            || (hasBracket && title.text.contains(Self.womensMark))
        let men = title.words.contains { ["men", "mens"].contains($0) } || (hasBracket && title.text.contains(Self.mensMark))
        return women != men && women != isWomens
    }

    /// Whether the text is about college for a professional game, or about a professional league for a college game.
    private func isOtherLevel(_ title: SportsTitle) -> Bool {
        isCollege ? Self.hasProfessionalTag(title) : title.words.contains(where: Self.isCollegeWord)
    }

    private static func isCollegeWord(_ word: Substring) -> Bool {
        // The cheap check first: this is asked for every word.
        guard let first = word.utf8.first, first == UInt8(ascii: "c") || first == UInt8(ascii: "n") else { return false }
        return ["ncaa", "college", "collegiate", "cfb", "cbb"].contains(where: word.hasPrefix)
    }

    /// College games run on "NFL Network" and "NBA TV" too, so a network's name is no tag.
    private static func hasProfessionalTag(_ title: SportsTitle) -> Bool {
        title.words.indices.contains { index in
            professionalTags.contains(title.words[index]) && !leagueNetworks.contains { title.stands($0, at: index) }
        }
    }

    private static let professionalTags: Set<Substring> = ["nfl", "nba", "wnba", "nhl", "mlb", "mls"]
    private static let leagueNetworks = [
        "nfl network", "nfl net", "nfl redzone", "nfl red zone", "nba tv", "nhl network", "nhl net", "mlb network", "mlb net",
    ].map(\.sportsWords)

    private static let womensMark = #/\(\s*W\s*\)/#.ignoresCase()
    private static let mensMark = #/\(\s*M\s*\)/#.ignoresCase()
}
