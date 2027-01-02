import Foundation
import SportsCore

/// What a poster of the start page says of its sport.
enum SportsPosterLine: Hashable, Sendable {
    /// Nothing can be said: it was not read, or a read of it failed.
    case empty
    case noGames
    case live(SportsGame)
    case game(SportsGame)
    case event(title: String, start: Date?, isTimeKnown: Bool)

    /// `next`: what the poster's reads brought; nil while none has landed. The game with `liveCardGameID` stands on the large
    /// card only: the poster shows the next other one it has read, `starredSoccer` leagues first.
    init(_ next: SportsPosterNext?, without liveCardGameID: String? = nil, starredSoccer: Set<String> = []) {
        switch next?.next {
        case .game(let game) where game.id == liveCardGameID:
            let others = (next?.games ?? []).filter { $0.id != game.id }
            // The same choice as `SportsFeedReader.posterNext`.
            let other = game.leagueKey.hasPrefix("soccer/")
                ? others.groupedBySoccerLeague(starred: starredSoccer).lazy.compactMap(\.games.nextGame).first
                : others.nextGame
            // Not `noGames`: there is one, on the large card.
            self = other.map { $0.state == .live ? .live($0) : .game($0) } ?? .empty
        case .game(let game):
            self = game.state == .live ? .live(game) : .game(game)
        case .event(let title, let start, let isTimeKnown):
            self = .event(title: title, start: start, isTimeKnown: isTimeKnown)
        case nil:
            // A day that could not be read may have a game; the status line names the league.
            self = SportsReadStatus(marks: next?.marks ?? []).isComplete ? .noGames : .empty
        }
    }
}

/// The logo of a poster at ESPN. The app brings none along.
struct SportsPosterPicture: Hashable, Sendable {
    let url: URL
    /// Drawn on a white circle, as its colours do not stand out from the poster's.
    let hasPlate: Bool

    /// Nil for the sports that show a symbol: ESPN has no logo of them, and of Fútbol only that of the World Cup.
    init?(posterKey: String) {
        let path: String
        switch posterKey {
        case "cfb": path = "/redesign/assets/img/icons/NCAASports_Football.png"
        case "nfl", "nba", "mlb", "nhl", "f1": path = "/i/teamlogos/leagues/500/\(posterKey).png"
        default: return nil
        }
        guard let url = URL(string: "https://a.espncdn.com" + path) else { return nil }
        self.url = url
        hasPlate = posterKey == "f1"
    }
}
