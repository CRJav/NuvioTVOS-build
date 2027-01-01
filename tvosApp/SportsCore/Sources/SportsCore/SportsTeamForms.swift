import Foundation

/// How sure it is that a text names a game, or one of its teams.
enum SportsMentionStrength: Int, Comparable {
    case none
    /// Every team only as a place ("Dallas at Houston"), which fits the games of other leagues too.
    case places
    /// A team only as a place or by one word of its name.
    case partly
    case names

    static func < (lhs: SportsMentionStrength, rhs: SportsMentionStrength) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// The ways channel names and guides write one team of a game.
struct SportsTeamForms {
    private enum Kind {
        case name
        /// "Cowboys", which other teams share.
        case nickname
        /// "Dallas", which every team and school there shares.
        case place
        /// The one word of a soccer club's name that tells it from others.
        case word
    }

    /// Where a text holds the team, and how sure that is.
    struct Hit {
        let range: Range<Int>
        let strength: SportsMentionStrength
    }

    private var forms: [(words: [Substring], kind: Kind)] = []
    /// What follows the place in the full name; empty when the name does not begin with it.
    private var nickname: [Substring] = []
    private var ownWords: Set<Substring> = []
    /// What stands before the nickname in the full name, without spaces ("newyork"), other names of that city and the
    /// team's abbreviation.
    private var city = ""
    private var cityNames: Set<Substring> = []
    /// The ways the team's place is written out: "golden state", "golden st".
    private var placeNames: [[Substring]] = []
    /// What short forms of the team add to those of the city: "VGK", "CHW" and "CWS".
    private var nicknameInitials: [String] = []
    private let isCollege: Bool

    /// The first words of all forms: a text with none of them does not hold the team.
    var firstWords: Set<Substring> {
        Set(forms.compactMap(\.words.first))
    }

    init(_ team: SportsCompetitor, in competition: SportsCompetition) {
        let full = team.name.sportsNormalized, short = team.shortName.sportsNormalized
        let location = team.location.map(\.sportsNormalized).flatMap { $0.count >= 4 ? $0 : nil }
        let shortLocation = location.map(Self.abbreviated)
        let abbreviation = team.abbreviation?.sportsNormalized
        let aliases = Self.clubAliases[full] ?? []
        isCollege = competition.isCollege

        add(full, .name)
        if isCollege {
            for place in [short, location, shortLocation, abbreviation] { add(place, .place) }
        } else if competition.isAmericanSoccer {
            addAmericanClub(full: full, others: [short] + aliases)
        } else if competition.isSoccer {
            for name in [short] + aliases { add(name, .name) }
            add(Self.distinctiveWord(of: full.sportsWords), .word)
        } else {
            add(location, .place)
            add(short, .nickname)
            let place = full.hasSuffix(" " + short) ? String(full.dropLast(short.count + 1)) : location ?? ""
            city = place.filter { $0 != " " }
            cityNames = (Self.otherCityNames[place] ?? []).union((abbreviation ?? "").sportsWords)
            placeNames = [place, location, shortLocation].compactMap { $0?.sportsWords }.filter { !$0.isEmpty }
            let initials = String(short.sportsWords.compactMap(\.first))
            nicknameInitials = [initials, String(initials.prefix(1))].filter { !$0.isEmpty }
        }
        if let location, full.hasPrefix(location + " ") {
            nickname = String(full.dropFirst(location.count)).sportsWords
        }
        for name in [full, short, location, shortLocation, abbreviation].compactMap({ $0 }) + aliases {
            ownWords.formUnion(name.sportsWords)
        }
    }

    /// Adds a form unless it is too short to mean anything or already there; the first kind stays.
    private mutating func add(_ text: String?, _ kind: Kind) {
        guard let text, text.count >= 3 else { return }
        let words = text.sportsWords
        if !forms.contains(where: { $0.words == words }) { forms.append((words, kind)) }
    }

