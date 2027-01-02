import Foundation

/// Takes scores out of the names of channels: "LIVE SCORE 21-14 | NFC Div. Eagles at Cardinals".
public enum SportsNameScores {
    /// The name without the numbers that can be a score, and exactly the same name when it has none. What is not clearly
    /// harmless goes. Empty when no letter and no number is left.
    /// - Parameter game: Its team words tell "PHI 21" from "ESPN 21"; without it the other rules hold.
    public static func removed(from name: String, game: SportsGame? = nil) -> String {
        var reading = SportsNameNumbers(name)
        // One number is no pair.
        guard reading.hasSeveralNumbers else { return name }
        reading.judge(teamWords: game.map(teamWords) ?? [])
        return reading.cleaned()
    }

    private static func teamWords(of game: SportsGame) -> Set<Substring> {
        let competition = SportsCompetition(leagueKey: game.leagueKey)
        return game.competitors.reduce(into: []) { words, team in
            let forms = SportsTeamForms(team, in: competition)
            words.formUnion(forms.ownWords)
            words.formUnion(forms.cityNames)
        }
    }
}

/// A name as words, numbers and what stands between them, and what each number is. Everything is read from left to right
/// without going back further than the neighbours: a name can have any length.
private struct SportsNameNumbers {
    private struct Token {
        /// Small letters without accents, or the digits 0-9.
        var text: String
        let isNumber: Bool
        var range: Range<String.Index>
    }

    private enum Verdict {
        /// Part of a word: "4K", "ESPN2".
        case word
        /// Nothing explains it yet.
        case open
        case harmless
        /// A channel number, unless one other number is left that nothing explains: "Packers 21 | Lions 14".
        case harmlessButForOne
        /// The same with any other number: "NFL 21 Eagles 14 Cardinals".
        case harmlessIfAlone
        /// A channel number with a plain word behind it, unless a number is left that nothing explains: "NFL 21 Cards 14 Eagles".
        case harmlessIfAllExplained
        case score
    }

    private let name: String
    private var tokens: [Token] = []
    /// What stands before each token, and after the last one: one sign for all of a kind, every space as " ".
    private var gaps: [[Unicode.Scalar]] = [[]]
    private var verdicts: [Verdict] = []
    /// The numbers and the month of a date with a day. A year alone is none.
    private var isDate: [Bool] = []
    private var teamWords: Set<Substring> = []

    var hasSeveralNumbers: Bool { tokens.lazy.filter(\.isNumber).prefix(2).count == 2 }

    // MARK: Reading

    private enum Sign {
        case digits(String)
        case letters(String)
        case space
        case mark(Unicode.Scalar)
        /// Not seen, or part of the sign before it: accents, "zero width" signs.
        case nothing
    }

    init(_ name: String) {
        self.name = name
        let scalars = name.unicodeScalars
        for index in scalars.indices {
            let next = scalars.index(after: index)
            switch Self.sign(scalars[index]) {
            case .digits(let text): add(text, isNumber: true, index..<next)
            case .letters(let text): add(text, isNumber: false, index..<next)
            case .space: gaps[gaps.count - 1].append(" ")
            case .mark(let mark): gaps[gaps.count - 1].append(mark)
            case .nothing:
                if let last = tokens.last, last.range.upperBound == index { tokens[tokens.count - 1].range = last.range.lowerBound..<next }
            }
        }
        verdicts = tokens.map { $0.isNumber ? .open : .word }
        isDate = tokens.map { _ in false }
    }

    private mutating func add(_ text: String, isNumber: Bool, _ range: Range<String.Index>) {
        // Without a copy of the last token, which would make every addition as long as its text.
        if tokens.last?.isNumber == isNumber, tokens.last?.range.upperBound == range.lowerBound {
            tokens[tokens.count - 1].text += text
            tokens[tokens.count - 1].range = tokens[tokens.count - 1].range.lowerBound..<range.upperBound
        } else {
            tokens.append(Token(text: text, isNumber: isNumber, range: range))
            gaps.append([])
        }
    }

