import Foundation

/// The name of a channel or the title of a programme, read once into the words that are compared.
struct SportsTitle {
    /// As many Unicode scalars of a text as are read. A listing of several games is longer than a subtitle, which has 200 at
    /// most; a broken guide can hold any length. Not counted in characters, as one of them can be endless.
    static let maxLength = 500
    /// As many letters in a row are read as one word of initials; a broken title can hold hundreds.
    static let maxInitials = 8

    /// The text, shortened to what is read.
    let text: String
    /// The words of `sportsNormalized`.
    let words: [Substring]
    /// For each word, what stands between it and the word before, and what follows the last word.
    private let gaps: [SportsWordGap]

    init(_ text: String) {
        var gaps: [SportsWordGap] = []
        let scalars = text.unicodeScalars
        let end = scalars.index(scalars.startIndex, offsetBy: Self.maxLength, limitedBy: scalars.endIndex)
        self.text = end.map { String(scalars[..<$0]) } ?? text
        words = self.text.sportsNormalizedText(gaps: &gaps).sportsWords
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

    /// The word that ends at `index`, and where it begins. Initials are one word: "N.Y.", "N. Y.", "9:30P.M.". A time before
    /// them is none of them: "1 p.m. N.Y. Giants".
    func wholeWord(endingAt index: Int) -> (word: Substring, start: Int) {
        guard isInitial(index) else { return (words[index], index) }
        var start = index
        while index - start + 1 < Self.maxInitials, continuesInitials(at: start) { start -= 1 }
        if words[start] == "m", start > 0, gaps[start] == .dot, words[start - 1].first?.isASCIIDigit == true,
           ["a", "p"].contains(words[start - 1].drop(while: \.isASCIIDigit)) { start -= 1 }
        return (start == index ? words[index] : Substring(words[start...index].joined()), start)
    }

    /// The word that begins at `index`, and where it ends.
    func wholeWord(startingAt index: Int) -> (word: Substring, end: Int) {
        var found = (word: words[index], end: index)
        var end = index + 1
        // One more than the initials, for the number of a time.
        while end < words.count, end - index <= Self.maxInitials, words[end].count == 1, !hasBreakBeyondDot(before: end) {
            let whole = wholeWord(endingAt: end)
            if whole.start == index { found = (whole.word, end) }
            end += 1
        }
        return found
    }

    /// Whether the letter at `index` can be one of several initials. One between two teams is none: "Rangers v. N.Y. Giants".
    private func isInitial(_ index: Int) -> Bool {
        words[index].count == 1 && !words[index].allSatisfy(\.isASCIIDigit)
            && !(["v", "x"].contains(words[index]) && !gaps[index].contains(.dot))
    }

    /// Whether the initial at `index` belongs to one before it.
    private func continuesInitials(at index: Int) -> Bool {
        index > 0 && !hasBreakBeyondDot(before: index) && isInitial(index - 1) && !endsTime(at: index - 1)
    }

    /// Whether more initials stand in a row than are read as one word. Such a text is broken and can't be sure of anything.
    var hasLongInitials: Bool {
        var length = 0
        for index in words.indices {
            length = !isInitial(index) ? 0 : continuesInitials(at: index) ? length + 1 : 1
            if length > Self.maxInitials { return true }
        }
        return false
    }

    /// Whether the "No." of a number stands at `index`: "No. 23".
    func isNumberMark(at index: Int) -> Bool {
        words[index] == "no" && index + 1 < words.count && isNumber(at: index + 1) && !hasBreakBeyondDot(before: index + 1)
    }

    /// Whether the word at `index` is a number or begins with one: "7", "25th", "1PM", "1080i".
    func isNumber(at index: Int) -> Bool {
        words[index].first?.isASCIIDigit == true
    }

    /// Whether the "m" of "1 p.m." or "1P.M." stands at `index`.
    private func endsTime(at index: Int) -> Bool {
        guard words[index] == "m", index > 0, !hasBreakBeyondDot(before: index) else { return false }
        let before = words[index - 1]
        if before.count > 1 { return before.first?.isASCIIDigit == true && ["a", "p"].contains(before.drop(while: \.isASCIIDigit)) }
        return ["a", "p"].contains(before) && index > 1 && !hasBreakBeyondDot(before: index - 1) && isNumber(at: index - 2)
    }

    /// The whole word before the one at `index`; nil when a sign parts them.
    func wordBefore(_ index: Int) -> Substring? {
        index > 0 && !gaps[index].contains(.sign) ? wholeWord(endingAt: index - 1).word : nil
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
        hasSeparatorWord || hasLeagueNumber
    }

    /// Whether "@", "vs", "v" or "at" stands in the text as a word.
    var hasSeparatorWord: Bool {
        text.split(whereSeparator: \.isWhitespace).contains { Self.separators.contains($0.lowercased()) }
    }

    /// Whether a mark of a game stands in the text, also with a sign at it: "|vs|", "(at Packers)", "@Packers", "PHI@ARI".
    /// Not a part of another word ("AT&T", "DE-AT"), the country "AT:", a picture rate ("@60fps") or a time ("@8PM").
    var hasGameMark: Bool {
        if hasSeparatorWord || words.contains("vs") || words.contains("versus") { return true }
        return text.split(whereSeparator: \.isWhitespace).contains { part in
            guard let sign = part.lastIndex(of: "@") else {
                return part.drop { !$0.isLetter && !$0.isNumber }.lowercased() == "at"
            }
            let letters = part[sign...].filter(\.isLetter).lowercased()
            return !part[sign...].contains(where: \.isNumber) || (letters.count > 2 && letters != "fps")
        }
    }

    /// Whether the text begins with a league and a number: "NCAAB 016:".
    var hasLeagueNumber: Bool {
        text.contains(":") && text.contains(Self.leagueNumber)
    }

    /// Whether a date with a time stands in the text: "11.21 12:00PM".
    var hasDateAndTime: Bool {
        text.contains(":") && text.contains(".") && text.contains(Self.dateAndTime)
    }

    /// Whether a channel is a provider's listing for one event: a numbered name ("ESPN UNLTD 003: ..."), a date with a
    /// time ("11.21 12:00PM"), or a pairing. It names its own programme, so its network says nothing about a game.
    var isEventListing: Bool {
        // All of these but a pairing hold a colon.
        (text.contains(":") && text.contains(Self.numberedName)) || hasDateAndTime || hasMatchupShape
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
