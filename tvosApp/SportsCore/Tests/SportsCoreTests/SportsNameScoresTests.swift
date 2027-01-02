import XCTest
@testable import SportsCore

/// No score out of a channel's name: what goes, what stays, and that what is left reads well.
final class SportsNameScoresTests: XCTestCase {
    private typealias Samples = SportsChannelSamples

    private static func pro(_ place: String, _ nickname: String, _ abbreviation: String) -> SportsCompetitor {
        Samples.team("\(place) \(nickname)", nickname, location: place, abbreviation: abbreviation)
    }

    private let game = Samples.game("football/nfl", pro("Philadelphia", "Eagles", "PHI"), pro("Arizona", "Cardinals", "ARI"))
    private let otherGame = Samples.game("football/nfl", pro("Green Bay", "Packers", "GB"), pro("Detroit", "Lions", "DET"))

    private func check(
        _ name: String, _ expected: String, _ games: [SportsGame?]? = nil, file: StaticString = #filePath, line: UInt = #line
    ) {
        for game in games ?? [game, otherGame, nil] {
            XCTAssertEqual(
                SportsNameScores.removed(from: name, game: game), expected, "\(name) / \(game?.competitors.first?.shortName ?? "no game")",
                file: file, line: line
            )
        }
    }

    private func checkStays(_ names: [String], file: StaticString = #filePath, line: UInt = #line) {
        for name in names { check(name, name, file: file, line: line) }
    }

    func testRealNamesStay() {
        checkStays([
            "NHL 05: Wild vs. Penguins (1.1 6:00 PM ET)", "NHL | 05 -", "NHL | 05 - 6pm Wild ? Penguins",
            "NHL 03: Devils vs. Ducks (1.1 4:00 PM ET)", "NBA 01: Spurs vs. Wizards (1.1 5:00 PM ET)",
            "NBA 06: Celtics vs. Jazz (1.1 9:30 PM ET)", "NHL Network", "VIP: NBA TV", "ABC 7 Houston", "ABC 7 Denver (KMGH)",
            "ESPN Deportes", "ESPN UNLTD 123: NCAA Football: BYU vs. Georgia • Command Center (1.1 4:10 PM ET)",
            "ESPN UNLTD 307: ABC: LSU vs. #9 Tennessee (11.21 03:30 PM ET)",
            "ESPN UNLTD 310: NCAA Football: LSU vs. #9 TENN • ARK vs. #5 TEX", "ABC 7.1", "SPORT 3 | EVENT 12", "UFC 310 | PPV 2",
            "Cuartos de final CFP: Rose Bowl : Texas vs. Wake Forest ᴸᶦᵛᵉ",
        ])
    }

    func testHarmlessNumbersStay() {
        checkStays([
            // In words.
            "ESPN2 | 4K 1080p", "49ers at 76ers", "B1G | FS1", "ESPN2-4K", "Arena 5-1080p",
            // Dates and years.
            "FOX 1/1 | 12/28", "Cup 2026-01-31 | 31.12.2026 | 1/2/26", "Cup 2026 | 1998", "Cup 2026-27 | 2025/26", "Cup 12.28 & 28.12",
            // Times.
            "Cup 1:10 PM | 4:15 p.m. | 7:30pm | 8:45P.M. | 9:30p", "Cup 20:45 CET | 7:30 ET | 9:45 pm pt", "Cup 1.1 20:45 | 2026-01-31 21:14",
            "Cup 07:05 | 20:00 | 2:05", "Cup 6 PM | 7 p.m.", "Cup 1:00-4:00 PM | 1-4 PM", "Cup 1:30 - 4:15 PM | 8-10:30pm",
            // Counts and channels.
            "Cup 05 | 041", "Sport 24/7 | NFL 24/7", "#9 Foo | No. 5 Bar | Top 25", "Week 18 | Game 7 | Super Bowl 60 | F1 12",
            "Arena 12: Foo | FOX 5", "12: Foo | HD 3", "PPV EVENT 3 | UK 7 HD", "ESPN+ 12 | PPV-5", "ABC 41.2", "Ch. 5 | Cam 2",
            "ESPN ² | FOX ５",
        ])
    }

