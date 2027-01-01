import XCTest
@testable import SportsCore

/// Whether the word before a nickname that several teams share is the team's own place, another one or a title word; and on
/// which networks two bare places are sure.
final class SportsNicknamePlaceTests: XCTestCase {
    private typealias Samples = SportsChannelSamples

    static let nfl = "football/nfl", nba = "basketball/nba", mlb = "baseball/mlb", nhl = "hockey/nhl"
    private static let collegeFootball = "football/college-football", collegeBasketball = "basketball/mens-college-basketball"

    struct Team {
        let league: String, place: String, nickname: String, abbreviation: String
        /// Other usual codes and short names of the place.
        let others: [String]

        func competitor(withAbbreviation: Bool = true) -> SportsCompetitor {
            Samples.team("\(place) \(nickname)", nickname, location: place, abbreviation: withAbbreviation ? abbreviation : nil)
        }
    }

    /// Place | nickname | ESPN's abbreviation | others. The Athletics, who have no place in their name, are not here.
    /// The rules see only letters, so a place need not be real: several are invented.
    static let teams: [Team] = [
        (nfl, """
            Arizona|Cardinals|ARI|AZ,ARZ,Ariz.
            Atlow|Falcons|ATL|Atl.
            Baltimore|Ravens|BAL|BLT,Balt.,Bmore
            Buffalo|Bills|BUF|Buff.
            Carolina|Panthers|CAR|Car.
            Chilton|Bears|CHI|Chi.
            Cincinnati|Bengals|CIN|Cincy,Cin.
            Clevedon|Browns|CLE|CLV,Cleve.
            Dallas|Cowboys|DAL|Dal.
            Denholm|Broncos|DEN|Den.
            Detling|Lions|DET|Det.
            Green Bay|Packers|GB|GBP
            Houston|Texans|HOU|HST,Hou.
            Indianapolis|Colts|IND|Indy,Ind.
            Jacksonville|Jaguars|JAX|JAC,Jax.
            Kansas City|Chiefs|KC|KCC
            Las Vegas|Raiders|LV|LVR
            Los Angeles|Chargers|LAC|LA
            Los Angeles|Rams|LAR|LA
            Miadale|Dolphins|MIA|Mia.
            Minnesota|Vikings|MIN|Minn.,MPLS
            New England|Patriots|NE|NEP
            New Orleans|Saints|NO|NOS,NOLA
            New York|Giants|NYG|NY,NYC
            New York|Jets|NYJ|NY,NYC
            Philadelphia|Eagles|PHI|Philly,Phila.
            Pittsburgh|Steelers|PIT|Pitt,Pitt.
            San Francisco|49ers|SF|SFO,Frisco
            Seaford|Seahawks|SEA|Sea.
            Tampa Bay|Buccaneers|TB|TBB,Tampa
            Tennessee|Titans|TEN|Tenn.
            Washington|Commanders|WSH|WAS,DC,Wash.
            """),
        (nba, """
            Atlow|Hawks|ATL|Atl.
            Bosworth|Celtics|BOS|Bos.
            Brooklyn|Nets|BKN|BRK
            Charlotte|Hornets|CHA|Char.
            Chilton|Bulls|CHI|Chi.
            Clevedon|Cavaliers|CLE|Cleve.
            Dallas|Mavericks|DAL|Dal.
            Denholm|Nuggets|DEN|Den.
            Detling|Pistons|DET|Det.
            Golden State|Warriors|GS|GSW,Golden St.
            Houston|Rockets|HOU|Hou.
            Indiana|Pacers|IND|Indy,Ind.
            LA|Clippers|LAC|Los Angeles
            Los Angeles|Lakers|LAL|LA
            Memphis|Grizzlies|MEM|Mem.
            Miadale|Heat|MIA|Mia.
            Milwaukee|Bucks|MIL|Milw.
            Minnesota|Timberwolves|MIN|Minn.
            New Orleans|Pelicans|NO|NOP,NOLA
            New York|Knicks|NY|NYK,NYC
            Oklahoma City|Thunder|OKC|Oklahoma
            Orlando|Magic|ORL|Orl.
            Philadelphia|76ers|PHI|Philly
            Phoenix|Suns|PHX|PHO
            Portland|Trail Blazers|POR|Port.
            Sacramento|Kings|SAC|Sacto
            San Antonio|Spurs|SA|SAS
            Torquay|Raptors|TOR|Tor.
            Utah|Jazz|UTAH|UTA
            Washington|Wizards|WSH|WAS,DC
            """),
        (mlb, """
            Arizona|Diamondbacks|ARI|AZ,Ariz.
            Atlow|Braves|ATL|Atl.
            Baltimore|Orioles|BAL|Balt.
            Bosworth|Red Sox|BOS|Bos.
            Chilton|Cubs|CHC|CHI
            Chilton|White Sox|CHW|CWS,CHI
            Cincinnati|Reds|CIN|Cincy
            Clevedon|Guardians|CLE|CLG
            Colorado|Rockies|COL|Colo.
            Detling|Tigers|DET|Det.
            Houston|Astros|HOU|Hou.
            Kansas City|Royals|KC|KCR
            Los Angeles|Angels|LAA|LA,Anaheim
            Los Angeles|Dodgers|LAD|LA
            Miadale|Marlins|MIA|Mia.
            Milwaukee|Brewers|MIL|Milw.
            Minnesota|Twins|MIN|Minn.
            New York|Mets|NYM|NY
            New York|Yankees|NYY|NY
            Philadelphia|Phillies|PHI|Phila.
            Pittsburgh|Pirates|PIT|Pitt.
            San Diego|Padres|SD|SDP
            San Francisco|Giants|SF|SFG,Frisco
            Seaford|Mariners|SEA|Sea.
            St. Louis|Cardinals|STL|St Louis,Saint Louis
            Tampa Bay|Rays|TB|TBR,Tampa
            Texas|Rangers|TEX|TX,Tex.
            Torquay|Blue Jays|TOR|Tor.
            Washington|Nationals|WSH|WAS,DC,WSN
            """),
        (nhl, """
            Anaheim|Ducks|ANA|Ana.
            Bosworth|Bruins|BOS|Bos.
            Buffalo|Sabres|BUF|Buff.
            Calgary|Flames|CGY|CAL
            Carolina|Hurricanes|CAR|Car.
            Chilton|Blackhawks|CHI|Chi.
            Colorado|Avalanche|COL|Colo.
            Columbus|Blue Jackets|CBJ|CLB
            Dallas|Stars|DAL|Dal.
            Detling|Red Wings|DET|Det.
            Edmonton|Oilers|EDM|Edm.
            Florida|Panthers|FLA|Fla.,FL
            Los Angeles|Kings|LA|LAK
            Minnesota|Wild|MIN|Minn.
            Montreal|Canadiens|MTL|MON
            Nashville|Predators|NSH|NAS
            New Jersey|Devils|NJ|NJD
            New York|Islanders|NYI|NY
            New York|Rangers|NYR|NY
            Ottawa|Senators|OTT|Ott.
            Philadelphia|Flyers|PHI|Philly
            Pittsburgh|Penguins|PIT|Pitt.
            San Jose|Sharks|SJ|SJS
            Seaford|Kraken|SEA|Sea.
            St. Louis|Blues|STL|St Louis,Saint Louis
            Tampa Bay|Lightning|TB|TBL,Tampa
            Torquay|Maple Leafs|TOR|Tor.
            Utah|Mammoth|UTAH|UTA
            Vancouver|Canucks|VAN|Van.
            Vegas|Golden Knights|VGK|LV,Las Vegas
            Washington|Capitals|WSH|WAS,DC
            Winnipeg|Jets|WPG|WIN,Win.
            """),
    ].flatMap { league, rows in
        rows.split(separator: "\n").map { row in
            let parts = row.split(separator: "|").map(String.init)
            return Team(
                league: league, place: parts[0], nickname: parts[1], abbreviation: parts[2],
                others: parts[3].split(separator: ",").map(String.init)
            )
        }
    }