    /// American clubs are called by their place, which other leagues' teams share: what the name begins with is one.
    /// So are two places a name can end with ("Sporting Kansas City", "Red Bull New York").
    private mutating func addAmericanClub(full: String, others: [String]) {
        let start = full.sportsWords.drop { ["fc", "cf", "sc", "real", "sporting", "inter"].contains($0) }
        func isPlace(_ name: String) -> Bool {
            if name == "kansas city" || name == "new york" { return true }
            let words = name.sportsWords
            return start.starts(with: words) && words.last != "united" && words.last != "city"
        }
        for name in others { add(name, isPlace(name) ? .place : .name) }

        let words = full.sportsWords
        guard let word = Self.distinctiveWord(of: words), let index = words.firstIndex(where: { $0 == word }) else { return }
        // "york" alone is half a place.
        let hasStart = index > 0 && ["new", "san", "st"].contains(words[index - 1])
        let distinctive = hasStart ? "\(words[index - 1]) \(word)" : word
        add(distinctive, isPlace(distinctive) ? .place : .word)
    }

    /// The longest word of a club's name that few clubs share; the first of equals.
    static func distinctiveWord(of words: [Substring], minLength: Int = 4) -> String? {
        words.filter { $0.count >= minLength && !genericClubWords.contains($0) }.max { $0.count < $1.count }.map(String.init)
    }

    /// Channels shorten a school: "Mississippi St", "Western KY".
    private static func abbreviated(_ location: String) -> String {
        location.sportsWords.map { $0 == "state" ? "st" : $0 == "kentucky" ? "ky" : $0 }.joined(separator: " ")
    }
}

// MARK: - Finding the team

extension SportsTeamForms {
    func hits(in title: SportsTitle) -> [Hit] {
        let found = forms.flatMap { form in title.places(of: form.words).map { (range: $0, kind: form.kind) } }
        return found.compactMap { range, kind in
            // "Florida" inside "Florida State" is another school, unless a longer form of this team covers it.
            if isCollege || kind == .place, isInsideOtherSchool(range, in: title),
               !found.contains(where: { $0.range.covers(range) }) { return nil }
            return strength(of: kind, at: range, in: title).map { Hit(range: range, strength: $0) }
        }
    }

    private func strength(of kind: Kind, at range: Range<Int>, in title: SportsTitle) -> SportsMentionStrength? {
        switch kind {
        case .name:
            return .names
        case .word:
            return .partly
        case .nickname:
            return followsAnotherPlace(range, in: title) ? nil : .names
        case .place:
            if title.stands(nickname, at: range.upperBound) { return .names }
            return standsAlone(range, in: title) ? .places : nil
        }
    }

    /// Whether a nickname belongs to another place: "Oklahoma State Cowboys" are not the Cowboys, "Golden State Warriors"
    /// are the Warriors. A separator parts it from the words before: "Hilltop | Otters", "Eagles-Cardinals". The dot of a
    /// short form and a closing bracket do not: "Ariz. Cardinals", "Miami (FL) Hurricanes".
    private func followsAnotherPlace(_ range: Range<Int>, in title: SportsTitle) -> Bool {
        var gap = title.gap(before: range.lowerBound)
        // Alone in its brackets it belongs to the word before them: "Toledo (Rockets) at Buffalo (Bulls)".
        if title.gap(before: range.upperBound).contains(.closing) { gap.remove(.opening) }
        guard range.lowerBound > 0, gap.isDisjoint(with: Self.separators) else { return false }
        return isAnotherPlace(endingAt: range.lowerBound - 1, in: title)
    }

    /// Whether the word at `index`, which stands before a nickname or a part of the team's place, names another place. Every
    /// word does that is neither the team's own nor known from titles: a viewer who is asked loses less than one who gets
    /// another game.
    private func isAnotherPlace(endingAt index: Int, in title: SportsTitle) -> Bool {
        func precedes(_ start: Int) -> Bool {
            start > 0 && title.gap(before: start).isDisjoint(with: Self.separators) && isAnotherPlace(endingAt: start - 1, in: title)
        }
        // "Texas A&M" is read as "texas a and m".
        if title.stands(["a", "and", "m"], at: index - 2) { return true }

        // A part of the place that does not begin it can end another: "Jersey Devils", but "Wayne State Warriors". So can
        // "St.", which begins St. Louis: "Ball St. Cardinals".
        var first = index + 1
        while first > 0, first > index || title.gap(before: first).isDisjoint(with: Self.separators),
              placeNames.contains(where: { $0.contains(title.words[first - 1]) }) { first -= 1 }
        if first <= index {
            let part = title.words[first...index]
            return !(placeNames.contains { $0.starts(with: part) } && Array(part) != ["st"]) && precedes(first)
        }

        let (word, start) = title.wholeWord(endingAt: index)
        // "Tonight's Eagles", "Saint Joseph's Hawks".
        if word == "s", start > 0, title.gap(before: start) == .sign { return isAnotherPlace(endingAt: start - 1, in: title) }
        return !isShortCity(word) && !Self.isTitleWord(word, after: start > 0 ? title.wholeWord(endingAt: start - 1).word : nil)
    }

