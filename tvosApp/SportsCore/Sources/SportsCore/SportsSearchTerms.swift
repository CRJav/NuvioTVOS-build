import Foundation

/// What to look for among all stored channels and programmes before `rankedChannels` decides what really fits.
/// Broad on purpose, and cheap.
public struct SportsSearchTerms: Hashable, Sendable {
    /// Looked for in the title and the subtitle of a programme.
    public let guideTerms: [String]
    /// Looked for in the names of channels: the words of a group in their order.
    public let channelNameTerms: [[String]]

    private let guideFinder: SportsTextFinder
    private let channelNameFinder: SportsTextFinder

    /// - Parameter homeCity: its local stations are looked for by name.
    public init(game: SportsGame, homeCity: String?) {
        if game.competitors.isEmpty {
            self.init(guideTerms: ["Formula 1", "F1", "Grand Prix"], channelNameTerms: [["F1"]])
            return
        }
        let competition = SportsCompetition(leagueKey: game.leagueKey)
        let teams = game.competitors.flatMap { team -> [String] in
            guard competition.isSoccer else { return Self.names(of: team) }
            // A guide may spell the club differently ("FC Bayern München").
            return [SportsTeamForms.distinctiveWord(of: team.name.sportsNormalized.sportsWords, minLength: 3) ?? team.shortName]
        }.withoutRepeats()

        var groups = teams.map { [$0] }
        // Many schools share a word, so a search for both finds the game's own channel among many.
        if competition.isCollege, game.competitors.count == 2 {
            let forms = game.competitors.map { team in
                (Self.names(of: team) + [team.abbreviation].compactMap { $0 }.filter { $0.count >= 3 }).withoutRepeats()
            }
            for first in forms[0] {
                for second in forms[1] { groups += [[first, second], [second, first]] }
            }
        }
        let homeCity = homeCity?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        for network in game.broadcasts.map(SportsNetwork.init) {
            groups += network.patterns.map(\.searchWords)
            if network.isLocal, !homeCity.isEmpty { groups.append([network.normalizedName, homeCity]) }
        }
        self.init(guideTerms: teams, channelNameTerms: groups.withoutRepeats())
    }

    init(guideTerms: [String], channelNameTerms: [[String]]) {
        self.guideTerms = guideTerms
        self.channelNameTerms = channelNameTerms
        guideFinder = SportsTextFinder(groups: guideTerms.map { [$0] })
        channelNameFinder = SportsTextFinder(groups: channelNameTerms)
    }

    public func findsChannel(named name: String) -> Bool {
        channelNameFinder.finds(name)
    }

    public func findsProgramme(title: String?, subtitle: String?) -> Bool {
        [title, subtitle].contains { $0.map(guideFinder.finds) == true }
    }

    /// The nickname, and the place: a college team's short name is shortened ("Abilene Chrstn"), its place is not.
    private static func names(of team: SportsCompetitor) -> [String] {
        [team.shortName.count >= 3 ? team.shortName : team.name] + [team.location].compactMap { $0 }.filter { $0.count >= 4 }
    }
}

extension SportsNetworkPattern {
    /// The first word finds all channels of the network. Where it is only the beginning of a word, all words are needed.
    fileprivate var searchWords: [String] {
        (isFirstWordOpen ? words : Array(words.prefix(1))).map(String.init)
    }
}

/// Finds groups of words in a text: each word anywhere after the one before, also inside another word. Case and
/// accents do not count on either side; every sign stands for itself. A group without words finds nothing.
struct SportsTextFinder: Hashable, Sendable {
    private let groups: [[[UInt8]]]

    init(groups: [[String]]) {
        self.groups = groups.map { group in
            group.map { Self.folded($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter { !$0.isEmpty }
        }.filter { !$0.isEmpty }
    }

    func finds(_ text: String) -> Bool {
        let text = Self.folded(text)
        return text.withUnsafeBufferPointer { text in
            groups.contains { group in
                var start = 0
                return group.allSatisfy { word in
                    guard let end = Self.end(of: word, in: text, from: start) else { return false }
                    start = end
                    return true
                }
            }
        }
    }

    /// Where the first `word` at or after `start` ends.
    private static func end(of word: [UInt8], in text: UnsafeBufferPointer<UInt8>, from start: Int) -> Int? {
        var index = start
        while index + word.count <= text.count {
            var length = 0
            while length < word.count, text[index + length] == word[length] { length += 1 }
            if length == word.count { return index + length }
            index += 1
        }
        return nil
    }

    private static func folded(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8)
        if bytes.allSatisfy({ $0 < 0x80 }) {
            return bytes.map { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) ? $0 | 0x20 : $0 }
        }
        let letters = text.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.properties.generalCategory != .nonspacingMark }
        return Array(String(String.UnicodeScalarView(letters)).lowercased().utf8)
    }
}

extension Array where Element: Hashable {
    /// Each element once, at its first place.
    fileprivate func withoutRepeats() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
