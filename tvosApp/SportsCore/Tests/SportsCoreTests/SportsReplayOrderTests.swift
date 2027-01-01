import XCTest
// Not @testable: these tests see what the app sees.
import SportsCore

/// Which copy of a replay wins, by the provider names in the viewer's order.
final class SportsReplayOrderTests: XCTestCase {
    private struct Copy {
        var id: String
        var title: String
        var folder: String
        var provider: String?
        var added: Double?
    }

    private func copy(_ id: String, _ title: String, in folder: String, from provider: String? = nil, added: Double? = nil) -> Copy {
        Copy(id: id, title: title, folder: folder, provider: provider, added: added)
    }

    private func fights(_ copies: [Copy], _ names: [String], _ categories: [FightCategory] = [.ufc]) -> [String] {
        let order = SportsReplayOrder(providerNames: names)
        let replays = copies.compactMap {
            FightReplay(
                id: $0.id, title: $0.title, added: $0.added.map { Date(timeIntervalSince1970: $0) },
                folderName: $0.folder, providerName: $0.provider, order: order
            )
        }
        return FightReplay.list(replays, categories: categories).map(\.id)
    }

    private func gameReplay(_ copies: [Copy], _ names: [String] = [], game: SportsGame? = nil) -> String? {
        let order = SportsReplayOrder(providerNames: names)
        let candidates = copies.map {
            SportsGameReplays.Candidate(
                id: $0.id, title: $0.title, folderName: $0.folder, rank: order.rank(ofFolder: $0.folder, provider: $0.provider)
            )
        }
        return SportsGameReplays.best(for: game ?? self.game(), among: candidates)?.id
    }

    /// A finished game of week 12, on November 29 in New York and November 30 in UTC.
    private func game(leagueKey: String = "football/nfl", teams: [String] = ["Rivertown Otters", "Lakeside Herons"]) -> SportsGame {
        SportsGame(
            id: "1", eventID: "1", leagueKey: leagueKey, title: "Otters at Herons",
            start: SportsSamples.date(2026, 11, 30, 1, in: .gmt), state: .finished,
            competitors: teams.map {
                SportsCompetitor(teamID: $0, name: $0, shortName: String($0.split(separator: " ").last ?? ""), isHome: false)
            },
            seasonType: 2, week: 12
        )
    }

    private let exact = "NFL 2026-11-29 Lakeside Herons vs Rivertown Otters"
    private let dayOff = "NFL 2026-11-30 Lakeside Herons vs Rivertown Otters"
    private let dateless = "NFL W12 Lakeside Herons vs Rivertown Otters 1080p"

    func testTheOrderOfTheNamesDecidesWhichFightCopyWins() {
        let copies = [
            copy("beta", "UFC 300: A vs. B (2026)", in: "Replays · UFC · Beta TV", added: 2000),
            copy("alpha", "UFC 300: A vs. B - 2026", in: "Replays · UFC · Alpha TV", added: 1000),
        ]
        XCTAssertEqual(fights(copies, ["Alpha TV", "Beta TV"]), ["alpha"])
        XCTAssertEqual(fights(copies, ["Beta TV", "Alpha TV"]), ["beta"])
    }

    func testTheOrderOfTheNamesDecidesWhichGameCopyWins() {
        let copies = [
            copy("beta", exact, in: "Replays · NFL · Beta TV"),
            copy("alpha", exact, in: "Replays · NFL · Alpha TV"),
        ]
        XCTAssertEqual(gameReplay(copies, ["Alpha TV", "Beta TV"]), "alpha")
        XCTAssertEqual(gameReplay(copies, ["Beta TV", "Alpha TV"]), "beta")
    }

    func testWithoutNamesTheNewestComesFirstAndTiesKeepTheInputOrder() {
        let copies = [
            copy("old", "UFC 300: A vs. B (2026)", in: "Replays · UFC · Beta TV", added: 1000),
            copy("new", "UFC 300: A vs. B (2026)", in: "Replays · UFC · Alpha TV", added: 2000),
            copy("same", "UFC 300: A vs. B (2026)", in: "Replays · UFC · Gamma TV", added: 2000),
            copy("other", "UFC 299: C vs. D (2026)", in: "Replays · UFC · Gamma TV", added: 3000),
        ]
        for _ in 0..<5 {
            XCTAssertEqual(fights(copies, []), ["other", "new"])
        }
        XCTAssertEqual(fights(copies.reversed(), []), ["other", "same"])
        let games = [copy("b", exact, in: "Replays · NFL · Beta TV"), copy("a", exact, in: "Replays · NFL · Alpha TV")]
        XCTAssertEqual(gameReplay(games), "b")
        XCTAssertEqual(gameReplay(games.reversed()), "a")
    }

    func testTheProviderDecidesBetweenCopiesOfOneAccount() {
        let copies = [
            copy("two", "UFC 300 (2026)", in: "Replays · UFC · Alpha TV", from: "Box Two", added: 2000),
            copy("one", "UFC 300 (2026)", in: "Replays · UFC · Alpha TV", from: "Box One", added: 1000),
        ]
        XCTAssertEqual(fights(copies, ["Box One", "Box Two"]), ["one"])
        XCTAssertEqual(fights(copies, ["Box Two", "Box One"]), ["two"])
        XCTAssertEqual(fights(copies, ["Alpha TV", "Box One", "Box Two"]), ["one"])
    }

    func testTheProvidersNameCountsWhenTheFolderNamesNoKnownAccount() {
        for folder in ["UFC Replays", "Replays · UFC · Gamma TV"] {
            let copies = [
                copy("beta", "UFC 300 (2026)", in: folder, from: "Beta TV", added: 2000),
                copy("alpha", "UFC 300 (2026)", in: folder, from: "Alpha TV", added: 1000),
            ]
            XCTAssertEqual(fights(copies, ["Alpha TV", "Beta TV"]), ["alpha"])
            XCTAssertEqual(fights(copies, ["Beta TV", "Alpha TV"]), ["beta"])
        }
    }

