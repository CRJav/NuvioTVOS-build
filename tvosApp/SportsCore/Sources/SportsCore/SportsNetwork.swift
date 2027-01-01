import Foundation

/// Words that name a network in a channel's name: side by side, and not followed by certain others ("ESPN", but not
/// "ESPN Deportes").
struct SportsNetworkPattern: Hashable {
    let words: [Substring]
    let notFollowedBy: Set<Substring>
    /// Whether any word that begins with the first one will do.
    let isFirstWordOpen: Bool

    init(_ text: String, notFollowedBy: Set<Substring> = [], isFirstWordOpen: Bool = false) {
        words = text.sportsWords
        self.notFollowedBy = notFollowedBy
        self.isFirstWordOpen = isFirstWordOpen
    }

    func matches(_ title: SportsTitle) -> Bool {
        title.words.indices.contains { stands(in: title, at: $0) }
    }

    /// Every place of the pattern in a name.
    func places(in title: SportsTitle) -> [Range<Int>] {
        title.words.indices.filter { stands(in: title, at: $0) }.map { $0..<$0 + words.count }
    }

    private func stands(in title: SportsTitle, at index: Int) -> Bool {
        guard hasWords(in: title, at: index) else { return false }
        let end = index + words.count
        // "ESPN App 3" is the stream, "ESPN: App State at Marshall" is ESPN.
        if words.last == "app", title.gap(before: end - 1).contains(.sign) { return false }
        guard let next = title.word(at: end), notFollowedBy.contains(next) else { return true }
        return next == "app" && title.gap(before: end).contains(.sign)
    }

    private func hasWords(in title: SportsTitle, at index: Int) -> Bool {
        guard isFirstWordOpen else { return title.stands(words, at: index) }
        return title.words[index].hasPrefix(words[0]) && title.stands(Array(words.dropFirst()), at: index + 1)
    }
}

/// A network that shows a game, as ESPN names it, and how channels write it. ESPN's names are not channel names
/// ("CBSSN", "USA Net", "Tele").
struct SportsNetwork {
    let name: String
    let normalizedName: String
    let patterns: [SportsNetworkPattern]

    init(_ name: String) {
        self.name = name
        normalizedName = name.sportsNormalized
        if let known = Self.patterns[normalizedName] {
            patterns = known
        } else if Self.regional.matches(SportsTitle(name)) {
            patterns = Self.regionalPatterns
        } else {
            // A name that is not in the table stands for itself.
            patterns = normalizedName.isEmpty ? [] : [SportsNetworkPattern(normalizedName)]
        }
    }

    func matches(_ channelName: SportsTitle) -> Bool {
        patterns.contains { $0.matches(channelName) }
    }

    /// Where a channel's name holds the network, by any of its patterns.
    func places(in channelName: SportsTitle) -> [Range<Int>] {
        // Most names hold none: the cheap question first.
        matches(channelName) ? patterns.flatMap { $0.places(in: channelName) } : []
    }

    /// Whether the network is the local station of each city, where different cities see different games.
    var isLocal: Bool {
        ["abc", "cbs", "nbc", "fox", "cw"].contains(normalizedName)
    }

    /// Whether everybody sees the same one game at a time. Not so for local stations, MLB Network and streams.
    var hasSingleFeed: Bool {
        Self.singleFeed.contains(normalizedName)
    }

    /// Whether this is a streaming service with many games at the same time: its name does not tell which one is meant.
    var showsManyGames: Bool {
        Self.manyGames.contains(normalizedName)
    }

    /// Not Prime Video or Netflix, which show one game at a time.
    private static let manyGames: Set<String> = [
        "espn plus", "espn3", "espn app", "espn unltd", "espn unlmtd", "espn unlimited", "secn plus", "sec network plus", "accnx",
        "peacock", "paramount plus", "disney plus", "apple tv", "apple tv plus", "mls season pass", "nba league pass", "mlb tv", "nhl tv",
    ]

    private static let singleFeed: Set<String> = [
        "espn", "espn2", "espnu", "espnews", "fs1", "fs2", "sec network", "secn", "acc network", "accn", "big ten network",
        "btn", "cbs sports network", "cbssn", "tnt", "tbs", "trutv", "usa", "usa net", "usa network", "nfl network",
        "nfl net", "nba tv", "nhl network", "nhl net",
    ]

    /// CHSN in full: its first word is a city.
    private static let regional = SportsNetworkPattern("ch sports network", isFirstWordOpen: true)
    private static let regionalPatterns = [regional, SportsNetworkPattern("chsn")]

