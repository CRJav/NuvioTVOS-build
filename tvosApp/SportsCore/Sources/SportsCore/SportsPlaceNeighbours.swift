import Foundation

/// The words behind a place, which several teams share: "New York (Jets)", "New York 2-4 Jets" and "New York Jets" are all
/// another team than the Giants. Without a list of nicknames: a word nobody knows is one.
extension SportsTeamForms {
    enum PlaceFollower {
        /// A word of the title or of a team of the game, or nothing.
        case known
        case unclear
        /// A name that can be another team's or the stadium's: "Cowboys at New York (Jets)", "Broncos at Detroit (Ford Field)".
        case otherName
        /// Another team of the place, and where its name stands. Only on the first side of a pairing, where no stadium stands.
        case otherTeam(Range<Int>)
    }

    /// Looks from a place to the right for the word that tells whose it is. Numbers, records, times and title words in
    /// brackets tell nothing, so the look goes on behind them. A sign or a dot ends it.
    func placeFollower(of place: Range<Int>, in title: SportsTitle) -> PlaceFollower {
        let end = place.upperBound
        var index = end
        var isInBrackets = false
        /// Whether the place stands in brackets that were not closed yet: "(New York) Jets".
        var isPlaceInBrackets = place.lowerBound < title.words.count && title.gap(before: place.lowerBound).contains(.opening)
        /// Whether the brackets hold more than numbers and a name: "(AFC Hilltop)", "(Jets vs Giants)".
        var hasTitleWord = false
        /// Whether something was passed that other things than a team's name can follow: "1 PM Lambeau Field", "1080p".
        var hasTime = false, isAfterTime = false

        while index < title.words.count {
            guard index - end < Self.maxLook else { return .unclear }
            let gap = title.gap(before: index)
            let isInNumber = index > end && title.isNumber(at: index - 1) && title.isNumber(at: index)
            if isInNumber, gap.contains(.colon) { hasTime = true }
            if !isInBrackets || gap.contains(.closing) {
                if gap.contains(.parting), !isInNumber { return .known }
                if gap.contains(.dot), !isInNumber, !isAfterTime {
                    // The dot of "(Sat.)" is inside, that of "(2-4). Next" behind the brackets: both look the same.
                    guard gap.contains(.closing) else { return .known }
                    hasTime = true
                }
                if !isInBrackets, gap.contains(.closing) {
                    // "(Dallas at Houston) Hilltop Stadium".
                    guard isPlaceInBrackets else { return .known }
                    isPlaceInBrackets = false
                }
                isInBrackets = gap.contains(.opening)
                hasTitleWord = false
            }
            if isInBrackets, gap.contains(.at) { hasTitleWord = true }
            isAfterTime = false

            if isNumberMark(at: index, in: title) {
                index += 2
                continue
            }
            let (word, last) = title.wholeWord(startingAt: index)
            let isMark = SportsCompetition.genderWords.contains(word) || (word == "s" && gap == [.sign, .parting])
            // ESPN writes "Houston (M)", "Houston (Women's)" and "Miami (FL)".
            if isInBrackets, isMark || (word == "fl" && index == end && title.words[index - 1] == "miami") {
                hasTitleWord = true
            } else if Self.isPassedNumber(word) {
                if !word.allSatisfy(\.isASCIIDigit) { (hasTime, isAfterTime) = (true, true) }
            } else if Self.isPartOfTime(word, after: title.wordBefore(index)) || (word == "sun" && Self.beginsTime(at: last + 1, in: title)) {
                (hasTime, isAfterTime) = (true, true)
            } else if isInGame(word, at: index, in: title) {
                return .known
            } else if Self.isPlaceTitleWord(word, after: title.wordBefore(index)) {
                let isAdjacent = index == end && !isInBrackets
                if !isAdjacent, mayBeginName(word, endingAt: last, in: title) { return .unclear }
                guard isInBrackets else { return .known }
                hasTitleWord = true
            } else {
                let name = unknownName(from: index, endingAt: last, in: title)
                // The conferences of schools stand there too: "Houston (Hilltop) at ...".
                guard !isCollege, !hasTime, !hasTitleWord, isLongName(name, in: title),
                      !isInBrackets || isLastName(endingAt: name.upperBound, in: title) else { return .unclear }
                let isFirstSide = !mark(before: place.lowerBound, in: title).isThere && mark(after: name.upperBound, in: title).isPairing
                return isFirstSide ? .otherTeam(name) : .otherName
            }
            index = last + 1
        }
        return .known
    }

