import XCTest
@testable import SportsCore

/// The words beside a team with something between them: the city's other team, a city before a time, a single letter, a
/// rank; and titles so broken that reading them could take long.
final class SportsWordsBesideTests: XCTestCase {
    private typealias Samples = SportsChannelSamples
    private typealias Places = SportsNicknamePlaceTests

    private static let giantsAtCowboys = Places.game(Places.nfl, "Giants", "Cowboys")
    private static let cowboysAtGiants = Places.game(Places.nfl, "Cowboys", "Giants")
    private static let eaglesAtCardinals = Places.game(Places.nfl, "Eagles", "Cardinals")
    private static let eaglesAtPackers = Places.game(Places.nfl, "Eagles", "Packers")

    private func strength(_ text: String, _ game: SportsGame) -> SportsMentionStrength {
        SportsGameFinder(game).strength(in: SportsTitle(text))
    }

    private func matches(_ game: SportsGame, _ name: String, _ title: String? = nil, _ subtitle: String? = nil) -> [SportsChannelMatch<String>] {
        game.rankedChannels(among: [Samples.channel("x", name, title, subtitle)], providerOrder: ["alpha"], homeCity: nil)
    }

    private enum Expected {
        case sure, listed, absent
    }

    /// As name, title and subtitle.
    private func check(_ expected: Expected, _ game: SportsGame, _ texts: [String], file: StaticString = #filePath, line: UInt = #line) {
        for text in texts {
            for found in [matches(game, text), matches(game, "Channel A", text), matches(game, "Channel A", "Live", text)] {
                XCTAssertEqual(found.sureKeys.isEmpty, expected != .sure, text, file: file, line: line)
                XCTAssertEqual(found.isEmpty, expected == .absent, text, file: file, line: line)
            }
        }
    }

    // MARK: The city's other team

    func testAnotherTeamOfThePlaceBehindBracketsAndNumbers() {
        let others = ["(Jets)", "(2-4) Jets", "2-4 Jets", "24 Jets", "#4 Jets", "No. 4 Jets", "(Jets 2-4)", "(2-4 Jets)", "(#4 Jets)", "(LIVE) Jets", "(Red Bulls)", "[Jets]"]
        check(.absent, Self.giantsAtCowboys, ["New York Jets at Dallas Cowboys", "(New York) Jets at Dallas Cowboys"])
        check(.absent, Self.giantsAtCowboys, others.map { "New York \($0) at Dallas Cowboys" })
        // Behind the mark it can be the stadium. Side by side it is the name of a team.
        check(.listed, Self.cowboysAtGiants, others.map { "Dallas Cowboys at New York \($0)" })
        check(.absent, Self.cowboysAtGiants, ["Dallas Cowboys at New York Jets"])
        check(.absent, Places.game(Places.nhl, "Rangers", "Panthers"), ["New York (Jets) at Panthers"])
        check(.absent, Places.game(Places.mlb, "Yankees", "Phillies"), ["New York (Mets) at Philadelphia Phillies"])
        check(.absent, Places.game(Places.nba, "Celtics", "Mavericks"), ["Bosworth (Red Sox) at Dallas Mavericks"])
        check(.absent, Places.game(Places.nba, "Pistons", "Mavericks"), ["Detling (Red Wings) at Dallas Mavericks"])
        check(.absent, Places.game(Places.nfl, "Saints", "Cowboys"), ["New Orleans No. 4 Pelicans at Dallas Cowboys"])
        check(.absent, Places.game(Places.mlb, "Giants", "Padres"), ["San Francisco (49ers) at San Diego Padres"])
    }

    func testBracketsAreReadLikeTheNameWithoutThem() {
        var onNetwork = Self.giantsAtCowboys
        onNetwork.broadcasts = ["ESPN"]
        for text in ["New York Jets at Dallas Cowboys", "New York (Jets) at Dallas Cowboys", "New York (2-4) Jets at Dallas Cowboys", "New York (Jets 2-4) at Dallas Cowboys"] {
            XCTAssertEqual(matches(onNetwork, "ESPN HD", text).sureKeys, [], text)
            XCTAssertEqual(matches(onNetwork, "ESPN HD", text).keys, ["x"], text)
            for bare in ["Giants at Cowboys", "NFL: Giants @ Cowboys"] {
                XCTAssertEqual(matches(Self.giantsAtCowboys, "Channel A", text, bare).sureKeys, [], text)
                XCTAssertEqual(matches(Self.giantsAtCowboys, "Channel A", bare, text).sureKeys, [], text)
                XCTAssertEqual(matches(Self.giantsAtCowboys, text, bare).sureKeys, [], text)
            }
        }
    }