    func testNamesFitAsWholeWordsAndTheLongestWins() {
        func label(_ account: String, _ names: [String]) -> String? {
            SportsReplayOrder(providerNames: names).sourceLabel(ofFolder: "Replays · UFC · \(account)")
        }
        XCTAssertEqual(label("Alpha New", ["Alpha"]), "Alpha")
        XCTAssertEqual(label("Alphabet", ["Alpha"]), "Alphabet")
        XCTAssertEqual(label("ALPHA-NEW 2", ["Alpha", "Alpha New"]), "Alpha New")
        XCTAssertEqual(label("Alpha Beta", ["Beta!", "Alpha"]), "Alpha")
        XCTAssertEqual(label("Alpha", ["", "  ", "ALPHA", "Alpha"]), "ALPHA")
        XCTAssertEqual(SportsReplayOrder(providerNames: ["Alpha"]).sourceLabel(ofFolder: "Alpha New · UFC"), "Alpha")

        // A blank name keeps its place and fits nothing.
        let order = SportsReplayOrder(providerNames: ["", "Alpha", "Alpha New"])
        XCTAssertEqual(order.sorted(["Alphabet", "Alpha New", "", "Alpha"]) { $0 }, ["Alpha", "Alpha New", "Alphabet", ""])
    }

    func testAnArchiveFolderLosesBetweenCopiesButKeepsItsPlaceInTheList() {
        let archive = "Fighting Replays - All Time"
        let copies = [
            copy("archive 300", "UFC 300 (2026)", in: archive, added: 5000),
            copy("own 300", "UFC 300 (2026)", in: "UFC Replays", added: 1000),
            copy("archive 301", "UFC 301 (2026)", in: archive, added: 2000),
        ]
        XCTAssertEqual(fights(copies, ["Alpha TV"]), ["archive 301", "own 300"])
    }

    func testACopyInACategoryNobodyAskedForDoesNotHideTheEvent() {
        let copies = [
            copy("ppv", "UFC 300 (2026)", in: "Replays · UFC PPV · Alpha TV", added: 2000),
            copy("ufc", "UFC 300 (2026)", in: "Replays · UFC · Beta TV", added: 1000),
        ]
        XCTAssertEqual(fights(copies, ["Alpha TV", "Beta TV"], [.ufc]), ["ufc"])
        XCTAssertEqual(fights(copies, ["Alpha TV", "Beta TV"], [.ufc, .ufcPPV]), ["ppv"])
    }

    func testTheExactDayComesBeforeADayOffAndADateBeforeNone() {
        let first = "Replays · NFL · Alpha TV", second = "Replays · NFL · Beta TV"
        let names = ["Alpha TV", "Beta TV"]
        // The day counts more than the rank.
        XCTAssertEqual(gameReplay([copy("off", dayOff, in: first), copy("exact", exact, in: second)], names), "exact")
        XCTAssertEqual(gameReplay([copy("none", dateless, in: first), copy("exact", exact, in: second)], names), "exact")
        XCTAssertEqual(gameReplay([copy("off", dayOff, in: first), copy("none", dateless, in: second)], names), "none")
        XCTAssertEqual(gameReplay([copy("off", dayOff, in: first)], names), "off")
    }

    func testNoReplayWithoutTwoTeamsOrALeagueWithReplays() {
        let copies = [copy("exact", exact, in: "Replays · NFL · Alpha TV")]
        XCTAssertEqual(gameReplay(copies), "exact")
        XCTAssertNil(gameReplay(copies, game: game(teams: ["Rivertown Otters"])))
        XCTAssertNil(gameReplay(copies, game: game(leagueKey: "football/college-football")))
        XCTAssertNil(gameReplay([]))
    }

    func testWhichFoldersHoldGamesOfALeague() {
        func holds(_ name: String, _ leagueKey: String) -> Bool {
            SportsReplayFolder(name: name).holdsGames(ofLeagueKey: leagueKey)
        }
        XCTAssertTrue(holds("Replays · NFL · Alpha TV", "football/nfl"))
        XCTAssertTrue(holds("NFL Game Replays - Monthly", "football/nfl"))
        XCTAssertFalse(holds("Replays · NFL · Alpha TV", "hockey/nhl"))
        XCTAssertFalse(holds("NFL Films", "football/nfl"))
        XCTAssertFalse(holds("Replays · F1 · Alpha TV", "racing/f1"))
    }

    func testTheThreeFeedDaysOfACard() {
        let entry = FightCalendarEntry(leagueKey: "mma/ufc", name: "UFC 300", start: SportsSamples.date(2027, 1, 1, 3, in: .gmt))
        XCTAssertEqual(entry.feedDays, ["20261231", "20261230", "20270101"])
        XCTAssertEqual(
            ESPNSportsFeed.fightCalendarURL(leagueKey: "mma/ufc")?.absoluteString,
            "https://site.api.espn.com/apis/site/v2/sports/mma/ufc/scoreboard"
        )
    }

    func testFoldersOfOneAccountOrProviderAreOneSource() {
        let order = SportsReplayOrder(providerNames: ["Alpha TV", "Box One"])
        let alpha = order.rank(ofFolder: "Replays · NFL · Alpha TV", provider: "Box One")
        XCTAssertTrue(alpha.hasSameSource(as: order.rank(ofFolder: "NFL Game Replays - Monthly", provider: "Alpha TV")))
        XCTAssertFalse(alpha.hasSameSource(as: order.rank(ofFolder: "NFL Game Replays", provider: "Box One")))
    }
}
