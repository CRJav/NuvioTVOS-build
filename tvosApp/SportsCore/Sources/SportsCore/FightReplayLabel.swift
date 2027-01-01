import Foundation

/// A film of a card that comes in several.
public enum FightReplayPart: Hashable, Sendable {
    case earlyPrelims, prelims, mainCard
    case part(Int)
    /// A show over two evenings.
    case night(Int)
}

/// What a fight replay is called, without any display text.
///
/// A provider's title can hold the result. While scores are hidden nothing of it is shown but the names of two fighters;
/// everything else is spelled as in the tables here or as ESPN has it.
public enum FightReplayLabel: Hashable, Sendable {
    public struct Fighters: Hashable, Sendable {
        public let red: String
        public let blue: String
    }

    /// Scores are shown: the title as sent.
    case title(String)
    /// At least one of `event` and `fighters` is there. `date` only where the event alone does not say which one it was.
    case named(event: String?, fighters: Fighters?, parts: [FightReplayPart], date: SportsDay?)
    /// Nothing in the title is known. `date` is nil when the provider does not say when it was added either.
    case category(FightCategory, parts: [FightReplayPart], date: SportsDay?)
}

extension FightReplay {
    /// `cards`: those the replay can be of. `zone`: the viewer's, for the day it was added.
    public func label(showsAllScores: Bool, cards: [FightCard], zone: TimeZone) -> FightReplayLabel {
        if showsAllScores { return .title(title) }
        let read = FightTitleReading(title, category: category)
        let event = read.event
        if let fighters = read.fighters {
            return .named(event: event.map(read.name), fighters: fighters, parts: read.parts, date: nil)
        }
        // An old fight of the same two must not get the new card's name.
        let number = event.flatMap { $0.isNumbered ? $0.name.sportsNormalized : nil }
        let card = cards.first { card in
            card.matches(replayTitle: title, added: added)
                && number.map { card.name.sportsNormalized.containsSportsWords($0) } ?? true
        }
        if let card { return .named(event: card.name, fighters: nil, parts: read.parts, date: nil) }

        let date = read.date ?? added.map { SportsDay($0, in: zone) }
        guard let event else { return .category(category, parts: read.parts, date: date) }
        let isDated = !event.isNumbered && !(event.isAnnual && read.year != nil)
        return .named(event: read.name(of: event), fighters: nil, parts: read.parts, date: isDated ? date : nil)
    }
}

/// The pieces of a fight title that are known for sure.
private struct FightTitleReading {
    struct Event {
        let name: String
        var isNumbered = false
        /// Once a year: the year belongs to its name.
        var isAnnual = false
    }

    private enum Piece {
        case event(Event), part(FightReplayPart), date(SportsDay), year(Int)
        /// Says nothing about the fight: "Full Event", "1080p".
        case filler
    }

    /// A word, or a sign between two parts of a title.
    private struct Unit {
        let text: String
        /// Normalized; "Night's" has two. Empty for a sign.
        let words: [String]
        var isSign = false
        var isKnown = false

        var isVersus: Bool { !isSign && !isKnown && (["v", "v."].contains(text) || ["vs", "vs."].contains(text.lowercased())) }
        /// A name can begin or end beside it.
        var isBound: Bool { isSign || isKnown }
    }

    private(set) var event: Event?
    private(set) var parts: [FightReplayPart] = []
    private(set) var date: SportsDay?
    private(set) var year: Int?
    private(set) var fighters: FightReplayLabel.Fighters?
    private var units: [Unit]
    private let isWrestling: Bool

    init(_ title: String, category: FightCategory) {
        units = Self.units(of: title)
        isWrestling = category == .wwe
        var index = 0
        while index < units.count {
            guard let (piece, end) = piece(at: index) else {
                index += 1
                continue
            }
            switch piece {
            // One with a number says more than any before it.
            case .event(let found): if event == nil || (found.isNumbered && event?.isNumbered == false) { event = found }
            case .part(let found): if !parts.contains(found) { parts.append(found) }
            case .date(let found): date = date ?? found
            case .year(let found): year = year ?? found
            case .filler: break
            }
            for known in index..<end { units[known].isKnown = true }
            index = end
        }
        fighters = readFighters()
    }

    func name(of event: Event) -> String {
        guard event.isAnnual, !event.isNumbered, let year else { return event.name }
        return "\(event.name) \(year)"
    }

    // MARK: Words

    private static let signs = Set<Character>(":|(),·–—[]•")

