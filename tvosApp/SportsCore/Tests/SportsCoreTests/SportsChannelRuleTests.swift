import XCTest
@testable import SportsCore

/// Where the channel rules differ from Android's: college against professional, places, and the viewer's order.
final class SportsChannelRuleTests: XCTestCase {
    private typealias Samples = SportsChannelSamples

    private static let nfl = "football/nfl", nba = "basketball/nba", mls = "soccer/usa.1"
    private static let collegeFootball = "football/college-football", collegeBasketball = "basketball/mens-college-basketball"

    private let cowboysAtTexans = Samples.game(nfl, Samples.pro("Dallas", "Cowboys"), Samples.pro("Houston", "Texans"), on: ["ESPN"])
    private let mavericksAtRockets = Samples.game(nba, Samples.pro("Dallas", "Mavericks"), Samples.pro("Houston", "Rockets"), on: ["ESPN"])
    private let titansAtTexans = Samples.game(nfl, Samples.pro("Tennessee", "Titans"), Samples.pro("Houston", "Texans"), on: ["ESPN"])
    private let grizzliesAtRockets = Samples.game(nba, Samples.pro("Memphis", "Grizzlies"), Samples.pro("Houston", "Rockets"), on: ["ESPN"])
    private let knicksAtMavericks = Samples.game(nba, Samples.pro("New York", "Knicks"), Samples.pro("Dallas", "Mavericks"))
    private let giantsAtCowboys = Samples.game(nfl, Samples.pro("New York", "Giants"), Samples.pro("Dallas", "Cowboys"))

    private static let memphis = Samples.school("Memphis", "Tigers", abbreviation: "MEM")
    private static let houston = Samples.school("Houston", "Cougars", abbreviation: "HOU")
    private static let tennessee = Samples.school("Tennessee", "Volunteers", abbreviation: "TENN")
    private static let lsu = Samples.school("LSU", "Tigers", abbreviation: "LSU")

    private func college(_ away: SportsCompetitor, _ home: SportsCompetitor, _ league: String, on broadcasts: [String] = []) -> SportsGame {
        Samples.game(league, away, home, on: broadcasts)
    }

    private func strength(_ text: String, _ game: SportsGame) -> SportsMentionStrength {
        SportsGameFinder(game).strength(in: SportsTitle(text))
    }

    private func check(
        _ expected: SportsMentionStrength, _ game: SportsGame, _ texts: [String], file: StaticString = #filePath, line: UInt = #line
    ) {
        for text in texts { XCTAssertEqual(strength(text, game), expected, text, file: file, line: line) }
    }

    private func ranked(
        _ game: SportsGame, _ candidates: [SportsChannelCandidate<String>], order: [String] = ["alpha", "beta"], homeCity: String? = nil
    ) -> [SportsChannelMatch<String>] {
        game.rankedChannels(among: candidates, providerOrder: order, homeCity: homeCity)
    }

    // MARK: College against professional

    func testACollegeWordRulesOutProfessionalGames() {
        let tags = ["NCAA", "NCAAF", "NCAAB", "NCAAM", "College", "Collegiate", "CFB", "CBB"]
        for tag in tags {
            check(.none, cowboysAtTexans, ["\(tag): Dallas at Houston", "\(tag): Dallas Cowboys at Houston Texans"])
            check(.none, mavericksAtRockets, ["\(tag): Dallas at Houston", "\(tag): Dallas Mavericks at Houston Rockets"])
        }
        check(.names, college(Self.houston, Self.memphis, Self.collegeFootball), ["CFB 012: Houston at Memphis", "College Football | Houston at Memphis"])
        check(.names, college(Self.houston, Self.memphis, Self.collegeBasketball), ["CBB 012: Houston at Memphis", "NCAAM: Houston at Memphis"])
        check(.none, college(Self.houston, Self.memphis, Self.collegeBasketball), ["CFB 012: Houston at Memphis"])
        check(.none, college(Self.houston, Self.memphis, Self.collegeFootball), ["CBB 012: Houston at Memphis"])
    }

    func testAProfessionalTagRulesOutCollegeGames() {
        let football = college(Self.tennessee, Self.houston, Self.collegeFootball)
        let basketball = college(Self.memphis, Self.houston, Self.collegeBasketball)
        check(.none, football, ["NFL: Tennessee at Houston", "Tennessee at Houston (NFL)", "NFL 03: Tennessee Volunteers at Houston Cougars"])
        check(.none, basketball, ["NBA: Memphis at Houston", "NBA Basketball | Memphis at Houston", "WNBA: Memphis at Houston"])
        check(.places, titansAtTexans, ["NFL: Tennessee at Houston"])
        check(.places, grizzliesAtRockets, ["NBA: Memphis at Houston"])
        // Both words: neither game.
        for game in [football, titansAtTexans] { check(.none, game, ["NFL | College Football: Tennessee at Houston"]) }
        for game in [basketball, grizzliesAtRockets] { check(.none, game, ["NBA | NCAAB: Memphis at Houston"]) }
    }