    /// The first words of all patterns; next to a team's place they are no part of a name. Without "red" (of "red
    /// zone"), which begins the nicknames of other teams: Red Sox, Red Wings, Red Bulls.
    static let firstWords: Set<Substring> = Set(
        (patterns.values.joined() + regionalPatterns).filter { !$0.isFirstWordOpen }.compactMap(\.words.first)
    ).subtracting(["red"])

    /// By ESPN's normalized name.
    private static let patterns: [String: [SportsNetworkPattern]] = {
        typealias Pattern = SportsNetworkPattern
        var table: [String: [Pattern]] = [
            "espn": [Pattern("espn", notFollowedBy: [
                "2", "u", "news", "deportes", "plus", "classic", "8", "bet", "xtra", "extra", "unltd", "unlmtd", "unlimited", "app",
            ])],
            "espn2": [Pattern("espn2"), Pattern("espn 2")],
            "espnu": [Pattern("espnu"), Pattern("espn u")],
            "espnews": [Pattern("espnews"), Pattern("espn news")],
            "espn deportes": [Pattern("espn deportes")],
            "espn plus": [Pattern("espn plus")],
            "abc": [Pattern("abc", notFollowedBy: ["news", "australia", "me", "kids", "family"])],
            "cbs": [Pattern("cbs", notFollowedBy: ["sports", "news", "reality", "justice"])],
            "nbc": [Pattern("nbc", notFollowedBy: ["sports", "news", "universo"])],
            "fox": [Pattern("fox", notFollowedBy: [
                "sports", "news", "business", "deportes", "soccer", "weather", "nation", "life", "crime", "kids", "one", "1", "2",
            ])],
            "cw": [Pattern("cw"), Pattern("the cw")],
            "fs1": [Pattern("fs1"), Pattern("fox sports 1")],
            "fs2": [Pattern("fs2"), Pattern("fox sports 2")],
            "fox deportes": [Pattern("fox deportes")],
            "nfl redzone": [Pattern("redzone"), Pattern("red zone")],
            "nba tv": [Pattern("nba tv")],
            // "TNT Sport(s)" is a British broadcaster.
            "tnt": [Pattern("tnt", notFollowedBy: ["sport", "sports"])],
            "tbs": [Pattern("tbs")],
            "trutv": [Pattern("trutv"), Pattern("tru tv")],
            "universo": [Pattern("universo")],
            "peacock": [Pattern("peacock")],
            "paramount plus": [Pattern("paramount plus"), Pattern("paramount")],
            "prime video": [Pattern("prime video"), Pattern("amazon prime"), Pattern("prime")],
            "nba league pass": [Pattern("nba league pass"), Pattern("league pass")],
            "mnmt": [Pattern("monumental")],
            "disney plus": [Pattern("disney plus")],
            "chsn": regionalPatterns,
        ]
        func add(_ names: [String], _ patterns: [Pattern]) {
            for name in names { table[name] = patterns }
        }
        add(["cbssn", "cbs sports network"], [
            Pattern("cbs sports network"), Pattern("cbssn"), Pattern("cbs sports", notFollowedBy: ["golazo", "hq"]),
        ])
        add(["cbs sports golazo", "golazo"], [Pattern("golazo")])
        add(["nfl net", "nfl network"], [Pattern("nfl network"), Pattern("nfl net")])
        add(["mlb network", "mlb net", "mlbn"], [Pattern("mlb network"), Pattern("mlbn")])
        add(["nhl network", "nhl net"], [Pattern("nhl network")])
        add(["usa net", "usa network"], [Pattern("usa network"), Pattern("usa net")])
        add(["tele", "telemundo"], [Pattern("telemundo")])
        add(["apple tv", "apple tv plus", "mls season pass"], [Pattern("apple tv"), Pattern("apple"), Pattern("mls season pass")])
        add(["btn", "big ten network"], [Pattern("big ten network"), Pattern("btn")])
        // Not followed by the name of their stream.
        let stream: Set<Substring> = ["plus", "extra", "app"]
        add(["sec network", "secn"], [Pattern("sec network", notFollowedBy: stream), Pattern("secn", notFollowedBy: stream)])
        add(["sec network plus", "secn plus"], [Pattern("sec network plus"), Pattern("secn plus")])
        add(["acc network", "accn"], [Pattern("acc network", notFollowedBy: stream), Pattern("accn", notFollowedBy: stream)])
        table["accnx"] = [Pattern("accnx"), Pattern("acc network extra"), Pattern("accn extra")]
        add(["bein sports", "bein"], [Pattern("bein sports"), Pattern("bein")])
        add(["marquee", "marquee sports network"], [Pattern("marquee")])
        return table
    }()
}