    private static func units(of title: String) -> [Unit] {
        var units: [Unit] = []
        var text = ""
        func endWord() {
            guard !text.isEmpty else { return }
            units.append(Unit(text: text, words: text.sportsNormalized.sportsWords.map(String.init)))
            text = ""
        }
        let characters = Array(title)
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            // "Frost-Rivers" is one word.
            let isDash = character == "-" && (text.isEmpty || !(next.isLetter || next.isNumber))
            if character.isWhitespace {
                endWord()
            } else if isDash || signs.contains(character) {
                endWord()
                units.append(Unit(text: String(character), words: [], isSign: true))
            } else {
                text.append(character)
            }
        }
        endWord()
        return units
    }

    /// Where `phrase` ends that begins at `start`; nil when it does not stand there.
    private func end(of phrase: [String], at start: Int) -> Int? {
        var rest = phrase[...]
        var index = start
        while !rest.isEmpty {
            guard index < units.count, !units[index].words.isEmpty, rest.starts(with: units[index].words) else { return nil }
            rest = rest.dropFirst(units[index].words.count)
            index += 1
        }
        return index
    }

    private func number(at index: Int) -> Int? {
        guard index < units.count, units[index].words.count == 1, let word = units[index].words.first,
              word.count <= 4, word.allSatisfy(\.isASCIIDigit) else { return nil }
        return Int(word)
    }

    // MARK: Pieces

    private func piece(at index: Int) -> (Piece, end: Int)? {
        guard !units[index].isSign else { return nil }
        if let found = dateOrYear(at: index) { return found }
        if let (event, end) = isWrestling ? show(at: index) ?? card(at: index) : card(at: index) { return (.event(event), end) }
        if let (part, end) = part(at: index) { return (.part(part), end) }
        for phrase in Self.fillers {
            if let end = end(of: phrase, at: index) { return (.filler, end) }
        }
        return nil
    }

    private func dateOrYear(at index: Int) -> (Piece, end: Int)? {
        let words = units[index].words
        let numbers = words.compactMap { $0.allSatisfy(\.isASCIIDigit) ? Int($0) : nil }
        if words.count == 3, numbers.count == 3 {
            if words.map(\.count) == [4, 2, 2] {
                let day = SportsDay(year: numbers[0], month: numbers[1], day: numbers[2])
                // February 30 becomes another day.
                return (day.adding(days: 0) == day ? .date(day) : .filler, index + 1)
            }
            // Which of the two is the month is not known.
            return words.contains { $0.count == 4 } ? (.filler, index + 1) : nil
        }
        if let year = number(at: index), Self.years.contains(year) { return (.year(year), index + 1) }
        guard index + 1 < units.count else { return nil }
        let pair = [words, units[index + 1].words]
        let isMonthAndDay = [pair, pair.reversed()].contains { pair in
            pair[0].count == 1 && pair[1].count == 1 && Self.months.contains(pair[0][0])
                && pair[1][0].wholeMatch(of: #/[0-9]{1,2}(?:st|nd|rd|th)?/#) != nil
        }
        return isMonthAndDay ? (.filler, index + 2) : nil
    }

    private func part(at index: Int) -> (FightReplayPart, end: Int)? {
        for (phrase, part) in Self.partNames {
            if let end = end(of: phrase, at: index) { return (part, end) }
        }
        guard index + 1 < units.count, let word = units[index].words.first, units[index].words.count == 1,
              let number = number(at: index + 1) ?? Self.numberWords[units[index + 1].words.joined(separator: " ")],
              (1...20).contains(number) else { return nil }
        switch word {
        case "part", "pt": return (.part(number), index + 2)
        case "night" where isWrestling: return (.night(number), index + 2)
        default: return nil
        }
    }

    /// A card of a fight promotion, by its number.
    private func card(at index: Int) -> (Event, end: Int)? {
        for series in Self.series {
            // "One" is a word as well.
            if series.phrase == ["one"], index > 0 { continue }
            guard let end = end(of: series.phrase, at: index) else { continue }
            // "UFC 5 round war" is not UFC 5.
            let isCount = end + 1 < units.count && units[end + 1].words.first.map(Self.counted.contains) == true
            if let number = number(at: end), (1...999).contains(number), !isCount {
                return (Event(name: "\(series.name) \(number)", isNumbered: true), end + 1)
            }
            if !series.needsNumber { return (Event(name: series.name), end) }
        }
        return nil
    }

    /// A WWE show, with or without "WWE" before it.
    private func show(at index: Int) -> (Event, end: Int)? {
        let start = end(of: ["wwe"], at: index) ?? index
        for show in Self.shows {
            guard let end = end(of: show.phrase, at: start) else { continue }
            let name = "WWE \(show.name)"
            if let number = number(at: end), !Self.years.contains(number) || units[end].text.hasPrefix("#") {
                switch show.kind {
                // A small number without a sign can be anything.
                case .weekly where number > 99 || units[end].text.hasPrefix("#"):
                    return (Event(name: "\(name) #\(number)", isNumbered: true), end + 1)
                case .annualWithNumber where (1...99).contains(number):
                    return (Event(name: "\(name) \(number)", isNumbered: true), end + 1)
                default: break
                }
            }
            return (Event(name: name, isAnnual: show.kind == .annual || show.kind == .annualWithNumber), end)
        }
        return nil
    }

    // MARK: Fighters

    /// Both names around the first "vs", or nothing: a name that can't be told from what stands around it is none.
    private func readFighters() -> FightReplayLabel.Fighters? {
        guard let versus = units.firstIndex(where: \.isVersus) else { return nil }
        var start = versus, end = versus + 1
        while start > 0, !units[start - 1].isBound { start -= 1 }
        while end < units.count, !units[end].isBound { end += 1 }
        let red = units[start..<versus], blue = units[(versus + 1)..<end]
        guard Self.isName(red), Self.isName(blue) else { return nil }
        // "Stone vs Marsh Stone": the second one is the start of a sentence.
        let words = Self.tellingWords(red) + Self.tellingWords(blue)
        guard Set(words).count == words.count else { return nil }
        func text(_ units: ArraySlice<Unit>) -> String { units.map(\.text).joined(separator: " ") }
        return FightReplayLabel.Fighters(red: text(red), blue: text(blue))
    }

    private static func isName(_ units: ArraySlice<Unit>) -> Bool {
        guard (1...3).contains(units.count), let last = units.last, last.text.filter(\.isLetter).count > 1 else { return false }
        return units.allSatisfy(isNameWord) && units.contains { !particles.contains($0.text.lowercased()) }
    }

    private static func isNameWord(_ unit: Unit) -> Bool {
        let text = unit.text
        guard let first = text.first, text.allSatisfy({ $0.isLetter || "'’.-".contains($0) }),
              first.isUppercase || particles.contains(text) else { return false }
        // "W" is a result, "W." an initial. After a longer word than "Jr." the dot ends a sentence.
        let dotted: [Substring] = text.split(separator: ".", omittingEmptySubsequences: false).dropLast()
        guard text.split(separator: "-").allSatisfy({ $0.count > 1 }), dotted.allSatisfy({ $0.count <= 2 }) else { return false }
        // "Marsh's" belongs to what follows. "K.O." is found too.
        return !["'s", "’s"].contains { text.hasSuffix($0) } && !unit.words.contains(where: notNames.contains)
            && !notNames.contains(unit.words.joined())
    }

    /// The words that can't be there twice.
    private static func tellingWords(_ units: ArraySlice<Unit>) -> [String] {
        units.flatMap(\.words).filter { !particles.contains($0) && $0 != "jr" && $0 != "sr" }
    }
}

