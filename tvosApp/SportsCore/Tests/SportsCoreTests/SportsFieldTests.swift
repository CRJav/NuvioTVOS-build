import XCTest
@testable import SportsCore

/// The name of a channel, the title and the subtitle of its programme: each is read for itself, and all are judged together.
final class SportsFieldTests: XCTestCase {
    private typealias Samples = SportsChannelSamples
    private typealias Places = SportsNicknamePlaceTests

    private static let collegeFootball = "football/college-football"

    private let eaglesAtCardinals = Places.game(Places.nfl, "Eagles", "Cardinals")
    private let giantsAtCardinals = Places.game(Places.nfl, "Giants", "Cardinals")
    private let baseballGiantsAtCardinals = Places.game(Places.mlb, "Giants", "Cardinals")
    private let easternMichiganAtBallState = Samples.game(
        collegeFootball, Samples.school("Eastern Michigan", "Eagles", abbreviation: "EMU"), Samples.school("Ball State", "Cardinals", abbreviation: "BALL")
    )

    private func list(_ game: SportsGame, _ name: String, _ title: String?, _ subtitle: String?) -> [SportsChannelMatch<String>] {
        game.rankedChannels(
            among: [Samples.channel("x", name, title, subtitle)], providerOrder: ["alpha", "beta"], homeCity: nil
        )
    }

    private func checkSure(
        _ game: SportsGame, _ name: String, _ title: String? = nil, _ subtitle: String? = nil, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(list(game, name, title, subtitle).sureKeys, ["x"], "\(name) / \(title ?? "") / \(subtitle ?? "")", file: file, line: line)
    }

    private func checkListed(
        _ game: SportsGame, _ name: String, _ title: String? = nil, _ subtitle: String? = nil, file: StaticString = #filePath, line: UInt = #line
    ) {
        let list = list(game, name, title, subtitle)
        XCTAssertEqual(list.keys, ["x"], "\(name) / \(title ?? "") / \(subtitle ?? "")", file: file, line: line)
        XCTAssertEqual(list.sureKeys, [], "\(name) / \(title ?? "") / \(subtitle ?? "")", file: file, line: line)
    }

    private func checkAbsent(
        _ game: SportsGame, _ name: String, _ title: String? = nil, _ subtitle: String? = nil, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(list(game, name, title, subtitle).keys, [], "\(name) / \(title ?? "") / \(subtitle ?? "")", file: file, line: line)
    }

    // MARK: Another game in another field

    func testAnotherGameInOneFieldMakesTheChannelUnclear() {
        checkListed(eaglesAtCardinals, "Eagles at Cardinals", "College Football", "Eastern Michigan at Ball State")
        checkSure(easternMichiganAtBallState, "Channel A", "College Football", "Eastern Michigan at Ball State")
        checkListed(giantsAtCardinals, "Giants at Cardinals", "MLB Baseball", "San Francisco at St. Louis")
        checkListed(giantsAtCardinals, "MLB Baseball", "Giants at Cardinals")
        checkSure(baseballGiantsAtCardinals, "MLB Baseball", "Giants at Cardinals")
        checkListed(eaglesAtCardinals, "Eagles vs Cardinals", "Eastern Michigan at Ball State")
        checkListed(eaglesAtCardinals, "Channel A", "Philadelphia Eagles at Arizona Cardinals", "Cowboys at Packers")
        checkListed(eaglesAtCardinals, "Philadelphia Eagles at Arizona Cardinals", "Cowboys at Packers")
        checkSure(eaglesAtCardinals, "Philadelphia Eagles at Arizona Cardinals", "PHI @ ARI")

        let wildAtPenguins = Places.game(Places.nhl, "Wild", "Penguins")
        checkListed(wildAtPenguins, "NHL 05: Wild vs. Penguins (1.1 6:00 PM ET)", "Blues at Stars")
        checkSure(wildAtPenguins, "NHL 05: Wild vs. Penguins (1.1 6:00 PM ET)", "Wild at Penguins")
    }