    static func team(_ league: String, _ nickname: String) -> SportsCompetitor {
        teams.first { $0.league == league && $0.nickname == nickname }!.competitor()
    }

    /// A professional game by its nicknames.
    static func game(_ league: String, _ away: String, _ home: String, on broadcasts: [String] = []) -> SportsGame {
        Samples.game(league, team(league, away), team(league, home), on: broadcasts)
    }

    private func check(
        _ expected: SportsMentionStrength, _ game: SportsGame, _ texts: [String], file: StaticString = #filePath, line: UInt = #line
    ) {
        let finder = SportsGameFinder(game)
        for text in texts { XCTAssertEqual(finder.strength(in: SportsTitle(text)), expected, text, file: file, line: line) }
    }

    private func ranked(_ game: SportsGame, _ candidates: SportsChannelCandidate<String>...) -> [SportsChannelMatch<String>] {
        game.rankedChannels(among: candidates, providerOrder: ["alpha"], homeCity: nil)
    }

    // MARK: Every team

    func testEveryTeamIsFoundByItsOwnPlaceAndByNoOther() {
        XCTAssertEqual(Self.teams.count, 123)
        let otters = Samples.pro("Rivertown", "Otters")
        for team in Self.teams {
            var own = [team.place, team.abbreviation] + team.others
            // "Jersey Devils", "State Warriors".
            own += team.place.split(separator: " ").dropFirst().map(String.init)
            own += own.filter { $0.count == 2 && $0 == $0.uppercased() }.flatMap { code in
                ["\(code.first!).\(code.last!).", "\(code.first!). \(code.last!)."]
            }
            for withAbbreviation in [true, false] {
                let game = Samples.game(team.league, team.competitor(withAbbreviation: withAbbreviation), otters)
                check(.names, game, own.map { "\($0) \(team.nickname) at Otters" })
                check(.names, game, ["\(team.nickname) at Otters", "Hilltop | \(team.nickname) at Otters", "\(team.place) (\(team.nickname)) at Otters"])
                check(.unclear, game, [
                    "Hilltop", "Hilltop.", "(Hilltop)", "QX", "Q.X.", "(QX)", "(Qxz.)", "QXZ",
                ].map { "\($0) \(team.nickname) at Otters" })
                check(.none, game, ["Hilltop A&M", "Hilltop State", "Hilltop St."].map { "\($0) \(team.nickname) at Otters" })
                check(.names, game, ["NFC Wild Card Rd.", "7 p.m.", "(USA)"].flatMap { start in
                    ["\(start) \(team.place) \(team.nickname) at Otters"]
                        + (withAbbreviation ? ["\(start) \(team.abbreviation) \(team.nickname) at Otters"] : [])
                })
            }
        }
    }