// MARK: - Tables

extension FightTitleReading {
    private struct Series {
        let name: String
        let phrase: [String]
        /// Without one it is only the promotion.
        let needsNumber: Bool

        init(_ name: String, as phrase: String? = nil, needsNumber: Bool = true) {
            self.name = name
            self.phrase = words(phrase ?? name.sportsNormalized)
            self.needsNumber = needsNumber
        }
    }

    private struct Show {
        enum Kind { case weekly, annual, annualWithNumber, other }
        let name: String
        let phrase: [String]
        let kind: Kind

        init(_ name: String, as phrase: String? = nil, _ kind: Kind = .annual) {
            self.name = name
            self.phrase = words(phrase ?? name.sportsNormalized)
            self.kind = kind
        }
    }

    private static func words(_ text: String) -> [String] { text.sportsWords.map(String.init) }

    /// In each table a longer name stands before the one it begins with.
    private static let series = [
        Series("UFC Fight Night", needsNumber: false), Series("UFC on ESPN"), Series("UFC on ABC"), Series("UFC on FOX"), Series("UFC"),
        Series("ONE Friday Fights", needsNumber: false), Series("ONE Fight Night", needsNumber: false),
        Series("ONE", as: "one championship"), Series("ONE", as: "one fc"), Series("ONE"),
        Series("BKFC Fight Night", needsNumber: false), Series("BKFC"), Series("PFL"),
        Series("Bellator", as: "bellator mma"), Series("Bellator"),
    ]