    func testANameBehindTheSecondPlaceIsListed() {
        let broncosAtLions = Places.game(Places.nfl, "Broncos", "Lions")
        for title in ["Broncos at Detling (Ford Field)", "Denholm Broncos vs. Detling (Delayed)", "Broncos @ Detling 2026 Ford Field"] {
            check(.listed, broncosAtLions, [title, "\(title) at 8 PM", "NFL: \(title)", "Eagles at Cardinals, \(title)"])
        }
        // No mark, or only that of a time.
        check(.listed, broncosAtLions, ["Broncos - Detling (Ford Field)", "Detling (Ford Field) - Broncos", "Broncos - Detling (Ford Field) at 8 PM"])
        check(.sure, broncosAtLions, ["Broncos at Detling", "Broncos at Detling, Ford Field", "Broncos at Lions, live from Detling (Ford Field)", "Broncos at Lions at Detling (Ford Field)"])
        // Known, and accepted: on the first side the stadium is read as a team.
        check(.absent, Places.game(Places.nfl, "Lions", "Broncos"), ["Detling (Ford Field) vs Broncos"])

        var onNetwork = Self.cowboysAtGiants
        onNetwork.broadcasts = ["ESPN"]
        for text in ["Dallas Cowboys at New York (Jets)", "Dallas Cowboys at New York 2-4 Jets", "NFL Football: Dallas Cowboys at New York (Jets)", "Dallas Cowboys at New York Jets"] {
            let found = matches(onNetwork, "ESPN HD", text)
            XCTAssertEqual(found.keys, ["x"], text)
            XCTAssertEqual(found.sureKeys, [], text)
            XCTAssertFalse(found.contains { $0.reasons.contains(.providerNetwork) }, text)
        }
    }

    /// One field names another pairing with the team's city, the other one the game by its nicknames.
    func testAnotherPairingInOneFieldMakesTheNicknamesInTheOtherUnclear() {
        func sure(_ game: SportsGame, _ text: String, beside other: String) -> [Bool] {
            [matches(game, "Channel A", text, other), matches(game, "Channel A", other, text), matches(game, text, other), matches(game, other, text)].map { !$0.sureKeys.isEmpty }
        }
        for text in ["New York Jets", "New York (Jets)", "New York 2-4 Jets", "Jets (New York)"].map({ "Dallas Cowboys at \($0)" }) + ["Dallas Cowboys (LIVE) @ New York (Jets)"] {
            XCTAssertEqual(sure(Self.cowboysAtGiants, text, beside: "Cowboys at Giants"), [false, false, false, false], text)
        }
        XCTAssertEqual(sure(Self.giantsAtCowboys, "Jets (New York) at Dallas Cowboys", beside: "Giants at Cowboys"), [false, false, false, false])
        // No pairing, no doubt.
        for name in ["FOX 5 New York WNYW", "FOX 5 New York (WNYW)", "WNYW (New York)", "YES New York Alt", "FOX 5 New York (WNYW) at 8 PM"] {
            XCTAssertEqual(sure(Self.giantsAtCowboys, name, beside: "Giants at Cowboys"), [true, true, true, true], name)
        }
        // As a channel's own name two sides that are not the game's are only listed: "Live" could be a team, as in "NO at New York"
        // (2.6.1 T13; was sure, and missing before 2.6.1).
        for name in ["Live at New York (Hilltop Stadium)", "NO at New York"] {
            XCTAssertEqual(sure(Self.giantsAtCowboys, name, beside: "Giants at Cowboys")[2], false, name)
            XCTAssertEqual(matches(Self.giantsAtCowboys, name, "Giants at Cowboys").keys, ["x"], name)
        }
        XCTAssertEqual(sure(Self.giantsAtCowboys, "Live at New York (Hilltop Stadium)", beside: "Giants at Cowboys"), [true, true, false, true])
        // Full names win, but not over the channel's own name.
        let broncosAtLions = Places.game(Places.nfl, "Broncos", "Lions")
        XCTAssertEqual(sure(broncosAtLions, "Broncos at Detling (Ford Field)", beside: "Denholm Broncos at Detling Lions"), [true, true, false, true])
        XCTAssertEqual(sure(broncosAtLions, "Broncos at Detling (Ford Field)", beside: "Broncos at Lions"), [false, false, false, false])
    }

