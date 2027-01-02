import XCTest
@testable import SportsCore

/// The titles the three code reviews of 2.6 named: one of another game is never sure, a right one is at least listed.
final class SportsUnclearNicknameTests: XCTestCase {
    private typealias Samples = SportsChannelSamples
    private typealias Places = SportsNicknamePlaceTests

    private static let football = "football/college-football"

    private func ranked(_ game: SportsGame, _ candidates: [SportsChannelCandidate<String>]) -> [SportsChannelMatch<String>] {
        game.rankedChannels(among: candidates, providerOrder: ["alpha", "beta"], homeCity: nil)
    }

    private func strength(_ text: String, _ game: SportsGame) -> SportsMentionStrength {
        SportsGameFinder(game).strength(in: SportsTitle(text))
    }

    /// Everywhere a title can stand: alone in a lookup, so that no other channel can hide it.
    private func checkNeverSure(_ game: SportsGame, _ titles: [String], file: StaticString = #filePath, line: UInt = #line) {
        var game = game
        game.broadcasts = ["ESPN"]
        for title in titles {
            for channel in [
                Samples.channel("guide", "Channel A", title), Samples.channel("subtitle", "Channel A", "Live", title),
                Samples.channel("name", title), Samples.channel("name and guide", title, title),
                Samples.channel("network", "ESPN HD", title), Samples.channel("network subtitle", "ESPN HD", "Live", title),
            ] {
                let list = ranked(game, [channel])
                XCTAssertEqual(list.sureKeys + list.namedKeys, [], title, file: file, line: line)
            }
        }
    }

    private func check(
        _ game: SportsGame, sure: [String] = [], listed: [String] = [], file: StaticString = #filePath, line: UInt = #line
    ) {
        for title in sure {
            XCTAssertEqual(ranked(game, [Samples.channel("x", "Channel A", title)]).sureKeys, ["x"], title, file: file, line: line)
        }
        for title in listed {
            let list = ranked(game, [Samples.channel("x", "Channel A", title)])
            XCTAssertEqual(list.keys, ["x"], title, file: file, line: line)
            XCTAssertEqual(list.sureKeys, [], title, file: file, line: line)
        }
    }

    // MARK: Other games

    func testOtherTeamsAreNeverSureWhateverStandsBesideTheNickname() {
        let pairs: [(SportsGame, String, String, String, String)] = [
            (Places.game(Places.nfl, "Eagles", "Cardinals"), "EMU", "Eagles", "BSU", "Cardinals"),
            (Places.game(Places.nfl, "Eagles", "Cardinals"), "Eastern Michigan", "Eagles", "Ball State", "Cardinals"),
            (Places.game(Places.nfl, "Eagles", "Panthers"), "GSU", "Eagles", "GSU", "Panthers"),
            (Places.game(Places.nfl, "Lions", "Panthers"), "East Texas A&M", "Lions", "Prairie View A&M", "Panthers"),
            (Places.game(Places.nfl, "Panthers", "Rams"), "FIU", "Panthers", "FOR", "Rams"),
            (Places.game(Places.nfl, "Jaguars", "Panthers"), "South Al", "Jaguars", "FIU", "Panthers"),
            (Places.game(Places.nfl, "Jets", "Panthers"), "Win.", "Jets", "Fla.", "Panthers"),
            (Places.game(Places.nba, "Bulls", "Rockets"), "Buffalo", "Bulls", "Toledo", "Rockets"),
            (Places.game(Places.nba, "Bulls", "Rockets"), "U.B.", "Bulls", "U.T.", "Rockets"),
            (Places.game(Places.mlb, "Giants", "Cardinals"), "N.Y.", "Giants", "Ariz.", "Cardinals"),
            (Places.game(Places.mlb, "Tigers", "Twins"), "KIA", "Tigers", "LG", "Twins"),
            (Places.game(Places.nhl, "Jets", "Panthers"), "N.Y.", "Jets", "Car.", "Panthers"),
            (Places.game(Places.nhl, "Flyers", "Stars"), "DAY", "Flyers", "All", "Stars"),
            (Places.game(Places.nhl, "Flyers", "Stars"), "Hilltop", "Flyers", "Team", "Stars"),
            (Places.game(Places.nhl, "Flyers", "Stars"), "Hilltop", "Flyers", "Pro", "Stars"),
        ]
        let marks = [
            "", "#23 ", "(#23) ", "23 ", "No. 23 ", "7-5 ", "(7-5) ", "(7-5, 4-2) ", "7 PM ", "7 p.m. ET ", "(LIVE) ", "(HD) ", "(LIVE!) ",
            "Football ",
        ]
        for (game, away, awayName, home, homeName) in pairs {
            checkNeverSure(game, marks.map { "\(away) \($0)\(awayName) at \(home) \($0)\(homeName)" })
            checkNeverSure(game, [
                "\(away) (\(awayName)) at \(home) (\(homeName))", "\(awayName) (\(away)) at \(homeName) (\(home))",
                "\(awayName) of \(away) at \(homeName) of \(home)", "\(awayName) (7-5, \(away)) at \(homeName) (\(home) 4-2)",
                "\(away) \(awayName) at \(home) \(homeName) | \(awayName) at \(homeName)",
            ])
        }
    }