    private static func sign(_ scalar: Unicode.Scalar) -> Sign {
        switch scalar {
        case "a"..."z": return .letters(String(scalar))
        case "A"..."Z": return .letters(String(scalar).lowercased())
        case "0"..."9": return .digits(String(scalar))
        case " ": return .space
        case "−", "⁻", "₋", "⁃", "~", "∼", "-": return .mark("-")
        case "：", "∶", "꞉", "︰", "ː": return .mark(":")
        case "¦", "‖", "│", "┃", "❘", "∣", "ǀ", "｜": return .mark("|")
        case "·", "●", "▪", "◦", "‣", "∙", "⋅", "・", ";", "；": return .mark("•")
        case "／", "⁄", "∕", "\\": return .mark("/")
        case "．", "․": return .mark(".")
        case "＃", "№": return .mark("#")
        case "，", "、": return .mark(",")
        default: break
        }
        if scalar.isASCII { return scalar.properties.isWhitespace ? .space : scalar.value < 32 ? .nothing : bracket(scalar) }
        let properties = scalar.properties
        if properties.numericType != nil {
            // "²", "２", "⑭"; a fraction is a number too.
            let value = properties.numericValue ?? 1
            return .digits(value >= 0 && value < 1e9 && value == value.rounded() ? String(Int(value)) : "1")
        }
        if properties.isWhitespace { return .space }
        switch properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format, .control: return .nothing
        case .dashPunctuation: return .mark("-")
        default: break
        }
        if properties.isAlphabetic {
            // "ᴾᴹ" and "ＰＭ" are "pm", "é" is "e".
            let plain = String(scalar).decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars
                .filter { $0.properties.isAlphabetic && $0.properties.generalCategory != .nonspacingMark }
            return .letters(plain.isEmpty ? String(scalar) : String(String.UnicodeScalarView(plain)))
        }
        return bracket(scalar)
    }

    private static func bracket(_ scalar: Unicode.Scalar) -> Sign {
        switch scalar.properties.generalCategory {
        case .openPunctuation: .mark("(")
        case .closePunctuation: .mark(")")
        default: .mark(scalar)
        }
    }

    // MARK: Neighbours

    private func isNumber(_ index: Int) -> Bool { tokens.indices.contains(index) && tokens[index].isNumber }
    private func isOpen(_ index: Int) -> Bool { isNumber(index) && verdicts[index] == .open }
    private func isGluedBefore(_ index: Int) -> Bool { index > 0 && gaps[index].isEmpty }
    private func isGluedAfter(_ index: Int) -> Bool { index + 1 < tokens.count && gaps[index + 1].isEmpty }
    private func isOnlySpace(_ gap: Int) -> Bool { gaps[gap].allSatisfy { $0 == " " } }

    /// The value of a number of one or two digits.
    private func small(_ index: Int) -> Int? {
        isNumber(index) && tokens[index].text.count <= 2 ? Int(tokens[index].text) : nil
    }

    /// The one sign that joins two numbers without a space.
    private func tightSign(before index: Int) -> Unicode.Scalar? {
        isNumber(index - 1) && isNumber(index) && gaps[index].count == 1 && gaps[index][0] != " " ? gaps[index][0] : nil
    }

    /// The whole word before a number ("espn2"); nil when there is only a number.
    private func wordBefore(_ index: Int) -> Substring? {
        guard index > 0, !isGluedBefore(index) else { return nil }
        var start = index - 1
        while isGluedBefore(start) { start -= 1 }
        return word(start..<index)
    }

    private func wordAfter(_ index: Int) -> Substring? {
        guard index + 1 < tokens.count, !isGluedAfter(index) else { return nil }
        var end = index + 1
        while isGluedAfter(end) { end += 1 }
        return word(index + 1..<end + 1)
    }

    private func word(_ range: Range<Int>) -> Substring? {
        guard range.count > 1 || !tokens[range.lowerBound].isNumber else { return nil }
        return Substring(tokens[range].map(\.text).joined())
    }

    // MARK: Judging

    mutating func judge(teamWords: Set<Substring>) {
        self.teamWords = teamWords
        judgeNumbersOfTheirOwn()
        judgeDates()
        judgeTimes()
        judgeGluedNumbers()
        judgeMonths()
        // Again for the times behind "Jan 10".
        judgeTimes()
        judgeNumbersAfterWords()
        judgePairs()
        judgeTheRest()
    }

    /// Years and other long numbers, "05".
    private mutating func judgeNumbersOfTheirOwn() {
        for index in tokens.indices where tokens[index].isNumber {
            let text = tokens[index].text
            if text.count >= 4 {
                verdicts[index] = .harmless
                // "2026-27"
                if isYear(index), let sign = tightSign(before: index + 1), sign == "-" || sign == "/", !isGluedAfter(index + 1),
                   tokens[index + 1].text.count == 2, let year = Int(text), small(index + 1) == (year + 1) % 100 {
                    verdicts[index + 1] = .harmless
                }
            } else if text.count >= 2, text.first == "0" {
                verdicts[index] = .harmless
            }
        }
    }

    private func isYear(_ index: Int) -> Bool {
        isNumber(index) && tokens[index].text.count == 4 && (1900...2099).contains(Int(tokens[index].text) ?? 0)
    }

    private func isDayAndMonth(_ first: Int, _ second: Int) -> Bool {
        guard let a = small(first), let b = small(second) else { return false }
        return (1...12).contains(a) && (1...31).contains(b) || (1...31).contains(a) && (1...12).contains(b)
    }

    /// "1.1", "12/28", "2026-01-31", "24/7".
    private mutating func judgeDates() {
        for index in tokens.indices where tokens[index].isNumber && !isGluedBefore(index) {
            guard let sign = tightSign(before: index + 1), ["-", "/", "."].contains(sign), tightSign(before: index) != sign else { continue }
            var last = index + 1
            if tightSign(before: index + 2) == sign {
                last = index + 2
                let isYearLast = isYear(last) || tokens[last].text.count == 2
                guard isYearLast && isDayAndMonth(index, index + 1)
                    || (isYear(index) || tokens[index].text.count == 2) && isDayAndMonth(index + 1, last) else { continue }
            } else {
                guard sign != "-", isDayAndMonth(index, last) || sign == "/" && small(index) == 24 && small(last) == 7 else { continue }
            }
            let isStamp = last == index + 2 && isYear(index) && judgeStampTime(after: last)
            guard tightSign(before: last + 1) != sign, isStamp || !isGluedAfter(last) else { continue }
            for part in index...last {
                verdicts[part] = .harmless
                isDate[part] = small(index) != 24
            }
            if isDate[last] { markYear(after: last) }
        }
    }

    /// The "T18:30" or "T18:30:15" of "2026-12-31T18:30".
    private mutating func judgeStampTime(after day: Int) -> Bool {
        let hour = day + 2
        guard isNumber(hour), tokens[day + 1].text == "t", isGluedAfter(day), isGluedAfter(day + 1),
              tightSign(before: hour + 1) == ":", let hours = small(hour), hours <= 24, let minutes = small(hour + 1), minutes <= 59
        else { return false }
        setHarmless(hour...hour + 1)
        if tightSign(before: hour + 2) == ":", let seconds = small(hour + 2), seconds <= 59 { setHarmless(hour + 2...hour + 2) }
        return true
    }

    /// The year of "12/28 2026" and "Jan 10, 2026".
    private mutating func markYear(after index: Int) {
        if isYear(index + 1), gaps[index + 1].allSatisfy({ [" ", ",", ".", "-", "/"].contains($0) }) { isDate[index + 1] = true }
    }

    private static let months: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
    ]

    /// "Jan 10", "10 January", "10-Jan-2026". Not a day that is joined to another number: "Jan 21-14".
    private mutating func judgeMonths() {
        let pairs = pairs()
        let isSecond = isSecond(in: pairs)
        func isDay(_ index: Int) -> Bool { small(index).map((1...31).contains) == true }
        func isBeside(_ gap: Int) -> Bool {
            gaps[gap] == ["-"] || gaps[gap] == ["/"] || gaps[gap].allSatisfy { $0 == " " || $0 == "." }
        }
        for index in tokens.indices where Self.months.contains(tokens[index].text) && !teamWords.contains(Substring(tokens[index].text)) {
            let after = index + 1, before = index - 1
            if isDay(after), isBeside(after), !isGluedAfter(after), tightSign(before: after + 1) == nil || isYear(after + 1),
               isApart(after, in: pairs) {
                setHarmless(after...after)
                isDate[after] = true
                markYear(after: after)
            } else if isDay(before), isBeside(index), !isGluedBefore(before), tightSign(before: before) == nil,
                      !isSecond[before] || isNumber(before - 1) && isOnlySpace(before) {
                setHarmless(before...before)
                isDate[before] = true
                isDate[index] = true
                markYear(after: index)
            }
        }
    }

    /// Whether "h:mm" begins at `index`, or "h.mm" with a dot as the sign.
    private func isClock(_ index: Int, latest: Int = 24, sign: Unicode.Scalar = ":") -> Bool {
        guard let hour = small(index), hour <= latest, tightSign(before: index + 1) == sign, tokens[index + 1].text.count == 2,
              let minute = small(index + 1) else { return false }
        return minute <= 59 && !isGluedBefore(index) && tightSign(before: index) != sign
    }

    private enum ClockWord { case half, zone }

    /// "PM", "p.m.", "7:30p", or a time zone, "20:45h" and "20:45 Uhr", as the word at `index`.
    private func clockWord(at index: Int) -> ClockWord? {
        guard index < tokens.count, !tokens[index].isNumber, isOnlySpace(index) else { return nil }
        let text = tokens[index].text
        if text == "a" || text == "p" {
            if gaps[index + 1] == ["."], index + 1 < tokens.count, tokens[index + 1].text == "m", !isGluedAfter(index + 1) { return .half }
            return gaps[index].isEmpty && !isGluedAfter(index) ? .half : nil
        }
        guard !isGluedAfter(index) else { return nil }
        if text == "am" || text == "pm" { return .half }
        if text == "uhr" || text == "h" && gaps[index].isEmpty { return .zone }
        return SportsTeamForms.timeZones.contains(Substring(text)) || text == "cet" || text == "cest" ? .zone : nil
    }

    private mutating func judgeTimes() {
        for index in tokens.indices where tokens[index].isNumber {
            if isClock(index) {
                let word = clockWord(at: index + 2)
                guard word != nil || !isGluedAfter(index + 1) else { continue }
                let hasZero = tokens[index + 1].text.first == "0" || tokens[index].text.count == 2 && tokens[index].text.first == "0"
                let isAfterDate = index > 0 && isDate[index - 1] && gaps[index].allSatisfy { $0 == " " || $0 == "," }
                guard word != nil || hasZero || isAfterDate || verdicts[index] == .harmless && verdicts[index + 1] == .harmless else { continue }
                setHarmless(index...index + 1)
                judgeStartOfRange(before: index, hasWord: word != nil)
                if tightSign(before: index + 2) == "-", isClock(index + 2) { setHarmless(index + 2...index + 3) }
            } else if isClock(index, latest: 12, sign: "."), clockWord(at: index + 2) == .half {
                setHarmless(index...index + 1)
                judgeStartOfRange(before: index, hasWord: true)
            } else if let hour = small(index), (1...12).contains(hour), !isGluedBefore(index), tightSign(before: index) != ":",
                      clockWord(at: index + 1) == .half {
                setHarmless(index...index)
                judgeStartOfRange(before: index, hasWord: true)
            }
        }
    }

    /// The "1:30" of "1:30 - 4 PM" and the "1" of "1-4 PM".
    private mutating func judgeStartOfRange(before index: Int, hasWord: Bool) {
        guard isNumber(index - 1), gaps[index].contains("-"), gaps[index].allSatisfy({ $0 == "-" || $0 == " " }) else { return }
        let isTight = gaps[index].count == 1
        if index > 1, isClock(index - 2, latest: isTight ? 24 : 12) || hasWord && isClock(index - 2, latest: 12, sign: ".") {
            if isTight || hasWord { setHarmless(index - 2...index - 1) }
        } else if isTight, hasWord, let hour = small(index - 1), (1...12).contains(hour), !isGluedBefore(index - 1),
                  tightSign(before: index - 1) == nil {
            setHarmless(index - 1...index - 1)
        }
    }

    private mutating func setHarmless(_ range: ClosedRange<Int>) {
        for index in range { verdicts[index] = .harmless }
    }

    /// A number in a word is none, but for "PHI21", "21PHI", "21pts", "PHI21-14ARI" and "21x14".
    private mutating func judgeGluedNumbers() {
        var isInTightPair = tokens.map { _ in false }
        for index in tokens.indices {
            if let partner = tightPartner(of: index) {
                isInTightPair[index] = true
                isInTightPair[partner] = true
            }
        }
        let glued = tokens.indices.filter { isOpen($0) && (isGluedBefore($0) || isGluedAfter($0)) && !isBareBesideWord($0) }
        for index in glued where !isInTightPair[index] { verdicts[index] = .word }
        // The 2 of "ESPN2:21-14" has no part in the pair.
        let pairs = pairs()
        let isSecond = isSecond(in: pairs)
        for index in glued where pairs[index] == nil && !isSecond[index] { verdicts[index] = .word }
    }

    /// The number joined to an open one without a space: "21-14", "21:14", "21x14". Also "21x 14", when neither is in a word.
    private func tightPartner(of index: Int) -> Int? {
        guard isOpen(index) else { return nil }
        if let sign = tightSign(before: index + 1) {
            return (sign == "-" || sign == ":") && isOpen(index + 1) && !isMeasure(index + 1) ? index + 1 : nil
        }
        guard let partner = partner(of: index), partner == index + 2, !isMeasure(partner),
              isGluedAfter(index) && isGluedAfter(index + 1) || !isGluedBefore(index) && !isGluedAfter(partner) else { return nil }
        return partner
    }

    private func isTeamWord(_ index: Int) -> Bool { teamWords.contains(Substring(tokens[index].text)) }

    /// "PHI21", "21PHI", "21pts".
    private func isBareBesideWord(_ index: Int) -> Bool {
        if isGluedBefore(index) { return isTeamWord(index - 1) }
        return isGluedAfter(index) && !isMeasure(index) && (isTeamWord(index + 1) || isBeforePoints(index))
    }

    /// "21pts", "21 points".
    private func isBeforePoints(_ index: Int) -> Bool {
        index + 1 < tokens.count && ["pt", "pts", "points"].contains(tokens[index + 1].text) && isOnlySpace(index + 1)
            && !isGluedAfter(index + 1)
    }

    /// "4K", "1080p", "2nd", "49ers": not the end of a score, also behind a dash.
    private func isMeasure(_ index: Int) -> Bool {
        guard isGluedAfter(index) else { return false }
        let digits = tokens[index].text
        switch tokens[index + 1].text {
        case "k": return ["2", "4", "8"].contains(digits)
        case "p", "i": return digits.count > 2
        case "fps", "hz": return digits.count > 1
        case "st", "nd", "rd", "th", "s", "ers": return true
        default: return false
        }
    }

    /// Whether what stands between two numbers can join them to a score. What parts a name does not: "ESPN 8: 21", "8 | 21".
    private func isJoined(_ gap: Int) -> Bool {
        let marks = gaps[gap]
        if marks.isEmpty || marks.contains(where: { $0 == "(" || $0 == ")" || $0 == "#" }) { return false }
        if marks.contains(where: { $0 == "|" || $0 == "•" }) { return marks.count == 1 }
        // "41.2" is a channel, "21.14" can be a score.
        if marks.contains(".") { return marks.count == 1 && tokens[gap].text.count > 1 }
        return !(marks.first == ":" && marks.count > 1 && marks[1] == " ")
    }

    private static let joiningWords: Set<String> = ["to", "x", "v", "vs", "at", "a"]

    /// The open number that makes a pair with an open one: the next, or the one after "to".
    private func partner(of index: Int) -> Int? {
        guard isOpen(index) else { return nil }
        if isOpen(index + 1) { return isJoined(index + 1) ? index + 1 : nil }
        guard isOpen(index + 2), !tokens[index + 1].isNumber, Self.joiningWords.contains(tokens[index + 1].text),
              isOnlySpace(index + 1),
              gaps[index + 2].allSatisfy({ $0 == " " || $0 == "." }) else { return nil }
        return index + 2
    }

    private static let loosest = 7

    /// How loosely an open number is joined to its partner: 0 for "21-14" and "21x14", the loosest for "21 14".
    private func looseness(of index: Int, to partner: Int) -> Int {
        let gap = gaps[partner]
        var looseness = 0
        if partner == index + 2 {
            guard isGluedAfter(index), isGluedAfter(index + 1) else { return Self.loosest - 1 }
        } else {
            if isOnlySpace(partner) || gap.count > 1 && gap.contains(",") { return Self.loosest }
            guard gap.count == 1 else { return Self.loosest - 1 }
            looseness = ["-", "/", "."].contains(gap[0]) ? 0 : gap[0] == ":" ? 1 : 2
        }
        // "ESPN2-21:14"
        return isGluedBefore(index) && !isTeamWord(index - 1) ? looseness + 3 : looseness
    }

    /// For each number the one behind it that it makes a pair with. The closest pairs come first, and a number joined to one
    /// from outside is not in it: "ESPN 8 21-14". Pairs as close as each other are one: "7-7-3".
    private func pairs() -> [Int?] {
        let partners = tokens.indices.map(partner)
        var byLooseness = [[Int]](repeating: [], count: Self.loosest + 1)
        for index in tokens.indices {
            if let partner = partners[index] { byLooseness[looseness(of: index, to: partner)].append(index) }
        }
        var pairs = [Int?](repeating: nil, count: tokens.count)
        var closest = [Int](repeating: .max, count: tokens.count)
        for (looseness, indices) in byLooseness.enumerated() {
            for index in indices {
                // "8 - 21 14": in doubt all of them.
                let isFree = closest[index] >= looseness || looseness == Self.loosest && closest[index] == looseness - 1
                guard let partner = partners[index], isFree, closest[partner] >= looseness else { continue }
                pairs[index] = partner
                closest[index] = min(closest[index], looseness)
                closest[partner] = looseness
            }
        }
        return pairs
    }

    private func isSecond(in pairs: [Int?]) -> [Bool] {
        pairs.reduce(into: [Bool](repeating: false, count: tokens.count)) { marks, partner in
            if let partner { marks[partner] = true }
        }
    }

    /// Whether a number is in no pair with the next, or only stands before one: "Week 18 21 14".
    private func isApart(_ index: Int, in pairs: [Int?]) -> Bool {
        guard let partner = pairs[index] else { return true }
        return partner == index + 1 && isOnlySpace(partner) && pairs[partner] != nil
    }

    private static let countWords: Set<Substring> = [
        "no", "top", "week", "round", "game", "day", "matchday", "match", "season", "part", "episode", "ufc", "f1",
        "group", "stage",
    ]

    /// Countries, which play too: "USA 3 Canada 2".
    private static let countryWords: Set<Substring> = ["usa", "us", "uk", "ca"]

    private static let channelWords: Set<Substring> = SportsNetwork.patternWords.union(SportsCompetition.sportWords.keys)
        .union(countryWords).union([
            "channel", "channels", "ch", "event", "events", "feed", "cam", "camera", "alt", "vip", "ppv", "tv", "hd", "fhd", "uhd",
            "sd", "sport", "sports", "stream", "arena", "court", "dazn", "eurosport", "sportsnet", "tsn", "supersport",
        ])

    /// What can stand behind a channel's number as part of its name: "SPORT 3 EVENT 12", "ESPN 2 HD". Not the words that
    /// begin a team's name too: "NFL 21 Red Sox 14".
    private static let wordsAfterChannel: Set<Substring> = channelWords.subtracting(countryWords).subtracting(["red", "big", "the"])
        .union(["4k", "8k", "720p", "1080p", "1080i", "2160p", "50fps", "60fps"])

    /// Ranks, counts and the numbers of channels.
    private mutating func judgeNumbersAfterWords() {
        var found: [(index: Int, verdict: Verdict)] = []
        let pairs = pairs()
        let isSecond = isSecond(in: pairs)
        let firstPartEnd = gaps.indices.dropFirst().first { gap in
            gaps[gap].contains { $0 == ":" || $0 == "|" }
                && !(isNumber(gap - 1) && isNumber(gap) && verdicts[gap - 1] == .harmless && verdicts[gap] == .harmless)
        }
        for index in tokens.indices where isOpen(index) && !isSecond[index] {
            if let verdict = verdictAfterWord(index, in: pairs, endsFirstPart: firstPartEnd == index + 1) { found.append((index, verdict)) }
        }
        for (index, verdict) in found { verdicts[index] = verdict }
    }

    private func verdictAfterWord(_ index: Int, in pairs: [Int?], endsFirstPart: Bool) -> Verdict? {
        let before = wordBefore(index)
        // Only ".", "+" and spaces, or a hyphen alone: "No. 5", "ESPN+ 5", "PPV-5".
        let isStraight = gaps[index] == ["-"] || gaps[index].allSatisfy { $0 == " " || $0 == "." || $0 == "+" || $0 == "_" }
        let isBowl = before == "bowl" && index > 1 && tokens[index - 2].text == "super"
        // "NFL 21 Eagles" and "NFL 21PHI": the number can be the team's.
        let after = wordAfter(index)
        let isBeforeTeam = (isGluedAfter(index) || after.map(teamWords.contains) == true)
            && !gaps[index + 1].contains { $0 == ":" || $0 == "|" || $0 == "(" || $0 == ")" }

        // "NFL 21 | 14", but not the "41.2" of a channel.
        let isBeforeNumber = pairs[index] == nil && isOpen(index + 1) && pairs[index + 1] == nil && tightSign(before: index + 1) != "."

        let isRank = gaps[index].last { $0 != " " } == "#"
        if !isRank, isBeforePoints(index) { return nil }
        if isRank || isStraight && (isBowl || before.map(Self.countWords.contains) == true) {
            // "Week 18 21-14", but not "Game 21-14" and "Game 21 14".
            guard isApart(index, in: pairs) else { return nil }
            return (isBeforeTeam || isBeforeNumber) && !isRank ? .harmlessButForOne : .harmless
        }

        guard pairs[index] == nil, !isGluedBefore(index), before.map(teamWords.contains) != true else { return nil }
        let isAfterChannelWord = isStraight && before.map(Self.channelWords.contains) == true
        let partingSign = gaps[index + 1].first { $0 != " " }
        let isAtEndOfFirstPart = endsFirstPart && (partingSign == ":" || partingSign == "|")
        guard isAfterChannelWord || isAtEndOfFirstPart else { return nil }
        if isBeforeTeam { return .harmlessIfAlone }
        let isCountry = isAfterChannelWord && before.map(Self.countryWords.contains) == true
        if let after, isOnlySpace(index + 1), !Self.wordsAfterChannel.contains(after) {
            return isCountry ? .harmlessIfAlone : .harmlessIfAllExplained
        }
        // "Packers 21 | Lions 14" and "USA 3 Canada 2" in the name of another game.
        let isDoubtful = isBeforeNumber || (isAfterChannelWord ? isCountry : partingSign == "|")
        return isDoubtful ? .harmlessButForOne : .harmless
    }

    private mutating func judgePairs() {
        let pairs = pairs()
        var isPaired = tokens.map { _ in false }
        for index in tokens.indices {
            // The word between them goes too.
            if let partner = pairs[index] { for part in index...partner { isPaired[part] = true } }
        }
        for index in tokens.indices where isPaired[index] { verdicts[index] = .score }
    }

    /// Two numbers that nothing explains can be a score wherever they stand: "Eagles 21, Cardinals 14".
    private mutating func judgeTheRest() {
        let left = verdicts.count { $0 == .open || $0 == .harmlessButForOne || $0 == .harmlessIfAlone }
        for index in tokens.indices where left > 1 {
            if verdicts[index] == .harmlessIfAlone || verdicts[index] == .harmlessButForOne && left == 2 { verdicts[index] = .open }
        }
        if verdicts.contains(.open) {
            for index in tokens.indices where verdicts[index] == .harmlessIfAllExplained { verdicts[index] = .open }
        }
        guard verdicts.count(where: { $0 == .open }) > 1 else { return }
        for index in tokens.indices where verdicts[index] == .open { verdicts[index] = .score }
    }

    // MARK: Writing

    /// The name without its scores and what joined them; everything else as it was written.
    func cleaned() -> String {
        guard verdicts.contains(.score) else { return name }
        guard verdicts.contains(where: { $0 != .score }) else { return "" }
        var result = ""
        var index = 0
        while index < tokens.count {
            guard verdicts[index] == .score else {
                if index == 0 || verdicts[index - 1] != .score { result += name[rawGap(index)] }
                result += name[tokens[index].range]
                index += 1
                continue
            }
            let first = index
            while index < tokens.count, verdicts[index] == .score { index += 1 }
            result += joint(from: first, to: index)
        }
        if verdicts.last != .score { result += name[rawGap(tokens.count)] }
        return result
    }

    private func rawGap(_ index: Int) -> Range<String.Index> {
        let start = index == 0 ? name.startIndex : tokens[index - 1].range.upperBound
        return start..<(index == tokens.count ? name.endIndex : tokens[index].range.lowerBound)
    }

    private struct Mark {
        /// As in the name.
        var text: String
        let sign: Unicode.Scalar
        var hasSpaceBefore: Bool
        let isBehind: Bool

        /// Whether it only parts what stands on its two sides. A dot belongs to the word before it: "Div. 21-14".
        var isSeparator: Bool {
            switch sign {
            case "-", ":", "|", "•", "/", ",", "_", "=": true
            default: false
            }
        }

        /// Whether it stands at the word before it without a space: "Eagles 21, Cardinals".
        var isAttached: Bool { isSeparator || [")", "!", "?", "@", "&", "+"].contains(sign) }
    }

    /// The signs of a gap, and whether it ends with a space.
    private func marks(of gap: Int, isBehind: Bool) -> (marks: [Mark], endsWithSpace: Bool) {
        var marks: [Mark] = []
        var hasSpace = false
        for scalar in name[rawGap(gap)].unicodeScalars {
            switch Self.sign(scalar) {
            case .space: hasSpace = true
            case .mark(let sign):
                marks.append(Mark(text: String(scalar), sign: sign, hasSpaceBefore: hasSpace, isBehind: isBehind))
                hasSpace = false
            default:
                if !hasSpace, !marks.isEmpty { marks[marks.count - 1].text.unicodeScalars.append(scalar) }
            }
        }
        return (marks, hasSpace)
    }

    /// What stands in the place of the scores `first..<end`, between the word before and the one behind.
    private func joint(from first: Int, to end: Int) -> String {
        let isAtStart = first == 0, isAtEnd = end == tokens.count
        var (all, hasSpace) = marks(of: first, isBehind: false)
        var behind = marks(of: end, isBehind: true)
        // "vs 1. FC": the dot goes with its number.
        if let next = behind.marks.first, next.sign == ".", !next.hasSpaceBefore { behind.marks.removeFirst() }
        // "Score:21 Eagles": the sign joined the word and the score.
        if !isAtStart, all.count == 1, !all[0].hasSpaceBefore, !hasSpace, all[0].isSeparator, !["|", "•"].contains(all[0].sign),
           isAtEnd || behind.endsWithSpace || !behind.marks.isEmpty { all = [] }
        // Of what stood between the scores only the brackets, as their other half can be outside.
        for gap in first + 1..<max(end, first + 1) { all += marks(of: gap, isBehind: false).marks.filter { "()".unicodeScalars.contains($0.sign) } }
        for (place, mark) in behind.marks.enumerated() {
            var mark = mark
            if place == 0, hasSpace, !mark.isAttached { mark.hasSpaceBefore = true }
            all.append(mark)
        }
        hasSpace = behind.endsWithSpace || behind.marks.isEmpty && hasSpace

        var kept: [Mark] = []
        /// The space of a mark that went.
        var hasLostSpace = false
        for mark in Self.withoutEmptyBrackets(all) {
            if mark.isSeparator {
                let isDouble = kept.last.map { $0.isSeparator && $0.isBehind != mark.isBehind } ?? isAtStart
                if isDouble || kept.last?.sign == "(" {
                    hasLostSpace = hasLostSpace || mark.hasSpaceBefore
                    continue
                }
            } else if mark.sign == ")" {
                while kept.last?.isSeparator == true { kept.removeLast() }
            }
            var mark = mark
            if hasLostSpace, !mark.isAttached { mark.hasSpaceBefore = true }
            hasLostSpace = false
            kept.append(mark)
        }
        if isAtEnd { while kept.last?.isSeparator == true { kept.removeLast() } }

        var text = ""
        var before: Unicode.Scalar? = isAtStart ? "(" : nil
        for mark in kept {
            if mark.hasSpaceBefore, before != "(", mark.sign != ")" { text += " " }
            text += mark.text
            before = mark.sign
        }
        if isAtEnd { return text }
        // Two words must not grow together.
        if before != "(", hasSpace || text.isEmpty { text += " " }
        return text
    }

    private static func withoutEmptyBrackets(_ marks: [Mark]) -> [Mark] {
        var kept: [Mark] = []
        for mark in marks {
            if mark.sign == ")", let inner = kept.lastIndex(where: { !$0.isSeparator }), kept[inner].sign == "(" {
                kept.removeSubrange(inner...)
            } else {
                kept.append(mark)
            }
        }
        return kept
    }
}