    func testTheNameOfANetworkIsNoProfessionalTag() {
        check(.names, college(Self.tennessee, Self.houston, Self.collegeFootball), [
            "NCAAF 012: TENNESSEE AT HOUSTON | 11.21 12:00PM | NFL NETWORK", "NCAAF 012: TENNESSEE AT HOUSTON | 11.21 12:00PM | NFLN",
            "College Football: Tennessee at Houston | NFL Net", "College Football: Tennessee at Houston | NFL RedZone",
        ])
        check(.names, college(Self.memphis, Self.houston, Self.collegeBasketball), ["NCAAB 012: MEMPHIS @ HOUSTON (M) | 11.21 7:00 PM | NBA TV"])
        check(.none, college(Self.memphis, Self.houston, Self.collegeBasketball), ["NBA 012: MEMPHIS @ HOUSTON | 11.21 7:00 PM | NBA TV"])
    }

    func testAGuideNamesACollegeGameOnALeaguesOwnNetwork() {
        let football = college(Self.tennessee, Self.houston, Self.collegeFootball, on: ["NFL Network"])
        XCTAssertEqual(ranked(football, [Samples.channel("x", "NFL Network", "College Football", "Tennessee at Houston")])[0].reasons, [.guide, .network])
        let basketball = college(Self.memphis, Self.houston, Self.collegeBasketball, on: ["NBA TV"])
        XCTAssertEqual(ranked(basketball, [Samples.channel("x", "NBA TV", "College Basketball", "Memphis at Houston")])[0].reasons, [.guide, .network])
    }

    func testAnotherLevelOnTheNetworkIsNoGuessAndBlocksTheOtherCopies() {
        for (game, own, other) in [
            (cowboysAtTexans, "Live: NFL Football", "Live: College Football"),
            (mavericksAtRockets, "Live: NBA Basketball", "Live: College Basketball"),
            (college(Self.tennessee, Self.houston, Self.collegeFootball, on: ["ESPN"]), "Live: College Football", "Live: NFL Football"),
            (college(Self.memphis, Self.houston, Self.collegeBasketball, on: ["ESPN"]), "Live: College Basketball", "Live: NBA Basketball"),
        ] {
            XCTAssertEqual(ranked(game, [Samples.channel("a", "ESPN", own)])[0].reasons, [.network, .providerNetwork], own)
            XCTAssertEqual(ranked(game, [Samples.channel("a", "ESPN", other)])[0].reasons, [.network], other)
            let copies = [Samples.channel("a", "ESPN", own), Samples.channel("b", "US: ESPN", other, provider: "beta")]
            XCTAssertEqual(ranked(game, copies).sureKeys, [], other)
        }
    }

    // MARK: Places

    func testAnotherTeamOfTheSameCityIsNotThisTeam() {
        check(.none, knicksAtMavericks, ["New York Rangers at Dallas Stars", "New York Liberty at Dallas Wings", "New York Giants at Dallas Cowboys"])
        check(.names, knicksAtMavericks, ["New York Knicks at Dallas Mavericks", "Knicks at Mavericks", "New York Knicks @ Mavericks"])
        check(.partly, knicksAtMavericks, ["New York Knicks at Dallas", "New York at Dallas Mavericks"])
        check(.places, knicksAtMavericks, ["New York at Dallas", "NBA Basketball: New York at Dallas", "New York @ Dallas"])

        check(.none, giantsAtCowboys, ["New York Jets at Dallas Cowboys", "New York Jets at Dallas", "New York Knicks at Dallas Mavericks"])
        check(.names, giantsAtCowboys, ["New York Giants at Dallas Cowboys", "NFL: Giants vs. Cowboys"])
        let ramsAt49ers = Samples.game(Self.nfl, Samples.pro("Los Angeles", "Rams"), Samples.pro("San Francisco", "49ers"))
        check(.none, ramsAt49ers, ["Los Angeles Chargers at San Francisco 49ers", "Los Angeles Dodgers at San Francisco Giants"])
        check(.names, ramsAt49ers, ["Los Angeles Rams at San Francisco 49ers"])
        let lakersAtRockets = Samples.game(Self.nba, Samples.pro("Los Angeles", "Lakers"), Samples.pro("Houston", "Rockets"))
        check(.none, lakersAtRockets, ["Los Angeles Clippers at Houston Rockets", "Los Angeles Clippers at Houston"])
        check(.names, lakersAtRockets, ["Los Angeles Lakers at Houston Rockets"])
        let bothLosAngeles = Samples.game(Self.nba, Samples.pro("Los Angeles", "Lakers"), Samples.pro("Los Angeles", "Clippers"))
        check(.names, bothLosAngeles, ["Los Angeles Lakers at Los Angeles Clippers"])
        check(.places, bothLosAngeles, ["Los Angeles at Los Angeles"])
        check(.none, bothLosAngeles, ["Los Angeles at Dallas", "Los Angeles Kings at Dallas"])
    }

