import Foundation
import SportsCore

/// The line under a poster's title.
enum SportsPosterLine: Hashable, Sendable {
    /// Nothing can be said: it was not read, or a read of it failed.
    case empty
    case noGames
    case live(SportsGame)
    case game(SportsGame)
    case event(title: String, start: Date?, isTimeKnown: Bool)

    /// `next`: what the poster's reads brought; nil while none has landed.
    init(_ next: SportsPosterNext?) {
        switch next?.next {
        case .game(let game):
            self = game.state == .live ? .live(game) : .game(game)
        case .event(let title, let start, let isTimeKnown):
            self = .event(title: title, start: start, isTimeKnown: isTimeKnown)
        case nil:
            // A day that could not be read may have a game; the status line names the league.
            self = SportsReadStatus(marks: next?.marks ?? []).isComplete ? .noGames : .empty
        }
    }

    var isLive: Bool {
        if case .live = self { return true }
        return false
    }
}

/// The logo of a poster at ESPN. The app brings none along.
struct SportsPosterPicture: Hashable, Sendable {
    let url: URL
    /// Drawn on a white circle, as its colours do not stand out from the poster's.
    let hasPlate: Bool

    /// Nil for the sports ESPN has no logo of: they show a symbol.
    init?(posterKey: String) {
        let path: String
        switch posterKey {
        case "futbol": path = "/i/leaguelogos/soccer/500/4.png"
        case "cfb": path = "/redesign/assets/img/icons/NCAASports_Football.png"
        case "nfl", "nba", "mlb", "nhl", "f1": path = "/i/teamlogos/leagues/500/\(posterKey).png"
        default: return nil
        }
        guard let url = URL(string: "https://a.espncdn.com" + path) else { return nil }
        self.url = url
        hasPlate = posterKey == "futbol" || posterKey == "f1"
    }
}
