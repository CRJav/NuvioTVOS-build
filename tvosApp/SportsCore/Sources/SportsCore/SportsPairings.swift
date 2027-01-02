import Foundation

/// The pairings of one text ("Eagles at Cowboys • Packers at Cardinals"), to tell whether two teams it holds play each other.
///
/// A mark ("at", "vs", "@") joins the words on its two sides. A side ends at the next mark and at a sign that parts a title:
/// a bar, a comma, a colon, a slash or a dash, but not that of "7-5" or "7:30". What stands in brackets belongs to the words
/// around it, unless the brackets hold a pairing of their own. Everything is found in one walk over the words.
struct SportsPairings {
    private enum Kind {
        case mark
        /// A number or a time: looked past.
        case passed
        /// "the": looked past too, but a word of a sentence.
        case article
        /// Of a team of the game.
        case ours
        case title
        case unknown
    }

    /// The words between two boundaries.
    private struct Segment {
        var range: Range<Int>
        /// The pairings it is the left and the right side of.
        var leftOf: Int?
        var rightOf: Int?

        var isSide: Bool { leftOf != nil || rightOf != nil }
    }

    private struct Pairing {
        let left: Int
        let right: Int
        /// "at" or "@", behind which a stadium can stand too.
        let isAt: Bool
    }

    /// How two places of a text stand to each other.
    enum Meeting {
        /// A pairing has them on its two sides.
        case joined
        /// Nothing says that they belong to two games.
        case together
        case apart(isOtherGame: Bool)
    }

    private let kinds: [Kind]
    /// Whether a word stands in brackets that hold no mark and no team.
    private var isBracketed: [Bool]
    /// The signs before each word that can part a title.
    private var signs: [SportsWordGap]
    private var segments: [Segment] = []
    /// The segment of each word; nil for a mark.
    private var segmentOfWord: [Int?]
    private var pairings: [Pairing] = []
    /// Whether the text may name a game, wherever its mark stands: "Sky vs. Liberty", "Suns: at Lakers", "NFL | vs Packers",
    /// "Live at Lambeau", but not "Football at 8 PM" or "DAZN x NFL".
    private(set) var mayNameGame = false
    /// How many unknown words, and how many of each sign, stand before a word.
    private var unknownBefore: [Int] = [0]
    private var listSignsBefore: [Int] = [0]
    private var commasBefore: [Int] = [0]
    private var colonsBefore: [Int] = [0]

    static let marks: Set<Substring> = ["at", "vs", "v", "versus", "x"]
    static let partingSigns: SportsWordGap = [.listSign, .comma, .colon, .slash, .dash]

    init(_ title: SportsTitle, teams: [SportsTeamForms]) {
        let count = title.words.count
        kinds = Self.kinds(of: title, teams: teams)
        isBracketed = Array(repeating: false, count: count)
        signs = []
        segmentOfWord = Array(repeating: nil, count: count)
        guard count > 0 else { return }

        let edges = findBrackets(in: title)
        // "New York (Jets)" is as much a team as "New York Jets".
        if isBracketed.contains(true) {
            for place in teams.flatMap({ $0.otherTeamsBehindPlaces(in: title) }).joined() { isBracketed[place] = false }
        }
        signs = (0..<count).map { signs(before: $0, in: title) }
        for index in 0..<count {
            unknownBefore.append(unknownBefore[index] + (kinds[index] == .unknown && !isBracketed[index] ? 1 : 0))
            listSignsBefore.append(listSignsBefore[index] + (signs[index].contains(.listSign) ? 1 : 0))
            commasBefore.append(commasBefore[index] + (signs[index].contains(.comma) ? 1 : 0))
            colonsBefore.append(colonsBefore[index] + (signs[index].contains(.colon) ? 1 : 0))
        }
        findPairings(in: title, edges: edges)
    }

    // MARK: Reading the text

    /// From the end, as initials are found by their last letter.
    private static func kinds(of title: SportsTitle, teams: [SportsTeamForms]) -> [Kind] {
        var kinds = Array(repeating: Kind.unknown, count: title.words.count)
        var index = title.words.count - 1
        while index >= 0 {
            let (word, start) = title.wholeWord(endingAt: index)
            let isBeforeNumber = index + 1 < title.words.count && title.isNumber(at: index + 1)
            let kind = kind(of: word, from: start, isBeforeNumber: isBeforeNumber, in: title, teams: teams)
            for place in start...index { kinds[place] = kind }
            index = start - 1
        }
        // The place of another team is not ours: "Cowboys at New York Jets".
        if zip(kinds, kinds.dropFirst()).contains(where: { $0 == .ours && $1 == .unknown }) {
            for place in teams.flatMap({ $0.placesOfOtherTeams(in: title) }).joined() { kinds[place] = .unknown }
        }
        return kinds
    }