    /// Whether a word is a short form of the team's city, also with the first letters of the nickname: "NY", "STL", "Minn",
    /// "Philly", "NYJ", "VGK".
    private func isShortCity(_ word: Substring) -> Bool {
        if cityNames.contains(word) { return true }
        if word.count >= 4 { return city.hasPrefix(word) }
        // "Ball St. Seahawks": the letters of "st" stand in "seattle" too.
        if Self.schoolSuffixes.contains(word) { return false }
        return isMadeOfCity(word) || (word.count == 3 && nicknameInitials.contains {
            word.count > $0.count && word.hasSuffix($0) && isMadeOfCity(word.dropLast($0.count))
        })
    }

    /// Whether the letters stand in the city's name in this order, the first one at its beginning.
    private func isMadeOfCity(_ letters: Substring) -> Bool {
        guard let first = letters.first, first == city.first else { return false }
        var rest = city[...]
        return letters.allSatisfy { letter in
            guard let index = rest.firstIndex(of: letter) else { return false }
            rest = rest[rest.index(after: index)...]
            return true
        }
    }

    /// Whether nothing beside a place makes it the name of another team or school. The team's own words beside it
    /// belong to it, so the word after them counts: "Kansas City" is a place, "Kansas City Chiefs" a team.
    private func standsAlone(_ range: Range<Int>, in title: SportsTitle) -> Bool {
        var (first, end) = (range.lowerBound, range.upperBound)
        while first > 0, !title.hasBreakBeyondDot(before: first), ownWords.contains(title.words[first - 1]) { first -= 1 }
        while end < title.words.count, !title.hasBreak(before: end), ownWords.contains(title.words[end]) { end += 1 }
        // "W. Virginia" is not Virginia, "vs. Houston" is Houston.
        func isPlain(_ word: Substring) -> Bool {
            // A dot can also end a sentence: "Tonight. Dallas at Houston".
            Self.isNeutral(word) || (title.gap(before: first).contains(.dot) && Self.isTitleWord(word, after: nil))
        }
        return (first == 0 || title.hasBreakBeyondDot(before: first) || isPlain(title.wholeWord(endingAt: first - 1).word))
            && (end == title.words.count || title.hasBreak(before: end) || Self.isNeutral(title.words[end]))
    }

    /// Whether the words around a school's name make it a longer name: "SOUTH FLORIDA", "S. Florida", "MICHIGAN ST",
    /// "MIAMI (OH)".
    /// A sign ends the name: "TNT (East) | Dallas", "Dallas @ St. Louis".
    private func isInsideOtherSchool(_ range: Range<Int>, in title: SportsTitle) -> Bool {
        if range.lowerBound > 0, !title.hasBreakBeyondDot(before: range.lowerBound) {
            let before = title.wholeWord(endingAt: range.lowerBound - 1).word
            if Self.schoolPrefixes.contains(before) { return true }
            if title.gap(before: range.lowerBound).contains(.dot), Self.shortSchoolPrefixes.contains(before) { return true }
        }
        guard let after = title.word(at: range.upperBound) else { return false }
        let gap = title.gap(before: range.upperBound)
        if !gap.isDisjoint(with: [.sign, .dot]) || gap.isSuperset(of: [.hyphen, .space]) { return false }
        // "Dallas-St. Louis": only side by side is "St" the short form of "State".
        if after == "st", title.hasBreak(before: range.upperBound) { return false }
        // "Miami-Ohio State" are two teams.
        if after == "ohio", gap.contains(.opening) { return true }
        // "FL" is no such state: "Miami (FL)" is ESPN's "Miami". "Texas A&M" is read as "texas a and m".
        return Self.schoolSuffixes.contains(after) || ["oh", "pa", "md", "mn"].contains(after)
            || title.stands(["a", "and", "m"], at: range.upperBound)
    }
}

extension Range<Int> {
    /// Whether this is a longer range around `other`.
    func covers(_ other: Range<Int>) -> Bool {
        lowerBound <= other.lowerBound && other.upperBound <= upperBound && other.count < count
    }
}

// MARK: - Words

extension SportsTeamForms {
    private static let schoolPrefixes: Set<Substring> = [
        "north", "south", "east", "west", "northern", "southern", "eastern", "western", "central", "middle",
        "northeast", "northeastern", "northwest", "southeast", "southeastern", "southwest", "southwestern",
    ]

