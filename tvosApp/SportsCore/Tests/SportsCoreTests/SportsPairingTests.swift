import XCTest
@testable import SportsCore

/// A listing of several games names a game only where one pairing holds both of its teams.
final class SportsPairingTests: XCTestCase {
    private typealias Samples = SportsChannelSamples
    private typealias Places = SportsNicknamePlaceTests

    private static let eaglesAtCardinals = Places.game(Places.nfl, "Eagles", "Cardinals")
    private static let cowboysAtPackers = Places.game(Places.nfl, "Cowboys", "Packers")
    private static let eaglesAtCowboys = Places.game(Places.nfl, "Eagles", "Cowboys")
    private static let packersAtCardinals = Places.game(Places.nfl, "Packers", "Cardinals")

    private func ranked(_ game: SportsGame, _ channel: SportsChannelCandidate<String>) -> [SportsChannelMatch<String>] {
        game.rankedChannels(among: [channel], providerOrder: ["alpha", "beta"], homeCity: nil)
    }

    private func isSure(_ game: SportsGame, _ name: String, _ title: String? = nil, _ subtitle: String? = nil) -> Bool {
        !ranked(game, Samples.channel("x", name, title, subtitle)).sureKeys.isEmpty
    }

    /// As name, title and subtitle, also on a network of the game.
    private func check(_ game: SportsGame, sure: [String] = [], not: [String] = [], file: StaticString = #filePath, line: UInt = #line) {
        var onNetwork = game
        onNetwork.broadcasts = ["ESPN"]
        for (titles, expected) in [(sure, true), (not, false)] {
            for text in titles {
                XCTAssertEqual(isSure(game, text), expected, "name: \(text)", file: file, line: line)
                XCTAssertEqual(isSure(game, "Channel A", text), expected, "title: \(text)", file: file, line: line)
                XCTAssertEqual(isSure(game, "Channel A", "Live", text), expected, "subtitle: \(text)", file: file, line: line)
                XCTAssertEqual(isSure(onNetwork, "ESPN HD", text), expected, "network: \(text)", file: file, line: line)
            }
        }
    }

    // MARK: Listings

    private static let forms: [(pair: String, join: String)] = [
        ("%@ at %@", " • "), ("%@ at %@", " | "), ("%@ at %@", "; "), ("%@ at %@", ", "), ("%@ at %@", " / "), ("%@ at %@", " - "), ("%@ at %@", " "),
        ("%@ @ %@", " · "), ("%@ vs. %@", " • "), ("%@ vs %@", " ‖ "), ("%@ v %@", " ● "), ("%@ x %@", " ¦ "), ("(%@ at %@)", " "), ("%@ -vs- %@", " • "),
        ("%@ (7-5) at %@ (8-4)", " • "), ("%@ at %@ 7:30 PM ET", " • "), ("7:30 PM %@ at %@", ", "), ("(%@) at (%@)", " • "),
        ("%@ - %@", " | "), ("%@-%@", ", "), ("%@/%@", ", "), ("%@ visit %@", " • "),
    ]

    private static func pair(_ form: String, _ away: String, _ home: String) -> String {
        form.components(separatedBy: "%@").enumerated().map { $0.offset == 0 ? $0.element : ($0.offset == 1 ? away : home) + $0.element }.joined()
    }

    func testTwoGamesMakeNoThirdOne() {
        for names in [
            ["Eagles", "Cowboys", "Packers", "Cardinals"],
            ["Philadelphia Eagles", "Dallas Cowboys", "Green Bay Packers", "Arizona Cardinals"],
        ] {
            for (form, join) in Self.forms {
                let first = Self.pair(form, names[0], names[1]), second = Self.pair(form, names[2], names[3])
                for prefix in ["", "NFL: "] {
                    let listing = prefix + first + join + second
                    check(Self.eaglesAtCardinals, not: [listing])
                    check(Self.cowboysAtPackers, not: [listing])
                    // "Cowboys Packers" without a sign between them: the word behind the nickname is one nobody knows.
                    if names[0] == "Eagles", join == " " { continue }
                    check(Self.eaglesAtCowboys, sure: [listing])
                    check(Self.packersAtCardinals, sure: [listing])
                }
            }
            // The same two games over title and subtitle, and beside a name that lists both.
            for form in ["%@ at %@", "%@ vs. %@", "%@ @ %@", "%@ - %@"] {
                let first = Self.pair(form, names[0], names[1]), second = Self.pair(form, names[2], names[3])
                for game in [Self.eaglesAtCardinals, Self.cowboysAtPackers] {
                    XCTAssertFalse(isSure(game, "Channel A", first, second), "\(first) / \(second)")
                    XCTAssertFalse(isSure(game, "NFL 01: \(first) • \(second)", first), first)
                }
            }
        }
    }