    func testDatesWithAMonthByNameStay() {
        checkStays([
            "Jan 10 20:45 Foo", "10 January", "10 January 20:45 | Jan. 10, 2026 21:14", "10-Jan-2026 21:14", "Foo DEC 31 | 5 may 2026 20:45",
            "ESPN 8 Jan 10 20:45 Foo", "Jan 05 20:45", "12/28 2026 20:45",
        ])
        check("Jan 10 21-14", "Jan 10")
        check("Foo Jan 21-14", "Foo Jan")
        check("Jan 2026 21:14", "Jan 2026")
        check("Eagles 21 Cardinals 14 Jan 10", "Eagles Cardinals Jan 10")
        check("January 41:14", "January")
    }

    func testMoreTimesStay() {
        checkStays([
            "Cup 7.45 PM", "Cup 7.45pm | 8.50 p.m.", "Cup 7.45-9.50 PM", "Cup 20:45h", "Cup 20:45 Uhr | 18:30-20:45 Uhr",
            "Cup 2026-12-31T18:30", "Cup 2026-12-31T18:30:15Z",
        ])
        check("Cup 21.14", "Cup")
        check("Cup 21:14 Foo", "Cup Foo")
        // A year alone is no date.
        check("NFL 2026 21:14", "NFL 2026")
        check("NFL 2026-27 21:14", "NFL 2026-27")
        check("NFL 2026 07:05", "NFL 2026 07:05")
    }

    func testGroupAndStageAreCounts() {
        checkStays(["Group 3 | Stage 5", "Cup Stage 12 Foo Group 2 Bar"])
        check("Group 21-14", "Group")
    }

    func testAChannelNumberBeforeAWordIsDoubtful() {
        check("NFL 21 Cards 14 Eagles", "NFL Cards Eagles")
        check("NFL 21 Eagles 14 Cardinals", "NFL Eagles Cardinals")
        check("NFL 21 Red Sox 14 Yankees", "NFL Red Sox Yankees")
        check("ESPN 21 vs Foo 5", "ESPN vs Foo")
        checkStays([
            "SPORT 3 EVENT 12", "ESPN 2 HD | Foo 5", "FOX 10 UHD Foo 5", "ESPN 2 4K Foo 5", "ESPN 5 Foo at Bar",
            "ABC 7 Houston | FOX 5 Dallas", "ESPN 5 Foo (1.1 4:10 PM ET)",
        ])
        check("ESPN 5 Foo 21-14 Bar", "ESPN 5 Foo Bar")
    }

    func testTheClosestPairGoesFirst() {
        for pair in ["21-14", "21:14", "21 - 14", "21x14", "21/14"] {
            check("ESPN 8 \(pair)", "ESPN 8")
            check("ESPN 8: \(pair)", "ESPN 8")
        }
        check("ESPN2:21-14", "ESPN2")
        check("ESPN2:21-14 Foo 5", "ESPN2 Foo 5")
        check("ESPN 8 21-14 Foo", "ESPN 8 Foo")
        check("ESPN 8 21 14", "ESPN")
        check("ESPN 8 - 21 14", "ESPN")
        check("NFL 21-14 24-17", "NFL")
    }

    func testGluedScoresGo() {
        for pair in ["21x14", "21to14", "21v14", "21vs14", "21X14", "21x 14", "21 v14"] {
            check("NFL \(pair) Foo", "NFL Foo")
            check("\(pair)", "")
        }
        check("PHI21x14ARI", "PHI ARI")
        checkStays(["ESPN2 x Foo 5", "FS1 to FS2", "Foo 1920x1080", "ESPN2 vs 4K"])
        check("21PHI 14ARI", "PHI ARI", [game])
        check("NFL 21PHI 14ARI", "NFL PHI ARI", [game])
        check("21Eagles-14Cardinals", "Eagles-Cardinals", [game])
        check("21PHI 14ARI", "21PHI 14ARI", [otherGame, nil])
    }

    func testPointsAreNumbersOfTheirOwn() {
        for points in ["pts", " pts", "pt", " points", "PTS"] {
            check("Eagles 21\(points) Cardinals 14\(points)", "Eagles\(points.first == " " ? "" : " ")\(points) Cardinals\(points.first == " " ? "" : " ")\(points)")
        }
        check("NFL 21 pts, 14 pts", "NFL pts, pts")
        check("Foo 21pts", "Foo 21pts")
        check("Foo 7:30 PT | 8:45pt", "Foo 7:30 PT | 8:45pt")
    }

