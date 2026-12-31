import Foundation

/// Small text rules the film files share, with Kotlin's meaning.
enum IPTVFilmText {
    /// Kotlin's `trim()`. Not quite Unicode's White_Space: U+0085 stays, U+001C to U+001F go.
    static func trimmed(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isTrimmed($0) }),
              let last = scalars.lastIndex(where: { !isTrimmed($0) }) else { return "" }
        return String(scalars[first...last])
    }

    static func isBlank(_ text: String) -> Bool { text.unicodeScalars.allSatisfy(isTrimmed) }

    /// A 32-bit whole number, or nil: "2016.0" is nil.
    static func int(_ text: String) -> Int? { Int32(text).map(Int.init) }

    private static func isTrimmed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1C...0x1F: return true
        case 0x85: return false
        default: return scalar.properties.isWhitespace
        }
    }
}

/// Android's title rules. Scanned by hand, no regular expressions: 200,000 titles go through `normalized` beside a running
/// channel.
enum IPTVFilmTitle {
    private static let languages = tokens(["EN", "ENG", "ES", "FR", "DE", "IT", "PT", "MULTI", "DUAL"])
    private static let bracketedTags = tokens([
        "EN", "ENG", "ES", "FR", "DE", "IT", "PT", "MULTI", "DUAL", "SUB", "SUBBED", "DUB", "DUBBED",
        "HD", "FHD", "UHD", "4K", "HDR", "SDR", "720P", "1080P", "2160P"
    ])
    private static let quality = Array("4K".unicodeScalars)

    /// The key two titles are compared by: no quality or language prefix, no bracketed tags, no year at the end, no accents,
    /// lower case, everything else one space.
    ///
    /// Android's quirks, kept so both apps match the same films:
    /// - a letter outside a-z is dropped ("Strøm" gives "str m", a Cyrillic title gives "");
    /// - "4Kings" loses its "4K";
    /// - "De-Lovely" loses its "De-", which looks like a language prefix.
    static func normalized(_ title: String) -> String {
        var scalars = Array(title.unicodeScalars)
        var start = 0
        if let end = match(quality, in: scalars, at: 0, ignoringCase: true) {
            start = skipSpaces(scalars, from: skipDash(scalars, from: skipSpaces(scalars, from: end)))
        }
        for language in languages {
            guard let end = match(language, in: scalars, at: start, ignoringCase: true) else { continue }
            // "ENG - X" fails here for "EN" and goes on to "ENG".
            let dash = skipSpaces(scalars, from: end)
            guard dash < scalars.count, scalars[dash] == "-" else { continue }
            start = skipSpaces(scalars, from: dash + 1)
            break
        }
        scalars = withoutBracketedTags(scalars[start...])
        if let year = trailingYear(scalars) { scalars.removeSubrange(year.start...) }
        return comparisonKey(scalars)
    }

    /// The title as shown: only a list prefix ("EN - ", "EN-TOP - 42. ") goes. Upper case only and with spaces around the
    /// dash, so "It - Chapter Two" keeps its "It".
    static func cleanedForDisplay(_ title: String) -> String {
        let trimmed = IPTVFilmText.trimmed(title)
        let scalars = Array(trimmed.unicodeScalars)
        guard let end = listPrefixEnd(scalars) else { return trimmed }
        return IPTVFilmText.trimmed(string(scalars[end...]))
    }

    /// The year of a title that ends in "(2016)" or "- 2016".
    static func trailingYear(in title: String) -> Int? {
        trailingYear(Array(IPTVFilmText.trimmed(title).unicodeScalars))?.year
    }

    // MARK: - Steps

    private static func listPrefixEnd(_ scalars: [Unicode.Scalar]) -> Int? {
        for language in languages {
            guard var index = match(language, in: scalars, at: 0, ignoringCase: false) else { continue }
            if index < scalars.count, scalars[index] == "-" {
                let tag = index + 1
                index = tag
                while index < scalars.count, isUpperOrDigit(scalars[index]) { index += 1 }
                guard (1...10).contains(index - tag) else { continue }
            }
            let dash = skipSpaces(scalars, from: index)
            guard dash > index, dash < scalars.count, scalars[dash] == "-" else { continue }
            let end = skipSpaces(scalars, from: dash + 1)
            guard end > dash + 1 else { continue }
            // The place in the list, "42. ".
            var dot = end
            while dot < scalars.count, isDigit(scalars[dot]) { dot += 1 }
            guard (1...4).contains(dot - end), dot < scalars.count, scalars[dot] == "." else { return end }
            return skipSpaces(scalars, from: dot + 1)
        }
        return nil
    }

    private static func withoutBracketedTags(_ scalars: ArraySlice<Unicode.Scalar>) -> [Unicode.Scalar] {
        let source = Array(scalars)
        guard source.contains(where: { $0 == "[" || $0 == "(" }) else { return source }
        var result: [Unicode.Scalar] = []
        result.reserveCapacity(source.count)
        var index = 0
        while index < source.count {
            if source[index] == "[" || source[index] == "(", let end = bracketedTagEnd(source, from: index + 1) {
                index = end
            } else {
                result.append(source[index])
                index += 1
            }
        }
        return result
    }