    func testNicknamesThatBeginWithANetworksWordAreOtherTeams() {
        let celticsAtKnicks = Samples.game(Self.nba, Samples.pro("Boston", "Celtics"), Samples.pro("New York", "Knicks"))
        check(.none, celticsAtKnicks, ["Boston Red Sox at New York", "Boston at New York Red Bulls"])
        check(.places, celticsAtKnicks, ["Boston at New York ESPN", "TNT Boston at New York"])
    }

    func testAPlaceStandsAloneBesideSignsNumbersAndNeutralWords() {
        for game in [cowboysAtTexans, mavericksAtRockets] {
            check(.places, game, [
                "Dallas at Houston", "DALLAS @ HOUSTON", "Dallas vs. Houston ᴸᶦᵛᵉ", "ESPN+ 012 | Dallas at Houston (Spanish)", "Live Dallas at Houston HD",
                "#4 Dallas at 12 Houston", "Dallas at Houston 7pm ET", "Dallas - Houston, Game 3", "Dallas x Houston Sunday", "[Dallas] Rerun [Houston]",
                "Dallas at Houston 1080p",
            ])
            check(.none, game, [
                "Dallas Stars at Houston", "Sam Houston at Dallas", "Dallas at Houston Christian",
                "South Dallas at Houston", "Dallas at Houston A&M",
            ])
        }
        check(.places, college(Self.memphis, Self.houston, Self.collegeBasketball), ["Memphis at Houston", "MEM vs. #5 HOU", "Basketball: Memphis vs. Houston"])
        check(.none, college(Self.memphis, Self.houston, Self.collegeBasketball), ["Memphis Grizzlies at Houston Rockets", "Memphis at Houston Christian"])
        check(.none, college(Self.tennessee, Self.houston, Self.collegeFootball), ["Tennessee Titans at Houston Texans", "Tennessee Tech at Houston"])
    }

    func testWordsOfAnotherSchoolAlsoCountBesideAProfessionalPlace() {
        let panthersAtDolphins = Samples.game(Self.nfl, Samples.pro("Carolina", "Panthers"), Samples.pro("Miami", "Dolphins"))
        check(.none, panthersAtDolphins, ["South Carolina at Miami", "Carolina at Miami (OH)", "Carolina-Monroe at Miami"])
        check(.places, panthersAtDolphins, ["Carolina at Miami", "Carolina at Miami (FL)", "FOX (East) | Carolina at Miami"])
        let starsAtBlues = Samples.game("hockey/nhl", Samples.pro("Dallas", "Stars"), Samples.pro("St. Louis", "Blues"))
        check(.places, starsAtBlues, [
            "NHL 012: DALLAS @ ST. LOUIS | 11.4 8:00 PM | ESPN+", "Dallas - St. Louis", "Dallas-St. Louis", "Dallas at St. Louis",
            "FanDuel Sports Southwest: Dallas at St. Louis",
        ])
        check(.names, college(Self.houston, Samples.school("Central Michigan", "Chippewas"), Self.collegeBasketball), ["NCAAB 012: HOUSTON @ CENTRAL MICHIGAN (M)"])
        let miami = Samples.school("Miami", "Hurricanes"), miamiOhio = Samples.school("Miami (OH)", "RedHawks")
        check(.none, college(miami, Self.lsu, Self.collegeFootball), ["CFB: Miami (OH) at LSU"])
        check(.names, college(miamiOhio, Self.lsu, Self.collegeFootball), ["CFB: Miami (OH) at LSU"])
    }