    func testAnUnclearWordBehindAPlaceIsListed() {
        check(.listed, Self.giantsAtCowboys, [
            "(Alt)", "(Reliant Stadium)", "(Jets vs Giants)", "(Jets, NFL)", "1 PM Jets", "7:30 Jets", "7 p.m. ET Jets", "(1 PM) Jets", "(Sun 1 PM) Jets",
        ].map { "New York \($0) at Dallas Cowboys" })
        check(.listed, Self.giantsAtCowboys, ["Jets (New York) at Dallas Cowboys", "Jets 2-4 (New York) at Dallas Cowboys", "Jets (New York 2-4) at Dallas Cowboys"])
        check(.listed, Self.cowboysAtGiants, ["Dallas Cowboys at Jets (New York)", "Dallas Cowboys at New York (Alt)", "Dallas Cowboys at New York 1 PM Jets"])
        // A single short word is never sure either.
        let dallas = Samples.pro("Dallas", "Mavericks")
        check(.listed, Samples.game(Places.nba, Samples.pro("Connecticut", "Otters"), dallas), ["Connecticut (Sun) at Dallas Mavericks", "Connecticut 2-4 Sun at Dallas Mavericks"])
        check(.listed, Places.game(Places.nba, "Bulls", "Mavericks"), [
            "Chilton (Sky) at Dallas Mavericks", "Chilton 2-4 Sky at Dallas Mavericks", "Sky (Chilton) at Dallas Mavericks", "Chilton (Big Otters) at Dallas Mavericks",
        ])
        check(.absent, Places.game(Places.mlb, "Rangers", "Padres"), ["Texas (A&M) at San Diego Padres", "Texas (AM) at San Diego Padres"])
        // Schools have their conference there.
        let school = Samples.game("football/college-football", Samples.school("Houston", "Cougars"), Samples.school("LSU", "Tigers"))
        check(.listed, school, ["Houston (Hilltop) at LSU", "NCAAF: Houston 2-4 Hilltop at LSU Tigers"])
        for text in ["Houston (Big 12) at LSU", "Houston (M) at LSU (M)", "Houston (Men's) at LSU"] { XCTAssertEqual(strength(text, school), .places, text) }
        check(.sure, Samples.game("football/college-football", Samples.school("Miami", "Hurricanes"), Samples.school("LSU", "Tigers")), ["NCAAF: Miami (FL) at LSU"])
    }

    func testRightWordsBehindAPlaceStaySure() {
        check(.sure, Self.giantsAtCowboys, [
            "(Giants)", "(NY)", "(NYG)", "(2-4)", "2-4", "(LIVE)", "(LIVE) Giants", "(2-4) Giants", "1 PM", "(1:00 PM ET)", "(NFL)", "(NFC East)", "No. 4 Giants",
        ].map { "New York \($0) at Dallas Cowboys" })
        check(.sure, Self.giantsAtCowboys, ["New York 24 Dallas Cowboys 21", "(New York) at Dallas Cowboys", "Giants (New York) at Dallas Cowboys", "NFL (New York) at Dallas Cowboys"])
        check(.sure, Self.cowboysAtGiants, ["Dallas Cowboys at New York 7:30 PM ET", "NFL (Dallas Cowboys at New York) Hilltop Stadium"])
        check(.sure, Places.game(Places.nba, "Bulls", "Mavericks"), ["Chilton (Sky Sports) at Dallas Mavericks"])
        // All of its words are of titles.
        check(.sure, Places.game(Places.nfl, "Texans", "Cowboys"), ["Houston (AFC South) at Dallas Cowboys"])
    }