    func testAListingIsListedAndTakesNoGuess() {
        var game = Self.eaglesAtCardinals
        game.broadcasts = ["ESPN"]
        for title in ["Eagles at Cowboys • Packers at Cardinals", "NFL Football: Eagles visit Cowboys • Packers visit Cardinals"] {
            XCTAssertEqual(ranked(game, Samples.channel("x", "Channel A", title)).keys, ["x"], title)
            XCTAssertEqual(ranked(game, Samples.channel("x", "ESPN", title)).sureKeys, [], title)
        }
    }

    func testTheRightPairingBesideSomethingElseStaysSure() {
        check(Self.eaglesAtCardinals, sure: [
            "Eagles at Cardinals • Packers at Cowboys", "Eagles at Cardinals - EMU at BSU", "Eagles at Cardinals: EMU visits BSU",
            "Packers at Cowboys | Eagles at Cardinals",
        ])
    }

    // MARK: What a mark joins

    func testBothTeamsOnOneSideOrBesideNoPairing() {
        check(Self.eaglesAtCardinals, sure: [
            "Eagles host Cardinals at Glendale", "Eagles/Cardinals at Glendale", "Eagles - Cardinals at State Farm Stadium",
            "Eagles vs Cardinals at State Farm Stadium", "Eagles, Cardinals", "Eagles | Cardinals", "Eagles - Cardinals", "Eagles/Cardinals",
            "The Eagles, led by their captain, visit the Cardinals", "Philadelphia (Eagles) at Arizona (Cardinals)",
            "Eagles (Philadelphia, PA) at Cardinals (Arizona, AZ)", "Eagles (7-5, 4-2) at Cardinals (8-4, 3-3)", "Eagles at the Cardinals 8:15 PM",
            "Football at 8 PM: Eagles - Cardinals", "Eagles -vs- Cardinals", "Eagles at Cardinals (at Glendale)",
        ], not: [
            "Eagles at Cowboys Packers at Cardinals", "Jets at Eagles • Cardinals Postgame", "Eagles Postgame / Packers at Cardinals",
            "Eagles - Cardinals vs Cowboys", "Eagles Postgame, Packers at Cardinals", "Jets at Eagles Cardinals at Packers",
        ])
    }

    func testARoundAtAVenueIsNoPairing() {
        func names(_ text: String) -> Bool { SportsPairings(SportsTitle(text), teams: []).hasUnknownPairing }
        for text in [
            "CFP Quarterfinal at the Rose Bowl", "CFP at the Rose Bowl", "Football at 8 PM", "Live at Lambeau", "Eagles at home", "Eagles at", "at Cowboys",
            "The Birds look for a second win in a row at Glendale", "The Birds look for a win at Glendale", "", "•",
        ] { XCTAssertFalse(names(text), text) }
        for text in ["Eagles at Cowboys", "Eagles at the Cowboys", "49ers at Rams", "Saint Joseph's at Hilltop", "Hilltop @ Stonebridge 7 PM"] {
            XCTAssertTrue(names(text), text)
        }
    }

    func testANicknameWithAnUnknownWordBehindItInAPairingMayBeAnotherTeam() {
        let game = Places.game(Places.nfl, "Giants", "Cardinals")
        XCTAssertFalse(isSure(game, "Channel A", "Giants at Cardinals", "Giants SF vs Cardinals STL"))
        XCTAssertFalse(isSure(game, "Giants SF vs Cardinals STL", "Giants at Cardinals"))
        XCTAssertTrue(isSure(game, "Channel A", "Giants at Cardinals", "Giants take on Cardinals"))
        XCTAssertTrue(isSure(game, "Channel A", "Giants at Cardinals", "Giants NY vs Cardinals ARI"))
    }

    func testTwoTeamsInOneWord() {
        let derby = Samples.game("soccer/eng.1", Samples.team("Manchester United", "Man United"), Samples.team("Manchester City", "Man City"))
        XCTAssertEqual(SportsGameFinder(derby).strength(in: SportsTitle("Manchester Derby")), .partly)
        XCTAssertEqual(SportsGameFinder(derby).strength(in: SportsTitle("Manchester United v Arsenal • Spurs v Manchester City")), .unclear)
    }

    // MARK: Broken titles

    func testABrokenTitleOfMarksAndSignsIsReadQuickly() {
        var game = Self.eaglesAtCardinals
        game.broadcasts = ["ESPN"]
        let start = Date()
        for part in ["at ", "• ", "(", ")", "@", "(@", "a at b • ", "x.", "Eagles Cardinals ", "Eagles at Cardinals • ", "Eagles at ", "Eagles - "] {
            let title = "Eagles " + String(repeating: part, count: 20_000) + " Cardinals"
            _ = ranked(game, Samples.channel("name", title))
            _ = ranked(game, Samples.channel("guide", "ESPN", title, title))
            _ = ranked(game, Samples.channel("all", title, title, title))
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
