import Foundation

/// The name of a channel or the title of a programme, read once into the words that are compared.
struct SportsTitle {
    let text: String
    /// The words of `sportsNormalized`.
    let words: [Substring]
    /// For each word, what stands between it and the word before, and what follows the last word.
    private let gaps: [SportsWordGap]

    init(_ text: String) {
        var gaps: [SportsWordGap] = []
        self.text = text
        words = text.sportsNormalizedText(gaps: &gaps).sportsWords
        self.gaps = gaps
    }

    /// Whether more than a space stands between the word at `index` and the one before it.
    func hasBreak(before index: Int) -> Bool {
        !gaps[index].isSubset(of: .space)
    }

    /// The same, but the dot of a short form is no break: "W. Virginia", "vs. Houston".
    func hasBreakBeyondDot(before index: Int) -> Bool {
        !gaps[index].isSubset(of: [.space, .dot])
    }

    /// What stands before the word at `index`; at `words.count`, what follows the last word.
    func gap(before index: Int) -> SportsWordGap {
        gaps[index]
    }

    func word(at index: Int) -> Substring? {
        words.indices.contains(index) ? words[index] : nil
    }

    /// The word that ends at `index`, and where it begins. Initials are one word: "N.Y.", "N. Y.", "9:30P.M.".
    func wholeWord(endingAt index: Int) -> (word: Substring, start: Int) {
        // "Rangers v. N.Y. Giants": a letter between two teams is no initial.
        func isInitial(_ index: Int) -> Bool {
            words[index].count == 1 && !words[index].allSatisfy(\.isASCIIDigit)
                && !(["v", "x"].contains(words[index]) && !gaps[index].contains(.dot))
        }
        guard isInitial(index) else { return (words[index], index) }
        var start = index
        while start > 0, !hasBreakBeyondDot(before: start), isInitial(start - 1) { start -= 1 }
        if words[start] == "m", start > 0, gaps[start] == .dot, words[start - 1].first?.isASCIIDigit == true,
           ["a", "p"].contains(words[start - 1].drop(while: \.isASCIIDigit)) { start -= 1 }
        return (start == index ? words[index] : Substring(words[start...index].joined()), start)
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