    /// Where other teams of the place stand in brackets or behind numbers.
    func otherTeamsBehindPlaces(in title: SportsTitle) -> [Range<Int>] {
        places(in: title).compactMap { range in
            guard case .otherTeam(let name) = placeFollower(of: withOwnWords(range, in: title), in: title) else { return nil }
            return name
        }
    }

    /// Where the place stands with an unknown name right behind it: the "New York" of "New York Jets".
    func placesOfOtherTeams(in title: SportsTitle) -> [Range<Int>] {
        places(in: title).compactMap { range in
            let end = withOwnWords(range, in: title).upperBound
            guard end < title.words.count, !title.hasBreak(before: end), isUnknown(at: end, in: title),
                  isLongName(unknownName(from: end, endingAt: end, in: title), in: title) else { return nil }
            return range.lowerBound..<end
        }
    }

    /// Whether a place beside an unknown name makes the text another pairing, so that the nickname alone in another text can
    /// be that team's too. Not so in "FOX 5 New York (WNYW)", "Live at Detroit (Ford Field)" and "Lions at Detroit (Ford Field)".
    func isInOtherPairing(_ place: Range<Int>, in title: SportsTitle) -> Bool {
        !title.contains(nickname)
            && (mark(before: place.lowerBound, in: title).isPairing || mark(after: place.upperBound, in: title).isPairing)
    }

    /// Whether a place stands alone in brackets behind a word nobody knows: "Jets (New York)".
    func isBehindUnknownWord(_ place: Range<Int>, in title: SportsTitle) -> Bool {
        var closing = place.upperBound
        while closing < title.words.count, closing - place.upperBound < Self.maxLook, title.isNumber(at: closing),
              !title.gap(before: closing).contains(.closing) { closing += 1 }
        guard title.gap(before: place.lowerBound).contains(.opening), title.gap(before: closing).contains(.closing) else { return false }

        var index = place.lowerBound
        while index > 0 {
            guard place.lowerBound - index < Self.maxLook else { return true }
            let isInNumber = index < place.lowerBound && title.isNumber(at: index) && title.isNumber(at: index - 1)
            if title.gap(before: index).contains(.parting), !isInNumber { return false }
            let (word, start) = title.wholeWord(endingAt: index - 1)
            if !Self.isPassedNumber(word), !isNumberMark(at: start, in: title) {
                return word == "sky" || !(isInGame(word, at: start, in: title) || Self.isPlaceTitleWord(word, after: title.wordBefore(start)))
            }
            index = start
        }
        return false
    }

    /// Whether "No." stands at `index` with its number, and not New Orleans: "NO 2-4".
    func isNumberMark(at index: Int, in title: SportsTitle) -> Bool {
        title.isNumberMark(at: index) && (!ownWords.contains("no") || title.gap(before: index + 1).contains(.dot))
    }

    // MARK: Pairings

    /// Looks to the left for a mark ("at", "vs", "@") in the same part of a listing, and behind it for a word that can be a
    /// team's. A look that gets to its end counts as one with a mark.
    private func mark(before start: Int, in title: SportsTitle) -> (isThere: Bool, isPairing: Bool) {
        var index = start, isThere = false
        while index > 0, !isParted(before: index, in: title) {
            guard start - index < Self.maxLook else { return (true, false) }
            // "at 8 PM" is none.
            let isBeforeTime = Self.beginsTime(at: index, in: title)
            if title.gap(before: index).contains(.at), !isBeforeTime { isThere = true }
            let (word, wordStart) = title.wholeWord(endingAt: index - 1)
            if isMark(word) {
                if !isBeforeTime { isThere = true }
            } else if isThere, mayBeTeam(word, at: wordStart, in: title) {
                return (true, true)
            }
            index = wordStart
        }
        return (isThere, false)
    }

    /// The same to the right.
    private func mark(after end: Int, in title: SportsTitle) -> (isThere: Bool, isPairing: Bool) {
        var index = end, isThere = false
        while index < title.words.count, index - end < Self.maxLook, !isParted(before: index, in: title) {
            if title.gap(before: index).contains(.at), !Self.beginsTime(at: index, in: title) { isThere = true }
            let (word, last) = title.wholeWord(startingAt: index)
            if isMark(word) {
                if !Self.beginsTime(at: last + 1, in: title) { isThere = true }
            } else if isThere, mayBeTeam(word, at: index, in: title) {
                return (true, true)
            }
            index = last + 1
        }
        return (isThere, false)
    }