    func testOneTeamOfAnotherGameIsEnoughToBeNotSure() {
        for game in [Places.game(Places.nhl, "Devils", "Wild"), Places.game(Places.nhl, "Devils", "Bruins")] {
            let (city, name) = game.competitors[1].shortName == "Wild" ? ("Minnesota", "Wild") : ("Bosworth", "Bruins")
            checkNeverSure(game, [
                "Hockey: Arizona State Sun Devils at \(city)", "\(city) (Golden Gophers) vs. Arizona State Sun Devils",
                "Arizona State Sun Devils at \(name)", "Sun Devils vs. \(name)", "Arizona State Sun Devils | Devils at \(city)",
                "Arizona State #23 Sun Devils at \(city)", "Devils (ASU) at \(city)", "Duke Blue Devils at \(city)",
            ])
        }
        checkNeverSure(Places.game(Places.nhl, "Devils", "Hurricanes"), ["Sun Devils vs. Hurricanes"])
        checkNeverSure(Places.game(Places.mlb, "Tigers", "Twins"), ["7:00 PM Pacific Tigers at Twins", "7:00 PM Pacific Tigers at Minnesota"])
        checkNeverSure(Places.game(Places.mlb, "Giants", "Cardinals"), [
            "7:00P.M. N.Y. Giants at Cardinals", "1 p.m. N.Y. Giants at Cardinals", "Giants (NY) at Cardinals (ARI)", "Giants (N.Y.) at Cardinals",
        ])
        checkNeverSure(Places.game(Places.nba, "Hawks", "Kings"), ["Hawks vs Kings XI Punjab", "Saint Joseph's Hawks at Kings", "Hawks at Kings (LA)"])
        checkNeverSure(Places.game(Places.nhl, "Hurricanes", "Panthers"), ["Miami (FL) Hurricanes vs FIU Panthers"])
    }