    func testAnotherTeamOfTheNicknameInOneField() {
        let devilsAtWild = Places.game(Places.nhl, "Devils", "Wild")
        checkListed(devilsAtWild, "Arizona State Sun Devils", "Devils at Minnesota")
        checkSure(devilsAtWild, "Arizona State Sun Devils", "New Jersey Devils at Minnesota Wild")
        for name in ["Boston College Eagles", "EMU Eagles TV"] {
            checkListed(eaglesAtCardinals, name, "Eagles at Cardinals")
        }
        checkSure(eaglesAtCardinals, "EMU Eagles TV", "Philadelphia Eagles at Arizona Cardinals")
        // "College" is another level, whatever the guide says.
        checkListed(eaglesAtCardinals, "Boston College Eagles", "Philadelphia Eagles at Arizona Cardinals")
        checkSure(eaglesAtCardinals, "Philadelphia Eagles TV", "Eagles at Cardinals")
    }

    func testAPlainNetworkWithAnotherGameIsNotUnclear() {
        var game = eaglesAtCardinals
        game.broadcasts = ["ESPN"]
        for (title, subtitle) in [("College Football", "Eastern Michigan at Ball State"), ("Cowboys at Packers", "Live"), ("MLB Baseball", "Boston College Eagles")] {
            XCTAssertEqual(list(game, "ESPN", title, subtitle).map(\.isUnclear), [false], title)
        }
    }

    // MARK: Title and subtitle

    func testTitleAndSubtitleNameTheGameTogether() {
        checkSure(eaglesAtCardinals, "Channel A", "Philadelphia Eagles", "at Arizona Cardinals")
        checkSure(eaglesAtCardinals, "Channel A", "NFL Football", "Eagles at Cardinals")
        let texasAtWakeForest = Samples.game(Self.collegeFootball, Samples.school("Texas", "Longhorns"), Samples.school("Wake Forest", "Demon Deacons"), on: ["ESPN"])
        checkSure(texasAtWakeForest, "ESPN", "CFP Quarterfinal at the Rose Bowl", "Texas vs. Wake Forest")
        checkSure(texasAtWakeForest, "Channel A", "College Football", "Texas at Wake Forest")
        checkSure(eaglesAtCardinals, "NFL 05", "Philadelphia Eagles vs. Arizona Cardinals", "The Eagles look for a win at Glendale")
        // A sport that fits in one of them is enough to be listed, and no more.
        checkListed(eaglesAtCardinals, "Channel A", "MLB Baseball", "NFL: Eagles at Cardinals")
    }

    func testAWordOfTheTitleIsNoNeighbourOfTheSubtitle() {
        func game(_ away: String, _ home: String) -> SportsGame {
            Samples.game(Self.collegeFootball, Samples.school(away, "Otters"), Samples.school(home, "Herons"))
        }
        for title in ["College Football: New Year’s", "College Football (N)", "College Football"] {
            checkAbsent(game("South Florida", "Miami"), "Channel A", title, "Florida at Miami")
            checkAbsent(game("North Texas", "Florida"), "Channel A", title, "Texas at Florida")
            checkSure(game("Florida", "Miami"), "Channel A", title, "Florida at Miami")
            checkSure(game("South Florida", "Miami"), "Channel A", title, "S. Florida at Miami")
        }
    }

    func testALongTitleHidesNoSubtitle() {
        let long = "Eagles at Cardinals | "
        for length in [500, 700, 20_000] {
            let title = long + String(repeating: "X", count: length - long.count)
            for subtitle in ["College Football: Eastern Michigan at Ball State", "Cowboys at Packers"] {
                XCTAssertEqual(list(eaglesAtCardinals, "Channel A", title, subtitle).sureKeys, [], subtitle)
                XCTAssertEqual(list(eaglesAtCardinals, "Channel A", subtitle, title).sureKeys, [], subtitle)
                XCTAssertEqual(list(eaglesAtCardinals, "Channel A", title, subtitle + String(repeating: " X", count: length)).sureKeys, [], subtitle)
            }
            checkSure(eaglesAtCardinals, "Channel A", title, "NFL Football")
        }
    }