    private func isMark(_ word: Substring) -> Bool {
        SportsPairings.marks.contains(word) && !ownWords.contains(word)
    }

    /// Whether a sign parts a listing before the word at `index`, as in `SportsPairings`.
    private func isParted(before index: Int, in title: SportsTitle) -> Bool {
        let gap = title.gap(before: index)
        guard gap.contains(.parting) else { return false }
        var signs = gap.intersection(SportsPairings.partingSigns)
        if title.isNumber(at: index - 1), title.isNumber(at: index) { signs.formIntersection(.listSign) }
        // "Jets -vs- Cowboys".
        if isMark(title.words[index - 1]) || isMark(title.words[index]) { signs.remove(.dash) }
        return !signs.isEmpty
    }

    private func mayBeTeam(_ word: Substring, at index: Int, in title: SportsTitle) -> Bool {
        let before = title.wordBefore(index)
        return isInGame(word, at: index, in: title)
            || !(Self.isPassedNumber(word) || Self.isPartOfTime(word, after: before) || Self.isPlaceTitleWord(word, after: before))
    }

    // MARK: Words

    /// The unknown words side by side from `index` on; the first one ends at `last`.
    private func unknownName(from index: Int, endingAt last: Int, in title: SportsTitle) -> Range<Int> {
        var end = last + 1
        while end < title.words.count, end - index < Self.maxLook, title.gap(before: end) == .space, isUnknown(at: end, in: title) { end += 1 }
        return index..<end
    }

    /// Not "Alt" or "HD".
    private func isLongName(_ name: Range<Int>, in title: SportsTitle) -> Bool {
        name.reduce(0) { $0 + title.words[$1].count } >= 4
    }

    /// Whether a word is one of this team or of the other one.
    private func isInGame(_ word: Substring, at index: Int, in title: SportsTitle) -> Bool {
        ownWords.contains(word) || rivalWords.contains(word) || isInitialOfPlace(at: index, in: title)
            || (isShortCity(word) && !Self.isNeutral(word))
    }

    /// "am" is that of "Texas A&M"; one of a time is passed before.
    private static func isPlaceTitleWord(_ word: Substring, after before: Substring?) -> Bool {
        word != "am" && (isNeutral(word) || isTitleWord(word, after: before)) && !isNumberName(word)
    }

    /// A number, also with its "pm", "th" or "fps", but not "49ers".
    private static func isPassedNumber(_ word: Substring) -> Bool {
        word.first?.isASCIIDigit == true && !isNumberName(word)
    }

    private static func isNumberName(_ word: Substring) -> Bool {
        let rest = word.drop(while: \.isASCIIDigit)
        return rest.count < word.count && rest.count > 2 && !isTitleWord(rest, after: nil)
    }

    private func isUnknown(at index: Int, in title: SportsTitle) -> Bool {
        let word = title.wholeWord(startingAt: index).word
        return word.first?.isASCIIDigit == false && !isInGame(word, at: index, in: title)
            && !Self.isPlaceTitleWord(word, after: title.wordBefore(index))
    }

    /// Whether a title word can be the first one of a team's name: "Big" before a word nobody knows, and "Sky", a team of its
    /// own, unless it is "Sky Sports".
    private func mayBeginName(_ word: Substring, endingAt last: Int, in title: SportsTitle) -> Bool {
        let next = last + 1
        let hasNext = next < title.words.count && title.gap(before: next) == .space
        if word == "sky" { return !hasNext || Self.isNeutral(title.words[next]) || !Self.isTitleWord(title.words[next], after: word) }
        return Self.teamWords.contains(word) && hasNext && isUnknown(at: next, in: title)
    }

    /// Whether only numbers follow a name until its brackets close: "(Jets 2-4)".
    private func isLastName(endingAt end: Int, in title: SportsTitle) -> Bool {
        var index = end
        while !title.gap(before: index).contains(.closing) {
            guard index < title.words.count, index - end < Self.maxLook,
                  title.gap(before: index).isDisjoint(with: [.at, .colon, .opening]) else { return false }
            if isNumberMark(at: index, in: title) {
                index += 2
            } else if title.words[index].allSatisfy(\.isASCIIDigit) {
                index += 1
            } else {
                return false
            }
        }
        return true
    }
}
