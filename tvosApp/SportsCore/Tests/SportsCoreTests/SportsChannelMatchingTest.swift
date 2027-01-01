import XCTest
@testable import SportsCore

/// The cases of Android's test of the same name, with other teams and cities.
final class SportsChannelMatchingTest: XCTestCase {
    private typealias Samples = SportsChannelSamples

    private let broncosAtSeahawks = Samples.game(
        "football/nfl", Samples.team("Denver Broncos", "Broncos"), Samples.team("Seattle Seahawks", "Seahawks", isHome: true), on: ["FOX"]
    )
    private let starsAtLightning = Samples.game(
        "hockey/nhl", Samples.team("Dallas Stars", "Stars"), Samples.team("Tampa Bay Lightning", "Lightning", isHome: true),
        on: ["ESPN+", "CHSN"], start: Date(timeIntervalSince1970: 1_793_919_600)
    )

    private func ranked(_ game: SportsGame, _ candidates: [SportsChannelCandidate<String>]) -> [SportsChannelMatch<String>] {
        game.rankedChannels(among: candidates, providerOrder: [], homeCity: "Denver")
    }

    private func matches(_ network: String, _ channelName: String) -> Bool {
        SportsNetwork(network).matches(SportsTitle(channelName))
    }

    private func strength(_ text: String, _ game: SportsGame) -> SportsMentionStrength {
        SportsGameFinder(game).strength(in: SportsTitle(text))
    }

    func testNormalizedTextHasNoAccentsAndReadsPlusAsAWord() {
        XCTAssertEqual("FC Bayern München".sportsNormalized, "fc bayern munchen")
        XCTAssertEqual("ESPN+ 03".sportsNormalized, "espn plus 03")
        XCTAssertEqual("US: ESPN [HD]".sportsNormalized, "us espn hd")
    }

    func testESPNIsNotESPN2OrESPNDeportesOrESPNPlus() {
        for name in ["US: ESPN HD", "ESPN"] { XCTAssertTrue(matches("ESPN", name), name) }
        for name in ["ESPN 2", "ESPN2", "ESPN Deportes", "ESPN+ 03"] { XCTAssertFalse(matches("ESPN", name), name) }
        XCTAssertTrue(matches("ESPN+", "ESPN+ 03"))
    }

    func testNetworkNamesOfESPNFindChannelNames() {
        for (network, name) in [
            ("CBSSN", "CBS Sports Network HD"), ("USA Net", "USA Network"), ("Tele", "Telemundo Houston"), ("FS1", "FOX Sports 1"),
            ("FOX", "FOX 31 Denver (KDVR)"), ("MNMT", "Monumental Sports"),
            // A network that is not in the table stands for itself.
            ("Fandango", "Fandango at Home"),
        ] { XCTAssertTrue(matches(network, name), name) }
        XCTAssertFalse(matches("FOX", "FOX Sports 1"))
        XCTAssertFalse(matches("FOX", "Fox News"))
    }

    func testGuideComesBeforeNetworkAndTheHomeCityBeforeOtherCities() {
        let list = ranked(broncosAtSeahawks, [
            Samples.channel("new york", "FOX 5 New York", "NFL Football", "Giants at Eagles"),
            Samples.channel("denver", "FOX 31 Denver", "NFL Football"),
            Samples.channel("espn", "ESPN", "SportsCenter"),
            Samples.channel("seattle", "FOX 13 Seattle", "NFL Football", "Denver Broncos at Seattle Seahawks"),
        ])
        XCTAssertEqual(list.keys, ["seattle", "denver", "new york"])
        XCTAssertEqual(list[0].reasons, [.guide, .network])
        XCTAssertTrue(list[0].isSure)
        XCTAssertFalse(list[1].isSure)
        XCTAssertEqual(list[1].network, "FOX")
    }

    func testOneTeamInTheGuideIsNotTheGame() {
        var game = broncosAtSeahawks
        game.broadcasts = []
        XCTAssertEqual(ranked(game, [Samples.channel("x", "NBC 9 Denver", "Broncos Postgame Live")]), [])
    }

    func testEventChannelNamedAfterTheGameMatchesByItsName() {
        let game = Samples.game(
            "soccer/usa.1", Samples.team("Charlotte FC", "Charlotte"), Samples.team("CF Montréal", "Montréal", isHome: true), on: ["Apple TV"]
        )
        let list = ranked(game, [Samples.channel("event", "(Apple) (MLS) 001 | Charlotte vs. Montréal")])
        // It names its game, not a network's feed.
        XCTAssertEqual(list.map(\.reasons), [[.channelName]])
        XCTAssertEqual(list.bestSureMatch(), list[0])
    }