    func testAWildCardGameIsNoGameOfTheWild() {
        for (rival, titles) in [
            ("Blackhawks", ["NFC Wild Card: Green Bay at Chilton", "NFC WILD CARD | GREEN BAY @ CHILTON | 1.10 7:00 PM", "NFC Wild-Card: Green Bay at Chilton"]),
            ("Flyers", ["NFC Wild Card: San Francisco at Philadelphia"]), ("Panthers", ["NFC Wild Card: Rams at Panthers"]),
            ("Jets", ["AFC Wild Card: Jets at Chargers", "AFC Wild Card | Jets at Chargers"]), ("Bruins", ["AL Wild Card: Detling at Bosworth"]),
        ] {
            let game = Places.game(Places.nhl, "Wild", rival)
            checkNeverSure(game, titles)
            for title in titles { XCTAssertEqual(strength(title, game), .none, title) }
            XCTAssertEqual(strength("Minnesota Wild at \(rival)", game), .names)
            XCTAssertEqual(strength("Wild at \(rival)", game), .names)
        }
        // The Wild's own city too, also on a network of the hockey game.
        checkNeverSure(Places.game(Places.nhl, "Wild", "Blackhawks"), ["NFC Wild Card: Minnesota at Chilton", "NFC Wild Card | Minnesota at Chilton"])
        check(Places.game(Places.nhl, "Wild", "Blackhawks"), sure: ["Wild Card Race: Minnesota Wild at Blackhawks"], listed: ["Wild Card Race: Wild at Blackhawks"])
        XCTAssertEqual(ranked(Places.game(Places.nhl, "Wild", "Jets"), [Samples.channel("x", "Channel A", "AFC Wild Card", "Jets at Chargers")]), [])
    }

    func testTitleWordsWithTheLettersOfACityAreNoCode() {
        checkNeverSure(Places.game(Places.nfl, "Eagles", "Falcons"), ["Philadelphia Eagles at Falcons (BGSU)"])
        checkNeverSure(Places.game(Places.nba, "Bulls", "Hawks"), ["Chilton Bulls at Hawks Hilltop"])
        check(Places.game(Places.nfl, "Saints", "Falcons"), sure: ["NO Saints at Falcons", "N.O. Saints at ATL Falcons"])
        check(Places.game(Places.nfl, "Eagles", "Falcons"), sure: ["NFL Football Eagles at Falcons", "Sunday Night Football Eagles at Falcons"])
    }

    // MARK: Right titles