    func testAPlaceWithItsOwnNicknameIsTheName() {
        let bulldogs = Samples.school("Mississippi State", "Bulldogs", short: "Miss St", abbreviation: "MSST")
        for league in [Self.collegeFootball, Self.collegeBasketball] {
            let game = college(bulldogs, Self.houston, league)
            check(.names, game, [
                "Miss St Bulldogs at Houston Cougars", "Miss St. Bulldogs at Houston Cougars", "Mississippi St Bulldogs vs Houston Cougars",
            ])
            check(.partly, game, ["Miss St Bulldogs at Houston"])
            check(.places, game, ["Miss St at Houston", "Mississippi St. vs. Houston"])
        }
    }

    func testANicknameAfterASchoolWordIsAnotherTeam() {
        check(.none, giantsAtCowboys, ["Oklahoma State Cowboys vs Giants", "Oklahoma St. Cowboys vs Giants"])
        check(.names, giantsAtCowboys, ["Giants at Cowboys", "Ohio State | Cowboys vs Giants"])
        let warriors = Samples.game(Self.nba, Samples.pro("Golden State", "Warriors"), Samples.pro("Houston", "Rockets"))
        check(.names, warriors, ["Golden State Warriors at Houston Rockets", "Golden St. Warriors at Rockets"])
    }

    func testANicknameAfterAnotherPlaceIsAnotherTeam() {
        let ottersAtHerons = Samples.game(Self.nba, Samples.pro("Rivertown", "Otters"), Samples.pro("Lakeside", "Herons"))
        // Nobody knows the word, so it may be a place: listed, never sure.
        check(.unclear, ottersAtHerons, [
            "Hilltop Otters at Stonebridge Herons", "Event 12: Hilltop Otters @ Stonebridge Herons", "Basketball | Hilltop Otters vs Stonebridge Herons",
            "Hilltop Otters at Herons", "Otters at Stonebridge Herons", "New Rivertown | Hilltop Otters at Lakeside Herons",
        ])
        check(.names, ottersAtHerons, [
            "Rivertown Otters at Lakeside Herons", "Otters at Herons", "Hilltop | Otters at Herons", "RT Otters at LS Herons", "River Otters at Lake Herons",
        ])
        // The other direction: the college game takes no professional title.
        let schools = college(Samples.school("Hilltop", "Otters"), Samples.school("Stonebridge", "Herons"), Self.collegeBasketball)
        check(.none, schools, ["Rivertown Otters at Lakeside Herons", "Otters at Herons"])
        check(.names, schools, ["Hilltop Otters at Stonebridge Herons"])

        let channel = Samples.channel("x", "Channel A", "Hilltop Otters at Stonebridge Herons")
        XCTAssertEqual(ranked(ottersAtHerons, [channel]).keys, ["x"])
        XCTAssertEqual(ranked(ottersAtHerons, [channel]).sureKeys, [])
        XCTAssertEqual(ranked(schools, [channel]).sureKeys, ["x"])
    }

    func testTwoLeaguesWithTheSameNicknamesAreToldApartByThePlace() {
        let football = Samples.game(Self.nfl, Samples.pro("New York", "Giants"), Samples.pro("Arizona", "Cardinals"))
        let baseball = Samples.game("baseball/mlb", Samples.pro("San Francisco", "Giants"), Samples.pro("St. Louis", "Cardinals"))
        for title in ["New York Giants at Arizona Cardinals", "NY Giants at ARI Cardinals", "NY Giants vs Ariz. Cardinals"] {
            check(.names, football, [title])
            check(.none, baseball, [title])
        }
        for title in ["San Francisco Giants at St. Louis Cardinals", "Frisco Giants at St Louis Cardinals"] {
            check(.none, football, [title])
            check(.names, baseball, [title])
        }
        // Codes of cities are no known places.
        check(.unclear, football, ["SF Giants at STL Cardinals"])
        check(.names, baseball, ["SF Giants at STL Cardinals"])
    }

    func testShortCitiesAndWordsOfTitlesBeforeANicknameAreNoOtherPlace() {
        let eagles = Samples.pro("Philadelphia", "Eagles"), bengals = Samples.pro("Cincinnati", "Bengals")
        check(.names, Samples.game(Self.nfl, eagles, bengals), [
            "Philly Eagles at Cincy Bengals", "PHI Eagles at CIN Bengals", "Phil Eagles at Cinci Bengals", "Monday Night Eagles at Bengals",
            "Sunday Night Football Eagles at Bengals", "TNF Eagles vs Bengals", "ESPN+ Eagles vs Bengals", "NFL Network Eagles vs Bengals",
            "Eagles against Bengals", "Bengals host Eagles", "Week 12 Eagles at Bengals", "NFL 03: Eagles at Bengals", "Tonight Eagles at Bengals",
        ])
        check(.names, Samples.game(Self.nfl, Samples.pro("Minnesota", "Vikings"), Samples.pro("Jacksonville", "Jaguars")), [
            "Minn Vikings at Jax Jaguars", "Minnesota Vikings at Jacksonville Jaguars",
        ])
        // ESPN's own name of this one team holds the short form.
        let clippers = Samples.game(Self.nba, Samples.pro("LA", "Clippers"), Samples.pro("Dallas", "Mavericks"))
        check(.names, clippers, ["Los Angeles Clippers at Dallas Mavericks", "LA Clippers at Dallas Mavericks", "L.A. Clippers at Mavericks"])
    }

