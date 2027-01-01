import Foundation

extension FightCard {
    /// Whether the film called `replayTitle` is the replay of this card: it has the card's name, or the numbered
    /// part before the colon ("UFC 333"), or the last names of both main event fighters. A card without a number
    /// ("UFC Fight Night") also takes a film of that name `added` within 4 days after its start.
    public func matches(replayTitle: String, added: Date? = nil) -> Bool {
        let title = SportsReplayYear.removed(from: replayTitle).sportsNormalized
        let fullName = name.sportsNormalized
        if title.containsSportsWords(fullName) { return true }

        let prefix = String(name.prefix { $0 != ":" }).sportsNormalized
        let isNumbered = prefix.contains(where: \.isASCIIDigit)
        if isNumbered, title.containsSportsWords(prefix) { return true }

        if let mainEvent, let red = mainEvent.red.replayName, let blue = mainEvent.blue.replayName,
           title.containsSportsWords(red), title.containsSportsWords(blue) { return true }

        guard !isNumbered, !prefix.isEmpty, title.hasPrefix(prefix), let added else { return false }
        return added >= start && added <= start.addingTimeInterval(4 * 24 * 3600)
    }
}

private extension Fighter {
    /// The last name; nil when it is too short to tell a fighter by.
    var replayName: String? {
        name.sportsNormalized.sportsWords.last.flatMap { $0.count >= 3 ? String($0) : nil }
    }
}

/// One film in a fight folder. `id` is whatever the caller finds the film by.
public struct FightReplay<ID> {
    public let id: ID
    public let title: String
    public let category: FightCategory
    /// When the provider added it.
    public let added: Date?
    public let rank: SportsReplayRank

    /// Nil for a folder without fights.
    public init?(
        id: ID,
        title: String,
        added: Date?,
        folderName: String,
        providerName: String? = nil,
        order: SportsReplayOrder
    ) {
        guard let category = SportsReplayFolder(name: folderName).fightCategory(ofTitle: title) else { return nil }
        self.id = id
        self.title = title
        self.category = category
        self.added = added
        self.rank = order.rank(ofFolder: folderName, provider: providerName)
    }
}

extension FightReplay: Equatable where ID: Equatable {}
extension FightReplay: Hashable where ID: Hashable {}
extension FightReplay: Sendable where ID: Sendable {}

extension FightReplay {
    /// The replays to show: one copy per event, category after category as asked, in each the viewer's first
    /// source first and its newest on top, at most `limit`.
    ///
    /// The best copy has the best rank, then the newest `added`. Without `added` the year, the date and the event
    /// number in the title tell what is newer.
    public static func list(_ replays: [FightReplay], categories: [FightCategory], limit: Int = 30) -> [FightReplay] {
        // First the categories: a copy nobody asked for must not stand in for one that was.
        let best = replays.filter { categories.contains($0.category) }.stablySorted { lhs, rhs in
            lhs.rank != rhs.rank ? lhs.rank < rhs.rank : isNewer(lhs.added, rhs.added)
        }
        var events = Set<String>()
        let sorted = newestFirst(best.filter { events.insert(SportsReplayYear.eventKey(of: $0.title)).inserted })
        var asked = Set<FightCategory>()
        return categories.filter { asked.insert($0).inserted }.flatMap { category in
            sorted.filter { $0.category == category }.prefix(max(0, limit))
        }
    }

    /// The order of `list` within a category, for replays of several: the viewer's first source first, in each the newest on top.
    public static func newestFirst(_ replays: [FightReplay]) -> [FightReplay] {
        replays.map { (replay: $0, title: FightReplayTitle($0.title)) }
            .stablySorted { lhs, rhs in
                // Not the whole rank: an archive folder would push its newer fights down.
                if lhs.replay.rank.source != rhs.replay.rank.source { return lhs.replay.rank.source < rhs.replay.rank.source }
                if lhs.replay.added != rhs.replay.added { return isNewer(lhs.replay.added, rhs.replay.added) }
                return lhs.title.isListed(before: rhs.title)
            }
            .map(\.replay)
    }

    /// A missing time is the oldest.
    private static func isNewer(_ lhs: Date?, _ rhs: Date?) -> Bool {
        guard let lhs else { return false }
        return rhs.map { lhs > $0 } ?? true
    }
}

/// What a fight title says about its age. 0 where it says nothing.
struct FightReplayTitle {
    let year: Int
    /// A date `2026-06-15` as 20260615: weekly shows are often added all at once.
    let date: Int
    /// The first number of up to three digits ("UFC 289").
    let eventNumber: Int
    let normalized: String

    init(_ title: String) {
        normalized = title.sportsNormalized
        year = SportsReplayYear(title)?.separateYear ?? 0
        date = title.firstMatch(of: Self.datePattern).flatMap { Int($0.1 + $0.2 + $0.3) } ?? 0
        eventNumber = SportsReplayYear.removed(from: title).sportsNormalized.sportsWords
            .first { $0.count <= 3 && $0.allSatisfy(\.isASCIIDigit) }
            .flatMap { Int($0) } ?? 0
    }

    func isListed(before other: FightReplayTitle) -> Bool {
        let (own, others) = ((year, date, eventNumber), (other.year, other.date, other.eventNumber))
        return own != others ? own > others : normalized < other.normalized
    }

    private static let datePattern = #/\b(\d{4})-(\d{2})-(\d{2})\b/#.asciiOnlyDigits().wordBoundaryKind(.simple)
}

/// The year at the end of a replay title: `(2026)`, `- 2026` or `2026`.
struct SportsReplayYear {
    private enum Form {
        case parentheses, dash, plain
    }

    private let form: Form
    private let year: Int
    private let isSeparate: Bool
    /// The title before it.
    private let rest: Substring

    init?(_ title: String) {
        var text = title[...]
        func dropSpaces() {
            while text.last?.isWhitespace == true { text.removeLast() }
        }
        dropSpaces()
        let hasParenthesis = text.last == ")"
        if hasParenthesis { text.removeLast() }
        let digits = text.suffix(4)
        guard digits.count == 4, digits.allSatisfy(\.isASCIIDigit), let year = Int(digits) else { return nil }
        self.year = year
        text.removeLast(4)
        if hasParenthesis {
            guard text.last == "(" else { return nil }
            text.removeLast()
            form = .parentheses
            isSeparate = true
        } else {
            isSeparate = text.last.map { $0 == "-" || $0.isWhitespace } ?? false
            let plain = text
            dropSpaces()
            if text.last == "-" {
                text.removeLast()
                form = .dash
            } else {
                text = plain
                form = .plain
            }
        }
        rest = text
    }

    /// The year, unless it hangs on a word ("UFC2026").
    var separateYear: Int? {
        isSeparate ? year : nil
    }

    /// `title` without `(2026)` or `- 2026`. A plain year can belong to the name ("Crown Jewel 2026") and stays.
    static func removed(from title: String) -> String {
        guard let found = SportsReplayYear(title), found.form != .plain else { return title }
        return String(found.rest)
    }

    /// The same for all copies of one event, whichever way each writes the year.
    static func eventKey(of title: String) -> String {
        (SportsReplayYear(title).map { String($0.rest) } ?? title).sportsNormalized
    }
}