    // MARK: The channel's name

    func testANumberedNameHidesTheGuideOnlyWithAnotherGame() {
        let guide = "NFL: Philadelphia Eagles at Arizona Cardinals"
        for name in ["NFL 01: Live", "NFL 01 | Live", "NFL 01: 8:00 PM", "NFL 01:"] { checkSure(eaglesAtCardinals, name, guide) }
        for name in ["NFL 01: Cowboys - Giants", "NFL 01: Cowboys at Giants", "Cowboys at Giants", "NFL 01: Eagles at Cowboys"] {
            checkAbsent(eaglesAtCardinals, name, guide)
        }
        for name in ["NFL 02: REDZONE", "NFL 01: Coming Soon"] { checkListed(eaglesAtCardinals, name, guide) }
    }

    /// Code review 1 of 2.6.1, B1: words that stand in titles too hid the other game, and the guide made the channel sure.
    func testAChannelNamedAfterAnotherGameIsNeverSureByItsGuide() {
        let title = "Philadelphia Eagles at Arizona Cardinals"
        for name in [
            "NFL Sunday Ticket 705: Dallas Cowboys at Los Angeles Chargers", "ESPN+ 041: Phoenix Suns vs. Los Angeles Lakers",
            "Dallas Cowboys vs Los Angeles Rams", "Phoenix Suns vs. LA Lakers", "Dallas Cowboys at New York Giants",
        ] {
            checkAbsent(eaglesAtCardinals, name, title)
            checkAbsent(eaglesAtCardinals, name, "NFL Football", title)
        }
        for name in ["LAC at NO", "NO vs NYG", "MIN @ SD", "SD @ NO", "Hilltop Sky at New York Liberty", "Sky vs. Liberty"] {
            XCTAssertEqual(list(eaglesAtCardinals, name, title, nil).sureKeys, [], name)
            XCTAssertEqual(list(eaglesAtCardinals, name, "NFL Football", title).sureKeys, [], name)
        }
        checkListed(eaglesAtCardinals, "LAC at NO", title)
        checkListed(giantsAtCardinals, "New York vs New Orleans", "New York Giants at Arizona Cardinals")
        // A time behind the mark is no side.
        checkSure(eaglesAtCardinals, "Football at 8 PM", title)
        checkSure(Places.game(Places.nfl, "Cowboys", "Rams"), "Dallas Cowboys at Los Angeles Rams", "Dallas Cowboys at Los Angeles Rams")
    }

    /// Every other game of the four leagues as a channel's name, by full names, nicknames, places and codes.
    func testNoOtherGameInTheNameIsSure() {
        let pressed = [(Places.nfl, "Eagles", "Cardinals"), (Places.nba, "Lakers", "Celtics"), (Places.mlb, "Cubs", "Royals"), (Places.nhl, "Wild", "Penguins")]
        for (league, away, home) in pressed {
            let game = Places.game(league, away, home)
            let teams = Places.teams.filter { $0.league == league }
            let own = teams.filter { [away, home].contains($0.nickname) }
            let title = own.sorted { $0.nickname == away && $1.nickname != away }.map { "\($0.place) \($0.nickname)" }.joined(separator: " at ")
            var sure: [String] = []
            for one in teams {
                for other in teams where one.nickname != other.nickname && Set([one.place, other.place]) != Set(own.map(\.place)) {
                    for name in [
                        "\(one.place) \(one.nickname) at \(other.place) \(other.nickname)", "\(one.nickname) vs. \(other.nickname)",
                        "\(one.place) vs \(other.place)", "\(one.abbreviation) @ \(other.abbreviation)",
                    ] where !list(game, name, title, nil).sureKeys.isEmpty { sure.append(name) }
                }
            }
            XCTAssertEqual(sure, [], title)
        }
    }