    func testATagMakesPlacesSureOnlyWhereTeamsAreCalledByThem() {
        check(.places, cowboysAtTexans, ["NFL: Dallas at Houston", "NFL Football | Dallas at Houston"])
        check(.places, mavericksAtRockets, ["NBA: Dallas at Houston", "NBA Basketball | Dallas at Houston"])
        check(.names, college(Self.memphis, Self.houston, Self.collegeBasketball), ["NCAAB 012: MEMPHIS @ HOUSTON"])
        check(.names, college(Self.tennessee, Self.houston, Self.collegeFootball), ["College Football: Tennessee at Houston"])
        let soccer = Samples.game(Self.mls, Samples.team("FC Dallas", "Dallas"), Samples.team("Houston Dynamo FC", "Houston"))
        check(.names, soccer, ["MLS: Dallas at Houston", "FC Dallas at Houston Dynamo FC"])
        check(.places, soccer, ["Dallas at Houston"])
    }

    func testAmericanSoccerClubsShareTheirPlaces() {
        let charlotte = Samples.team("Charlotte FC", "Charlotte"), portland = Samples.team("Portland Timbers", "Portland")
        let soccer = Samples.game(Self.mls, charlotte, portland)
        check(.none, soccer, ["Charlotte Hornets at Portland Trail Blazers", "NBA: Charlotte at Portland", "Charlotte Hornets at Portland"])
        check(.places, soccer, ["Charlotte at Portland"])
        check(.names, soccer, ["Charlotte FC at Portland Timbers", "MLS Soccer: Charlotte at Portland"])
        let hornets = Samples.game(Self.nba, Samples.pro("Charlotte", "Hornets"), Samples.pro("Portland", "Trail Blazers"))
        check(.none, hornets, ["MLS: Charlotte at Portland", "Charlotte FC at Portland Timbers"])

        let newYork = Samples.game(Self.mls, Samples.team("New York City FC", "NYCFC"), charlotte)
        check(.none, newYork, ["New York Knicks at Charlotte Hornets", "New York Red Bulls at Charlotte FC", "York at Charlotte"])
        check(.names, newYork, ["NYCFC at Charlotte FC", "New York City at Charlotte FC"])
        check(.places, newYork, ["New York at Charlotte"])

        let kansasCity = Samples.game(Self.mls, Samples.team("Sporting Kansas City", "Sporting KC"), Samples.team("Houston Dynamo FC", "Houston"))
        check(.none, kansasCity, ["Kansas City Chiefs at Houston Texans", "Kansas City Chiefs at Houston", "Kansas State at Houston"])
        check(.places, kansasCity, ["Kansas City at Houston"])
        check(.partly, kansasCity, ["Sporting KC at Houston"])
        let shortPlaces = Samples.game(Self.mls, Samples.team("Red Bull New York", "New York"), Samples.team("Sporting Kansas City", "Kansas City"))
        check(.none, shortPlaces, ["New York Giants at Kansas City Chiefs", "New York at Kansas City Chiefs"])
        check(.places, shortPlaces, ["New York at Kansas City"])
        let miami = Samples.game(Self.mls, Samples.team("Inter Miami CF", "Miami"), Samples.team("Atlanta United FC", "Atlanta United"))
        check(.none, miami, ["Miami Heat at Atlanta Hawks"])
        check(.places, miami, ["Miami at Atlanta"])
        check(.names, miami, ["Inter Miami at Atlanta United"])
    }

    func testOtherSoccerLeaguesHaveNoPlaceRule() {
        let game = Samples.game("soccer/eng.1", Samples.team("Liverpool", "Liverpool"), Samples.team("Chelsea", "Chelsea"))
        check(.names, game, ["Liverpool Reds v Chelsea Blues"])
    }

    // MARK: Only places