    func testPairsGoWhateverStandsBeforeThem() {
        for pair in [
            "21-14", "21 - 14", "21 – 14", "21—14", "21:14", "2 : 1", "21 to 14", "21 x 14", "21 v 14", "21/14", "21 14", "3-0", "0:0",
            "²¹⁻¹⁴", "２１－１４", "㉑-⑭", "2️⃣1️⃣-1️⃣4️⃣", "21\u{200B}-\u{200E}14", "21 | 14", "21 vs. 14", "21, 14", "21×14", "21.14", "20:45", "28:31",
        ] {
            check("NFL \(pair)", "NFL")
            check("NFL \(pair) Foo", "NFL Foo")
            check("Final (\(pair)) Foo", "Final Foo")
            check("\(pair) Foo", "Foo")
            check("Week 18 \(pair == "21-14" ? pair : "| \(pair)") Foo", pair == "21-14" ? "Week 18 Foo" : "Week 18 | Foo")
            check("Game \(pair)", "Game")
            check("ESPN 8: \(pair)", "ESPN 8")
            // Two numbers on their own, not a pair: the 5 before a word is as doubtful.
            check("Arena 5 Foo \(pair) Bar", pair == "21 | 14" ? "Arena Foo Bar" : "Arena 5 Foo Bar")
        }
        check("Foo 7-7-3", "Foo")
        check("21-14OT Foo", "OT Foo")
        check("NFL 21-14 | 24-17", "NFL")
    }

    func testTwoNumbersNothingExplainsGo() {
        check("Eagles 21, Cardinals 14", "Eagles, Cardinals")
        check("PHI 21 @ ARI 14", "PHI @ ARI")
        check("Eagles (21) at Cardinals (14)", "Eagles at Cardinals")
        check("21 Eagles 14 Cardinals", "Eagles Cardinals")
        check("Packers 21 | Lions 14", "Packers | Lions")
        check("Eagles-21 Cardinals-14", "Eagles Cardinals")
        check("Eagles:21 | Cardinals:14", "Eagles | Cardinals")
        check("USA 3 Canada 2", "USA Canada")
        check("ESPN 8: Eagles 21 Cardinals 14", "ESPN 8: Eagles Cardinals")
        check("Eagles 21 at Cardinals", "Eagles 21 at Cardinals")
    }

    func testTheWordsOfTheGame() {
        check("PHI21 ARI14", "PHI ARI", [game])
        check("PHI21 ARI14", "PHI21 ARI14", [otherGame, nil])
        check("PHI21-14ARI", "PHI ARI")
        check("NFL 21 Eagles 14 Cardinals", "NFL Eagles Cardinals", [game])
        check("NFL 5 Eagles at Cardinals", "NFL 5 Eagles at Cardinals")
        check("Game 21 Eagles 14 Cardinals", "Game Eagles Cardinals", [game])
        let countries = Samples.game("hockey/olympics", Samples.team("USA", "USA"), Samples.team("Canada", "Canada"))
        check("USA 3 Canada 2 Period 3", "USA Canada Period", [countries])
    }

    func testWhatIsLeftReadsWell() {
        check("LIVE SCORE 21-14 | NFC Div. Eagles at Cardinals", "LIVE SCORE | NFC Div. Eagles at Cardinals")
        check("NFC Div. 21-14 | Foo", "NFC Div. | Foo")
        check("Foo | 21-14 | Bar", "Foo | Bar")
        check("Foo - 21-14 - Bar", "Foo - Bar")
        check("Foo: 21-14 Bar", "Foo: Bar")
        check("21-14 | Foo", "Foo")
        check("★ 21-14 | Foo ★", "★ | Foo ★")
        check("Foo (21-14 | Final) Bar", "Foo (Final) Bar")
        check("Foo (Final: 21-14) Bar", "Foo (Final) Bar")
        check("Foo [ 21 - 14 ]", "Foo")
        check("Foo 21-14!", "Foo!")
        check("Foo 96 and 1. FC Bar 21-14.", "Foo and FC Bar")
        check("Foo  Bar | 21-14", "Foo  Bar")
        check("21-14", "")
        check("(21) | (14)", "")
    }

    func testOddNamesStayAsTheyAre() {
        checkStays(["", " ", "21", "  Foo   | | Bar ()  ", "★ | ★", "Foo 5", "ＦＯＯ  ²"])
    }

