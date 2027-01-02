import XCTest
import SportsCore

final class SportsCatalogTest: XCTestCase {
    func testDefaultOrder() {
        XCTAssertEqual(
            SportsPoster.ordered(starred: []).map(\.key),
            ["futbol", "nfl", "cfb", "nba", "mlb", "nhl", "f1", "boxing", "mma", "wwe"]
        )
    }

    func testStarredPostersComeFirstAndKeepTheirOrder() {
        XCTAssertEqual(
            SportsPoster.ordered(starred: ["wwe", "nba"]).map(\.key),
            ["nba", "wwe", "futbol", "nfl", "cfb", "mlb", "nhl", "f1", "boxing", "mma"]
        )
    }

    func testEverySoccerLeagueHasItsOwnESPNID() {
        let soccer = SportsLeague.all.filter { $0.kind == .soccer }.map(\.key)
        XCTAssertEqual(soccer.count, 26)
        XCTAssertEqual(Set(soccer), Set(SportsLeague.soccerESPNIDs.keys))
        XCTAssertEqual(Set(SportsLeague.soccerESPNIDs.values).count, 26)
        XCTAssertEqual(SportsLeague.soccerLeagueKey(forESPNID: "700"), "soccer/eng.1")
        XCTAssertNil(SportsLeague.soccerLeagueKey(forESPNID: "3915"))
    }

    func testEverySoccerLeagueHasALogoOfItsOwn() {
        let numbers = SportsLeague.soccerLogoNumbers
        // A league without one would be named here; it shows the ball.
        let without: Set<String> = []
        XCTAssertEqual(Set(numbers.keys).union(without), Set(SportsLeague.soccerESPNIDs.keys))
        XCTAssertTrue(without.isDisjoint(with: numbers.keys))
        XCTAssertEqual(Set(numbers.values).count, numbers.count)
        XCTAssertEqual(
            SportsLeague.soccerLogoURL(forKey: "soccer/ita.1")?.absoluteString,
            "https://a.espncdn.com/i/leaguelogos/soccer/500/12.png"
        )
        XCTAssertNil(SportsLeague.soccerLogoURL(forKey: "soccer/xyz.1"), "the ball")
        XCTAssertNil(SportsLeague.soccerLogoURL(forKey: "football/nfl"))
    }

    func testStarredSoccerLeaguesFirst() {
        let keys = SportsLeague.soccerLeagues(starred: ["soccer/esp.1", "soccer/usa.1"]).map(\.key)
        XCTAssertEqual(Array(keys.prefix(4)), ["soccer/usa.1", "soccer/esp.1", "soccer/mex.1", "soccer/eng.1"])
    }

    func testEveryPosterHasItsArtwork() {
        XCTAssertEqual(Set(SportsPoster.all.map(\.key)), Set(SportsPosterLogo.byPosterKey.keys))
        let expected: [String: [SportsPosterLogo]] = [
            "futbol": [.init(.worldCup, height: 75, hasPlate: true)], "nfl": [.init(.nfl, height: 70)],
            "cfb": [.init(.cfp, height: 85)], "nba": [.init(.nba, height: 75)], "mlb": [.init(.mlb, height: 60)],
            "nhl": [.init(.nhl, height: 70)], "f1": [.init(.f1, height: 55)], "boxing": [.init(.glove, height: 70)],
            "mma": [.init(.ufc, height: 56, hasPlate: true), .init(.pfl, height: 50)], "wwe": [.init(.wwe, height: 65)],
            "nope": [],
        ]
        for (key, logos) in expected { XCTAssertEqual(SportsPosterLogo.logos(forPosterKey: key), logos, key) }
    }

    func testOnlyWorldCupAndUFCHaveAPlateAndOnlyTheCFPIsTallerThanTheLogoArea() {
        let logos = SportsPosterLogo.byPosterKey
        XCTAssertEqual(Set(logos.filter { $0.value.contains(where: \.hasPlate) }.keys), ["futbol", "mma"])
        XCTAssertEqual(Set(logos.filter { $0.value.contains { $0.height > 75 } }.keys), ["cfb"])
    }
}