    func testOnlyPlacesAreSureOnANetworkOfTheGame() {
        for game in [cowboysAtTexans, mavericksAtRockets] {
            let list = ranked(game, [
                Samples.channel("elsewhere", "Channel A", "Dallas at Houston"),
                Samples.channel("listing elsewhere", "ESPN+ 012 | Dallas at Houston"),
                Samples.channel("own network", "ESPN HD", "Dallas at Houston"),
                Samples.channel("british", "UK: ESPN", "Dallas at Houston"),
                Samples.channel("network", "ESPN", "SportsCenter"),
                Samples.channel("own listing", "ESPN 012 | Dallas at Houston"),
            ])
            XCTAssertEqual(list.keys, ["own network", "own listing", "elsewhere", "british", "listing elsewhere", "network"])
            XCTAssertEqual(list.sureKeys, ["own network", "own listing"])
            XCTAssertEqual(list.namedKeys, ["own network", "own listing"])
            XCTAssertEqual(list.map(\.score), [130, 70, 90, 90, 70, 40])
            XCTAssertEqual(list.map(\.namesOnlyPlaces), [true, true, true, true, true, false])
            XCTAssertEqual(list[1].reasons, [.channelName])
        }
    }

    func testOnlyPlacesAreNotSureOnAServiceWithManyGames() {
        for service in ["ESPN+", "Peacock", "Apple TV"] {
            let game = Samples.game("hockey/nhl", Samples.pro("Rivertown", "Otters"), Samples.pro("Lakeside", "Herons"), on: [service])
            let list = ranked(game, [
                Samples.channel("listing", "\(service) 041: Rivertown vs. Lakeside"),
                Samples.channel("guide", "\(service) 41", "Rivertown vs. Lakeside"),
                Samples.channel("names", "\(service) 42", "Rivertown Otters vs. Lakeside Herons"),
            ])
            XCTAssertEqual(Set(list.keys), ["listing", "guide", "names"], service)
            XCTAssertEqual(list.sureKeys, ["names"], service)
            XCTAssertEqual(list.namedKeys, ["names"], service)
        }
        // One game at a time.
        let game = Samples.game(Self.nfl, Samples.pro("Dallas", "Cowboys"), Samples.pro("Houston", "Texans"), on: ["Prime Video"])
        XCTAssertEqual(ranked(game, [Samples.channel("x", "Prime Video", "Dallas at Houston")]).sureKeys, ["x"])
    }

    func testAListingThatHoldsTheGamesNetworkIsSure() {
        let game = college(Self.lsu, Self.tennessee, Self.collegeFootball, on: ["ABC"])
        let list = ranked(game, [
            Samples.channel("abc", "ESPN UNLTD 307: ABC: LSU vs. #9 Tennessee (11.21 03:30 PM ET)"),
            Samples.channel("secn", "ESPN UNLTD 308: SECN: LSU vs. #9 Tennessee (11.21 03:30 PM ET)"),
        ])
        XCTAssertEqual(list.keys, ["abc", "secn"])
        XCTAssertEqual(list.namedKeys, ["abc"])
        XCTAssertEqual(list[0].reasons, [.channelName])
    }

    func testBetterThanPlacesInNameOrGuideIsSureAnywhere() {
        let list = ranked(cowboysAtTexans, [
            Samples.channel("partly", "Channel A", "Dallas Cowboys at Houston"),
            Samples.channel("name", "NFL 03: Cowboys at Texans", "Dallas at Houston"),
            Samples.channel("places", "NFL 04: Dallas at Houston", "Dallas at Houston"),
        ])
        XCTAssertEqual(list.keys, ["name", "partly", "places"])
        XCTAssertEqual(list.sureKeys, ["name", "partly"])
        XCTAssertEqual(list.map(\.score), [170, 90, 160])
    }

    func testAGuessMayPlayButIsNotRecorded() {
        let match = ranked(cowboysAtTexans, [Samples.channel("x", "ESPN", "Live: NFL Football")])[0]
        XCTAssertTrue(match.isSure)
        XCTAssertFalse(match.isNamed)
    }

    // MARK: The order

    private var copies: [SportsChannelCandidate<String>] {
        ["delta", "gamma", "beta", "alpha"].map { Samples.channel($0, "ESPN", "Dallas Cowboys at Houston Texans", provider: $0) }
    }

    func testProvidersComeInTheViewersOrder() {
        XCTAssertEqual(ranked(cowboysAtTexans, copies, order: ["alpha", "beta", "gamma"]).keys, ["alpha", "beta", "gamma", "delta"])
        XCTAssertEqual(ranked(cowboysAtTexans, copies, order: ["gamma", "beta", "alpha"]).keys, ["gamma", "beta", "alpha", "delta"])
        // None is in the order: as they come.
        XCTAssertEqual(ranked(cowboysAtTexans, copies, order: []).keys, ["delta", "gamma", "beta", "alpha"])
    }

