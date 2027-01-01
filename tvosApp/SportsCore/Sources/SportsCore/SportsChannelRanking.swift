import Foundation

extension SportsGame {
    /// The channels that may show this game, the best first; channels without any reason are left out, and a key
    /// that comes twice counts once.
    ///
    /// Sure channels come first: by kind (see `SportsChannelGroup`), then in the viewer's order of providers, then
    /// by score. The others follow by score.
    /// - Parameters:
    ///   - providerOrder: the viewer's order. Only the first provider can earn `.providerNetwork`; one that is not in
    ///     the order comes after all that are.
    ///   - homeCity: its local stations come before those of other cities.
    public func rankedChannels<Key>(
        among candidates: [SportsChannelCandidate<Key>], providerOrder: [String], homeCity: String?
    ) -> [SportsChannelMatch<Key>] {
        let ranking = SportsChannelRanking(game: self, homeCity: homeCity)
        let places = Dictionary(zip(providerOrder, providerOrder.indices), uniquingKeysWith: min)
        var seen: Set<Key> = []
        var entries: [SportsChannelRanking.Entry<Key>] = []
        var networksWithOtherGame: Set<String> = []
        for candidate in candidates where seen.insert(candidate.key).inserted {
            let place = places[candidate.providerID]
            guard let entry = ranking.entry(for: candidate, place: place, networksWithOtherGame: &networksWithOtherGame) else { continue }
            entries.append(entry)
        }
        return SportsChannelRanking.sorted(entries, networksWithOtherGame: networksWithOtherGame, lastPlace: providerOrder.count)
    }
}

/// The kinds of sure channels, in the order they are listed.
enum SportsChannelGroup: Int {
    /// The first provider's copy of a network of the game.
    case firstProviderNetwork
    /// The first provider's channel for just this game.
    case firstProviderEvent
    /// The second provider's copies of a network of the game: a few, as there can be one for each city.
    case secondProviderNetwork
    case other
    /// "ESPN UNLTD nnn:", those with one game before those with several.
    case espnUnlimited

    static let maxSecondProviderNetworks = 3
}

/// The game's side of a ranking, prepared once for all channels.
private struct SportsChannelRanking {
    /// A match on its way into the list.
    struct Entry<Key: Hashable> {
        var match: SportsChannelMatch<Key>
        let name: SportsTitle
        let isEventListing: Bool
        /// The provider's place in the viewer's order.
        let place: Int?
        /// The network the channel may be trusted to show the game on, unless another copy shows another game.
        let guessedNetwork: String?
    }

    private let finder: SportsGameFinder
    private let networks: [SportsNetwork]
    private let homeCity: [Substring]
    private let gameSport: Substring

    init(game: SportsGame, homeCity: String?) {
        finder = SportsGameFinder(game)
        networks = game.broadcasts.map(SportsNetwork.init)
        self.homeCity = (homeCity ?? "").sportsNormalized.sportsWords
        gameSport = finder.competition.sport[...]
    }

    func entry<Key>(
        for candidate: SportsChannelCandidate<Key>, place: Int?, networksWithOtherGame: inout Set<String>
    ) -> Entry<Key>? {
        let name = SportsTitle(candidate.channelName)
        let guide = Guide(candidate)
        var nameStrength = finder.strength(in: name)
        // A channel named after another pairing shows that one, whatever its guide says.
        let isOtherGame = !finder.isRace && nameStrength == .none && name.hasMatchupShape
        let guideStrength = isOtherGame ? .none : strength(in: guide)
        if finder.isRace, !finder.namesGrandPrix(name) { nameStrength = .none }

        var reasons: Set<SportsMatchReason> = []
        var score = 0
        if guideStrength > .none {
            reasons.insert(.guide)
            score += guideStrength == .names ? 100 : 90
        }
        if nameStrength > .none {
            reasons.insert(.channelName)
            score += nameStrength == .names ? 80 : 70
        }

        // "UK: ..." is the feed of another country.
        let network = name.words.first == "uk" ? nil : network(of: name)
        let isNetworkChannel = network != nil || (finder.isRace && SportsRaceSession.isFormula1Channel(name))
        guard !reasons.isEmpty || isNetworkChannel else { return nil }
        let isEventListing = name.isEventListing
        var guessedNetwork: String?
        if isNetworkChannel, !isEventListing {
            if let network, !finder.isRace {
                if showsOtherGame(guide) {
                    networksWithOtherGame.insert(network.normalizedName)
                } else if reasons.isEmpty, place == 0, network.hasSingleFeed, isGenericLiveSports(guide) {
                    guessedNetwork = network.normalizedName
                }
            }
            reasons.insert(.network)
            score += 40
            if network?.isLocal == true, name.contains(homeCity) { score += 5 }
        }
        guard !reasons.isEmpty else { return nil }
        let match = SportsChannelMatch(
            key: candidate.key, providerID: candidate.providerID, channelName: candidate.channelName, reasons: reasons,
            score: score, network: network?.name, namesOnlyPlaces: max(guideStrength, nameStrength) == .places,
            isOneOfManyGames: !finder.competition.isCollege && network?.showsManyGames == true
        )
        return Entry(match: match, name: name, isEventListing: isEventListing, place: place, guessedNetwork: guessedNetwork)
    }

