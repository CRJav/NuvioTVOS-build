import Foundation
import SportsCore

/// What one address gave: the kept answer with the time it arrived, and whether the last try after it failed.
/// No value and not failed: nothing was asked (not allowed, or cancelled).
struct SportsRead<Value: Sendable>: Sendable {
    var value: Value?
    var readAt: Date?
    var failed = false
}

/// What a read was for, so that the page can name what could not be loaded.
enum SportsReadSource: Hashable, Sendable {
    case league(String)
    /// All soccer leagues, which come in one answer.
    case soccer
    case team(FollowedSportsTeam)
    /// Only for the posters ESPN has no league of.
    case poster(String)
}

struct SportsReadMark: Hashable, Sendable {
    let source: SportsReadSource
    let readAt: Date?
    let failed: Bool
    /// Whether scores that change now came from this read.
    let holdsActiveGames: Bool
}

/// What the reads of a page say about its content: how old the scores are and what is missing.
struct SportsReadStatus: Hashable, Sendable {
    var marks: [SportsReadMark] = []

    /// What could not be read, each once, in the order of the reads.
    var failedSources: [SportsReadSource] {
        var seen = Set<SportsReadSource>()
        return marks.filter(\.failed).map(\.source).filter { seen.insert($0).inserted }
    }

    /// Every read failed and there is no older answer either.
    var hasNothing: Bool {
        !marks.isEmpty && marks.allSatisfy { $0.failed && $0.readAt == nil }
    }

    /// Everything was read and nothing failed: what the page does not have is not there. Stays true while it is read again.
    var isComplete: Bool {
        !marks.isEmpty && marks.allSatisfy { !$0.failed && $0.readAt != nil }
    }

    /// Something is missing or older than it should be, but there is content.
    var isPartial: Bool {
        !hasNothing && marks.contains(where: \.failed)
    }

    /// When the scores were read: the oldest of the reads with active games, as the page must not claim more than its
    /// oldest score. Without such a read the oldest of all; nil when nothing was read.
    var scoresReadAt: Date? {
        marks.filter(\.holdsActiveGames).compactMap(\.readAt).min() ?? marks.compactMap(\.readAt).min()
    }
}

/// The result of a page's load.
struct SportsLoad<Value: Sendable>: Sendable {
    var value: Value
    var marks: [SportsReadMark]
}

/// What a poster of the start page shows next.
struct SportsPosterNext: Hashable, Sendable {
    enum Next: Hashable, Sendable {
        case game(SportsGame)
        /// A fight card or show. `isTimeKnown` is false while only the day is known.
        case event(title: String, start: Date?, isTimeKnown: Bool)
    }

    var next: Next?
    /// Every game read on the way. The live card of the start page is chosen from them.
    var games: [SportsGame] = []
    var marks: [SportsReadMark] = []

    /// Whether it names the game `id` and has read no other one that is on or to come.
    func hasOnly(gameID id: String?) -> Bool {
        guard case .game(let game) = next, game.id == id else { return false }
        return games.filter { $0.id != id }.nextGame == nil
    }
}

/// The content of a fight page.
struct SportsFightPage: Hashable, Sendable {
    /// Earliest first, a card that may still be on included.
    var upcoming: [FightCard] = []
    /// The cards of the last days, earliest first.
    var recent: [FightCard] = []
    /// Boxing and WWE, which have no cards.
    var events: [TheSportsDBFeed.Event] = []
    /// Of all categories of the page, in the order of `FightReplay.newestFirst`, which also holds for those of one category.
    var replays: [SportsFightReplay] = []
    /// The cards of `recent` that none of `replays` is of, newest first. Empty until the replays were looked up.
    var withoutReplay: [FightCard] = []

    /// This page with the replays found for it.
    func adding(replays: [SportsFightReplay]) -> SportsFightPage {
        var page = self
        page.replays = FightReplay.newestFirst(replays)
        page.withoutReplay = recent.reversed().filter { card in
            !replays.contains { card.matches(replayTitle: $0.title, added: $0.added) }
        }
        return page
    }
}
