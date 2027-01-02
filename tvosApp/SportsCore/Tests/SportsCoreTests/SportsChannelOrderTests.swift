import XCTest
@testable import SportsCore

/// Doubtful channels stand last, and a stream named beside a network is no channel of the network's own.
final class SportsChannelOrderTests: XCTestCase {
    private typealias Samples = SportsChannelSamples
    private typealias Places = SportsNicknamePlaceTests

    private static let football = "football/college-football"

    private func ranked(_ game: SportsGame, _ candidates: SportsChannelCandidate<String>...) -> [SportsChannelMatch<String>] {
        game.rankedChannels(among: candidates, providerOrder: ["alpha", "beta"], homeCity: nil)
    }

    private func schools(on broadcasts: [String]) -> SportsGame {
        Samples.game(Self.football, Samples.school("LSU", "Tigers"), Samples.school("Tennessee", "Volunteers"), on: broadcasts)
    }

    private func stars(on broadcasts: [String]) -> SportsGame {
        Places.game(Places.nhl, "Stars", "Panthers", on: broadcasts)
    }

    // MARK: The order

    func testADoubtfulChannelStandsBehindEveryOther() {
        let game = Places.game(Places.nfl, "Eagles", "Cardinals", on: ["ESPN"])
        let plain = Samples.channel("plain", "ESPN HD", "SportsCenter")
        for (doubtful, score) in [
            (Samples.channel("doubtful", "ESPN+ 041: EMU Eagles vs BSU Cardinals", "EMU Eagles vs BSU Cardinals"), 50),
            (Samples.channel("doubtful", "ESPN FHD", "EMU Eagles at BSU Cardinals"), 70),
            (Samples.channel("doubtful", "ESPN", "NFC Div. Eagles at Cardinals"), 70),
        ] {
            let list = ranked(game, doubtful, plain)
            XCTAssertEqual(list.keys, ["plain", "doubtful"], doubtful.channelName)
            XCTAssertEqual(list.map(\.score), [40, score], doubtful.channelName)
            XCTAssertEqual(list.map(\.isUnclear), [false, true], doubtful.channelName)
        }
    }

    func testDoubtfulChannelsFollowByScoreThenByPlace() {
        let game = Places.game(Places.nfl, "Eagles", "Cardinals", on: ["ESPN"]), title = "EMU Eagles at BSU Cardinals"
        let list = ranked(
            game, Samples.channel("30 a", "Channel A", title), Samples.channel("70", "ESPN", title),
            Samples.channel("30 b", "Channel B", title), Samples.channel("sure", "Channel C", "Eagles at Cardinals")
        )
        XCTAssertEqual(list.keys, ["sure", "70", "30 a", "30 b"])
    }

    func testADoubtfulCopyDoesNotTakeTheGuessAway() {
        let game = Places.game(Places.nfl, "Eagles", "Cardinals", on: ["ESPN"])
        let guessed = Samples.channel("guessed", "ESPN HD", "Live: NFL Football")
        XCTAssertEqual(ranked(game, guessed).sureKeys, ["guessed"])
        let list = ranked(game, guessed, Samples.channel("doubtful", "ESPN | Eagles - Cardinals (ALT)", "PHI at ARI", provider: "beta"))
        XCTAssertEqual(list.map(\.isUnclear), [false, true])
        XCTAssertEqual(list.sureKeys, ["guessed"])
        // A plain copy with another game still does.
        XCTAssertEqual(ranked(game, guessed, Samples.channel("other", "ESPN", "Otters at Herons", provider: "beta")).sureKeys, [])
    }

    // MARK: Streams beside networks

    func testAStreamBesideItsNetworkGetsNoGuess() {
        for (name, broadcasts) in [
            ("ESPN | ESPN+ 041", ["ESPN", "ESPN+"]), ("US: ESPN ESPN+ 41", ["ESPN", "ESPN+"]),
            // A service that does not show the game counts too.
            ("ESPN | ESPN+ 041", ["ESPN"]), ("ESPN Peacock 04", ["ESPN"]),
        ] {
            let match = ranked(stars(on: broadcasts), Samples.channel("x", name, "NHL Hockey")).first
            XCTAssertEqual(match?.network, "ESPN", "\(name) \(broadcasts)")
            XCTAssertEqual(match?.reasons, [.network], "\(name) \(broadcasts)")
        }
        for (name, broadcasts) in [
            ("SEC Network | SECN+ 04", ["SECN", "SECN+"]), ("ESPN UNLTD | ESPN 307", ["ESPN", "ESPN UNLTD"]),
        ] {
            XCTAssertEqual(ranked(schools(on: broadcasts), Samples.channel("x", name, "College Football")).map(\.reasons), [[.network]], name)
        }
        for name in ["ESPN", "US: ESPN HD"] {
            XCTAssertEqual(ranked(stars(on: ["ESPN", "ESPN+"]), Samples.channel("x", name, "NHL Hockey")).sureKeys, ["x"], name)
        }
    }