    func testSoccerClubsMatchByTheirDistinctiveWordButLessSurely() {
        let game = Samples.game(
            "soccer/ger.1", Samples.team("Borussia Dortmund", "Dortmund"), Samples.team("Bayern Munich", "Bayern Munich", isHome: true)
        )
        let list = ranked(game, [
            Samples.channel("full", "US CNBC", "Bundesliga Soccer : FC Bayern München vs. Borussia Dortmund"),
            Samples.channel("short", "Sky Sport", "Bayern v Dortmund"),
        ])
        XCTAssertEqual(list.keys, ["full", "short"])
        XCTAssertEqual(list.map(\.isSure), [true, true])
        XCTAssertGreaterThanOrEqual(list[0].score, list[1].score)
    }

    func testClubAliases() {
        let game = Samples.game(
            "soccer/eng.1", Samples.team("Manchester United", "Man United"), Samples.team("Tottenham Hotspur", "Tottenham", isHome: true)
        )
        XCTAssertEqual(ranked(game, [Samples.channel("p", "Peacock 1", "Spurs v Man Utd")]).sureKeys, ["p"])
    }

    func testFormula1SessionDecidesAndAnEventChannelMustNameTheGrandPrix() {
        let game = Samples.game("racing/f1", nil, nil, on: ["Apple TV"], title: "Mexico City Grand Prix", sessionCode: "Qual")
        let list = ranked(game, [
            Samples.channel("sky", "UK: Sky Sports F1", "Formula 1 : Mexico City Grand Prix: Qualifying"),
            Samples.channel("f1tv", "F1 TV (USA)", "Mexico City Grand Prix Qualification"),
            Samples.channel("practice", "DAZN F1", "Formula 1: Mexico City Grand Prix Practice 3"),
            Samples.channel("motogp", "Sky Sports MotoGP", "MotoGP: Valencia Grand Prix Qualifying"),
            Samples.channel("event", "(F1TV 16) | 2618 Mexico City GP F1 Qualifying (2026-10-31 1)"),
            Samples.channel("other event", "(F1TV 17) | 2619 Sao Paulo GP F1 Qualifying (2026-11-07 1)"),
        ])
        XCTAssertEqual(Set(list.sureKeys), ["sky", "f1tv", "event"])
        XCTAssertEqual(Set(list.keys), ["sky", "f1tv", "event", "practice", "other event"])
    }

    func testFormula1TitleWithoutASessionIsTheRace() {
        let game = Samples.game("racing/f1", nil, nil, title: "Mexico City Grand Prix", sessionCode: "Race")
        XCTAssertEqual(ranked(game, [Samples.channel("sky", "Sky Sports F1", "Formula 1: Mexico City Grand Prix")]).sureKeys, ["sky"])
    }

    func testAChannelIsListedOnce() {
        XCTAssertEqual(ranked(broncosAtSeahawks, [Samples.channel("a", "FOX 31 Denver"), Samples.channel("a", "FOX 31 Denver")]).count, 1)
    }

    func testPressPlaysOrAsks() {
        func match(_ key: String, _ reason: SportsMatchReason) -> SportsChannelMatch<String> {
            SportsChannelMatch(key: key, providerID: "alpha", channelName: key, reasons: [reason], score: 0)
        }
        let guide = match("a", .guide), name = match("b", .channelName), network = match("c", .network)
        XCTAssertEqual([guide, network].pressAction(choosesChannelOnClick: true), .play)
        XCTAssertEqual([guide, name].pressAction(choosesChannelOnClick: true), .choose)
        XCTAssertEqual([guide, name].pressAction(choosesChannelOnClick: false), .play)
        XCTAssertEqual([network].pressAction(choosesChannelOnClick: false), .choose)
        XCTAssertEqual([SportsChannelMatch<String>]().pressAction(choosesChannelOnClick: false), .choose)
        XCTAssertNil([network].bestSureMatch())
    }

    func testSearchTermsHoldNicknamesNetworksAndTheLocalStation() {
        let terms = SportsSearchTerms(game: broncosAtSeahawks, homeCity: "Denver")
        XCTAssertEqual(terms.guideTerms, ["Broncos", "Seahawks"])
        XCTAssertTrue(terms.channelNameTerms.contains(["fox"]))
        XCTAssertTrue(terms.channelNameTerms.contains(["fox", "denver"]))

        let soccer = Samples.game(
            "soccer/ger.1", Samples.team("Borussia Dortmund", "Dortmund"), Samples.team("Bayern Munich", "Bayern Munich", isHome: true)
        )
        XCTAssertEqual(SportsSearchTerms(game: soccer, homeCity: "Denver").guideTerms, ["dortmund", "bayern"])
    }

