import Foundation

extension SportsGame {
    /// The channels that may show this game, the best first; channels without any reason are left out, and a key
    /// that comes twice counts once.
    ///
    /// Sure channels come first: by kind (see `SportsChannelGroup`), then in the viewer's order of providers, then
    /// by score. The others follow by score, the unclear ones behind all the rest.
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
        let nameMention = finder.mention(in: name)
        var nameStrength = nameMention.strength
        var guideMention = mention(in: guide)
        // A channel named after another pairing shows that one, whatever its guide says.
        if !finder.isRace, nameStrength == .none, guideMention.strength > .none || guideMention.isDoubtful, finder.isOtherGame(name) {
            guideMention = .init()
        }
        var guideStrength = guideMention.strength
        if finder.isRace, !finder.namesGrandPrix(name) { nameStrength = .none }
        // A name or a guide that may mean another game makes the other one unclear too: both tell of the same programme.
        let isUnclear = nameMention.isDoubtful || (guideMention.isDoubtful && !nameMention.isExplicit)
            || max(guideStrength, nameStrength) == .unclear
            || (!finder.isRace && max(guideStrength, nameStrength) > .none && isDoubted(nameMention, name, guideMention, guide))
        if isUnclear { (guideStrength, nameStrength) = (min(guideStrength, .unclear), min(nameStrength, .unclear)) }

        var reasons: Set<SportsMatchReason> = []
        var score = 0
        if guideStrength > .none {
            reasons.insert(.guide)
            score += Self.score(guideStrength, names: 100, others: 90, unclear: 30)
        }
        if nameStrength > .none {
            reasons.insert(.channelName)
            score += Self.score(nameStrength, names: 80, others: 70, unclear: 20)
        }

        // "UK: ..." is the feed of another country.
        let network = name.words.first == "uk" ? nil : network(of: name)
        let services = network == nil ? [] : SportsNetwork.servicePlaces(in: name)
        let isNetworkChannel = network != nil || (finder.isRace && SportsRaceSession.isFormula1Channel(name))
        guard !reasons.isEmpty || isNetworkChannel else { return nil }
        let isEventListing = name.isEventListing
        var guessedNetwork: String?
        if isNetworkChannel, !isEventListing {
            // An unclear copy says nothing about the network.
            if let network, !finder.isRace, !isUnclear {
                if showsOtherGame(guide) {
                    networksWithOtherGame.insert(network.normalizedName)
                } else if reasons.isEmpty, place == 0, network.hasSingleFeed, services.isEmpty, isGenericLiveSports(guide) {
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
            isOneOfManyGames: !finder.competition.isCollege && network.map { isOneOfManyGames(on: $0, name, services) } == true,
            isUnclear: isUnclear
        )
        return Entry(match: match, name: name, isEventListing: isEventListing, place: place, guessedNetwork: guessedNetwork)
    }

    /// Whether the name or a part of the guide speaks against the game that the channel names elsewhere.
    private func isDoubted(
        _ nameMention: SportsGameFinder.Mention, _ name: SportsTitle, _ guideMention: SportsGameFinder.Mention, _ guide: Guide
    ) -> Bool {
        finder.isDoubted(by: name, isChannelName: true, isExplicitElsewhere: guideMention.isExplicit)
            || guide.fields.contains { finder.isDoubted(by: $0, isExplicitElsewhere: nameMention.isExplicit || guideMention.isExplicit) }
    }

    /// The points of an unclear mention order the unclear channels only: `sorted` puts them behind all others.
    private static func score(_ strength: SportsMentionStrength, names: Int, others: Int, unclear: Int) -> Int {
        strength == .names ? names : strength == .unclear ? unclear : others
    }

    /// Whether a channel of the network may be a stream with any game: its name holds a service with many. Not so when the
    /// service is numbered and names the network it carries: "ESPN UNLTD 307: ABC: ...".
    private func isOneOfManyGames(on network: SportsNetwork, _ name: SportsTitle, _ services: [Range<Int>]) -> Bool {
        guard !network.showsManyGames else { return true }
        guard !services.isEmpty else { return false }
        let places = network.places(in: name)
        return !services.contains { service in
            let number = service.upperBound
            return name.word(at: number)?.allSatisfy(\.isASCIIDigit) == true && name.gap(before: number + 1).contains(.colon)
                && places.contains { $0.lowerBound == number + 1 }
        }
    }

    /// The network of the game that a channel's name fits best, by the longest pattern, whatever ESPN's order. One with one
    /// game at a time comes before a service with many when its name stands for itself: "ESPN UNLTD 307: ABC: ..." and
    /// "NBC (Peacock)" are ABC and NBC, but "SEC Network+ 12" is SECN+.
    private func network(of name: SportsTitle) -> SportsNetwork? {
        let found = networks.map { (network: $0, places: $0.places(in: name)) }.filter { !$0.places.isEmpty }
        let services = found.filter(\.network.showsManyGames)
        let single = found.filter { !$0.network.showsManyGames }.compactMap { network, places in
            let free = places.filter { place in
                !services.contains { $0.places.contains { $0.lowerBound <= place.lowerBound && place.upperBound <= $0.upperBound } }
            }
            return free.isEmpty ? nil : (network: network, places: free)
        }
        var best: (network: SportsNetwork, length: Int)?
        for (network, places) in single.isEmpty ? services : single {
            let length = places.map(\.count).max() ?? 0
            if length > best?.length ?? 0 { best = (network, length) }
        }
        return best?.network
    }
}

// MARK: - The guide

extension SportsChannelRanking {
    /// The programme of a channel.
    private struct Guide {
        let title: String?
        /// The title and the subtitle, those there are.
        let fields: [SportsTitle]