    /// A sign beside the mark, or one team only, hid the other game (code review 2, C1).
    func testAMarkAnywhereInTheNameOfAnotherGameIsNeverSure() {
        let pressed = [
            (Places.nfl, "Eagles", "Cardinals"), (Places.nba, "Heat", "Knicks"), (Places.mlb, "Cubs", "Royals"),
            (Places.nhl, "Wild", "Penguins"),
        ]
        for (league, away, home) in pressed {
            let game = Places.game(league, away, home)
            let teams = Places.teams.filter { $0.league == league }
            func full(_ nickname: String) -> String { teams.first { $0.nickname == nickname }.map { "\($0.place) \($0.nickname)" } ?? "" }
            let title = "\(full(away)) at \(full(home))"
            var sure: [String] = []
            for index in teams.indices {
                let (one, other) = (teams[index], teams[(index + 1) % teams.count])
                // Names with both teams of the game name it.
                if Set([one.nickname, other.nickname]) == Set([away, home]) { continue }
                let sides = [
                    ("\(one.place) \(one.nickname)", "\(other.place) \(other.nickname)"), (one.nickname, other.nickname),
                    (one.place, other.place), (one.abbreviation, other.abbreviation),
                ]
                for (left, right) in sides {
                    for name in [
                        "\(left): at \(right)", "\(left) | vs. | \(right)", "\(left)|vs|\(right)", "\(left) - 7:30 PM @ \(right)",
                        "\(left), 8-3 @ \(right), 6-5", "NFL 05 | \(left) | vs \(right)", "\(left) / @ \(right)", "\(left) • at • \(right)",
                        "\(left) (at \(right))", "\(left) | @\(right)", "NFL | vs. \(right)", "@ \(right)", "vs. \(right)",
                    ] where !list(game, name, title, nil).sureKeys.isEmpty || !list(game, name, "Live", title).sureKeys.isEmpty {
                        sure.append(name)
                    }
                }
            }
            XCTAssertEqual(sure, [], title)
        }
        checkListed(eaglesAtCardinals, "Dallas Cowboys @ 7 PM", "Philadelphia Eagles at Arizona Cardinals")
    }

    /// "AT&T" and "@60fps" are no marks of a game (code review 2, C3).
    func testAChannelWithAMarkInAnotherWordStaysSure() {
        for name in [
            "US AT&T SportsNet Hilltop", "NFL AT&T SportsNet Hilltop", "US ESPN HD @60fps", "ESPN FHD@50fps", "ABC 7 HD @60 FPS",
            "DAZN x NFL", "Prime Video x NFL", "ESPN X HD", "DE-AT DAZN 1 HD", "AT: DAZN 1", "ESPN @8PM", "Live from AT&T Stadium",
        ] { checkSure(eaglesAtCardinals, name, "Philadelphia Eagles at Arizona Cardinals") }
    }

    /// "Los" began no side of a pairing, so two games in one listing looked like one.
    func testTwoGamesAgainstTeamsOfLosAngeles() {
        checkListed(eaglesAtCardinals, "Channel A", "Cardinals at Los Angeles Rams, Eagles at Los Angeles Chargers")
        checkListed(eaglesAtCardinals, "Channel A", "Philadelphia Eagles at Arizona Cardinals", "Cowboys at Los Angeles Rams")
    }

    func testTheNetworkOfALeagueShowsOtherSports() {
        for name in ["NBA TV", "NHL Network", "MLB Network"] { checkSure(eaglesAtCardinals, name, "Eagles at Cardinals") }
        checkListed(eaglesAtCardinals, "NBA 03", "Eagles at Cardinals")
    }
}