    func testTwoPlacesAreNotSureOnAStreamBesideItsNetwork() {
        for (name, network, service) in [
            ("NBC Peacock 12", "NBC", "Peacock"), ("Peacock NBC 05", "NBC", "Peacock"), ("ESPN+ ABC 12", "ABC", "ESPN+"),
            ("CBS Paramount+ 03", "CBS", "Paramount+"), ("ESPN | ESPN+ 041", "ESPN", "ESPN+"),
            ("ESPN UNLTD 307 | ABC", "ABC", "ESPN UNLTD"), ("ESPN UNLTD 307: Live on ABC", "ABC", "ESPN UNLTD"),
        ] {
            for broadcasts in [[network], [network, service], [service, network]] {
                let game = stars(on: broadcasts), label = "\(name) \(broadcasts)"
                let places = ranked(game, Samples.channel("x", name, "Dallas at Florida")).first
                XCTAssertEqual(places?.network, network, label)
                XCTAssertEqual(places?.isSure, false, label)
                XCTAssertEqual(places?.isUnclear, false, label)
                XCTAssertEqual(ranked(game, Samples.channel("x", name, "Dallas Stars at Florida Panthers")).namedKeys, ["x"], label)
            }
        }
    }

    func testANumberedServiceThatNamesItsNetworkStaysSure() {
        let game = Places.game(Places.nfl, "Cowboys", "Texans", on: ["ABC"])
        for name in ["ESPN UNLTD 307: ABC: Dallas at Houston", "ESPN+ 307: ABC: Dallas at Houston"] {
            let match = ranked(game, Samples.channel("x", name)).first
            XCTAssertEqual(match?.network, "ABC", name)
            XCTAssertEqual(match?.isNamed, true, name)
        }
    }

    func testNothingChangesForTwoSchools() {
        for (name, network) in [("ESPN | ESPN+ 041", "ESPN"), ("ESPN+ ABC 12", "ABC"), ("SEC Network | SECN+ 04", "SECN")] {
            XCTAssertEqual(ranked(schools(on: [network]), Samples.channel("x", name, "LSU at Tennessee")).namedKeys, ["x"], name)
        }
    }

    func testAnAppWithANumberOrNothingAfterASignIsTheStream() {
        let game = Places.game(Places.nba, "Mavericks", "Rockets", on: ["ESPN", "ESPN App"])
        for name in ["ESPN | App 3", "ESPN: App 3", "ESPN | App", "ESPN App 3"] {
            let match = ranked(game, Samples.channel("x", name, "Dallas (Cowboys) at Houston (Texans)")).first
            XCTAssertEqual(match?.network, "ESPN App", name)
            XCTAssertEqual(match?.isSure, false, name)
            XCTAssertFalse(SportsNetwork("ESPN").matches(SportsTitle(name)), name)
        }
        XCTAssertTrue(SportsNetwork("ESPN").matches(SportsTitle("ESPN: App State at Marshall")))
        XCTAssertFalse(SportsNetwork("ESPN App").matches(SportsTitle("ESPN: App State at Marshall")))
    }

    // MARK: USA

    func testUSAAsACountryMarkIsNoNetwork() {
        for network in ["USA", "USA Net", "USA Network"] {
            func matches(_ name: String) -> Bool { SportsNetwork(network).matches(SportsTitle(name)) }
            for name in [
                "[USA] Peacock 03", "(USA) Peacock 03", "|USA| Peacock 03", "USA | Peacock 03", "USA: Peacock 03", "USA - Peacock 03",
                "Peacock 03 (USA)",
            ] { XCTAssertFalse(matches(name), "\(network): \(name)") }
            for name in ["USA Network", "USA-Network HD", "[US] USA Network", "USA Network: Rangers at Bruins", "US: USA Network ᴴᴰ", "USA | USA Network"] {
                XCTAssertTrue(matches(name), "\(network): \(name)")
            }
        }
        for name in ["USA", "USA HD", "US: USA", "US | USA HD", "US: USA ᴴᴰ", "US: USA ◉", "(US) USA (East)", "USA | USA HD"] {
            XCTAssertTrue(SportsNetwork("USA").matches(SportsTitle(name)), name)
        }
    }

    func testAStreamWithACountryMarkIsTheStream() {
        for broadcasts in [["USA", "Peacock"], ["Peacock", "USA"]] {
            let game = Places.game(Places.nba, "Knicks", "Celtics", on: broadcasts)
            let match = ranked(game, Samples.channel("x", "[USA] Peacock 03", "New York (Rangers) at Boston (Bruins)")).first
            XCTAssertEqual(match?.network, "Peacock")
            XCTAssertEqual(match?.isSure, false)
        }
    }
}