    func testRightTitlesAreAtLeastListed() {
        check(Places.game(Places.nfl, "Eagles", "Packers"), sure: [
            "Wild Card Round Eagles at Packers", "Wild Card: Eagles at Packers", "NFC Wild Card Eagles vs Packers", "Eagles hosting Packers",
            "Oct 25th Eagles at Packers", "1080i Eagles at Packers", "TSN4 Eagles at Packers", "ESPN+ Eagles at Packers", "Eagles Packers",
            "Sun 1 PM Eagles at Packers", "Eagles at Packers Sun 1 PM", "Eagles at Packers 8:15 p.m. ET", "Eagles (7-5) at Packers (8-4)",
            "#3 Eagles at #2 Packers", "(2) Eagles at (7) Packers", "Eagles at Packers (Spanish)", "Super Bowl LV Eagles vs Packers",
            "Thanksgiving Day Eagles at Packers", "NFL 05 | 7:30 PM Eagles at Packers", "8:15 p.m. E.T. Eagles at Packers",
        ], listed: [
            "NFC Wild Card Rd. Eagles at Packers", "NFL Playoffs: NFC Div. Eagles at Packers", "NFC Champ. Eagles at Packers",
            "NBC (ALT) Eagles at Packers", "8pm CET Eagles at Packers", "NFL 05 20:15 CET Eagles @ Packers", "[20:15 CET] Eagles @ Packers",
            "(USA) Eagles at Packers", "NFL Kick-Off Eagles at Packers", "FOX One Eagles at Packers", "SB LXI Eagles vs Packers",
            "New Year's Eagles at Packers", "TBA Eagles at Packers", "NFC Title Eagles at Packers", "Prime Time Eagles at Packers",
            "Gameday Eagles at Packers", "8:15 PM Eastern Time Eagles at Packers", "NFLN Eagles at Packers", "Eagles at Packers (Alt)",
        ])
        check(Places.game(Places.nfl, "Chiefs", "Bills"), sure: [
            "AFC Wild Card: #7 Chiefs at #2 Bills", "AFC Title Game Chiefs at Bills", "2026-27 NFL Wild Card Playoffs Chiefs at Bills",
        ], listed: ["7-seed Chiefs at 2-seed Bills", "No. 7 seed Chiefs at No. 2 seed Bills"])
        check(Places.game(Places.mlb, "Yankees", "Red Sox"), sure: [
            "World Series Game Seven Yankees at Red Sox", "AL East Yankees at Red Sox", "7:05 p.m. N.Y. Yankees at Bosworth Red Sox",
        ], listed: ["World Series Game One Yankees at Red Sox", "MLB DH Yankees at Red Sox", "AVC Yankees at Red Sox"])
        check(Places.game(Places.nba, "Lakers", "Celtics"), sure: [
            "8:30 p.m. L.A. Lakers vs. Bosworth Celtics", "7:30 p.m. L.A. Lakers at Bosworth", "Christmas Day Lakers at Celtics",
        ], listed: ["NBA Playoffs 1st Rd. Lakers vs Celtics", "NBA LP Lakers vs Celtics", "[L] Lakers at Celtics"])
        check(Places.game(Places.nhl, "Bruins", "Rangers"), sure: [
            "7:00 p.m. N.Y. Rangers vs. Bosworth Bruins", "7 p.m.: N.Y. Rangers at Bruins",
        ], listed: ["NHL 1st Rd. Bruins at Rangers", "NHL Center Ice Bruins at Rangers", "SNW Bruins at Rangers"])
        check(Places.game(Places.nhl, "Canadiens", "Bruins"), sure: ["Hockey Night in Canada Canadiens vs Bruins"], listed: [
            "Canadiens c. Bruins", "Canadiens à Bruins", "LNH Canadiens vs Bruins",
        ])
        check(Places.game(Places.nfl, "Giants", "Cowboys"), sure: [
            "NFL: 1 p.m. N.Y. Giants at Dallas Cowboys", "8:15 P.M. N.Y. Giants at Dallas Cowboys", "Sat. 8 p.m. N.Y. Giants at Cowboys",
        ])
        // The one professional place of two letters.
        check(Places.game(Places.nba, "Nuggets", "Clippers"), sure: ["Nuggets at LA Clippers"], listed: ["Denholm Nuggets at LA"])
    }

    // MARK: Places

    func testADotBeforeAPlaceMayEndASentence() {
        let duke = Samples.school("Duke", "Blue Devils")
        let virginia = Samples.game(Self.football, Samples.school("Virginia", "Cavaliers"), duke, on: ["ESPN"])
        for title in ["NCAAF: 7 p.m. EST. Virginia at Duke", "CFB: 7:30 p.m. CT. Virginia at Duke"] { XCTAssertEqual(strength(title, virginia), .names, title) }
        XCTAssertEqual(strength("7:30 p.m. E.T. Virginia at Duke", virginia), .places)
        for title in ["Univ. Virginia at Duke", "Gameday. Virginia at Duke", "20:30 CET. Virginia at Duke", "Big East. Virginia at Duke"] {
            XCTAssertEqual(strength(title, virginia), .unclear, title)
        }
        XCTAssertEqual(strength("W. Virginia at Duke", virginia), .none)
        XCTAssertEqual(strength("Preview. Dallas at Houston", Places.game(Places.nfl, "Cowboys", "Texans")), .unclear)
        XCTAssertEqual(strength("Sun. Dallas at Houston", Places.game(Places.nfl, "Cowboys", "Texans")), .places)
    }

    func testASchoolIsFoundByTheFirstLetterOfItsDirection() {
        let duke = Samples.school("Duke", "Blue Devils")
        for (place, short) in [
            ("West Virginia", "W. Virginia"), ("North Carolina", "N. Carolina"), ("South Florida", "S. Florida"), ("Central Michigan", "C. Michigan"),
        ] {
            let game = Samples.game(Self.football, Samples.school(place, "Otters"), duke)
            XCTAssertEqual(strength("\(short) at Duke", game), .places, short)
            XCTAssertEqual(strength("\(short) Otters at Duke Blue Devils", game), .names, short)
            XCTAssertEqual(strength("\(short) State at Duke", game), .none, short)
            XCTAssertEqual(strength("\(short) St. at Duke", game), .none, short)
        }
    }

