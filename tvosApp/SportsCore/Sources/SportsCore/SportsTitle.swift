import Foundation

/// The name of a channel or the title of a programme, read once into the words that are compared.
struct SportsTitle {
    let text: String
    /// The words of `sportsNormalized`.
    let words: [Substring]
    /// For each word, what stands between it and the word before.
    private let gaps: [SportsWordGap]

    init(_ text: String) {
        var gaps: [SportsWordGap] = []
        self.text = text
        words = text.sportsNormalizedText(gaps: &gaps).sportsWords
        self.gaps = gaps
    }

    /// Whether a sign stands between the word at `index` and the one before it.
    func hasBreak(before index: Int) -> Bool {
        gaps[index] != .space
    }

    func gap(before index: Int) -> SportsWordGap {
        gaps[index]
    }

    func word(at index: Int) -> Substring? {
        words.indices.contains(index) ? words[index] : nil
    }

    func contains(_ wanted: [Substring]) -> Bool {
        words.indices.contains { stands(wanted, at: $0) }
    }

    func stands(_ wanted: [Substring], at index: Int) -> Bool {
        guard let first = wanted.first, words.indices.contains(index), words[index] == first else { return false }
        return index + wanted.count <= words.count && words[index..<index + wanted.count].elementsEqual(wanted)
    }

    /// Every place of `wanted` as whole words, side by side.
    func places(of wanted: [Substring]) -> [Range<Int>] {
        words.indices.filter { stands(wanted, at: $0) }.map { $0..<$0 + wanted.count }
    }
}

// MARK: - Channels named after one event

extension SportsTitle {
    /// Whether the text names one pairing: a league with a number ("NCAAB 016:"), or "@", "vs", "v", "at" as a word.
    /// "NHL Network" and "ESPN+" do not.
    var hasMatchupShape: Bool {
        text.split(whereSeparator: \.isWhitespace).contains { Self.separators.contains($0.lowercased()) }
            || (text.contains(":") && text.contains(Self.leagueNumber))
    }

    /// Whether a channel is a provider's listing for one event: a numbered name ("ESPN UNLTD 003: ..."), a date with a
    /// time ("11.21 12:00PM"), or a pairing. It names its own programme, so its network says nothing about a game.
    var isEventListing: Bool {
        // The other two shapes hold a colon.
        (text.contains(":") && (text.contains(Self.numberedName) || (text.contains(".") && text.contains(Self.dateAndTime))))
            || hasMatchupShape
    }

    /// Whether this is one of the "ESPN UNLTD nnn:" channels.
    var isESPNUnlimited: Bool {
        words.count > 1 && words[0] == "espn" && ["unltd", "unlmtd", "unlimited"].contains(words[1])
    }

    /// Whether several games are listed: "A vs. B • C vs. D".
    var listsSeveralGames: Bool {
        text.contains("•") || words.count { $0 == "vs" } > 1
    }

    /// Whether " - ", "/", "," or " & " may part two teams.
    var hasTeamSeparator: Bool {
        text.contains("/") || text.contains(",")
            || text.split(whereSeparator: \.isWhitespace).dropFirst().dropLast().contains { ["-", "–", "—", "&"].contains($0) }
    }

    private static let separators: Set<String> = ["@", "vs", "vs.", "v", "at"]

    // Kept, not made anew for each title: a pattern is compiled at its first use.
    private static let leagueNumber = #/^\s*(?:NCAAB|NCAAF|NFL|NBA|NHL|MLB|WNBA|MLS|EPL|UFC)\s+\d{2,}\s*:/#.ignoresCase()
    private static let numberedName = #/^\s*[A-Za-z0-9][A-Za-z0-9+.\- ]{0,24}?[\s\-]\d{2,4}\s*:/#
    private static let dateAndTime = #/\d{1,2}\.\d{1,2}\s+\d{1,2}:\d{2}/#
}