    /// The same with a dot: "N. Carolina", "So. Florida", "C. Michigan".
    private static let shortSchoolPrefixes: Set<Substring> = ["n", "s", "e", "w", "c", "no", "so"]

    private static let schoolSuffixes: Set<Substring> = [
        "state", "st", "tech", "southern", "christian", "atlantic", "international", "am", "baptist", "gulf", "poly",
        "central", "monroe", "lafayette",
    ]

    /// Whether a word beside a place is no part of a team's name. A number may carry its "pm" or "p" ("7pm", "1080p").
    private static func isNeutral(_ word: Substring) -> Bool {
        if neutralWords.contains(word) || word.hasPrefix("ncaa") { return true }
        let rest = word.drop(while: \.isASCIIDigit)
        return rest.count < word.count && ["", "am", "pm", "p"].contains(rest)
    }

    private static let neutralWords: Set<Substring> = Set<Substring>([
        "at", "vs", "v", "versus", "and", "x", "the", "no", "on", "live", "watch", "hd", "fhd", "uhd", "4k", "sd",
        "game", "week", "preseason", "season", "playoff", "playoffs", "final", "finals", "am", "pm", "et", "fc", "sc", "cf",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "mon", "tue", "tues", "wed", "thu", "thur", "thurs", "fri", "sat", // not "sun": the Connecticut Sun
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
    ]).union(SportsCompetition.sportWords.keys).union(SportsNetwork.firstWords)

    /// What ends the look for a place before a nickname.
    private static let separators: SportsWordGap = [.sign, .hyphen, .opening]

    /// Whether a word before a nickname belongs to the title and is no place. Some do only after a certain word.
    private static func isTitleWord(_ word: Substring, after before: Substring?) -> Bool {
        if word.contains(where: \.isASCIIDigit) { return true }
        // "1PM Eastern Eagles", but "Eastern Eagles"; "9:30 AM Jaguars", but "Texas AM Jaguars".
        let isAfterTime = before.map { $0.contains(where: \.isASCIIDigit) || ["am", "pm"].contains($0) } == true
        if word == "am" || timeZones.contains(word) { return isAfterTime }
        switch before {
        case "nfc", "afc", "al", "nl": if ["north", "south", "central"].contains(word) { return true } // "NFC North Packers"
        case "play": if word == "in" { return true } // "Play-In Bulls"
        case "bowl": if word.allSatisfy("ivxlcdm".contains) { return true } // "Super Bowl LXI Eagles"
        default: break
        }
        // "USA Jaguars" are South Alabama's; "USA Network Eagles" end in "network".
        return word != "usa" && (isNeutral(word) || wordsBeforeNicknames.contains(word))
    }

    private static let timeZones: Set<Substring> = [
        "eastern", "central", "mountain", "pacific", "est", "edt", "ct", "cst", "cdt", "mt", "mst", "mdt", "pt", "pst", "pdt",
        "gmt", "utc", "bst",
    ]