    private static func kind(
        of word: Substring, from start: Int, isBeforeNumber: Bool, in title: SportsTitle, teams: [SportsTeamForms]
    ) -> Kind {
        if teams.contains(where: { $0.ownWords.contains(word) || $0.cityNames.contains(word) }) { return .ours }
        if marks.contains(word) { return .mark }
        let before = title.wordBefore(start)
        // "7", "25th", "1PM", but "49ers" are a team.
        if title.isNumber(at: start), word.count(where: { !$0.isASCIIDigit }) <= 2 { return .passed }
        if word == "the" { return .article }
        if SportsTeamForms.isPartOfTime(word, after: before) { return .passed }
        // "Saint Joseph's at Hilltop".
        if word == "s", start > 0, title.gap(before: start) == [.sign, .parting] { return .passed }
        // "los" stands in titles too, but "Los Angeles" is a city.
        if SportsTeamForms.longCityNames.contains(where: { title.stands($0, at: start) }) { return .unknown }
        // Before the letters of a city, as "nhl" stands in "nashville".
        if !title.isNumber(at: start), SportsTeamForms.isTitleWord(word, after: before) { return .title }
        if teams.contains(where: { $0.isShortCity(word) || $0.isInitialOfPlace(at: start, in: title) }) { return .ours }
        return word == "sun" && isBeforeNumber ? .title : .unknown
    }

    /// Marks the words in brackets without a mark, and returns where brackets with one begin and end. One that never closes
    /// is no bracket.
    private mutating func findBrackets(in title: SportsTitle) -> Set<Int> {
        let count = title.words.count
        func isOutside(_ gap: SportsWordGap) -> Bool { gap.contains(.parting) }
        // A mark in the gap before a word counts with that word, one before an opening bracket stands outside of it.
        var marksBefore = [0]
        for index in 0..<count {
            let hasMark = kinds[index] == .mark || title.gap(before: index).contains(.at)
            marksBefore.append(marksBefore[index] + (hasMark ? 1 : 0))
        }
        var edges: Set<Int> = []
        var open: [Int] = []
        // +1 where brackets without a mark begin, -1 where they end.
        var steps = Array(repeating: 0, count: count + 1)
        for index in 0...count {
            let gap = title.gap(before: index)
            if gap.contains(.closing), let start = open.popLast() {
                let first = title.gap(before: start)
                let isBeforeBracket = first.contains(.at) && isOutside(first) && kinds[start] != .mark
                if marksBefore[index] - marksBefore[start] - (isBeforeBracket ? 1 : 0) > 0 {
                    edges.formUnion([start, index])
                } else {
                    steps[start] += 1
                    steps[index] -= 1
                }
            }
            if gap.contains(.opening) { open.append(index) }
        }
        var depth = 0
        for index in 0..<count {
            depth += steps[index]
            isBracketed[index] = depth > 0
        }
        return edges
    }

    private func signs(before index: Int, in title: SportsTitle) -> SportsWordGap {
        guard index > 0 else { return [] }
        let gap = title.gap(before: index)
        if gap.isDisjoint(with: [.opening, .closing]) {
            if isBracketed[index - 1], isBracketed[index] { return [] }
        } else if !gap.contains(.parting) {
            // "(LIVE |) Eagles": inside of them.
            return []
        }
        var found = gap.intersection(Self.partingSigns)
        func isNumber(_ index: Int) -> Bool { title.isNumber(at: index) && kinds[index] == .passed }
        if isNumber(index - 1), isNumber(index) { found.formIntersection(.listSign) }
        // "Eagles -vs- Cowboys".
        if kinds[index - 1] == .mark || kinds[index] == .mark { found.remove(.dash) }
        return found
    }

