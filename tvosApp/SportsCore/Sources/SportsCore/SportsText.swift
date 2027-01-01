import Foundation

/// What stands between two words of a text.
enum SportsWordGap {
    case space
    /// A bracket, or a hyphen without spaces: "Miami (OH)", "Louisiana-Monroe".
    case joint
    /// Any other sign: `|`, `@`, `:`, `#`, " - ", a small raised letter, ...
    case sign
}

extension String {
    /// The form in which names and titles are compared: lower case without accents, `+` as the word "plus",
    /// `&` as "and", everything else that is not a letter a-z or a digit as one space.
    var sportsNormalized: String {
        var gaps: [SportsWordGap] = []
        return sportsNormalizedText(gaps: &gaps)
    }

    /// The same form, and for each of its words what stood before it. The dot of "St." is no sign.
    func sportsNormalizedText(gaps: inout [SportsWordGap]) -> String {
        var result = String.UnicodeScalarView()
        var startsWord = false
        var (hasSign, hasSpace, hasHyphen, hasBracket) = (false, false, false, false)
        func add(_ scalars: some Sequence<Unicode.Scalar>) {
            if startsWord || result.isEmpty {
                if !result.isEmpty { result.append(" ") }
                gaps.append(hasSign || (hasHyphen && hasSpace) ? .sign : hasHyphen || hasBracket ? .joint : .space)
            }
            startsWord = false
            (hasSign, hasSpace, hasHyphen, hasBracket) = (false, false, false, false)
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
                hasSign = true
                add((scalar == "+" ? "plus" : "and").unicodeScalars)
                startsWord = true
                hasSign = true
            case " ", "\t", "\n", "\r":
                startsWord = true
                hasSpace = true
            case "-":
                startsWord = true
                hasHyphen = true
            case "(", ")", "[", "]":
                startsWord = true
                hasBracket = true
            case ".":
                if startsWord || !result.endsWithSaint { hasSign = true }
                startsWord = true
            default:
                // An accent stands between the letters of one word.
                let category = scalar.properties.generalCategory
                if category == .nonspacingMark { continue }
                startsWord = true
                if category == .spaceSeparator {
                    hasSpace = true
                } else if category != .format {
                    hasSign = true
                }
            }
        }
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