        init<Key>(_ candidate: SportsChannelCandidate<Key>) {
            title = candidate.programmeTitle
            fields = [candidate.programmeTitle, candidate.programmeSubtitle].compactMap { $0.map(SportsTitle.init) }
        }
    }

    private func mention(in guide: Guide) -> SportsGameFinder.Mention {
        guard finder.isRace else { return finder.mention(in: guide.fields) }
        // A session is read from both as one text with a sign between them, or from one of them: the subtitle can name another.
        let whole = finder.mention(in: SportsTitle(guide.fields.map(\.text).joined(separator: " | ")))
        guard guide.fields.count > 1 else { return whole }
        return .init(strength: guide.fields.map(finder.strength).reduce(whole.strength, max))
    }

    /// Whether the programme is another competition or another pairing.
    private func showsOtherGame(_ guide: Guide) -> Bool {
        finder.competition.isRuledOut(by: guide.fields) || guide.fields.contains {
            $0.hasMatchupShape && finder.strength(in: $0) == .none
        }
    }

    /// Whether the programme is live sport of the game's kind without saying which game: "Live: College Football".
    /// Not so a show about it ("College Football Scoreboard", "NFL Live") or a replay.
    private func isGenericLiveSports(_ guide: Guide) -> Bool {
        let words = guide.fields.flatMap(\.words)
        return guide.title?.contains { !$0.isWhitespace } == true
            && words.contains(gameSport) && words.last != "live" && !words.contains(where: Self.showWords.contains)
            && !guide.fields.contains(where: \.hasTeamSeparator) && guide.fields.first?.isEventListing != true
            // A number at its beginning is no channel's: "Week 12: ...".
            && !guide.fields.dropFirst().contains { $0.hasSeparatorWord || $0.hasDateAndTime }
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
            guard match.isSure else { return (match, [1, match.isUnclear ? 1 : 0, 0, 0, -match.score, index]) }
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
            network: network, namesOnlyPlaces: namesOnlyPlaces, isOneOfManyGames: isOneOfManyGames, isUnclear: isUnclear
        )
    }
}
