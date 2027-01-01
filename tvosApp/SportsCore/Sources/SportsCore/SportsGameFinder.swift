import Foundation

/// Finds one game in texts. Made once for a game and asked about every channel.
struct SportsGameFinder {
    let competition: SportsCompetition
    /// Whether the game is a session of a race weekend, which has no teams.
    let isRace: Bool
    private let teams: [SportsTeamForms]
    private let firstWords: [Set<Substring>]
    private let session: SportsRaceSession?
    /// The words that tell this Grand Prix from the others.
    private let raceWords: [Substring]

    init(_ game: SportsGame) {
        let competition = SportsCompetition(leagueKey: game.leagueKey)
        self.competition = competition
        isRace = game.competitors.isEmpty
        teams = game.competitors.map { SportsTeamForms($0, in: competition) }
        firstWords = teams.map(\.firstWords)
        session = SportsRaceSession(code: game.sessionCode)
        raceWords = game.title.sportsNormalized.sportsWords.filter { $0.count >= 4 && !SportsRaceSession.commonWords.contains($0) }
    }

    /// How surely a text names the game. A text about another competition never does.
    func strength(in title: SportsTitle) -> SportsMentionStrength {
        if isRace {
            guard let session, SportsRaceSession.isFormula1(title) else { return .none }
            return SportsRaceSession(in: title) == session ? .names : .none
        }
        guard firstWords.allSatisfy({ words in title.words.contains(where: words.contains) }) else { return .none }

        let hits = teams.map { $0.hits(in: title) }
        let own = hits.indices.map { index in
            // "Florida" inside "Florida St" is not Florida when both play.
            hits[index].filter { hit in
                !hits.indices.contains { $0 != index && hits[$0].contains { $0.range.covers(hit.range) } }
            }
        }
        let strengths = own.map { $0.map(\.strength).max() ?? .none }
        guard !strengths.contains(.none), !competition.isRuledOut(by: title) else { return .none }
        // Two teams of one city need it twice: "Los Angeles at Dallas" is not Rams at Chargers.
        if strengths.allSatisfy({ $0 == .places }), Set(own.joined().map(\.range)).count < own.count { return .none }
        let isTagged = competition.isTagged(in: title)
        let sure = strengths.map { $0 == .places && isTagged ? .names : $0 }
        if sure.allSatisfy({ $0 == .names }) { return .names }
        return sure.allSatisfy { $0 == .places } ? .places : .partly
    }

    /// Whether a channel's name can mean this Grand Prix: it carries no time, and "F1 Qualifying" is on every time.
    func namesGrandPrix(_ channelName: SportsTitle) -> Bool {
        raceWords.isEmpty || raceWords.contains(where: channelName.words.contains)
    }
}

/// The sessions of a race weekend, as far as titles tell them apart.
enum SportsRaceSession {
    case practice
    case qualifying
    case sprintQualifying
    case sprint
    case race

    /// From ESPN's code; nil for an unknown one.
    init?(code: String?) {
        switch code?.lowercased() {
        case "fp1", "fp2", "fp3": self = .practice
        case "qual": self = .qualifying
        case "ss": self = .sprintQualifying
        case "sr": self = .sprint
        case "race": self = .race
        default: return nil
        }
    }

    /// From a title; one without a word for a session is the race.
    init(in title: SportsTitle) {
        func has(_ words: Set<Substring>) -> Bool { title.words.contains(where: words.contains) }
        let isQualifying = has(["qualifying", "qualification", "quali", "shootout"])
        if has(["sprint"]) {
            self = isQualifying ? .sprintQualifying : .sprint
        } else if isQualifying {
            self = .qualifying
        } else {
            self = has(["practice", "fp1", "fp2", "fp3"]) ? .practice : .race
        }
    }

    static func isFormula1(_ title: SportsTitle) -> Bool {
        if title.words.contains(where: otherSeries.contains) || title.contains(["formula", "e"]) { return false }
        return isFormula1Channel(title)
            || [["formula", "1"], ["formula", "one"], ["grand", "prix"], ["gran", "premio"]].contains(where: title.contains)
    }

    /// Whether a channel carries Formula 1, whatever networks ESPN lists.
    static func isFormula1Channel(_ name: SportsTitle) -> Bool {
        name.words.contains { $0 == "f1" || $0 == "f1tv" }
    }

    private static let otherSeries: Set<Substring> = ["motogp", "indycar", "moto2", "moto3", "f2", "f3"]

    /// Words in the name of a Grand Prix that do not tell which one it is.
    static let commonWords: Set<Substring> = [
        "grand", "prix", "gran", "premio", "formula", "f1", "airways", "airlines", "cruises", "aramco", "heineken",
        "pirelli", "lenovo",
    ]
}