    func testOnlyTheFirstProviderEarnsAGuess() {
        let candidates = ["alpha", "beta"].map { Samples.channel($0, "ESPN", "Live: NFL Football", provider: $0) }
        XCTAssertEqual(ranked(cowboysAtTexans, candidates, order: ["alpha", "beta"]).sureKeys, ["alpha"])
        XCTAssertEqual(ranked(cowboysAtTexans, candidates, order: ["beta", "alpha"]).sureKeys, ["beta"])
        XCTAssertEqual(ranked(cowboysAtTexans, candidates, order: []).sureKeys, [])
    }

    func testKindsOfChannelsComeBeforeScores() {
        var game = college(Self.lsu, Self.tennessee, Self.collegeFootball)
        game.broadcasts = ["ESPN"]
        let guide = "College Football : LSU at Tennessee"
        let list = ranked(game, [
            Samples.channel("several", "ESPN UNLTD 310: NCAA Football: LSU vs. #9 TENN • ARK vs. #5 TEX"),
            Samples.channel("single", "ESPN UNLTD 297: ESPN: LSU vs. #9 Tennessee (11.21 03:30 PM ET)"),
            Samples.channel("third", "ESPN HD", guide, provider: "gamma"),
            Samples.channel("other", "TSN 1", guide, provider: "beta"),
            Samples.channel("second", "ESPN", guide, provider: "beta"),
            Samples.channel("event", "NCAAF 070: LSU AT 9 TENNESSEE | 11.21 3:30PM | ESPN"),
            Samples.channel("first", "ESPN", "Live: College Football"),
        ], order: ["alpha", "beta", "gamma"])
        XCTAssertEqual(list.keys, ["first", "event", "second", "other", "third", "single", "several"])
        XCTAssertEqual(list.sureKeys, list.keys)
    }

    func testAtMostThreeNetworkCopiesOfTheSecondProviderStayAhead() {
        var game = cowboysAtTexans
        game.broadcasts = ["ABC"]
        let title = "Dallas Cowboys at Houston Texans"
        let stations = ["Atlanta", "Baltimore", "Boston", "Buffalo", "Dallas"].map { Samples.channel($0, "ABC \($0)", title, provider: "beta") }
        let candidates = [Samples.channel("other", "TSN 1", title, provider: "beta")] + stations
        XCTAssertEqual(ranked(game, candidates, homeCity: "Dallas").keys, ["Dallas", "Atlanta", "Baltimore", "Boston", "Buffalo", "other"])
        for city in [nil, " "] {
            let list = ranked(game, candidates, homeCity: city)
            XCTAssertEqual(list.keys, ["Atlanta", "Baltimore", "Boston", "Buffalo", "Dallas", "other"])
            XCTAssertEqual(Set(list.map(\.score)), [100, 140])
            XCTAssertEqual(SportsSearchTerms(game: game, homeCity: city).channelNameTerms, [["Cowboys"], ["Dallas"], ["Texans"], ["Houston"], ["abc"]])
        }
        // The first provider's station is ahead of the surplus, whatever the scores.
        let first = Samples.channel("first", "TSN 2", title)
        XCTAssertEqual(ranked(game, [first] + stations).keys, ["Atlanta", "Baltimore", "Boston", "first", "Buffalo", "Dallas"])
    }

    // MARK: Searching and pressing

    func testSearchFindsTheGamesOwnChannelsAndProgrammes() {
        let terms = SportsSearchTerms(game: college(Self.tennessee, Self.houston, Self.collegeFootball, on: ["SEC Network", "CHSN"]), homeCity: nil)
        for name in ["NCAAF 001: HOUSTON AT TENNESSEE", "TENN vs HOU", "SEC Network", "Chandler Sports Network"] {
            XCTAssertTrue(terms.findsChannel(named: name), name)
        }
        XCTAssertFalse(terms.findsChannel(named: "FOX Sports 1"))
        XCTAssertTrue(terms.channelNameTerms.contains(["Tennessee", "HOU"]))
        XCTAssertTrue(terms.findsProgramme(title: "College Football", subtitle: "Houston at Tennessee"))
        XCTAssertFalse(terms.findsProgramme(title: "College Football", subtitle: nil))
        XCTAssertFalse(terms.findsProgramme(title: nil, subtitle: nil))
    }

    func testTheGuideIsReadForNowOrSoonAfterTheStart() {
        let start = Date(timeIntervalSince1970: 1_000), now = Date(timeIntervalSince1970: 5_000)
        XCTAssertEqual(Samples.game(Self.nfl, nil, nil, start: start, state: .live).guideMoment(now: now), now)
        XCTAssertEqual(Samples.game(Self.nfl, nil, nil, start: start).guideMoment(now: now), Date(timeIntervalSince1970: 1_600))
    }

