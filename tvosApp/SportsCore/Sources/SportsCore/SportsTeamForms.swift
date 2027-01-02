import Foundation

/// How sure it is that a text names a game, or one of its teams.
enum SportsMentionStrength: Int, Comparable {
    case none
    /// A team by its nickname beside a word nobody knows ("Hilltop Eagles"), or by a place that may be part of a longer
    /// name. Good enough for the list and never sure, on no network.
    case unclear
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
        /// A professional team's place of two or three letters, which means too much to be sure of: "LA".
        case shortPlace
        /// The one word of a soccer club's name that tells it from others.
        case word
    }

    /// Where a text holds the team, and how sure that is.
    struct Hit {
        let range: Range<Int>
        /// `.none` only for another team with this nickname.
        let strength: SportsMentionStrength
        /// Whether the text says which team of the nickname it is: by the full name, the place or its code.
        var isExplicit = false
        /// Whether the nickname stands beside a word that is, or may be, another team's.
        var isForeign = false
        /// Whether a word nobody knows follows the nickname: "Giants SF", but also "Giants take on".
        var hasUnknownFollower = false
    }

    private var forms: [(words: [Substring], kind: Kind)] = []
    /// What follows the place in the full name; empty when the name does not begin with it.
    private(set) var nickname: [Substring] = []
    private(set) var ownWords: Set<Substring> = []
    /// What stands before the nickname in the full name, without spaces ("newyork"), other names of that city and the
    /// team's abbreviation.
    private var city = ""
    private(set) var cityNames: Set<Substring> = []
    /// The ways the team's place is written out: "golden state", "golden st".
    private(set) var placeNames: [[Substring]] = []
    /// What short forms of the team add to those of the city: "VGK", "CHW" and "CWS".
    private var nicknameInitials: [String] = []
    let isCollege: Bool
    /// What the other teams of the game are called, without their places, and all words of their names.
    private(set) var rivalNames: [[Substring]] = []
    private(set) var rivalWords: Set<Substring> = []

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
            for place in [location, shortLocation] { add(place.flatMap(Self.withInitial), .place) }
        } else if competition.isAmericanSoccer {
            addAmericanClub(full: full, others: [short] + aliases)
        } else if competition.isSoccer {
            for name in [short] + aliases { add(name, .name) }
            add(Self.distinctiveWord(of: full.sportsWords), .word)
        } else {
            add(location, .place)
            if location == nil { add(team.location?.sportsNormalized, .shortPlace, minLength: 2) }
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

    /// Tells the team which others play in its game.
    mutating func meet(_ rivals: [SportsTeamForms]) {
        rivalNames = rivals.flatMap(\.forms).filter { $0.kind == .name || $0.kind == .nickname }.map(\.words)
        rivalWords = rivals.reduce(into: []) { $0.formUnion($1.ownWords) }
    }

    /// Adds a form unless it is too short to mean anything or already there; the first kind stays.
    private mutating func add(_ text: String?, _ kind: Kind, minLength: Int = 3) {
        guard let text, text.count >= minLength else { return }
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

    /// The same by the first letter of a direction: "W. Virginia", "C. Michigan".
    private static func withInitial(_ location: String) -> String? {
        let words = location.sportsWords
        guard words.count > 1, schoolPrefixes.contains(words[0]) else { return nil }
        return ([words[0].prefix(1)] + words.dropFirst()).joined(separator: " ")
    }
}

// MARK: - Finding the team

extension SportsTeamForms {
    /// Where the text holds the place without the nickname behind it.
    func places(in title: SportsTitle) -> [Range<Int>] {
        forms.filter { $0.kind == .place || $0.kind == .shortPlace }.flatMap { title.places(of: $0.words) }
            .filter { !title.stands(nickname, at: $0.upperBound) }
    }

    func hits(in title: SportsTitle) -> [Hit] {
        let found = forms.flatMap { form in
            title.places(of: form.words).filter { !isWildCard(form.words, endingAt: $0.upperBound, in: title) }.map { (range: $0, kind: form.kind) }
        }
        // Such a round makes the team's place doubtful too: "NFC Wild Card: Minnesota at Philadelphia".
        let wildCards = forms.filter { $0.kind == .nickname }.flatMap { form in
            title.places(of: form.words).filter { isWildCard(form.words, endingAt: $0.upperBound, in: title) }
        }.map { Hit(range: $0, strength: .none, isForeign: true) }
        return wildCards + found.compactMap { range, kind in
            // "Florida" inside "Florida State" is another school, unless a longer form of this team covers it.
            if isCollege || kind == .place || kind == .shortPlace, isInsideOtherSchool(range, in: title),
               !found.contains(where: { $0.range.covers(range) }) { return nil }
            return hit(of: kind, at: range, in: title)
        }
    }

    private func hit(of kind: Kind, at range: Range<Int>, in title: SportsTitle) -> Hit? {
        switch kind {
        case .name:
            return Hit(range: range, strength: .names, isExplicit: true)
        case .word:
            return Hit(range: range, strength: .partly)
        case .nickname:
            return nicknameHit(at: range, in: title)
        case .place:
            if title.stands(nickname, at: range.upperBound), !isWildCard(nickname, endingAt: range.upperBound + nickname.count, in: title) {
                return Hit(range: range, strength: .names, isExplicit: true)
            }
            return placeStrength(at: range, in: title).map { Hit(range: range, strength: $0.strength, isForeign: $0.isForeign) }
        case .shortPlace:
            return placeStrength(at: range, in: title).map { Hit(range: range, strength: .unclear, isForeign: $0.isForeign) }
        }
    }

    /// "NFC Wild Card: Rams at Panthers" holds no Minnesota Wild.
    private func isWildCard(_ form: [Substring], endingAt end: Int, in title: SportsTitle) -> Bool {
        form.last == "wild" && (title.word(at: end) == "card" || title.word(at: end) == "cards")
    }

    /// Whether a word is a short form of the team's city, also with the first letters of the nickname: "NY", "STL", "Minn",
    /// "Philly", "NYJ", "VGK".
    func isShortCity(_ word: Substring) -> Bool {
        // "Toledo (H) Rockets", "Class A Falcons".
        if word.count == 1 { return false }
        if cityNames.contains(word) { return true }
        if word.count >= 4 { return city.hasPrefix(word) }
        // "Ball St. Seahawks": the letters of "st" stand in "seattle" too.
        if Self.schoolSuffixes.contains(word) { return false }
        return isMadeOfCity(word) || (word.count == 3 && nicknameInitials.contains {
            word.count > $0.count && word.hasSuffix($0) && isMadeOfCity(word.dropLast($0.count))
        })
    }

    /// Whether a letter stands for the first word of the place and the others follow it: "N. Orleans", "G. Bay".
    func isInitialOfPlace(at index: Int, in title: SportsTitle) -> Bool {
        let letter = title.words[index]
        guard letter.count == 1, index + 1 < title.words.count, !title.hasBreakBeyondDot(before: index + 1) else { return false }
        return placeNames.contains { $0.count > 1 && $0[0].first == letter.first && title.stands(Array($0.dropFirst()), at: index + 1) }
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
    /// belong to it, so the word after them counts: "Kansas City" is a place, "Kansas City Chiefs" a team. An unknown word
    /// with a dot can end a sentence or shorten a longer name: "Preview. Dallas at Houston", "Univ. Virginia".
    private func placeStrength(at range: Range<Int>, in title: SportsTitle) -> (strength: SportsMentionStrength, isForeign: Bool)? {
        let place = withOwnWords(range, in: title)
        let (first, end) = (place.lowerBound, place.upperBound)
        guard end == title.words.count || title.hasBreak(before: end) || Self.isNeutral(title.words[end]) else { return nil }
        switch placeFollower(of: place, in: title) {
        case .otherTeam: return nil
        case .otherName: return strength(before: first, in: title).map { (min($0, .unclear), isInOtherPairing(place, in: title)) }
        case .unclear: return strength(before: first, in: title).map { (min($0, .unclear), false) }
        case .known: break
        }
        if place.count >= Self.maxLook { return (.unclear, false) }
        if isBehindUnknownWord(place, in: title) { return (.unclear, isInOtherPairing(place, in: title)) }
        return strength(before: first, in: title).map { ($0, false) }
    }

    /// A place with the team's own words on both sides.
    func withOwnWords(_ range: Range<Int>, in title: SportsTitle) -> Range<Int> {
        var (first, end) = (range.lowerBound, range.upperBound)
        func goesOn() -> Bool { end - first < Self.maxLook }
        while first > 0, goesOn(), !title.hasBreakBeyondDot(before: first), ownWords.contains(title.words[first - 1]) { first -= 1 }
        // "New Orleans No. 4 Pelicans": that is no code of the city.
        while end < title.words.count, goesOn(), !title.hasBreak(before: end), ownWords.contains(title.words[end]),
              !isNumberMark(at: end, in: title) { end += 1 }
        return first..<end
    }

    /// What the word before a place that begins at `first` leaves of it.
    private func strength(before first: Int, in title: SportsTitle) -> SportsMentionStrength? {
        if first == 0 || title.hasBreakBeyondDot(before: first) { return .places }
        let (word, start) = title.wholeWord(endingAt: first - 1)
        // "vs. Houston".
        if Self.isNeutral(word) { return .places }
        guard title.gap(before: first).contains(.dot) else { return nil }
        // "Tonight. Dallas at Houston", "7 p.m. EST. Dallas at Houston".
        return word == "sun" || Self.isTitleWord(word, after: title.wordBefore(start)) ? .places : .unclear
    }

    /// Whether the words around a school's name make it a longer name: "SOUTH FLORIDA", "S. Florida", "MICHIGAN ST",
    /// "MIAMI (OH)".
    /// A sign ends the name: "TNT (East) | Dallas", "Dallas @ St. Louis".
    private func isInsideOtherSchool(_ range: Range<Int>, in title: SportsTitle) -> Bool {
        if range.lowerBound > 0, !title.hasBreakBeyondDot(before: range.lowerBound) {
            let before = title.wholeWord(endingAt: range.lowerBound - 1).word
            // A direction written out ends with no dot: "Big East. Oregon at Houston".
            let prefixes = title.gap(before: range.lowerBound).contains(.dot) ? Self.shortSchoolPrefixes : Self.schoolPrefixes
            if prefixes.contains(before) { return true }
        }
        guard let after = title.word(at: range.upperBound) else { return false }
        let gap = title.gap(before: range.upperBound)
        if !gap.isDisjoint(with: [.sign, .numberSign, .dot]) || gap.isSuperset(of: [.hyphen, .space]) { return false }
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
    static func isNeutral(_ word: Substring) -> Bool {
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

    /// Whether a word beside a nickname belongs to the title and is no team's name. Some do only after a certain word.
    static func isTitleWord(_ word: Substring, after before: Substring?) -> Bool {
        if word.first?.isASCIIDigit == true || isTitleWordThere(word, after: before) || isPartOfTime(word, after: before) { return true }
        if word == "am" || teamWords.contains(word) { return false }
        if isHarmless(word) || wordsBeforeNicknames.contains(word) { return true }
        // "TSN4", "DAZN1", but "EMU7".
        let letters = word.prefix { !$0.isASCIIDigit }
        return letters.count < word.count && word.dropFirst(letters.count).allSatisfy(\.isASCIIDigit) && isTitleWord(letters, after: nil)
    }

    /// Whether a word beside a place is none of a name, nor the code of a team.
    static func isHarmless(_ word: Substring) -> Bool {
        isNeutral(word) && !teamWords.contains(word) && word != "am"
    }

    /// The words that belong to a title only after a certain other one.
    static func isTitleWordThere(_ word: Substring, after before: Substring?) -> Bool {
        switch before {
        case "nfc", "afc", "al", "nl": ["north", "south", "east", "west", "central"].contains(word) // "NFC North Packers"
        case "christmas", "thanksgiving", "opening": word == "day"
        case "play": word == "in" // "Play-In Bulls"
        case "in": word == "canada" // "Hockey Night in Canada Stars"
        case "bowl": word.allSatisfy("ivxlcdm".contains) // "Super Bowl LXI Eagles"
        default: false
        }
    }

    /// Whether a word goes on with the time before it: "1 PM", "7:30 ET", "7 p.m. EST".
    static func isPartOfTime(_ word: Substring, after before: Substring?) -> Bool {
        guard let before else { return false }
        let isAfterNumber = before.first?.isASCIIDigit == true
        if word == "am" || word == "pm" { return isAfterNumber }
        return timeZones.contains(word) && (isAfterNumber || before == "am" || before == "pm")
    }

    /// Without those written out, which are schools too: "7:00 PM Pacific Tigers", "8 p.m. Eastern Eagles".
    static let timeZones: Set<Substring> = [
        "et", "est", "edt", "ct", "cst", "cdt", "mt", "mst", "mdt", "pt", "pst", "pdt", "gmt", "utc", "bst",
    ]

    /// Words of titles, harmless beside a place, that before a nickname can be another team or its code: "USA Jaguars" are
    /// South Alabama's.
    static let teamWords: Set<Substring> = ["et", "sc", "fc", "cf", "usa", "sec", "acc", "big"]

    /// Words that end the name of a school.
    static let schoolWords: Set<Substring> = ["state", "st", "tech"]

    /// Words that stand before a nickname and are no place: "Monday Night Giants at Cowboys", "ESPN+ Stars vs Lightning".
    private static let wordsBeforeNicknames: Set<Substring> = [
        "night", "morning", "afternoon", "evening", "tonight", "today", "tomorrow", "primetime", "next", "upcoming", "showcase",
        "matchup", "kickoff", "coverage", "feed", "home", "away", "road", "your", "channel", "event", "stream", "series",
        "round", "bowl", "classic", "rivalry", "opener", "opening", "conference", "division", "championship", "quarterfinal",
        "quarterfinals", "semifinal", "semifinals", "regular", "exhibition", "doubleheader", "encore", "rerun", "replay",
        "spanish", "english", "french", "espanol", "against", "contra", "contre", "with", "from", "between", "featuring",
        "host", "hosts", "visit", "visits", "face", "faces", "battle", "battles", "play", "plays", "meet", "meets",
        "plus", "network", "sports", "deportes", "video", "pass", "zone", "radio", "local", "alternate", "extra", "bonus", "ticket",
        "center", "innings", "league", "unlimited", "unltd", "unlmtd",
        // Not "super": "Lucknow Super Giants".
        "card", "wildcard", "divisional", "postseason", "training", "alcs", "nlcs", "alds", "nlds", "elimination", "pennant",
        "qualifier", "tournament", "cup", "nfc", "afc", "nl", "wcf", "ecf", "star",
        "thanksgiving", "christmas", "holiday", "eve", "winter", "heritage", "special", "weekend", "weekday", "midnight", "noon",
        "wk", "gm", "games", "now", "tbd",
        "hosting", "visiting", "y", "seven", "stadium", "arena", "main", "simulcast", "broadcast", "telecast", "presents", "pregame",
        "postgame", "condensed", "highlights", "full", "repeat", "premiere", "multi", "backup", "raw", "vip", "ppv", "snf", "mnf",
        "tnf", "hevc", "hdr", "fps", "tv", "net", "of", "to", "los", "les", "en", "vivo", "esp", "es",
        "nesn", "sportsnet", "dazn", "netflix", "spectrum", "bally", "fanduel", "masn", "nbcsn", "action", "sport", "fubo", "hulu",
        "sling", "directv", "youtube", "tubi", "roku", "viaplay", "eurosport", "sny", "yes", "msg", "bsn", "rsn", "tsn", "rds",
        "tva", "wgn", "sky", "itv", "bbc", "cbc", "ctv", "hbo", "accnx", "app",
    ]

    /// By the place in the full name. Forms that are its beginning or some of its letters need no line.
    private static let otherCityNames: [String: Set<Substring>] = [
        "la": ["angeles"], "los angeles": ["anaheim"], "philadelphia": ["philly"], "indianapolis": ["indy"], "indiana": ["indy"],
        "cincinnati": ["cincy"], "jacksonville": ["jax"], "minnesota": ["minny", "minneapolis", "mpls"], "new orleans": ["nola"],
        "washington": ["dc"], "san francisco": ["frisco"], "baltimore": ["bmore"],
        "vegas": ["lv"], "st louis": ["saint"], "sacramento": ["sacto"], "new york": ["nyc"],
    ]
    /// The same cities as single words, with the initials of New York; and those of several words.
    static let cityWords: Set<Substring> = Set(
        otherCityNames.values.joined() + otherCityNames.keys.filter { !$0.contains(" ") }.map { $0[...] } + ["ny"]
    )
    static let longCityNames: [[Substring]] = otherCityNames.keys.filter { $0.contains(" ") }.map(\.sportsWords)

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