    /// Android tests the SQL patterns; here the finder that stands in for them.
    func testSearchTakesSignsAsTheyAreAndWordsInOrder() {
        func finds(_ words: [String], _ text: String) -> Bool { SportsTextFinder(groups: [words]).finds(text) }
        XCTAssertTrue(finds(["fox", "denver"], "US: FOX 31 Denver"))
        XCTAssertFalse(finds(["fox", "denver"], "Denver FOX 31"))
        XCTAssertFalse(finds(["fox", "fox"], "FOX 31"))
        XCTAssertTrue(finds(["100%"], "100% Sport"))
        XCTAssertFalse(finds(["100%"], "1000 Sport"))
        XCTAssertTrue(finds(["a_b"], "A_B"))
        XCTAssertFalse(finds(["a_b"], "axb"))
        XCTAssertFalse(finds([" "], "a b"))
        XCTAssertFalse(finds([], "a b"))
        XCTAssertTrue(finds([" fox ", ""], "FOX"))
    }

    func testOnlyAGameOnNowOrSoonPlaysWithoutTheList() {
        let start = Date(timeIntervalSince1970: 10_000)
        func mayPlay(_ state: SportsGameState, _ now: Date) -> Bool {
            Samples.game("football/nfl", nil, nil, start: start, state: state).mayPlayNow(now: now)
        }
        XCTAssertTrue(mayPlay(.scheduled, start.addingTimeInterval(-SportsGame.playLead)))
        XCTAssertFalse(mayPlay(.scheduled, start.addingTimeInterval(-SportsGame.playLead - 0.001)))
        XCTAssertTrue(mayPlay(.live, Date(timeIntervalSince1970: 0)))
        XCTAssertFalse(mayPlay(.finished, start.addingTimeInterval(0.001)))
        XCTAssertFalse(mayPlay(.postponed, start))
    }

    /// Android tests the SQL patterns; here the finder that stands in for them.
    func testSearchIgnoresAccentsAndCaseBothWays() {
        for (term, text) in [("Montréal", "MONTREAL at Charlotte"), ("Montreal", "CF MONTRÉAL"), ("Broncos", "broncos"), ("são", "SAO")] {
            XCTAssertTrue(SportsTextFinder(groups: [[term]]).finds(text), term)
        }
    }

    func testCollegeTeamsMatchBySchoolWhichIsSearchedToo() {
        let game = Samples.game(
            "football/college-football", Samples.school("Abilene Christian", "Wildcats", short: "Abilene Chrstn"), Samples.school("Auburn", "Tigers")
        )
        XCTAssertEqual(ranked(game, [Samples.channel("sec", "SEC Network", "College Football", "Abilene Christian at Auburn")]).sureKeys, ["sec"])
        XCTAssertTrue(SportsSearchTerms(game: game, homeCity: nil).guideTerms.contains("Abilene Christian"))
    }

    /// Not as on Android: a channel that names only the cities is listed, but it is not sure.
    func testCitiesAloneAreListedAfterTheTeamsAndNotSure() {
        let game = Samples.game("football/nfl", Samples.pro("Denver", "Broncos"), Samples.pro("Seattle", "Seahawks"))
        let list = ranked(game, [
            Samples.channel("cities", "Channel A", "Denver at Seattle"), Samples.channel("names", "Channel B", "Broncos at Seahawks"),
        ])
        XCTAssertEqual(list.keys, ["names", "cities"])
        XCTAssertEqual(list.map(\.isSure), [true, false])
    }

    func testAClubInsideTheOtherClubsNameDoesNotCountButASharedWordDoes() {
        let game = Samples.game(
            "soccer/eng.1", Samples.team("Manchester United", "Man United"), Samples.team("Manchester City", "Man City", isHome: true)
        )
        XCTAssertEqual(strength("Manchester United v Manchester City", game), .names)
        XCTAssertEqual(strength("Man Utd v Man City", game), .names)
        XCTAssertEqual(strength("Manchester Derby", game), .partly)
        XCTAssertEqual(strength("Manchester United vs Arsenal", game), .none)
    }

    func testATeamIsNotFoundInsideTheNameOfItsCityRival() {
        let game = Samples.game("hockey/nhl", Samples.pro("New York", "Rangers"), Samples.pro("New York", "Islanders"))
        XCTAssertEqual(ranked(game, [Samples.channel("x", "New York Islanders at Anaheim Ducks | 10:00 PM ET")]), [])
        XCTAssertEqual(strength("New York Rangers at New York Islanders", game), .names)
        XCTAssertEqual(strength("Rangers at Islanders", game), .names)
    }

