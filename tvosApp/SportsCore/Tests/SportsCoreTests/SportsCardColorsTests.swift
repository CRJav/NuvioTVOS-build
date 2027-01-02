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

    /// The card's colour at a point, each way from 0 (left, top) to 1, drawn as the app draws it: the first colour's glow over the
    /// second's over the base.
    private func color(of card: SportsCardColors, x: Double, y: Double) -> SportsColor {
        var color = SportsCardColors.baseTop.mixed(with: SportsCardColors.baseBottom, amount: y)
        for (glow, centre) in [(card.second, 1.0), (card.first, 0.0)] {
            let (across, down) = ((x - centre) / 1.05, (y - 0.1) / 1.5)
            color = color.mixed(with: glow, amount: max(0, 1 - (across * across + down * down).squareRoot() / 0.68))
        }
        return color
    }

    private func assertReadable(_ card: SportsCardColors, _ label: String) {
        // The centres of the glows are the brightest points.
        for y in [0, 0.1, 0.3, 0.5, 0.75, 1] {
            for step in 0...8 {
                XCTAssertGreaterThanOrEqual(color(of: card, x: Double(step) / 8, y: y).whiteTextContrast, 4.5, label)
            }
        }
    }

    private func assertEqual(_ color: SportsColor, _ parts: [Double], _ label: String, line: UInt = #line) {
        for (part, expected) in zip([color.red, color.green, color.blue], parts) {
            XCTAssertEqual(part, expected, accuracy: 1e-9, label, line: line)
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
                            XCTAssertTrue(own.washed.looksLike(card.first), label)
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
        XCTAssertEqual(colors(side(blue, red), nil).first, SportsColor(hex: blue)?.washed)
        XCTAssertEqual(colors(side(nil, red), nil).first, SportsColor(hex: red)?.washed)
        XCTAssertEqual(colors(side("no colour", red), nil).first, SportsColor(hex: red)?.washed)
        let leagues = ["football/nfl", "basketball/nba", "baseball/mlb", "hockey/nhl", "soccer/eng.1", "racing/f1", "mma/ufc", "boxing"]
        let fallbacks = leagues.map { colors(side(nil), nil, $0).first }
        XCTAssertEqual(Set(fallbacks).count, leagues.count)
        for league in leagues { assertReadable(colors(nil, nil, league), league) }
    }

    /// The values of docs/reviews/phase2.6.1-card-look.html, the approved look.
    func testTheWashedColoursAreThoseOfTheApprovedLook() throws {
        let expected: [String: [Double]] = [
            "000000": [0.3215686274509804, 0.3215686274509804, 0.3568627450980392],
            "0b162a": [0.16238095238095243, 0.3247619047619047, 0.62],
            "ffffff": [0.44105367741510076, 0.46376935812100123, 0.4940569323955352],
            "ffb612": [0.6073239652391367, 0.4291146068861399, 0.02955753172788703],
            "0000fa": [0.132, 0.132, 0.66],
            "e31837": [0.86, 0.09092511013215862, 0.20837004405286344],
            "29126f": [0.229009009009009, 0.10054054054054054, 0.62],
            "003da5": [0.057647058823529426, 0.2755508021390375, 0.6470588235294118],
        ]
        for (hex, parts) in expected {
            let washed = try XCTUnwrap(SportsColor(hex: hex)).washed
            assertEqual(washed, parts, hex)
            assertReadable(colors(side(hex), side(hex)), hex)
        }
    }

    func testNearBlackIsLifted() {
        // Black, black with a trace of red, and a dark grey become the same grey; a dark navy stays blue.
        let black = colors(side("#000000"), nil).first
        XCTAssertEqual(black, SportsColor(hex: "52525B"))
        XCTAssertEqual(black, colors(side("#0a0000"), nil).first)
        XCTAssertEqual(black, colors(side("#231f20"), nil).first)
        let navy = colors(side("#0b162a"), nil).first
        XCTAssertGreaterThan(navy.blue, navy.green)
        XCTAssertGreaterThan(navy.green, navy.red)
    }

    func testLightIsDarkened() {
        let white = colors(side("#ffffff"), nil).first
        XCTAssertEqual(white.luminance, SportsColor.brightestOnCard, accuracy: 1e-9)
        XCTAssertEqual(white, colors(side("#c0c0c0"), nil).first)
        let yellow = colors(side("#ffb612"), nil).first
        XCTAssertEqual(yellow.luminance, SportsColor.brightestOnCard, accuracy: 1e-9)
        XCTAssertGreaterThan(yellow.red, yellow.green)
        XCTAssertGreaterThan(yellow.green, yellow.blue)
    }

    func testTheSecondSideTakesItsOtherColourWhenBothLookAlike() {
        let red = side("#c8102e", "#003da5"), blue = SportsColor(hex: "#1d428a")?.washed
        XCTAssertEqual(colors(red, side("#ba0c2f", "#1d428a")).second, blue)
        // Different colours stay, and the first side never changes.
        XCTAssertEqual(colors(red, side("#1d428a", "#ba0c2f")).second, blue)
        XCTAssertEqual(colors(red, side("#ba0c2f", "#1d428a")).first, colors(red, nil).first)
        // Two light colours are alike once darkened.
        XCTAssertEqual(colors(side("#ffffff"), side("#c0c0c0", "#1d428a")).second, blue)
        // Without another colour that differs, the main one stays.
        let main = SportsColor(hex: "#ba0c2f")?.washed
        XCTAssertEqual(colors(red, side("#ba0c2f")).second, main)
        XCTAssertEqual(colors(red, side("#ba0c2f", "#c8102e")).second, main)
    }

    func testEveryPosterHasTwoFixedColours() throws {
        for poster in SportsPoster.all {
            let card = try XCTUnwrap(SportsCardColors.fixed(posterKey: poster.key), poster.key)
            XCTAssertFalse(card.first.looksLike(card.second), poster.key)
            assertReadable(card, poster.key)
        }
        XCTAssertNil(SportsCardColors.fixed(posterKey: "unknown"))
        let racing = try XCTUnwrap(SportsCardColors.fixed(posterKey: "f1"))
        assertEqual(racing.first, [0.7725490196078432, 0.058043365494345994, 0.03862745098039219], "f1")
    }

    func testAGameWithoutTwoSidesHasTheFixedColoursOfItsPoster() {
        func game(_ league: String, _ sides: [SportsCompetitor]) -> SportsGame {
            SportsGame(
                id: "1", eventID: "1", leagueKey: league, title: "Game", start: Date(timeIntervalSince1970: 0), state: .scheduled,
                competitors: sides
            )
        }
        XCTAssertEqual(SportsCardColors(game: game("racing/f1", [])), SportsCardColors.fixed(posterKey: "f1"))
        XCTAssertEqual(SportsCardColors(game: game("invented/race", [])), colors(nil, nil, "invented/race"))
        let pair = [side("#c8102e"), side("#1d428a")]
        XCTAssertEqual(SportsCardColors(game: game("football/nfl", pair)), colors(pair[0], pair[1]))
    }
}