    // MARK: Other teams

    func testTitlesOfOtherTeamsWithTheSameNicknamesAreNeverSure() {
        let titles: [(SportsGame, String)] = [
            (Self.game(Self.mlb, "Giants", "Cardinals"), "N.Y. Giants at Ariz. Cardinals"),
            (Self.game(Self.nhl, "Jets", "Panthers"), "N.Y. Jets vs Car. Panthers"),
            (Self.game(Self.nfl, "Jets", "Panthers"), "Win. Jets at Fla. Panthers"),
            (Self.game(Self.nhl, "Hurricanes", "Panthers"), "Miami (FL) Hurricanes vs FIU Panthers"),
            (Self.game(Self.nba, "Bulls", "Rockets"), "UB Bulls at UT Rockets"),
        ]
        for (game, title) in titles {
            XCTAssertEqual(ranked(
                game, Samples.channel("guide", "Channel A", title), Samples.channel("name", title),
                Samples.channel("subtitle", "Channel B", "Live", title)
            ).sureKeys, [], title)
        }
        // New York is a known city.
        check(.none, titles[0].0, [titles[0].1])
        check(.none, titles[1].0, [titles[1].1])
        for (game, title) in titles[2...] { check(.unclear, game, [title]) }
    }

    func testSchoolsAndForeignTeamsAreNoProfessionalTeams() {
        check(.none, Self.game(Self.nfl, "Lions", "Panthers"), [
            "East Texas A&M Lions at Prairie View A&M Panthers", "East Texas A & M Lions at Prairie View A and M Panthers",
            "East Texas A.&M. Lions at Prairie View A.M. Panthers", "East Texas AM Lions at Prairie View AM Panthers",
        ])
        let eagles = Self.game(Self.nfl, "Eagles", "Cardinals")
        check(.none, eagles, [
            "Boston College Eagles at Ball State Cardinals", "Eastern Michigan Eagles at Ball State Cardinals", "B.C. Eagles at Ball St. Cardinals",
            "Boston College Eagles at Louisville Cardinals",
        ])
        check(.unclear, eagles, [
            "EMU Eagles at BSU Cardinals", "Eastern Eagles at Cardinals",
            "Arkansas Central Eagles at Cardinals", "Super Eagles at Cardinals",
        ])
        check(.none, Self.game(Self.nfl, "Eagles", "Panthers"), ["Georgia Southern Eagles at Georgia State Panthers"])
        check(.unclear, Self.game(Self.nfl, "Eagles", "Panthers"), ["GSU Eagles at GSU Panthers", "BC Eagles at Pitt Panthers"])
        check(.unclear, Self.game(Self.nfl, "Panthers", "Rams"), ["FIU Panthers at CSU Rams", "UNI Panthers at VCU Rams", "Int'l Panthers at Rams"])
        check(.unclear, Self.game(Self.nba, "Rockets", "Bulls"), [
            "UT Rockets at UB Bulls", "Toledo Rockets at Buffalo Bulls", "Toledo (Rockets) at Buffalo (Bulls)", "U.T. Rockets at U.B. Bulls",
        ])
        check(.unclear, Self.game(Self.mlb, "Tigers", "Twins"), ["KIA Tigers vs. LG Twins"])
        check(.none, Self.game(Self.nfl, "Jaguars", "Panthers"), ["Southern Jaguars at Prairie View A&M Panthers"])
        check(.unclear, Self.game(Self.nfl, "Jaguars", "Panthers"), ["USA Jaguars at Panthers"])
        check(.unclear, Self.game(Self.nba, "Hawks", "Kings"), ["Saint Joseph's Hawks at Kings", "Hawks vs Chennai Super Kings"])
        check(.none, Self.game(Self.nba, "Warriors", "Rockets"), ["Wayne State Warriors at Rockets", "Winona St. Warriors at Rockets"])
        check(.unclear, Self.game(Self.nba, "Warriors", "Rockets"), ["Hawai'i Warriors at Rockets"])
        check(.unclear, Self.game(Self.nfl, "Giants", "Eagles"), ["Lucknow Super Giants at Eagles", "GWS Giants v West Coast Eagles"])
        check(.none, Self.game(Self.mlb, "Cardinals", "Mariners"), ["Ball St. Cardinals at Mariners", "Cardinals at Ball St. Mariners"])
        check(.unclear, Self.game(Self.mlb, "Red Sox", "Mets"), ["Worcester Red Sox at Syracuse Mets"])
        check(.none, Self.game(Self.mlb, "Rangers", "Cardinals"), ["N.Y. Rangers at Cardinals"])
        check(.unclear, Self.game(Self.mlb, "Rangers", "Cardinals"), ["Rangers at ARZ Cardinals", "Rangers at AZ Cardinals"])
        check(.unclear, Self.game(Self.nfl, "Giants", "Jets"), ["SFG Giants at Jets", "Giants at WIN Jets"])
        check(.unclear, Self.game(Self.nba, "Lakers", "Kings"), ["Lakers at LAK Kings"])
        check(.none, Self.game(Self.nba, "Lakers", "Kings"), ["Los Angeles Kings at Lakers"])
    }