    private static func bracketedTagEnd(_ scalars: [Unicode.Scalar], from start: Int) -> Int? {
        for tag in bracketedTags {
            guard let end = match(tag, in: scalars, at: start, ignoringCase: true), end < scalars.count,
                  scalars[end] == "]" || scalars[end] == ")" else { continue }
            return end + 1
        }
        return nil
    }

    private static func trailingYear(_ scalars: [Unicode.Scalar]) -> (start: Int, year: Int)? {
        var end = scalars.count
        while end > 0, isSpace(scalars[end - 1]) { end -= 1 }
        let isBracketed = end > 0 && scalars[end - 1] == ")"
        if isBracketed { end -= 1 }
        guard end >= 5 else { return nil }
        var year = 0
        for scalar in scalars[(end - 4)..<end] {
            guard isDigit(scalar) else { return nil }
            year = year * 10 + Int(scalar.value - 48)
        }
        var start = end - 5
        if isBracketed { return scalars[start] == "(" ? (start, year) : nil }
        while start > 0, isSpace(scalars[start]) { start -= 1 }
        return scalars[start] == "-" ? (start, year) : nil
    }

    private static func comparisonKey(_ scalars: [Unicode.Scalar]) -> String {
        var key: [UInt8] = []
        key.reserveCapacity(scalars.count)
        var needsSpace = false
        func add(_ scalar: Unicode.Scalar) {
            var value = scalar.value
            if (65...90).contains(value) { value += 32 }
            if (97...122).contains(value) || (48...57).contains(value) {
                if needsSpace, !key.isEmpty { key.append(32) }
                needsSpace = false
                key.append(UInt8(value))
            } else if !isMark(scalar) {
                needsSpace = true
            }
        }
        if scalars.allSatisfy(\.isASCII) {
            scalars.forEach(add)
        } else {
            #if canImport(ObjectiveC)
            autoreleasepool { string(scalars[...]).decomposedStringWithCanonicalMapping.unicodeScalars.forEach(add) }
            #else
            string(scalars[...]).decomposedStringWithCanonicalMapping.unicodeScalars.forEach(add)
            #endif
        }
        return String(decoding: key, as: UTF8.self)
    }

    // MARK: - Scalars

    private static func tokens(_ names: [String]) -> [[Unicode.Scalar]] { names.map { Array($0.unicodeScalars) } }

    /// The index after `token` (upper case), when the text has it at `start`.
    private static func match(
        _ token: [Unicode.Scalar], in scalars: [Unicode.Scalar], at start: Int, ignoringCase: Bool
    ) -> Int? {
        guard start + token.count <= scalars.count else { return nil }
        for offset in token.indices {
            var value = scalars[start + offset].value
            if ignoringCase, (97...122).contains(value) { value -= 32 }
            guard value == token[offset].value else { return nil }
        }
        return start + token.count
    }

    private static func skipSpaces(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        var index = start
        while index < scalars.count, isSpace(scalars[index]) { index += 1 }
        return index
    }

    private static func skipDash(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        start < scalars.count && scalars[start] == "-" ? start + 1 : start
    }

    /// `\s` of Android's patterns.
    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII ? scalar == " " || (9...13).contains(scalar.value) : scalar.properties.isWhitespace
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { (48...57).contains(scalar.value) }

    private static func isUpperOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        (65...90).contains(scalar.value) || isDigit(scalar)
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        guard !scalar.isASCII else { return false }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }
}

/// One stored film, cut down to what matching needs.
struct IPTVFilmCandidate: Equatable, Sendable {
    let providerID: UUID
    let streamID: String
    let providerName: String
    let tmdbID: String?
    let title: String
    let normTitle: String
    /// 0 = unknown.
    let year: Int
    let containerExtension: String
}

enum IPTVFilmMatching {
    /// The candidates that are the film of the page. By TMDB id when any has it; else by the same title and year, never with
    /// an unknown year, and never a candidate whose own TMDB id already says it is another film.
    static func matches(
        _ candidates: [IPTVFilmCandidate],
        tmdbID: String?,
        normalizedTitle: String,
        year: Int?
    ) -> [IPTVFilmCandidate] {
        let pageID = tmdbID.map(IPTVFilmText.trimmed).flatMap { $0.isEmpty ? nil : $0 }
        if let pageID {
            let sameID = candidates.filter { $0.tmdbID == pageID }
            if !sameID.isEmpty { return sameID }
        }
        guard let year, year != 0, !normalizedTitle.isEmpty else { return [] }
        return candidates.filter {
            $0.year == year && $0.normTitle == normalizedTitle && (($0.tmdbID ?? "").isEmpty || pageID == nil)
        }
    }
}