    /// Every team with another one of its place, in its league and in the others.
    func testEveryOtherTeamOfAPlaceIsNoneOfTheGame() {
        func city(_ team: Places.Team) -> String { team.place == "LA" ? "Los Angeles" : team.place }
        let otters = Samples.pro("Rivertown", "Otters")
        var pairs = 0
        for team in Places.teams {
            let away = SportsGameFinder(Samples.game(team.league, team.competitor(), otters))
            let home = SportsGameFinder(Samples.game(team.league, otters, team.competitor()))
            func check(_ expected: SportsMentionStrength, atHome: SportsMentionStrength, _ text: String) {
                XCTAssertEqual(away.strength(in: SportsTitle("\(text) at Rivertown Otters")), expected, "\(team.league) \(team.nickname): \(text)")
                XCTAssertEqual(home.strength(in: SportsTitle("Rivertown Otters at \(text)")), atHome, "\(team.league) \(team.nickname): \(text)")
            }
            for other in Places.teams where city(other) == city(team) && other.nickname != team.nickname {
                pairs += 1
                for place in Set([team.place, other.place]) {
                    for form in ["(%)", "(2-4) %", "2-4 %", "4 %", "#4 %", "(% 2-4)"] {
                        // "LA" finds no team whose place is "Los Angeles".
                        check(.none, atHome: place == team.place ? .unclear : .none, "\(place) " + form.replacingOccurrences(of: "%", with: other.nickname))
                    }
                }
            }
            for form in ["(%)", "(2-4) %", "2-4 %"] { check(.names, atHome: .names, "\(team.place) " + form.replacingOccurrences(of: "%", with: team.nickname)) }
        }
        XCTAssertGreaterThan(pairs, 200)
    }

    // MARK: One letter

    func testOneLetterIsNoCity() {
        let rockets = Places.game(Places.nba, "Rockets", "Nuggets"), falcons = Places.game(Places.nfl, "Falcons", "Seahawks")
        check(.listed, rockets, ["Toledo (H) Rockets at Nuggets", "H Rockets at Nuggets", "Nuggets at (H) Rockets"])
        check(.listed, falcons, ["Bowling Green (A) Falcons at Seahawks", "Class A Falcons at Seahawks"])
        check(.listed, Places.game(Places.mlb, "Cardinals", "Padres"), ["B.S.U.'s Cardinals at Padres"])
        check(.listed, Places.game(Places.nba, "Lakers", "Celtics"), ["[L] Lakers at Celtics"])
        check(.sure, Places.game(Places.nba, "Lakers", "Celtics"), ["L.A. Lakers at Celtics"])
        for (nickname, place) in [("Saints", "N. Orleans"), ("Packers", "G. Bay"), ("49ers", "S. Francisco"), ("Giants", "N. York"), ("Giants", "N.Y.")] {
            check(.sure, Places.game(Places.nfl, nickname, "Eagles"), ["\(place) \(nickname) at Eagles", "\(nickname) (\(place)) at Eagles"])
            check(.sure, Places.game(Places.nfl, "Eagles", nickname), ["Eagles at \(place) \(nickname)"])
        }
    }

    // MARK: A known city behind something

    func testAKnownCityBehindATimeIsListed() {
        check(.listed, Self.eaglesAtCardinals, [
            "CBS New York 1:00 PM Eagles at Cardinals", "CBS 2 New York 1:00 PM Eagles at Cardinals", "FOX 9 Minneapolis 7:30 PM Eagles at Cardinals",
            "Live from Las Vegas 8:15 PM Eagles at Cardinals", "(New York) 1:00 PM Eagles at Cardinals", "New York (LIVE) Eagles at Cardinals",
            "Super Bowl LXI Los Angeles 2027 Eagles vs Cardinals", "Giants at Washington 1:00PM Eagles at Cardinals 4:30PM",
        ])
        check(.listed, Self.eaglesAtPackers, ["NFL 05: FOX 5 Washington 1:00 PM Eagles at Packers"])
        check(.absent, Self.eaglesAtCardinals, [
            "New York Eagles at Cardinals", "(New York) Eagles at Cardinals", "Ball State 7 PM Eagles at Cardinals", "Texas A&M 7 PM Eagles at Cardinals", "Texas AM #4 Eagles at Cardinals",
        ])
    }