    // MARK: Right titles

    func testTitleWordsBeforeANicknameAreNoPlace() {
        check(.names, Self.game(Self.nfl, "Eagles", "Cardinals"), [
            "NFL Wild Card Eagles at Cardinals", "NFC Wildcard Eagles at Cardinals", "NFC Divisional Eagles at Cardinals",
            "Wild Card: Eagles at Cardinals", "NFL Wild Card (Eagles at Cardinals)", "Eagles-Cardinals", "Eagles hosting Cardinals", "Eagles visiting Cardinals", "Eagles y Cardinals", "WGN Eagles at Cardinals", "Battle of Eagles and Cardinals",
            "Thanksgiving Eagles at Cardinals", "Oct 25th Eagles at Cardinals", "1PM ET Eagles at Cardinals", "60fps Eagles at Cardinals",
            "8:20 p.m. EST Eagles at Cardinals", "1080i Eagles at Cardinals", "HEVC Eagles at Cardinals", "Netflix Eagles at Cardinals",
            "DAZN 1: Eagles at Cardinals", "DAZN Eagles at Cardinals", "TSN4 Eagles at Cardinals", "USA Network Eagles at Cardinals",
            "Super Bowl LXI Eagles vs Cardinals", "Super Bowl Eagles vs Cardinals", "Tonight's Eagles at Cardinals", "Sunday's Eagles at Cardinals",
            "Philadelphia (Eagles) at Arizona (Cardinals)", "(FL) | Eagles at Cardinals", "NFC East Eagles at Cardinals", "Phila Eagles at Cardinals",
            "NFL Wild Card Philadelphia Eagles at Arizona Cardinals",
        ])
        check(.names, Self.game(Self.nfl, "Jaguars", "Packers"), [
            "9:30 AM Jaguars at Packers", "9:30AM Jaguars at Packers", "9:30 A.M. Jaguars at Packers", "9:30A.M. Jaguars at Packers",
            "NFC North Packers vs Jaguars", "Bay Packers vs Jaguars",
        ])
        check(.names, Self.game(Self.nfl, "Vikings", "Jaguars"), ["MPLS Vikings vs Jaguars"])
        check(.names, Self.game(Self.mlb, "Yankees", "Red Sox"), [
            "MLB Postseason Yankees at Red Sox", "ALCS Yankees at Red Sox", "2026 ALDS Yankees at Red Sox", "Spring Training Yankees at Red Sox",
            "DAZN Yankees at Red Sox", "MLB.TV Yankees at Red Sox", "World Series Game Seven Yankees at Red Sox",
        ])
        check(.names, Self.game(Self.nba, "Lakers", "Celtics"), [
            "NBA Christmas Lakers at Celtics", "Spectrum SportsNet Lakers at Celtics", "L.A. Lakers at Celtics",
        ])
        check(.names, Self.game(Self.nba, "Bulls", "Rockets"), ["NBA Play-In Tournament Bulls vs Rockets", "NBA Play-In Bulls vs Rockets"])
        check(.names, Self.game(Self.nba, "Warriors", "Rockets"), [
            "Golden State Warriors at Rockets", "Golden St. Warriors at Rockets", "GSW Warriors at Rockets",
        ])
        check(.names, Self.game(Self.nhl, "Bruins", "Rangers"), [
            "NESN Bruins vs Rangers", "Sportsnet Bruins vs Rangers", "Bruins vs N.Y. Rangers", "Bruins v. N.Y. Rangers", "Bruins v. N. Y. Rangers",
        ])
        check(.names, Self.game(Self.nhl, "Canadiens", "Stars"), ["Hockey Night in Canada Canadiens vs Stars"])
        check(.names, Self.game(Self.nhl, "Golden Knights", "Stars"), [
            "LV Golden Knights at Dallas Stars", "L.V. Golden Knights at Stars", "Las Vegas Golden Knights at Stars",
        ])
        check(.names, Samples.game(Self.nba, Samples.pro("Rivertown", "Otters"), Samples.pro("Lakeside", "Herons")), ["Hilltop | Otters at Herons"])
        check(.names, Self.game(Self.nfl, "Giants", "Panthers"), ["N.Y. | Giants at (FL) | Panthers"])
    }

