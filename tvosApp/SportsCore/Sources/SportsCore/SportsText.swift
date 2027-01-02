import Foundation

/// The marks between two words of a text, as they are: what they mean depends on the words beside them.
struct SportsWordGap: OptionSet {
    let rawValue: UInt16

    static let space = SportsWordGap(rawValue: 1)
    static let hyphen = SportsWordGap(rawValue: 2)
    /// "(" and "[".
    static let opening = SportsWordGap(rawValue: 4)
    /// ")" and "]".
    static let closing = SportsWordGap(rawValue: 8)
    /// Not the dot of "St.".
    static let dot = SportsWordGap(rawValue: 16)
    /// Any other sign: `|`, `@`, `:`, an apostrophe, a small raised letter, ...
    static let sign = SportsWordGap(rawValue: 32)
    /// "#", which a rank or a number has before it: "Toledo #23 Rockets".
    static let numberSign = SportsWordGap(rawValue: 64)
    /// A sign or a hyphen outside the brackets: that of "(FL) | Eagles", not that of "(LIVE!) Eagles".
    static let parting = SportsWordGap(rawValue: 128)

    // Which sign it was, beside `.sign` or `.hyphen`: some part the games of a listing.
    /// `|`, `;`, `•` and what looks like them.
    static let listSign = SportsWordGap(rawValue: 256)
    static let comma = SportsWordGap(rawValue: 512)
    static let colon = SportsWordGap(rawValue: 1024)
    static let slash = SportsWordGap(rawValue: 2048)
    /// A hyphen or a longer dash.
    static let dash = SportsWordGap(rawValue: 4096)
    /// "@".
    static let at = SportsWordGap(rawValue: 8192)
    /// A letter that is none of a-z, which counts as a sign: the small raised ones of "USA ᴴᴰ".
    static let otherLetter = SportsWordGap(rawValue: 16384)

    /// The flag of a sign that has one of its own.
    fileprivate static func flag(of sign: Unicode.Scalar) -> SportsWordGap {
        switch sign {
        case "|", ";", "•", "·", "●", "▪", "◦", "‣", "¦", "‖": .listSign
        case ",": .comma
        case ":": .colon
        case "/": .slash
        case "–", "—", "−": .dash
        case "@": .at
        default: []
        }
    }
}

extension String {
    /// The form in which names and titles are compared: lower case without accents, `+` as the word "plus",
    /// `&` as "and", everything else that is not a letter a-z or a digit as one space.
    var sportsNormalized: String {
        var gaps: [SportsWordGap] = []
        return sportsNormalizedText(gaps: &gaps)
    }

    /// The same form, and for each of its words what stood before it; the last gap is what follows the last word.
    func sportsNormalizedText(gaps: inout [SportsWordGap]) -> String {
        var result = String.UnicodeScalarView()
        var startsWord = false
        var gap: SportsWordGap = []
        /// The last bracket of the gap.
        var bracket: SportsWordGap = []
        func addMark(_ mark: SportsWordGap) {
            gap.insert(mark)
            if bracket != .opening { gap.insert(.parting) }
        }
        func add(_ scalars: some Sequence<Unicode.Scalar>) {
            if startsWord || result.isEmpty {
                if !result.isEmpty { result.append(" ") }
                gaps.append(gap)
            }
            startsWord = false
            gap = []
            bracket = []
            result.append(contentsOf: scalars)
        }
        for scalar in decomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar {
            case "a"..."z", "0"..."9":
                add(CollectionOfOne(scalar))
            case "A"..."Z":
                add(scalar.properties.lowercaseMapping.unicodeScalars)
            case "+", "&":
                startsWord = true
                addMark(.sign)
                add((scalar == "+" ? "plus" : "and").unicodeScalars)
                startsWord = true
                addMark(.sign)
            case " ", "\t", "\n", "\r":
                startsWord = true
                gap.insert(.space)
            case "-":
                startsWord = true
                addMark([.hyphen, .dash])
            case "(", "[":
                startsWord = true
                gap.insert(.opening)
                bracket = .opening
            case ")", "]":
                startsWord = true
                // What stood before the first closing bracket is inside it.
                if bracket.isEmpty { gap.remove(.parting) }
                gap.insert(.closing)
                bracket = .closing
            case "#":
                startsWord = true
                gap.insert(.numberSign)
            case ".":
                if startsWord || !result.endsWithSaint { gap.insert(.dot) }
                startsWord = true
            default:
                // An accent stands between the letters of one word.
                let category = scalar.properties.generalCategory
                if category == .nonspacingMark { continue }
                startsWord = true
                if category == .spaceSeparator {
                    gap.insert(.space)
                } else if category != .format {
                    addMark(SportsWordGap.flag(of: scalar).union(.sign))
                    if scalar.properties.isAlphabetic { gap.insert(.otherLetter) }
                }
            }
        }
        gaps.append(gap)
        return String(result)
    }

    /// The words of a normalized text.
    var sportsWords: [Substring] {
        split(separator: " ")
    }

    /// Whether `words` stand in this text as whole words, side by side. Both are normalized; no words are in no text.
    func containsSportsWords(_ words: String) -> Bool {
        !words.isEmpty && " \(self) ".contains(" \(words) ")
    }
}

extension String.UnicodeScalarView {
    /// Whether the last word is "st".
    fileprivate var endsWithSaint: Bool {
        let end = suffix(3)
        return end.elementsEqual(" st".unicodeScalars) || (end.count == 2 && end.elementsEqual("st".unicodeScalars))
    }
}

extension Character {
    var isASCIIDigit: Bool {
        ("0"..."9").contains(self)
    }
}

extension SportsTeam {
    /// Whether the text of a search field finds this team: in its name (a college team's holds the school), its
    /// short name or its abbreviation, without regard to case and accents. A blank text finds every team.
    public func matches(query: String) -> Bool {
        let wanted = query.sportsNormalized
        guard !wanted.isEmpty else { return true }
        return [name, shortName, abbreviation].contains { $0?.sportsNormalized.contains(wanted) == true }
    }
}
