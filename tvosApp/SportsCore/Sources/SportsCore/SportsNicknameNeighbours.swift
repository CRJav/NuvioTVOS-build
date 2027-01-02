import Foundation

/// The words beside a nickname, which several teams share: they tell whose it is. "Eagles" are Philadelphia's alone, after
/// "Philly" or after "NFC Wild Card", and another team's after "Boston College". After a word nobody knows they are listed
/// and never sure: a viewer who is asked loses less than one who gets another game.
extension SportsTeamForms {
    private enum Neighbour {
        /// The team's own place.
        case own
        /// A word of the title, or nothing.
        case clean
        case unknown
        /// A known city of other teams.
        case otherCity
        /// Another team's place, or a word that ends a school's name.
        case otherTeam
    }

    /// How many words a look goes through at most. One that gets there is never sure.
    static let maxLook = 24

    func nicknameHit(at range: Range<Int>, in title: SportsTitle) -> Hit {
        switch neighbour(before: range, in: title) {
        case .own:
            return Hit(range: range, strength: .names, isExplicit: true)
        case .otherTeam, .otherCity:
            return Hit(range: range, strength: .none, isForeign: true)
        case .unknown:
            return Hit(range: range, strength: .unclear, isForeign: true)
        case .clean:
            switch follower(of: range, in: title) {
            case .known: return Hit(range: range, strength: .names)
            case .unknown: return Hit(range: range, strength: .unclear, hasUnknownFollower: true)
            case .unknownInBrackets: return Hit(range: range, strength: .unclear, isForeign: true)
            }
        }
    }

    // MARK: Before the nickname

    /// Looks from a nickname to the left for the word that tells whose it is. Numbers, times and what stands in brackets
    /// tell nothing, so the look goes on behind them: "Toledo #23 Rockets", "Toledo (LIVE) Rockets". A sign ends it:
    /// "Hilltop | Otters", "Eagles-Cardinals". A loop, as a broken title can hold a thousand of them.
    private func neighbour(before range: Range<Int>, in title: SportsTitle) -> Neighbour {
        /// Where the part begins that was looked through.
        var start = range.lowerBound
        var isInBrackets = false, hasNumber = false, isPossessive = false
        /// Whether a number, a time or something in brackets was looked through.
        var hasPassed = false
        /// Set after a part of the team's place that does not begin it, and whether that part can end a school's name.
        var endsSchool: Bool?

        // A part of the place can end another: "Jersey Devils", but "Wayne State Warriors", "Ball St. Cardinals".
        func result(_ found: Neighbour) -> Neighbour {
            guard let endsSchool else { return found }
            switch found {
            case .own, .clean: return .own
            case .unknown: return endsSchool ? .otherTeam : .unknown
            case .otherTeam, .otherCity: return .otherTeam
            }
        }

        while start > 0 {
            guard range.lowerBound - start < Self.maxLook else { return .unknown }
            var gap = title.gap(before: start)
            // Alone in its brackets it belongs to the word before them: "Toledo (Rockets) at Buffalo (Bulls)".
            if start == range.lowerBound, title.gap(before: range.upperBound).contains(.closing) { gap.remove(.opening) }
            // In brackets every mark is passed until they open. The apostrophe of "Joseph's" is passed too.
            if !isPossessive, !isInBrackets || gap.contains(.opening) {
                // "7-5", "7:30".
                let isInNumber = start < range.lowerBound && title.isNumber(at: start) && title.isNumber(at: start - 1)
                if gap.contains(.parting), !isInNumber { break }
                if gap.contains(.opening), !isInBrackets, !hasNumber { break }
                isInBrackets = gap.contains(.closing)
            }
            isPossessive = false

            let last = start - 1
            // "Texas A&M" is read as "texas a and m".
            if title.stands(["a", "and", "m"], at: last - 2) { return .otherTeam }
            // "Eagles Packers", "Cowboys 49ers".
            if rivalNames.contains(where: { title.stands($0, at: start - $0.count) }) { return result(.clean) }

            let partStart = startOfPlacePart(endingAt: last, in: title)
            if partStart < start {
                let part = title.words[partStart..<start]
                // "St." begins St. Louis, and ends "Ball St. Cardinals".
                if placeNames.contains(where: { $0.starts(with: part) }), !part.elementsEqual(["st"]) { return .own }
                endsSchool = endsSchool == true || part.contains(where: Self.schoolWords.contains)
                start = partStart
                continue
            }

            let (word, wordStart) = title.wholeWord(endingAt: last)
            let before = title.wordBefore(wordStart)
            if title.isNumber(at: wordStart) {
                (hasNumber, hasPassed) = (true, true)
            } else if Self.isPartOfTime(word, after: before) || (word == "no" && start < range.lowerBound && title.isNumber(at: start))
                || (word == "sun" && Self.beginsTime(at: start, in: title)) {
                // "Toledo 7 p.m. ET Rockets", "Toledo No. 23 Rockets", "Toledo Sun 1 PM Rockets".
                hasPassed = true
            } else if isInitialOfPlace(at: last, in: title) {
                return .own
            } else if SportsCompetition.sportWords[word]?.contains(String(word)) == true {
                // "Toledo Basketball Rockets", "NFL Football Eagles".
            } else if word == "s", wordStart > 0, title.gap(before: wordStart) == [.sign, .parting] {
                // "Tonight's Eagles", "Saint Joseph's Hawks".
                isPossessive = true
            } else {
                let found = meaning(of: word, endingAt: last, after: before, in: title)
                // "FOX 5 Washington 1 PM Eagles": the city can be the station's.
                if found == .otherCity, hasPassed { return result(.unknown) }
                guard isInBrackets, found == .clean else { return result(found) }
                hasPassed = true
            }
            start = wordStart
        }
        return result(.clean)
    }