    /// Right titles that are only listed, as the word can be another team: "Eastern Eagles", "Area Warriors".
    func testATitleWordThatCanBeATeamIsNotSure() {
        check(.unclear, Self.game(Self.nfl, "Eagles", "Cardinals"), ["1PM Eastern Eagles at Cardinals", "8:20 p.m. Eastern Eagles at Cardinals"])
        check(.unclear, Self.game(Self.nba, "Warriors", "Rockets"), ["NBC Sports Bay Area Warriors at Rockets"])
    }

    // MARK: Places

    func testADotBeforeAPlaceIsLookedThrough() {
        let pitt = Samples.school("Pitt", "Panthers")
        let others = [
            ("Virginia", "W. Virginia"), ("Florida", "S. Florida"), ("Florida", "So. Florida"), ("Carolina", "N. Carolina"),
            ("Carolina", "No. Carolina"), ("Michigan", "C. Michigan"), ("Miami", "Miami (Ohio)"),
        ]
        for (place, other) in others {
            check(.none, Samples.game(Self.collegeFootball, Samples.school(place, "Otters"), pitt), ["\(other) at Pitt", "NCAAF: \(other) at Pitt"])
            check(.none, Samples.game(Self.nfl, Samples.pro(place, "Otters"), Samples.pro("Pitt", "Herons")), ["\(other) at Pitt"])
        }
        let game = Samples.game(Self.collegeFootball, Samples.school("LSU", "Tigers"), Samples.school("Houston", "Cougars"))
        check(.places, game, ["LSU vs. Houston", "11.21 LSU vs. Houston", "7 P.M. LSU at Houston", "7:30P.M. LSU at Houston"])
        check(.places, game, ["Tonight. LSU at Houston"])
        check(.names, game, ["NCAAF. LSU at Houston"])
        check(.names, Samples.game(Self.collegeFootball, Samples.school("Miami", "Hurricanes"), Samples.school("Ohio State", "Buckeyes")), ["CFB: Miami-Ohio State"])
    }