    /// - Parameter edges: where brackets with a mark begin and end.
    private mutating func findPairings(in title: SportsTitle, edges: Set<Int>) {
        /// The mark that the next segment would be the right side of, and the left side of that mark.
        var pending: (left: Int, isAt: Bool)?
        /// The segment that goes on to the word before; nil after a mark or a boundary.
        var current: Int?
        for index in kinds.indices {
            if !signs[index].isEmpty || edges.contains(index) { (pending, current) = (nil, nil) }
            let hasAtSign = title.gap(before: index).contains(.at)
            if hasAtSign || kinds[index] == .mark {
                pending = current.map { ($0, hasAtSign || title.words[index] == "at") }
                current = nil
                if kinds[index] == .mark { continue }
            }
            if let current {
                segments[current].range = segments[current].range.lowerBound..<index + 1
            } else {
                current = segments.count
                segments.append(Segment(range: index..<index + 1))
                if let (left, isAt) = pending { pairings.append(Pairing(left: left, right: segments.count - 1, isAt: isAt)) }
                pending = nil
            }
            segmentOfWord[index] = current
        }
        mayNameGame = (title.hasGameMark && !hasOnlyTimeBehindMark(in: title)) || pairings.contains { pairing in
            let start = segments[pairing.right].range.lowerBound
            guard start > 0, title.words[start - 1] == "x", let right = nearest(to: pairing)?.right else { return false }
            return right != .title
        }
        pairings = pairings.filter { isPairing($0, in: title) }
        for (index, pairing) in pairings.enumerated() {
            segments[pairing.left].leftOf = index
            segments[pairing.right].rightOf = index
        }
    }

    /// Whether the last mark has only a time behind it and no unknown word stands in the text: "Football at 8 PM", but not
    /// "Cowboys at 8 PM".
    private func hasOnlyTimeBehindMark(in title: SportsTitle) -> Bool {
        guard !hasUnknownWord, let mark = kinds.indices.last(where: { kinds[$0] == .mark || title.gap(before: $0).contains(.at) })
        else { return false }
        let behind = kinds[mark...].drop { $0 == .mark }
        return !behind.isEmpty && behind.allSatisfy { $0 == .passed }
    }

    /// Whether a mark stands between two teams, or what may be one: not in "Football at 8 PM", "Live at Lambeau" or "Eagles
    /// at home".
    private func isPairing(_ pairing: Pairing, in title: SportsTitle) -> Bool {
        let right = segments[pairing.right].range
        guard let (before, after) = nearest(to: pairing), before != .title, after != .title else { return false }
        // "CFP at the Rose Bowl".
        return !(pairing.isAt && title.words[right.lowerBound] == "the" && right.contains { kinds[$0] == .title && !isBracketed[$0] })
    }

    /// The first word on each side that tells something. Words in brackets do only when both sides have no others:
    /// "(Eagles) at (Cowboys)", but not "Giants at (FL)".
    private func nearest(to pairing: Pairing) -> (left: Kind, right: Kind)? {
        let (left, right) = (segments[pairing.left].range, segments[pairing.right].range)
        func first(_ places: some Sequence<Int>, inBrackets: Bool) -> Kind? {
            places.first { ![.passed, .article].contains(kinds[$0]) && isBracketed[$0] == inBrackets }.map { kinds[$0] }
        }
        let before = first(left.reversed(), inBrackets: false), after = first(right, inBrackets: false)
        if let before, let after { return (before, after) }
        guard before == nil, after == nil, let before = first(left.reversed(), inBrackets: true),
              let after = first(right, inBrackets: true) else { return nil }
        return (before, after)
    }

    // MARK: What it says

    var hasUnknownWord: Bool {
        unknownBefore.last ?? 0 > 0
    }

    /// Whether a pairing holds a team that is none of the game. Long sides are a sentence: "... hope to win again at ...".
    var hasUnknownPairing: Bool {
        pairings.contains { pairing in
            guard let (before, after) = nearest(to: pairing), before == .unknown || after == .unknown else { return false }
            let sides = [segments[pairing.left].range, segments[pairing.right].range]
            return sides.allSatisfy { side in side.count { !isBracketed[$0] && [.ours, .unknown, .article].contains(kinds[$0]) } <= 5 }
        }
    }

    /// Whether a dash or a slash has an unknown word beside it: "Cowboys - Giants".
    var hasUnknownBesideDash: Bool {
        signs.indices.contains { index in
            guard !signs[index].isDisjoint(with: [.dash, .slash]) else { return false }
            return [index - 1, index].contains { place in
                segmentOfWord[place].map { hasUnknownWord(in: segments[$0].range) } ?? false
            }
        }
    }