    func testWhatAPressLeadsTo() {
        func match(_ key: String, isSure: Bool = true) -> SportsChannelMatch<String> {
            SportsChannelMatch(
                key: key, providerID: "alpha", channelName: key, reasons: [isSure ? .guide : .network], score: 100
            )
        }
        let now = Date(timeIntervalSince1970: 100_000)
        let all = [match("a"), match("b"), match("x", isSure: false)]
        func press(
            _ state: SportsGameState = .live, in seconds: TimeInterval = 0, _ matches: [SportsChannelMatch<String>]? = nil,
            isHeld: Bool = false, chosen: String? = nil, failed: Set<String> = [], asks: Bool = false
        ) -> SportsPressResult<String> {
            Samples.game(Self.nfl, nil, nil, start: now + seconds, state: state).press(
                matches: matches ?? all, isHeld: isHeld, now: now, chosen: chosen, failed: failed, choosesChannelOnClick: asks
            )
        }
        XCTAssertEqual(press(), .play("a"))
        XCTAssertEqual(press(.finished), .ended)
        XCTAssertEqual(press(.finished, isHeld: true, chosen: "a"), .ended)
        XCTAssertEqual(press(isHeld: true, chosen: "a"), .choose)
        // Not on yet, or not at all.
        XCTAssertEqual(press(.scheduled, in: 900), .play("a"))
        XCTAssertEqual(press(.scheduled, in: 901, chosen: "a"), .choose)
        XCTAssertEqual(press(.postponed), .choose)
        XCTAssertEqual(press(.cancelled), .choose)
        // The chosen one, unless it is gone or failed.
        XCTAssertEqual(press(chosen: "b"), .play("b"))
        XCTAssertEqual(press(chosen: "x", asks: true), .play("x"))
        XCTAssertEqual(press(chosen: "gone"), .play("a"))
        XCTAssertEqual(press(chosen: "b", failed: ["b"]), .play("a"))
        XCTAssertEqual(press(chosen: "gone", asks: true), .choose)
        // Without one.
        XCTAssertEqual(press(asks: true), .choose)
        XCTAssertEqual(press(failed: ["a"]), .play("b"))
        XCTAssertEqual(press(failed: ["a"], asks: true), .play("b"), "one sure channel is left")
        XCTAssertEqual(press(failed: ["a", "b"]), .choose)
        XCTAssertEqual(press(.live, [match("x", isSure: false)]), .choose)
        XCTAssertEqual(press(.live, []), .choose)
    }

    func testAProviderCanBeClosedByItself() {
        let matches = [("a1", "alpha"), ("b1", "beta"), ("a2", "alpha")].map { key, provider in
            SportsChannelMatch(key: key, providerID: provider, channelName: key, reasons: [.guide], score: 100)
        }
        var retry = SportsAutoRetry<String>()
        retry.close(providerID: "beta")
        XCTAssertEqual(retry.closedProviderIDs, ["beta"])
        XCTAssertEqual(retry.next(in: matches, after: matches[0], because: .other)?.key, "a2")
    }

    func testAProviderInUseIsClosedForTheRestOfThePress() {
        let matches = [("a1", "alpha"), ("a2", "alpha"), ("b1", "beta"), ("a3", "alpha"), ("c1", "gamma")].map { key, provider in
            SportsChannelMatch(key: key, providerID: provider, channelName: key, reasons: [.guide], score: 100)
        }
        var retry = SportsAutoRetry<String>()
        XCTAssertEqual(retry.next(in: matches, after: matches[0], because: .inUse)?.key, "b1")
        XCTAssertTrue(retry.isClosed(providerID: "alpha"))
        XCTAssertFalse(retry.isClosed(providerID: "beta"))
        // Still closed after a failure of another kind.
        XCTAssertEqual(retry.next(in: matches, after: matches[2], because: .other)?.key, "c1")
        XCTAssertFalse(retry.isClosed(providerID: "beta"))
        // No channel is left to open, but the provider is closed all the same.
        XCTAssertNil(retry.next(in: matches, after: matches[4], because: .inUse))
        XCTAssertTrue(retry.isClosed(providerID: "gamma"))

        var other = SportsAutoRetry(failedEarlier: ["a2"])
        XCTAssertEqual(other.next(in: matches, after: matches[0], because: .other)?.key, "b1")
        XCTAssertFalse(other.isClosed(providerID: "alpha"))
    }
}