    /// The network of the game that a channel's name fits best, by the longest pattern: "SEC Network+ 12" is SECN+ and not
    /// SECN, whatever ESPN's order. Of equal ones a service with many games comes first, as it makes less sure.
    private func network(of name: SportsTitle) -> SportsNetwork? {
        var best: (network: SportsNetwork, length: Int)?
        for network in networks {
            guard let length = network.matchLength(in: name) else { continue }
            if let best, (length, network.showsManyGames ? 1 : 0) <= (best.length, best.network.showsManyGames ? 1 : 0) { continue }
            best = (network, length)
        }
        return best?.network
    }
}

// MARK: - The guide

extension SportsChannelRanking {
    /// The programme of a channel: title and subtitle alone, and both as one text with a sign between them.
    private struct Guide {
        let title: String?
        let parts: [String]
        let whole: SportsTitle

        init<Key>(_ candidate: SportsChannelCandidate<Key>) {
            title = candidate.programmeTitle
            parts = [candidate.programmeTitle, candidate.programmeSubtitle].compactMap { $0 }
            whole = SportsTitle(parts.joined(separator: " | "))
        }
    }

    private func strength(in guide: Guide) -> SportsMentionStrength {
        let whole = finder.strength(in: guide.whole)
        // One part can name the game where both together do not: in a race weekend the subtitle can name another session.
        guard guide.parts.count > 1, whole < .names else { return whole }
        if !finder.isRace, finder.competition.isRuledOut(by: guide.whole) { return .none }
        return guide.parts.map { finder.strength(in: SportsTitle($0)) }.reduce(whole, max)
    }

    /// Whether the programme is another competition or another pairing.
    private func showsOtherGame(_ guide: Guide) -> Bool {
        finder.competition.isRuledOut(by: guide.whole) || guide.parts.map { SportsTitle($0) }.contains {
            $0.hasMatchupShape && finder.strength(in: $0) == .none
        }
    }

    /// Whether the programme is live sport of the game's kind without saying which game: "Live: College Football".
    /// Not so a show about it ("College Football Scoreboard", "NFL Live") or a replay.
    private func isGenericLiveSports(_ guide: Guide) -> Bool {
        let (whole, words) = (guide.whole, guide.whole.words)
        return guide.title?.contains { !$0.isWhitespace } == true
            && words.contains(gameSport) && words.last != "live" && !words.contains(where: Self.showWords.contains)
            && !whole.isEventListing && !whole.hasTeamSeparator
    }

    private static let showWords: Set<Substring> = [
        "scoreboard", "sportscenter", "gameday", "countdown", "postgame", "pregame", "halftime", "highlights", "replay",
        "classic", "encore", "recap", "preview", "report", "tonight", "daily", "show",
    ]
}

// MARK: - The order

extension SportsChannelRanking {
    static func sorted<Key>(
        _ entries: [Entry<Key>], networksWithOtherGame: Set<String>, lastPlace: Int
    ) -> [SportsChannelMatch<Key>] {
        typealias Ranked = (match: SportsChannelMatch<Key>, order: [Int])
        // The last number is the place among the candidates, so no two orders are equal.
        func isBefore(_ lhs: Ranked, _ rhs: Ranked) -> Bool { lhs.order.lexicographicallyPrecedes(rhs.order) }

        var ranked = entries.enumerated().map { index, entry -> Ranked in
            var match = entry.match
            if let network = entry.guessedNetwork, !networksWithOtherGame.contains(network) {
                match = match.adding(.providerNetwork)
            }
            guard match.isSure else { return (match, [1, 0, 0, 0, -match.score, index]) }
            let group = group(of: match, entry)
            let severalGames = group == .espnUnlimited && entry.name.listsSeveralGames ? 1 : 0
            return (match, [0, group.rawValue, severalGames, entry.place ?? lastPlace, -match.score, index])
        }.sorted(by: isBefore)

        // More of them than a few move down to the others.
        let second = SportsChannelGroup.secondProviderNetwork.rawValue
        let surplus = ranked.indices.filter { ranked[$0].order[...1] == [0, second] }.dropFirst(SportsChannelGroup.maxSecondProviderNetworks)
        guard !surplus.isEmpty else { return ranked.map(\.match) }
        for index in surplus { ranked[index].order[1] = SportsChannelGroup.other.rawValue }
        return ranked.sorted(by: isBefore).map(\.match)
    }

    private static func group<Key>(of match: SportsChannelMatch<Key>, _ entry: Entry<Key>) -> SportsChannelGroup {
        if entry.name.isESPNUnlimited { return .espnUnlimited }
        let isNetworkChannel = match.reasons.contains(.network)
        switch entry.place {
        case 0 where isNetworkChannel && !match.reasons.isDisjoint(with: [.guide, .providerNetwork]): return .firstProviderNetwork
        case 0 where entry.isEventListing || match.reasons.contains(.channelName): return .firstProviderEvent
        case 1 where isNetworkChannel: return .secondProviderNetwork
        default: return .other
        }
    }
}

extension SportsChannelMatch {
    fileprivate func adding(_ reason: SportsMatchReason) -> SportsChannelMatch {
        SportsChannelMatch(
            key: key, providerID: providerID, channelName: channelName, reasons: reasons.union([reason]), score: score,
            network: network, namesOnlyPlaces: namesOnlyPlaces, isOneOfManyGames: isOneOfManyGames
        )
    }
}