    // MARK: The list

    func testAnUnclearCopyTakesNothingFromTheOthers() {
        let game = Places.game(Places.nfl, "Eagles", "Cardinals", on: ["ESPN"])
        let now = Date(timeIntervalSince1970: 0)
        func press(_ list: [SportsChannelMatch<String>]) -> SportsPressResult<String> {
            game.press(matches: list, isHeld: false, now: now, chosen: nil, failed: [], choosesChannelOnClick: true)
        }
        let unclear = Samples.channel("unclear", "ESPN", "Hilltop Eagles at Stonebridge Cardinals")
        let sure = ranked(game, [unclear, Samples.channel("sure", "Channel A", "Eagles at Cardinals", provider: "beta")])
        XCTAssertEqual(sure.keys, ["sure", "unclear"])
        XCTAssertEqual(press(sure), .play("sure"))
        XCTAssertEqual(press(ranked(game, [unclear])), .choose)

        let guessed = ranked(game, [unclear, Samples.channel("guessed", "ESPN HD", "Live: NFL Football")])
        XCTAssertEqual(guessed.sureKeys, ["guessed"])
        XCTAssertEqual(press(guessed), .play("guessed"))

        // Behind a plain channel of the network, whatever the points.
        XCTAssertEqual(ranked(game, [
            Samples.channel("unclear", "Hilltop Eagles at Cardinals", "Hilltop Eagles at Cardinals"), Samples.channel("guide", "Channel A", "Hilltop Eagles at Cardinals"),
            Samples.channel("network", "ESPN", "SportsCenter"),
        ]).map(\.score), [40, 50, 30])
    }

    func testNameAndGuideAreJudgedTogether() {
        let game = Places.game(Places.nfl, "Eagles", "Cardinals")
        func sureKeys(_ name: String, _ title: String, _ subtitle: String? = nil) -> [String] {
            ranked(game, [Samples.channel("x", name, title, subtitle)]).sureKeys
        }
        let other = "EMU Eagles at BSU Cardinals", bare = "Eagles at Cardinals", full = "Philadelphia Eagles at Arizona Cardinals"
        XCTAssertEqual(sureKeys(other, bare), [])
        XCTAssertEqual(sureKeys(other, full), [])
        XCTAssertEqual(sureKeys(bare, other), [])
        XCTAssertEqual(sureKeys("Channel A", bare, other), [])
        XCTAssertEqual(sureKeys("Channel A", other, bare), [])
        XCTAssertEqual(sureKeys(full, other), ["x"])
        XCTAssertEqual(sureKeys("Channel A", full, "NFC Wild Card Rd. Eagles at Cardinals"), ["x"])
    }

    func testUnclearChannelsHaveTheirOwnLimit() {
        let game = Places.game(Places.nfl, "Eagles", "Cardinals", on: ["FOX"])
        let unclear = (0..<40).map { Samples.channel("u\($0)", "Channel \($0)", "Hilltop Eagles at Cardinals") }
        let stations = (0..<40).map { Samples.channel("s\($0)", "FOX \($0 + 10)") }
        let named = (0..<35).map { Samples.channel("n\($0)", "NFL \($0 + 10): Eagles at Cardinals") }
        func counts(_ candidates: [SportsChannelCandidate<String>]) -> [Int] {
            let all = ranked(game, candidates), offered = all.offeredMatches()
            XCTAssertEqual(offered.keys, all.keys.filter(Set(offered.keys).contains), "the order stays")
            return [offered.count(where: \.isUnclear), offered.count(where: { !$0.isUnclear })]
        }
        XCTAssertEqual(counts(unclear), [30, 0])
        XCTAssertEqual(counts(unclear + stations), [30, 30])
        XCTAssertEqual(counts(unclear + stations + named), [30, 35])
    }