    func testAnotherGamesEventChannelIsNoNetworkMatch() {
        XCTAssertEqual(ranked(starsAtLightning, [
            Samples.channel("a", "NCAAB 016: CONCORDIA IRVINE @ SIU EDWARDSVILLE (M) | 11.4 7:00 PM | ESPN+"),
            Samples.channel("b", "NCAAB 027: CAL STATE NORTHRIDGE @ WICHITA STATE (M) | 11.4 7:30 PM | ESPN+"),
        ]), [])
    }

    func testAPlainRegionalNetworkIsANetworkMatch() {
        let list = ranked(starsAtLightning, [
            Samples.channel("full", "Chandler Sports Network"), Samples.channel("short", "CHSN"), Samples.channel("other", "Marquee Sports Network"),
        ])
        XCTAssertEqual(list.keys, ["full", "short"])
        XCTAssertEqual(list.map(\.reasons), [[.network], [.network]])
    }

    func testAPlainNetworkChannelWithANumberIsANetworkMatch() {
        XCTAssertEqual(ranked(starsAtLightning, [Samples.channel("plus", "ESPN+ 01")]).map(\.reasons), [[.network]])
    }

    func testNetworksNamedAfterALeagueAreNetworkMatches() {
        var game = starsAtLightning
        game.broadcasts = ["NHL Network", "NBA TV", "NFL RedZone"]
        let list = ranked(game, ["NHL Network", "NBA TV", "NFL RedZone"].map { Samples.channel($0, $0) })
        XCTAssertEqual(list.keys, ["NHL Network", "NBA TV", "NFL RedZone"])
        XCTAssertTrue(list.allSatisfy { $0.reasons == [.network] })
    }

    func testMatchupShapeIsALeagueWithANumberOrASeparator() {
        for name in [
            "NCAAB 016: CONCORDIA IRVINE @ SIU EDWARDSVILLE (M)", "NFL 02: REDZONE", "(Apple) (MLS) 001 | Charlotte vs. Montréal", "Spurs v Man Utd",
        ] { XCTAssertTrue(SportsTitle(name).hasMatchupShape, name) }
        for name in ["Chandler Sports Network (CHSN)", "ESPN+ 01", "NHL Network", "NBA TV", "NFL RedZone"] {
            XCTAssertFalse(SportsTitle(name).hasMatchupShape, name)
        }
    }

    /// Android reads the date itself. Every name with one is an event listing, and a listing is never a network match, so
    /// there is nothing left to compare.
    func testANameWithADateAndATimeIsAnEventListingAndAStationNumberIsNot() {
        XCTAssertTrue(SportsTitle("NCAAB 016: ... | 11.4 7:00 PM | ESPN+").isEventListing)
        XCTAssertTrue(SportsTitle("ESPN+ | 11.4 7:00 PM").isEventListing)
        for name in ["ESPN+ 01", "Chandler Sports Network (CHSN)", "ABC 7.1", "NBC 5.1", "FOX 32.2"] {
            XCTAssertFalse(SportsTitle(name).isEventListing, name)
        }
        for day in ["11.4", "11.5"] { XCTAssertEqual(ranked(starsAtLightning, [Samples.channel("x", "ESPN+ | \(day) 7:00 PM |")]), []) }
    }

    func testBritishTNTSportIsNotTNT() {
        var game = starsAtLightning
        game.broadcasts = ["TNT"]
        XCTAssertEqual(ranked(game, [
            Samples.channel("uk1", "UK: TNT SPORT ULTIMATE ᵁᴴᴰ ³⁸⁴⁰ᴾ"), Samples.channel("uk2", "TNT Sport Ultimate UHD (Live Only)"),
            Samples.channel("us", "US TNT (East)"),
        ]).keys, ["us"])
    }

    func testAChannelMarkedUKIsNoAmericanNetwork() {
        var game = starsAtLightning
        game.broadcasts = ["truTV"]
        XCTAssertEqual(ranked(game, [
            Samples.channel("us", "US truTV (East)"), Samples.channel("uk1", "UK | truTV"), Samples.channel("uk2", "UK truTV"),
        ]).keys, ["us"])
        game.broadcasts = ["TNT"]
        XCTAssertEqual(ranked(game, [Samples.channel("us", "US TNT (East)"), Samples.channel("uk", "TNT Sports 1")]).keys, ["us"])
    }
}