    // MARK: Networks

    func testTwoPlacesOfAProfessionalGameAreNotSureOnAStreamWhateverTheOrderOfTheNetworks() {
        for (linear, stream, listing) in [("SECN", "SECN+", "SECN+ 041"), ("SECN", "SECN+", "SEC Network+ 12"), ("ESPN", "ESPN App", "ESPN App 3")] {
            for broadcasts in [[linear, stream], [stream, linear], [stream]] {
                let game = Self.game(Self.nhl, "Stars", "Panthers", on: broadcasts)
                let match = ranked(game, Samples.channel("x", listing, "Dallas at Florida")).first
                XCTAssertEqual(match?.network, stream, "\(listing) \(broadcasts)")
                XCTAssertEqual(match?.isSure, false, "\(listing) \(broadcasts)")
            }
        }
        for (network, channel) in [("SECN", "SEC Network"), ("ESPN", "ESPN")] {
            let game = Self.game(Self.nhl, "Stars", "Panthers", on: ["\(network)+", network])
            XCTAssertEqual(ranked(game, Samples.channel("x", channel, "Dallas at Florida")).namedKeys, ["x"], channel)
        }
    }

    func testTwoSchoolsAreSureOnAStreamOfTheGame() {
        let drake = Samples.school("Drake", "Bulldogs"), belmont = Samples.school("Belmont", "Bruins")
        for service in ["ESPN+", "B1G+"] {
            let list = ranked(
                Samples.game(Self.collegeBasketball, drake, belmont, on: [service]),
                Samples.channel("name", "\(service) 041: Drake vs. Belmont"), Samples.channel("guide", "\(service) 41", "Drake vs. Belmont"),
                Samples.channel("elsewhere", "Channel A", "Drake vs. Belmont")
            )
            XCTAssertEqual(Set(list.namedKeys), ["name", "guide"], service)
            XCTAssertEqual(Set(list.sureKeys), ["name", "guide"], service)
        }
    }
}