    private func hasUnknownWord(in range: Range<Int>) -> Bool {
        unknownBefore[range.upperBound] > unknownBefore[range.lowerBound]
    }

    /// What a comparison needs to know of one place of a team, found once for each.
    struct Place {
        let range: Range<Int>
        fileprivate let sides: [Int]
        /// Whether the part between two list signs holds an unknown word.
        fileprivate let isInOtherItem: Bool
        /// Whether the part between two commas is a pairing with a dash: "Eagles-Cowboys, ...".
        fileprivate let isInOtherDashPair: Bool
    }

    func place(of range: Range<Int>) -> Place {
        var sides: [Int] = []
        for index in range {
            if let segment = segmentOfWord[index], segments[segment].isSide, sides.last != segment { sides.append(segment) }
        }
        let item = part(around: range, endingAt: .listSign)
        let smallItem = part(around: range, endingAt: [.listSign, .comma])
        let dashes = smallItem.dropFirst().filter { !signs[$0].isDisjoint(with: [.dash, .slash]) }
        let isInDashPair = dashes.last { $0 <= range.lowerBound }.map { hasUnknownWord(in: smallItem.lowerBound..<$0) } == true
            || dashes.first { $0 >= range.upperBound }.map { hasUnknownWord(in: $0..<smallItem.upperBound) } == true
        return Place(range: range, sides: sides, isInOtherItem: hasUnknownWord(in: item), isInOtherDashPair: isInDashPair)
    }

    private func part(around range: Range<Int>, endingAt ends: SportsWordGap) -> Range<Int> {
        var (start, end) = (range.lowerBound, range.upperBound)
        while start > 0, signs[start].isDisjoint(with: ends) { start -= 1 }
        while end < signs.count, signs[end].isDisjoint(with: ends) { end += 1 }
        return start..<end
    }

    /// Whether two teams at these places play each other, as far as the text says.
    func meeting(of one: Place, and other: Place) -> Meeting {
        let (first, second) = one.range.lowerBound <= other.range.lowerBound ? (one, other) : (other, one)
        func joins(_ left: Place, _ right: Place) -> Bool {
            left.sides.contains { side in segments[side].leftOf.map { right.sides.contains(pairings[$0].right) } ?? false }
        }
        if joins(first, second) || joins(second, first) { return .joined }
        // "Manchester Derby".
        if first.range.overlaps(second.range) { return .together }

        func count(_ before: [Int]) -> Int { before[second.range.lowerBound + 1] - before[first.range.upperBound] }
        let hasListSign = count(listSignsBefore) > 0
        switch (first.sides.isEmpty, second.sides.isEmpty) {
        case (false, false):
            // "Eagles host Cardinals at Glendale", but "Jets at Eagles Cardinals at Packers".
            let isOneSide = first.sides.contains { side in
                second.sides.contains(side) && (segments[side].leftOf == nil || segments[side].rightOf == nil)
            }
            return isOneSide ? .together : .apart(isOtherGame: true)
        case (true, true):
            // "Eagles visit Cowboys • Packers visit Cardinals", but "Eagles | Cardinals".
            if hasListSign, first.isInOtherItem, second.isInOtherItem { return .apart(isOtherGame: true) }
            // "Eagles-Cowboys, Packers-Cardinals", but "The Eagles, led by their captain, visit the Cardinals".
            let isInTwoPairs = count(commasBefore) > 0 && first.isInOtherDashPair && second.isInOtherDashPair
            return isInTwoPairs ? .apart(isOtherGame: hasListSign) : .together
        default:
            // "Eagles - Cardinals at State Farm Stadium", but "Eagles Postgame / Packers at Cardinals".
            let isBehindPairing = first.sides.contains { segments[$0].rightOf != nil }
            let isParted = hasListSign || count(commasBefore) > 0 || count(colonsBefore) > 0
                || unknownBefore[second.range.lowerBound] > unknownBefore[first.range.upperBound]
            let isAt = (first.sides + second.sides).allSatisfy { side in
                [segments[side].leftOf, segments[side].rightOf].allSatisfy { $0.map { pairings[$0].isAt } ?? true }
            }
            return isBehindPairing || isParted || !isAt ? .apart(isOtherGame: hasListSign) : .together
        }
    }
}