    private static let shows = [
        Show("Raw", .weekly), Show("SmackDown", .weekly), Show("SmackDown", as: "smack down", .weekly), Show("NXT", .weekly),
        Show("Main Event", .weekly),
        Show("Saturday Night's Main Event", .other), Show("Saturday Night's Main Event", as: "saturday nights main event", .other),
        Show("WrestleMania", .annualWithNumber), Show("Royal Rumble"), Show("SummerSlam"), Show("Survivor Series"),
        Show("Money in the Bank"), Show("Crown Jewel"), Show("Backlash"), Show("Elimination Chamber"), Show("Night of Champions"),
        Show("Clash at the Castle"), Show("Clash of Champions"), Show("Clash in Paris"), Show("Clash in Italy"),
        Show("King and Queen of the Ring"), Show("King of the Ring"), Show("Extreme Rules"), Show("Hell in a Cell"),
        Show("Bad Blood"), Show("Bash in Berlin"), Show("Fastlane"),
    ]

    private static let partNames: [(phrase: [String], part: FightReplayPart)] = [
        (words("early prelims"), .earlyPrelims), (words("early preliminary card"), .earlyPrelims), (words("prelims"), .prelims),
        (words("preliminary card"), .prelims), (words("main card"), .mainCard),
    ]

    private static let numberWords = ["one": 1, "two": 2, "three": 3]

    private static let fillers = [
        "full fight", "full event", "full show", "full card", "full match", "full replay", "full", "replays", "replay", "live",
        "ppv", "pay per view", "co main event", "main event", "720p", "1080p", "1080i", "2160p", "480p", "4k", "hd", "fhd", "uhd",
        "hdr", "50fps", "60fps", "ufc", "pfl", "bellator", "bkfc", "wwe", "one championship", "one fc", "mma", "boxing",
    ].map(words)

    private static let years = 1900...2099

    private static let months = Set(words("""
        jan january feb february mar march apr april may jun june jul july aug august sep sept september oct october nov november
        dec december
        """.sportsNormalized))

    /// After a number they say that it counts something.
    private static let counted = Set(words("round rounds rd rds minute minutes min second seconds sec time times fight fights win wins"))

    private static let particles = Set(words("de da das di do dos du del della van von den der ten ter el al la le bin ibn ben st"))

    /// Words of results, of praise and of plain sentences. A fighter called like one of them only loses the name here.
    private static let notNames = Set(words("""
        an and the with without after before in on at for to of over off up down his her is was are were be this that how why who
        what when as from into via by vs
        win wins won winner winners winning lose loses lost loser loss losing beat beats beaten beating defeat defeats defeated
        defeating def victory victorious victor triumph triumphs survive survives survived edge edges edged outpoint outpoints
        outpointed dominate dominates dominated dominant domination destroy destroys destroyed crush crushes crushed batter batters
        smash smashes smashed drop drops dropped floor floors floored hurt hurts get gets got go goes take takes took make makes
        ko kos kod ked tko tkos tkod knock knocks knocked knockout knockouts out cold sleep sleeps submit submits submitted submission
        submissions sub tap taps tapped tapout choke chokes choked armbar triangle guillotine kimura rnc kick kicks punch punches
        decision decisions split unanimous majority technical draw draws drawn tie tied dq disqualified disqualification disqualifies nc
        no contest stop stops stopped stoppage finish finishes finished finisher finishing end ends ended ending round rounds rd
        first second third fourth fifth final minute minutes seconds quick quickly fast easy easily early late
        retain retains retained defend defends defended defense claim claims claimed capture captures captured earn earns earned
        dethrone dethrones dethroned crown crowned crowns new and still champ champs champion champions championship title titles belt
        belts undisputed undefeated unbeaten unified interim vacant history record streak perfect
        upset upsets shock shocks shocked shocker shocking stun stuns stunned stunner stunning surprise surprises surprising huge big
        massive insane crazy epic brutal vicious bloody war wild incredible amazing unbelievable controversial controversy robbery
        robbed comeback revenge return returns rematch debut retire retires retired retirement injury injured doctor corner referee
        result results highlight highlights recap review reaction reactions interview analysis breakdown score scores scorecard
        scorecards best greatest top moment moments must see watch official extended video clip free fight fights bout match event show
        card tonight night world heavyweight middleweight welterweight lightweight featherweight bantamweight flyweight strawweight
        cruiserweight catchweight weight
        ud sd md slept sleeper sleeping flatten flattens flattened forfeit forfeits forfeited overturn overturns overturned avenge
        avenges avenged trilogy repeat repeats outclass outclasses outclassed ruthless
        """.sportsNormalized))
}