    // MARK: Sunday, ranks and times

    func testSunIsADayOnlyBeforeATime() {
        let devils = Places.game(Places.nhl, "Devils", "Wild")
        check(.absent, devils, ["Hockey: Arizona State Sun 7:30 p.m. E.T. Devils at Minnesota", "Arizona State Sun 1 PM Devils at Wild"])
        check(.listed, devils, ["Hockey: Arizona State Sun 7-5 Devils at Minnesota", "Arizona State Sun #23 Devils at Wild", "Sun 7-5 Devils at Wild"])
        check(.sure, Self.eaglesAtCardinals, ["Sun 1 PM", "Sun 7:30", "Sun 1pm", "Sun. 1 p.m.", "NFL Sun 7:30 PM ET", "(Sun 1 PM)"].map { "\($0) Eagles at Cardinals" })
    }

    func testARankBehindANicknameIsLookedThrough() {
        let bulls = Places.game(Places.nba, "Bulls", "Rockets")
        check(.listed, bulls, [
            "Bulls (No. 23 Buffalo) at Rockets (No. 11 Toledo)", "Bulls No. 23 Buffalo at Rockets", "Bulls (#23 Buffalo) at Rockets (#11 Toledo)",
            "Bulls (7 PM Buffalo) at Rockets", "Bulls (7:30 p.m. ET Buffalo) at Rockets",
        ])
        check(.sure, bulls, ["Bulls (No. 2) at Rockets (No. 3)", "Bulls No. 2 at No. 3 Rockets", "Bulls at Rockets (7 PM ET)"])
        check(.sure, Self.eaglesAtPackers, ["Eagles at Packers 8:15 PM Lambeau Field", "Eagles at Packers (8:15 PM) Lambeau Field"])
        check(.sure, Places.game(Places.nfl, "Saints", "Eagles"), ["Saints (NO 2-4) at Eagles"])
    }

    // MARK: Broken titles

    func testBrokenTitlesAreReadAtOnceAndNeverSure() {
        func times(_ text: String, _ count: Int) -> String { String(repeating: text, count: count) }
        let titles = [
            "Eagles " + times("1 ", 75) + times("N.", 160) + " at Cardinals", "Eagles " + times("1 N. ", 90) + "at Cardinals", "Eagles " + times("N. 1 ", 90) + "at Cardinals",
            "Eagles " + times("No. 1 ", 70) + "at Cardinals", times("(1) ", 100) + "Eagles at Cardinals", times("N.", 200) + " Eagles at Cardinals",
            "Eagles " + times("(1) ", 100) + "at Cardinals", "Philadelphia " + times("1 ", 200) + "at Arizona Cardinals",
            // Full names and places do not help.
            "Philadelphia Eagles at Arizona Cardinals " + times("N.", 200), times("N. ", 9) + "| Philadelphia Eagles at Arizona Cardinals",
        ]
        for title in titles {
            for (name, guide, subtitle) in [(title, nil, nil), ("Channel A", title, nil), ("Channel A", "Live", title)] as [(String, String?, String?)] {
                let start = Date()
                let found = matches(Self.eaglesAtCardinals, name, guide, subtitle)
                XCTAssertLessThan(Date().timeIntervalSince(start), 0.1, title)
                XCTAssertEqual(found.sureKeys, [], title)
            }
        }
        for title in [times("Eagles ", 65) + "at Cardinals", times("Philadelphia (1) ", 28) + "at Cardinals", times("(", 200) + "Eagles" + times(")", 200) + " at Cardinals"] {
            let start = Date()
            _ = matches(Self.eaglesAtCardinals, title, title, title)
            XCTAssertLessThan(Date().timeIntervalSince(start), 0.3, title)
        }
        check(.sure, Self.eaglesAtCardinals, ["L I V E | Eagles at Cardinals", "Philadelphia Eagles at Arizona Cardinals (L.I.V.E.)"])
    }
}
