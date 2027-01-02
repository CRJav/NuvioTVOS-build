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
        let forms = game.competitors.map { SportsTeamForms($0, in: competition) }
        teams = forms.indices.map { index in
            var team = forms[index]
            team.meet(forms.indices.filter { $0 != index }.map { forms[$0] })
            return team
        }
        firstWords = teams.map(\.firstWords)
        session = SportsRaceSession(code: game.sessionCode)
        raceWords = game.title.sportsNormalized.sportsWords.filter { $0.count >= 4 && !SportsRaceSession.commonWords.contains($0) }
    }

    /// What a text says about the game.
    struct Mention {
        var strength = SportsMentionStrength.none
        /// Whether the text holds every nickname or place of the game, and one of them only beside a word that is, or may
        /// be, another team's. Another text that seems to name the game may then mean the same other one.
        var isDoubtful = false
        /// Whether the text says of every team which one it is, by the full name, the place or its code.
        var isExplicit = false
    }

    /// What one text says about each team of the game.
    private struct Reading {
        /// By the places where the teams play each other.
        var strengths: [SportsMentionStrength]
        var isForeign: [Bool]
        var isExplicit: [Bool]
        /// Whether the text holds the team at all, if only as another one of this name.
        var isHit: [Bool]
        /// In how many places of the text a team stands.
        var count: Int
        /// Whether both teams are there and do not play each other: "Eagles at Cowboys, Packers at Cardinals".
        var isApart = false
        /// Whether they then are in two games for certain.
        var isOtherGame = false
    }

    /// How surely a text names the game. A text about another competition never does.
    func strength(in title: SportsTitle) -> SportsMentionStrength {
        mention(in: title).strength
    }

    func mention(in title: SportsTitle) -> Mention {
        if isRace {
            guard let session, SportsRaceSession.isFormula1(title) else { return Mention() }
            return Mention(strength: SportsRaceSession(in: title) == session ? .names : .none)
        }
        return mention(in: [title])
    }

    /// What the fields of one programme, its title and its subtitle, say together about a game of teams. Each is read for
    /// itself, so that no word of one is taken for a neighbour of the other's.
    func mention(in fields: [SportsTitle]) -> Mention {
        guard firstWords.allSatisfy({ words in fields.contains { $0.words.contains(where: words.contains) } }) else { return Mention() }
        let readings = fields.map(reading)
        guard fields.count > 1 else { return mention(of: readings, in: fields) }

        let alone = fields.indices.map { mention(of: [readings[$0]], in: [fields[$0]]) }
        // A field about another game adds nothing to this one.
        let kept = fields.indices.filter { !namesOtherGame(fields[$0], readings[$0], alone[$0].strength) }
        var result = mention(of: kept.map { readings[$0] }, in: fields)
        // "Eagles at Cardinals" over "EMU Eagles at BSU Cardinals".
        result.isDoubtful = !result.isExplicit && (result.isDoubtful || kept.contains { alone[$0].isDoubtful })
        // "Eagles - Cowboys" over "Packers - Cardinals", as when a sign stands between them.
        let isSplit = kept.count > 1 && !kept.contains { !readings[$0].strengths.contains(.none) }
            && kept.allSatisfy { SportsPairings(fields[$0], teams: teams).hasUnknownWord }
        if result.isDoubtful || isSplit { result.strength = min(result.strength, .unclear) }
        // A listing with both teams in two games is still listed.
        if result.strength == .none, readings.contains(where: \.isApart), !competition.isRuledOut(by: fields) { result.strength = .unclear }
        return result
    }

    private func reading(of title: SportsTitle) -> Reading {
        let hits = teams.map { $0.hits(in: title) }
        var own = hits.indices.map { index in
            // "Florida" inside "Florida St" is not Florida when both play.
            hits[index].filter { hit in
                !hits.indices.contains { $0 != index && hits[$0].contains { $0.range.covers(hit.range) } }
            }
        }
        var reading = Reading(
            strengths: [], isForeign: own.map { $0.contains(where: \.isForeign) },
            isExplicit: own.map { $0.contains(where: \.isExplicit) }, isHit: own.map { !$0.isEmpty }, count: 0
        )
        if own.count == 2, own.allSatisfy({ $0.contains { $0.strength > .none } }) { keepMeetingHits(&own, in: title, &reading) }
        reading.strengths = own.map { $0.map(\.strength).max() ?? .none }
        reading.count = Set(own.joined().map(\.range)).count
        if reading.isApart {
            reading.strengths = reading.strengths.map { min($0, .unclear) }
            reading.isForeign = [true, true]
            reading.isExplicit = [false, false]
        }
        if title.hasLongInitials {
            reading.strengths = reading.strengths.map { min($0, .unclear) }
            reading.isForeign = reading.isHit
            reading.isExplicit = own.map { _ in false }
        }
        return reading
    }

    /// Leaves the hits of each team that meet one of the other: in "Eagles at Cowboys • Packers at Cardinals" none does.
    private func keepMeetingHits(_ own: inout [[SportsTeamForms.Hit]], in title: SportsTitle, _ reading: inout Reading) {
        let pairings = SportsPairings(title, teams: teams)
        let named = own.map { $0.filter { $0.strength > .none } }
        let places = named.map { $0.map { pairings.place(of: $0.range) } }
        var meets = named.map { $0.map { _ in false } }
        var isApart = false, isOtherGame = false
        for first in named[0].indices {
            for second in named[1].indices {
                let hits = [named[0][first], named[1][second]]
                // Two teams of one city need it twice.
                if hits.allSatisfy({ $0.strength == .places }), hits[0].range.overlaps(hits[1].range) { continue }
                switch pairings.meeting(of: places[0][first], and: places[1][second]) {
                case .joined:
                    (meets[0][first], meets[1][second]) = (true, true)
                    // "Giants SF vs Cardinals STL", but not "Giants take on Cardinals".
                    for team in 0...1 where hits[team].hasUnknownFollower { reading.isForeign[team] = true }
                case .together:
                    (meets[0][first], meets[1][second]) = (true, true)
                case .apart(let isOther):
                    isApart = true
                    isOtherGame = isOtherGame || isOther
                }
            }
        }
        if meets[0].contains(true) {
            own = own.indices.map { team in zip(named[team], meets[team]).filter(\.1).map(\.0) }
        } else if isApart {
            (reading.isApart, reading.isOtherGame) = (true, isOtherGame)
        }
    }

    /// - Parameter fields: all texts of the programme, also those whose reading was left out.
    private func mention(of readings: [Reading], in fields: [SportsTitle]) -> Mention {
        let isExplicit = teams.indices.map { team in readings.contains { $0.isExplicit[team] } }
        // A team that is another one in one place of the text is no sure one in the rest, unless the text says which it is:
        // "EMU Eagles at BSU Cardinals | Eagles at Cardinals".
        let isForeign = teams.indices.map { team in !isExplicit[team] && readings.contains { $0.isForeign[team] } }
        let strengths = teams.indices.map { team in
            let strongest = readings.map { $0.strengths[team] }.max() ?? .none
            return isForeign[team] ? min(strongest, .unclear) : strongest
        }
        return Mention(
            strength: strength(of: strengths, at: readings.reduce(0) { $0 + $1.count }, in: fields),
            isDoubtful: isForeign.contains(true) && teams.indices.allSatisfy { team in readings.contains { $0.isHit[team] } },
            isExplicit: isExplicit.allSatisfy { $0 }
        )
    }

    /// - Parameter count: in how many places of the texts a team stands.
    private func strength(of teams: [SportsMentionStrength], at count: Int, in fields: [SportsTitle]) -> SportsMentionStrength {
        guard !teams.contains(.none), !competition.isRuledOut(by: fields) else { return .none }
        if teams.contains(.unclear) { return .unclear }
        // Two teams of one city need it twice: "Los Angeles at Dallas" is not Rams at Chargers.
        if teams.allSatisfy({ $0 == .places }), count < teams.count { return .none }
        let isTagged = fields.contains(where: competition.isTagged)
        let sure = teams.map { $0 == .places && isTagged ? .names : $0 }
        if sure.allSatisfy({ $0 == .names }) { return .names }
        return sure.allSatisfy { $0 == .places } ? .places : .partly
    }

    // MARK: Other games

    private static let redZone = SportsNetwork("NFL RedZone")

    private func namesOtherGame(_ title: SportsTitle, _ reading: Reading, _ strength: SportsMentionStrength) -> Bool {
        reading.isOtherGame || (strength == .none && SportsPairings(title, teams: teams).hasUnknownPairing)
    }

    /// Whether a channel's name that does not name the game shows that the channel has another one, whatever its guide says:
    /// "Eagles at Cowboys", "NFL 01: Cowboys - Giants", but not "NFL 01: Live".
    func isOtherGame(_ channelName: SportsTitle) -> Bool {
        let pairings = SportsPairings(channelName, teams: teams)
        return pairings.hasUnknownPairing || (channelName.hasLeagueNumber && pairings.hasUnknownBesideDash)
    }

    /// Whether one text of a channel speaks against the game that another one names: by another pairing, another competition
    /// or another team of the same nickname. Asked only about channels that name the game.
    /// - Parameter isExplicitElsewhere: whether the other texts say of every team which one it is.
    func isDoubted(by title: SportsTitle, isChannelName: Bool = false, isExplicitElsewhere: Bool) -> Bool {
        if competition.isRuledOut(by: [title], isChannelName: isChannelName) { return true }
        let reading = reading(of: title)
        let strength = mention(of: [reading], in: [title]).strength
        if namesOtherGame(title, reading, strength) { return true }
        // "LAC at NO", "Sky vs. Liberty", "NFL | vs Packers": a mark, and not this game. Whether they are teams the rules
        // can't tell.
        if isChannelName, strength == .none, SportsPairings(title, teams: teams).mayNameGame { return true }
        // "NFL 01: Coming Soon", and "NFL 02: REDZONE", which shows all games at once.
        if isChannelName, strength == .none, title.hasLeagueNumber,
           SportsPairings(title, teams: teams).hasUnknownWord || !Self.redZone.places(in: title).isEmpty { return true }
        // "Boston College Eagles" beside "Eagles at Cardinals".
        let isOneForeign = reading.isHit.count(where: { $0 }) == 1
            && teams.indices.contains { reading.isForeign[$0] && !reading.isExplicit[$0] }
        return isOneForeign && !isExplicitElsewhere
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
