import XCTest
@testable import SportsCore

/// The forms in which providers really write names and guides, one channel at a time: what is sure stays sure.
final class SportsRealTitleTests: XCTestCase {
    private typealias Samples = SportsChannelSamples

    private static let live = " ᴸᶦᵛᵉ"

    private static func pro(_ place: String, _ nickname: String, _ abbreviation: String) -> SportsCompetitor {
        Samples.team("\(place) \(nickname)", nickname, location: place, abbreviation: abbreviation)
    }

    private let wildAtPenguins = Samples.game(
        "hockey/nhl", pro("Minnesota", "Wild", "MIN"), pro("Pittsburgh", "Penguins", "PIT"), on: ["NHL Network"]
    )
    private let devilsAtDucks = Samples.game("hockey/nhl", pro("New Jersey", "Devils", "NJ"), pro("Anaheim", "Ducks", "ANA"))
    private let spursAtWizards = Samples.game(
        "basketball/nba", pro("San Antonio", "Spurs", "SA"), pro("Washington", "Wizards", "WSH"), on: ["NBA TV"]
    )
    private let celticsAtJazz = Samples.game("basketball/nba", pro("Boston", "Celtics", "BOS"), pro("Utah", "Jazz", "UTAH"))
    private let byuAtGeorgia = Samples.game(
        "football/college-football", Samples.school("BYU", "Cougars", abbreviation: "BYU"), Samples.school("Georgia", "Bulldogs", abbreviation: "UGA"),
        on: ["ESPN"]
    )
    private let texasAtWakeForest = Samples.game(
        "football/college-football", Samples.school("Texas", "Longhorns", abbreviation: "TEX"),
        Samples.school("Wake Forest", "Demon Deacons", abbreviation: "WAKE"), on: ["ABC", "ESPN Deportes"]
    )

    private func ranked(_ game: SportsGame, _ name: String, _ title: String?) -> [SportsChannelMatch<String>] {
        game.rankedChannels(among: [Samples.channel("x", name, title)], providerOrder: ["alpha", "beta"], homeCity: nil)
    }

    private func checkSure(_ game: SportsGame, _ name: String, _ title: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ranked(game, name, title).sureKeys, ["x"], "\(name) / \(title ?? "")", file: file, line: line)
    }

    private func checkOnlyListed(_ game: SportsGame, _ name: String, _ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let list = ranked(game, name, title)
        XCTAssertEqual(list.keys, ["x"], "\(name) / \(title)", file: file, line: line)
        XCTAssertEqual(list.sureKeys, [], "\(name) / \(title)", file: file, line: line)
    }

    func testNumberedChannelsOfALeague() {
        checkSure(wildAtPenguins, "NHL 05: Wild vs. Penguins (1.1 6:00 PM ET)")
        checkSure(wildAtPenguins, "NHL 05: Wild vs. Penguins (1.1 6:00 PM ET)", "Wild vs. Penguins" + Self.live)
        checkSure(wildAtPenguins, "NHL | 05 -", "NHL | 05 - 6pm Wild ? Penguins")
        checkSure(wildAtPenguins, "NHL | 05 - 6pm Wild ? Penguins")
        checkSure(devilsAtDucks, "NHL 03: Devils vs. Ducks (1.1 4:00 PM ET)")
        checkSure(spursAtWizards, "NBA 01: Spurs vs. Wizards (1.1 5:00 PM ET)", "Spurs vs. Wizards" + Self.live)
        checkSure(celticsAtJazz, "NBA 06: Celtics vs. Jazz (1.1 9:30 PM ET)", "Celtics vs. Jazz" + Self.live)
    }

    func testTheNetworkOfALeague() {
        checkSure(wildAtPenguins, "NHL Network", "NHL Hockey : Minnesota Wild at Pittsburgh Penguins" + Self.live)
        checkSure(spursAtWizards, "VIP: NBA TV", "Spurs vs. Wizards" + Self.live)
    }

    func testCollegeGames() {
        checkSure(byuAtGeorgia, "ESPN UNLTD 123: NCAA Football: BYU vs. Georgia • Command Center (1.1 4:10 PM ET)")
        // The guide names the round and the bowl, and no more.
        checkOnlyListed(texasAtWakeForest, "ABC 7 Houston", "CFP Quarterfinal at the Chic…")
        // Two places, on a network of the game.
        checkSure(texasAtWakeForest, "ESPN Deportes", "Cuartos de final CFP: Rose Bowl : Texas vs. Wake Forest" + Self.live)
        // Where ESPN does not list that network, they are not enough.
        var elsewhere = texasAtWakeForest
        elsewhere.broadcasts = ["ABC"]
        checkOnlyListed(elsewhere, "ESPN Deportes", "Cuartos de final CFP: Rose Bowl : Texas vs. Wake Forest" + Self.live)
    }
}