    /// Where the words begin that end at `last` and are all part of the team's place; `last + 1` when there are none.
    private func startOfPlacePart(endingAt last: Int, in title: SportsTitle) -> Int {
        var start = last + 1
        while start > 0, last - start < Self.maxLook, start > last || title.gap(before: start).isDisjoint(with: [.sign, .hyphen, .opening]),
              placeNames.contains(where: { $0.contains(title.words[start - 1]) }) { start -= 1 }
        return start
    }

    private func meaning(of word: Substring, endingAt last: Int, after before: Substring?, in title: SportsTitle) -> Neighbour {
        // "Texas AM Jaguars"; that of a time is passed before.
        if word == "am" { return .otherTeam }
        // Before the letters of the city: "at" stands in "atlanta" and "nhl" in "nashville".
        if !cityNames.contains(word), Self.isHarmless(word) { return .clean }
        if isShortCity(word) { return .own }
        // Before the cities: "Super Bowl LV Eagles".
        if Self.isTitleWordThere(word, after: before) { return .clean }
        if Self.schoolWords.contains(word) { return .otherTeam }
        if Self.cityWords.contains(word) || Self.longCityNames.contains(where: { title.stands($0, at: last + 1 - $0.count) }) { return .otherCity }
        return Self.isTitleWord(word, after: before) ? .clean : .unknown
    }

    /// Whether a time begins at `index`: "1 PM", "7:30", "7pm". Before one "Sun" is the day, before another number it can be
    /// a team's: "Arizona State Sun 7-5 Devils".
    static func beginsTime(at index: Int, in title: SportsTitle) -> Bool {
        guard index < title.words.count, title.isNumber(at: index) else { return false }
        let number = title.words[index], rest = number.drop(while: \.isASCIIDigit)
        guard number.count - rest.count <= 2 else { return false }
        if ["am", "pm", "a", "p"].contains(rest) { return true }
        guard rest.isEmpty, index + 1 < title.words.count else { return false }
        if title.isNumber(at: index + 1) { return title.gap(before: index + 1).contains(.colon) }
        return !title.hasBreakBeyondDot(before: index + 1) && isPartOfTime(title.wholeWord(startingAt: index + 1).word, after: number)
    }

    // MARK: After the nickname

    private enum Follower {
        /// A word of the title or of a team of the game, or nothing.
        case known
        /// "Kings XI Punjab".
        case unknown
        /// Most likely the place: "Giants (NY) at Cardinals (ARI)".
        case unknownInBrackets
    }

    /// The first word after a nickname. Numbers are looked through, in brackets times too: "Rockets (7-5, Toledo)", "Rockets
    /// No. 23 Toledo", "Rockets (7 PM Toledo)".
    private func follower(of range: Range<Int>, in title: SportsTitle) -> Follower {
        var index = range.upperBound
        var isInBrackets = false, hasTime = false
        while index < title.words.count {
            guard index - range.upperBound < Self.maxLook else { return .unknown }
            let gap = title.gap(before: index)
            if !isInBrackets || gap.contains(.closing) {
                // "Eagles at Packers (8:15 PM) Lambeau Field".
                if hasTime { return .known }
                let isInNumber = index > range.upperBound && title.isNumber(at: index - 1) && title.isNumber(at: index)
                if !gap.isDisjoint(with: [.parting, .dot]), !isInNumber { return .known }
                isInBrackets = gap.contains(.opening)
            }
            if isNumberMark(at: index, in: title) {
                index += 2
                continue
            }
            let (word, end) = title.wholeWord(startingAt: index)
            if isInBrackets, Self.isPartOfTime(word, after: title.wordBefore(index)) {
                hasTime = true
            } else if !title.isNumber(at: index) {
                let isKnown = ownWords.contains(word) || isShortCity(word) || isInitialOfPlace(at: index, in: title) || rivalWords.contains(word)
                    || word == "sun" || word == "am" || Self.timeZones.contains(word)
                    // "Eagles of Hilltop".
                    || (word != "of" && Self.isTitleWord(word, after: title.wordBefore(index)))
                return isKnown ? .known : isInBrackets ? .unknownInBrackets : .unknown
            }
            index = end + 1
        }
        return .known
    }
}