    // MARK: Broken titles

    func testABrokenTitleOfAnyLengthIsRead() {
        let game = Places.game(Places.nfl, "Eagles", "Packers", on: ["ESPN"])
        for part in ["'s", " 7", " (7)", "N.", " St", "\u{301}"] {
            let title = "Tonight" + String(repeating: part, count: 20_000) + " Eagles at Packers"
            _ = ranked(game, [
                Samples.channel("name", title), Samples.channel("title", "ESPN", title), Samples.channel("subtitle", "ESPN 2", "Live", title),
            ])
            // As long as it can be and still be read to its end.
            let short = "Tonight" + String(repeating: part, count: 450 / part.unicodeScalars.count) + " Eagles at Packers"
            XCTAssertLessThanOrEqual(short.unicodeScalars.count, SportsTitle.maxLength)
            XCTAssertEqual(ranked(game, [Samples.channel("title", "Channel A", short)]).keys.count, part == " St" ? 0 : 1, part)
        }
        XCTAssertEqual(SportsTitle(String(repeating: "\u{301}", count: 20_000)).text.unicodeScalars.count, SportsTitle.maxLength)
    }

    // MARK: Networks

    func testANetworkWithOneGameCountsBeforeTheServiceNamedBesideIt() {
        // Two bare places are sure only where the numbered service names the network it carries.
        for (linear, service, name, isSure) in [
            ("ABC", "ESPN UNLTD", "ESPN UNLTD 307: ABC: Dallas at Florida", true),
            ("CBS", "Paramount+", "CBS (Paramount+) Houston", false), ("NBC", "Peacock", "NBC (Peacock)", false),
        ] {
            for broadcasts in [[linear, service], [service, linear]] {
                let match = ranked(Places.game(Places.nhl, "Stars", "Panthers", on: broadcasts), [Samples.channel("x", name, "Dallas at Florida")]).first
                XCTAssertEqual(match?.network, linear, "\(name) \(broadcasts)")
                XCTAssertEqual(match?.isSure, isSure, "\(name) \(broadcasts)")
            }
        }
    }

    func testAppStateAfterASignIsNoStream() {
        let game = Samples.game(
            Self.football, Samples.school("Appalachian State", "Mountaineers", short: "App State"), Samples.school("Marshall", "Thundering Herd")
        )
        for broadcasts in [["ESPN"], ["ESPN", "ESPN App"], ["ESPN App", "ESPN"]] {
            var game = game
            game.broadcasts = broadcasts
            for name in ["ESPN: App State at Marshall", "ESPN | App State at Marshall", "ESPN UNLTD 307: ESPN: App State vs. Marshall"] {
                XCTAssertEqual(ranked(game, [Samples.channel("x", name)]).first?.network, "ESPN", "\(name) \(broadcasts)")
            }
        }
        XCTAssertFalse(SportsNetwork("ESPN").matches(SportsTitle("ESPN App 3")))
    }

    func testTheStreamOfTheACCNetworkIsFoundByItsLongNames() {
        for broadcasts in [["ACCN", "ACCNX"], ["ACCNX", "ACCN"]] {
            let game = Samples.game(Self.football, Samples.school("Virginia", "Cavaliers"), Samples.school("Pitt", "Panthers"), on: broadcasts)
            for (name, network) in [("ACC Network Extra", "ACCNX"), ("ACCN Extra 4", "ACCNX"), ("ACCNX", "ACCNX"), ("ACC Network", "ACCN"), ("ACCN", "ACCN")] {
                let match = ranked(game, [Samples.channel("x", name, "Virginia at Pitt")]).first
                XCTAssertEqual(match?.network, network, "\(name) \(broadcasts)")
                XCTAssertEqual(match?.isNamed, true, "\(name) \(broadcasts)")
            }
        }
    }
}