    func testAnyLength() {
        let words = String(repeating: "Foo | ", count: 20_000)
        check(words + "21-14", String(words.dropLast(3)))
        check(words, words)
        check(String(repeating: "9", count: 100_000) + " Foo 21-14", String(repeating: "9", count: 100_000) + " Foo")
        check("Foo 21-14 " + String(repeating: "(", count: 50_000) + String(repeating: "-)", count: 50_000), "Foo", [nil])
        for part in ["7 ", "7-", "1:", "a1", "7:30-", "7 to ", "(7", "1.1 ", "7)", "-", "7 PM-"] {
            _ = SportsNameScores.removed(from: String(repeating: part, count: 100_000 / part.count), game: game)
        }
    }

    /// Every way to write a score, with every spelling, prefix and place: no two of its numbers are left.
    func testNoScoreIsLeft() {
        let spellings = [("Eagles", "Cardinals"), ("PHI", "ARI"), ("Philadelphia Eagles", "Arizona Cardinals"), ("Philadelphia", "Arizona")]
        let prefixes = [
            "", "NFL ", "NFL: ", "NFL | ", "ESPN 8: ", "FOX ", "LIVE ", "Week 18 ", "Week 18 | ", "US: ", "NFL 05: ", "Arena 12: ", "HD ",
            "1.1 8:20 PM ", "PPV EVENT 3 | ", "2026 ", "Game ",
            "NFL 21 ", "NFL 14 ", "ESPN 8 ", "ESPN2:", "Jan 10 | ",
        ]
        let suffixes = ["", " HD | 4K", " (1.1 4:10 PM ET)", ")"]
        let joiners = ["-", " - ", "–", " – ", ":", " : ", " to ", " x ", " v ", " ", "/", " | ", ", ", "⁻", " vs "]
        let joinersOfNumbers = ["x", "to", "v", "vs", "x ", "pts ", "pts-", " pts - ", " points, "]
        for (place, (away, home)) in spellings.enumerated() {
            for (a, b) in [("21", "14"), ("3", "0"), ("28", "31"), ("45", "38"), ("²¹", "¹⁴")].dropLast(place == 0 ? 0 : 3) {
                var scores: [String] = []
                for joiner in joiners where !(joiner == ":" && a == "3") {
                    scores += [
                        "\(a)\(joiner)\(b)", "\(away) \(a)\(joiner)\(b) \(home)", "\(away) \(a)\(joiner)\(home) \(b)",
                        "\(a) \(away)\(joiner)\(b) \(home)", "\(away) vs \(home) \(a)\(joiner)\(b)", "\(away) (\(a))\(joiner)\(home) (\(b))",
                        "\(away)\(a)\(joiner)\(home)\(b)", "\(a)\(away)\(joiner)\(b)\(home)",
                    ]
                }
                for joiner in joinersOfNumbers {
                    scores += ["\(a)\(joiner)\(b)", "\(away) \(a)\(joiner)\(b) \(home)", "\(away) vs \(home) \(a)\(joiner)\(b)"]
                }
                for prefix in prefixes {
                    for score in scores {
                        for suffix in suffixes {
                            let name = prefix + score + suffix
                            let left = SportsNameScores.removed(from: name, game: game)
                            let numbers = left.split { !$0.isNumber }
                            XCTAssertFalse(numbers.contains(Substring(a)) && numbers.contains(Substring(b)), "\(name) -> \(left)")
                            guard suffix.isEmpty else { continue }
                            // Also when the game is not known, but for its words in one with a number, for "Game 21", and for
                            // "Eagles 21: Cardinals 14", which begins as "Arena 12: Foo" does.
                            let isLikeChannel = ["\(a):\(home)", "\(a) : \(home)"].contains { score.contains($0) }
                            if prefix != "Game ", !isLikeChannel, !score.contains("\(away)\(a)"), !score.contains("\(b)\(home)") {
                                let left = SportsNameScores.removed(from: name).split { !$0.isNumber }
                                XCTAssertFalse(left.contains(Substring(a)) && left.contains(Substring(b)), "no game: \(name) -> \(left)")
                            }
                            XCTAssertEqual(SportsNameScores.removed(from: left, game: game), left, "again: \(name)")
                        }
                    }
                }
            }
        }
    }
}
