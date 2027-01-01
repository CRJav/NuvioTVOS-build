import XCTest
@testable import SportsCore

final class SportsCardColorsTests: XCTestCase {
    private func side(_ color: String?, _ other: String? = nil) -> SportsCompetitor {
        SportsCompetitor(teamID: "1", name: "A", shortName: "A", isHome: false, color: color, alternateColor: other)
    }

    private func colors(_ first: SportsCompetitor?, _ second: SportsCompetitor?, _ league: String = "football/nfl") -> SportsCardColors {
        SportsCardColors(first: first, second: second, leagueKey: league)
    }

    /// ESPN's team lists of 2027-01-01, cut down to main and second colour. No ids: a short number could be a private one.
    private func sampleTeams() throws -> [String: [SportsCompetitor]] {
        let data = try SportsSamples.file("espn-team-colors-2027-01-01.json")
        let leagues = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [[Any]]])
        return leagues.mapValues { rows in
            rows.map { side($0[0] as? String, $0[1] as? String) }
        }
    }

    private func assertReadable(_ card: SportsCardColors, _ label: String) {
        for side in [card.first, card.second] {
            XCTAssertGreaterThanOrEqual(side.luminance, SportsColor.darkestOnCard - 1e-9, label)
            for step in 0...10 {
                let amount = Double(step) / 10
                XCTAssertGreaterThanOrEqual(side.mixed(with: SportsCardColors.fadeEnd, amount: amount).whiteTextContrast, 4.5, label)
                XCTAssertGreaterThanOrEqual(card.first.mixed(with: card.second, amount: amount).whiteTextContrast, 4.5, label)
            }
        }
    }

    func testWhiteTextIsReadableOnEveryPairOfTheSampleTeams() throws {
        let leagues = try sampleTeams()
        XCTAssertEqual(leagues.count, 12)
        XCTAssertEqual(leagues["football/college-football"]?.count, 763)
        for (league, teams) in leagues {
            // College football has too many teams for every pair; each one meets the 20 after it.
            let opponents = teams.count > 100 ? 20 : teams.count - 1
            for (index, first) in teams.enumerated() {
                for step in 1...opponents {
                    let second = teams[(index + step) % teams.count]
                    let card = colors(first, second, league)
                    let label = "\(league) \(index) against \((index + step) % teams.count)"
                    assertReadable(card, label)
                    // Alike only when the second side has no colour that differs.
                    if card.second.looksLike(card.first) {
                        for hex in [second.color, second.alternateColor] {
                            guard let own = SportsColor(hex: hex) else { continue }
                            XCTAssertTrue(own.tonedForCard.looksLike(card.first), label)
                        }
                    }
                }
            }
        }
    }

    func testGamesOfTheSamplesAreReadable() throws {
        for game in try SportsSamples.allGames() {
            assertReadable(SportsCardColors(game: game), game.title)
        }
    }

    func testMainThenSecondThenTheLeaguesColour() {
        let blue = "#1d428a", red = "#a6192e"
        XCTAssertEqual(colors(side(blue, red), nil).first, SportsColor(hex: blue))
        XCTAssertEqual(colors(side(nil, red), nil).first, SportsColor(hex: red))
        XCTAssertEqual(colors(side("no colour", red), nil).first, SportsColor(hex: red))
        let leagues = ["football/nfl", "basketball/nba", "baseball/mlb", "hockey/nhl", "soccer/eng.1", "racing/f1", "mma/ufc", "boxing"]
        let fallbacks = leagues.map { colors(side(nil), nil, $0).first }
        XCTAssertEqual(Set(fallbacks).count, leagues.count)
        for league in leagues { assertReadable(colors(nil, nil, league), league) }
    }

    func testNearBlackIsLiftedAndKeepsItsHue() {
        let navy = colors(side("#0b162a"), nil).first
        XCTAssertEqual(navy.luminance, SportsColor.darkestOnCard, accuracy: 1e-9)
        XCTAssertGreaterThan(navy.blue, navy.green)
        XCTAssertGreaterThan(navy.green, navy.red)
        // Black, and black with a trace of red, become the same neutral grey.
        let black = colors(side("#000000"), nil).first
        XCTAssertEqual(black, colors(side("#0a0000"), nil).first)
        XCTAssertEqual(black.red, black.blue, accuracy: 0.05)
    }

    func testLightIsTonedDown() {
        let white = colors(side("#ffffff"), nil).first
        XCTAssertEqual(white.luminance, SportsColor.brightestOnCard, accuracy: 1e-9)
        XCTAssertEqual(white.red, white.blue, accuracy: 1e-9)
        let yellow = colors(side("#ffb612"), nil).first
        XCTAssertEqual(yellow.luminance, SportsColor.brightestOnCard, accuracy: 1e-9)
        XCTAssertGreaterThan(yellow.red, yellow.green)
        XCTAssertGreaterThan(yellow.green, yellow.blue)
    }

    func testTheSecondSideTakesItsOtherColourWhenBothLookAlike() {
        let red = side("#c8102e", "#003da5")
        XCTAssertEqual(colors(red, side("#ba0c2f", "#1d428a")).second, SportsColor(hex: "#1d428a"))
        // Different colours stay, and the first side never changes.
        XCTAssertEqual(colors(red, side("#1d428a", "#ba0c2f")).second, SportsColor(hex: "#1d428a"))
        XCTAssertEqual(colors(red, side("#ba0c2f", "#1d428a")).first, colors(red, nil).first)
        // Two light colours only look alike once toned down.
        XCTAssertEqual(colors(side("#ffffff"), side("#c0c0c0", "#1d428a")).second, SportsColor(hex: "#1d428a"))
        // Without another colour that differs, the main one stays.
        let main = SportsColor(hex: "#ba0c2f")?.tonedForCard
        XCTAssertEqual(colors(red, side("#ba0c2f")).second, main)
        XCTAssertEqual(colors(red, side("#ba0c2f", "#c8102e")).second, main)
    }
}