    /// Words that stand before a nickname and are no place: "Monday Night Giants at Cowboys", "ESPN+ Stars vs Lightning".
    private static let wordsBeforeNicknames: Set<Substring> = [
        "night", "morning", "afternoon", "evening", "tonight", "today", "tomorrow", "primetime", "next", "upcoming", "showcase",
        "matchup", "kickoff", "coverage", "feed", "home", "away", "road", "team", "your", "channel", "event", "stream", "series",
        "round", "bowl", "classic", "rivalry", "opener", "opening", "conference", "division", "championship", "quarterfinal",
        "quarterfinals", "semifinal", "semifinals", "regular", "exhibition", "doubleheader", "encore", "rerun", "replay", "east",
        "west", "spanish", "english", "french", "espanol", "against", "contra", "contre", "with", "from", "between", "featuring",
        "host", "hosts", "visit", "visits", "face", "faces", "battle", "battles", "play", "plays", "meet", "meets",
        "plus", "network", "sports", "deportes", "video", "pass", "zone", "radio", "local", "alternate", "extra", "bonus", "ticket",
        "center", "innings", "league", "unlimited", "unltd", "unlmtd",
        // Not "super": "Lucknow Super Giants".
        "card", "wildcard", "divisional", "postseason", "training", "alcs", "nlcs", "alds", "nlds", "elimination", "pennant",
        "qualifier", "tournament", "cup", "nfc", "afc", "al", "nl", "wc", "wcf", "ecf", "pro", "star", "all",
        "thanksgiving", "christmas", "holiday", "eve", "winter", "heritage", "special", "weekend", "weekday", "midnight", "noon",
        "day", "sun", "wk", "gm", "games", "new", "now", "tbd",
        "hosting", "visiting", "y", "seven", "canada", "stadium", "arena", "area", "main", "simulcast", "broadcast", "telecast", "presents", "pregame",
        "postgame", "condensed", "highlights", "full", "repeat", "premiere", "multi", "backup", "raw", "vip", "ppv", "snf", "mnf",
        "tnf", "hevc", "hdr", "fps", "tv", "net", "for", "of", "to", "los", "les", "en", "vivo", "us", "uk", "eng", "esp", "es", "fr",
        "nesn", "sportsnet", "dazn", "netflix", "spectrum", "bally", "fanduel", "masn", "nbcsn", "action", "sport", "fubo", "hulu",
        "sling", "directv", "youtube", "tubi", "roku", "viaplay", "eurosport", "sny", "yes", "msg", "bsn", "rsn", "sn", "tsn", "rds",
        "tva", "wgn", "sky", "itv", "bbc", "cbc", "ctv", "hbo", "max", "accnx", "app",
    ]

    /// By the place in the full name. Forms that are its beginning or some of its letters need no line.
    private static let otherCityNames: [String: Set<Substring>] = [
        "la": ["angeles"], "los angeles": ["anaheim"], "philadelphia": ["philly"], "indianapolis": ["indy"], "indiana": ["indy"],
        "cincinnati": ["cincy"], "jacksonville": ["jax"], "minnesota": ["minny", "minneapolis", "mpls"], "new orleans": ["nola"],
        "washington": ["dc"], "san francisco": ["frisco"], "baltimore": ["bmore"],
        "vegas": ["lv"], "st louis": ["saint"], "sacramento": ["sacto"], "new york": ["nyc"],
    ]

    /// Words many clubs share; none of them tells a club from the others.
    private static let genericClubWords: Set<Substring> = [
        "fc", "cf", "afc", "sc", "ac", "as", "cd", "ca", "cs", "club", "united", "city", "real", "athletic", "atletico",
        "sporting", "de", "del", "la", "el", "the", "of", "and", "fk", "sk", "sv", "vfb", "vfl", "tsg", "rb", "us", "ss",
        "st", "saint", "san", "new", "los", "las", "deportivo", "racing", "olympique", "town", "county", "rovers",
        "wanderers", "albion", "hotspur", "palace", "villa", "borussia", "1", "04", "05", "1899", "1846",
    ]

    /// Short names guides use and ESPN does not have.
    private static let clubAliases: [String: [String]] = [
        "internazionale": ["inter", "inter milan"],
        "manchester united": ["man utd", "man united"],
        "manchester city": ["man city"],
        "tottenham hotspur": ["spurs", "tottenham"],
        "paris saint germain": ["psg"],
        "wolverhampton wanderers": ["wolves"],
        "bayern munich": ["bayern munchen", "fc bayern"],
        "borussia dortmund": ["dortmund", "bvb"],
        "atletico madrid": ["atletico de madrid", "atleti"],
        "new york red bulls": ["ny red bulls", "new york"],
        "new york city fc": ["nycfc", "new york city"],
        "la galaxy": ["galaxy"],
        "inter miami cf": ["inter miami", "miami"],
    ]
}
