import XCTest
@testable import SportsCore

final class FightFeedTest: XCTestCase {
    private let alpha = "Replays · UFC · Alpha TV"
    private let beta = "Replays · UFC · Beta TV"
    private let order = SportsReplayOrder(providerNames: ["Alpha TV", "Beta TV"])

    private func time(_ text: String) -> Date {
        ESPNSportsFeed.date(from: text)!
    }

    private func category(_ folder: String, _ title: String) -> FightCategory? {
        SportsReplayFolder(name: folder).fightCategory(ofTitle: title)
    }

    private func isFolder(_ name: String, of category: FightCategory) -> Bool {
        SportsReplayFolder(name: name).fightCategories == [category]
    }

    private func replay(_ title: String, added: Double? = nil, in folder: String? = nil) -> FightReplay<String> {
        FightReplay(
            id: title, title: title, added: added.map { Date(timeIntervalSince1970: $0) },
            folderName: folder ?? alpha, order: order
        )!
    }

    private func titles(
        _ replays: [FightReplay<String>], _ categories: [FightCategory] = [.ufc], limit: Int = 30
    ) -> [String] {
        FightReplay.list(replays, categories: categories, limit: limit).map(\.title)
    }

    // MARK: - FightFeedTest

    private let calendar = """
        {"leagues":[{"calendar":[
        {"label":"UFC 1","startDate":"2026-11-01T05:00Z"},
        {"label":"UFC Dec","startDate":"2026-12-05T05:00Z"},
        {"label":"UFC Nov","startDate":"2026-11-21T05:00Z"}]}]}
        """

    func testCalendarDropsPastEntriesAndSortsTheRest() {
        let entries = ESPNSportsFeed.fightCalendar(
            from: Data(calendar.utf8), leagueKey: "mma/ufc", since: time("2026-11-15T00:00Z")
        )
        XCTAssertEqual(entries.map(\.name), ["UFC Nov", "UFC Dec"])
        XCTAssertEqual(entries.first?.leagueKey, "mma/ufc")
    }

    private let card = """
        {"events":[{"id":"1","date":"2026-11-21T18:00Z","name":"UFC Fight Night","competitions":[
        {"id":"10","date":"2026-11-21T18:00Z","type":{"abbreviation":"LW"},"broadcasts":[{"names":["ESPN+"]}],"competitors":[
          {"id":"100","order":2,"athlete":{"displayName":"Blue One","shortName":"B. One"}},
          {"id":"101","order":1,"winner":true,"athlete":{"displayName":"Red One","shortName":"R. One","flag":{"href":"https://example.com/flag.png"}}}]},
        {"id":"11","date":"2026-11-21T22:00Z","type":{"abbreviation":"HW"},"competitors":[
          {"id":"200","order":1,"athlete":{"displayName":"Red Two"}},
          {"id":"201","order":2,"athlete":{"displayName":"Blue Two"}}]}]}]}
        """

    private func card(_ text: String, _ name: String, start: Date? = nil) -> FightCard? {
        ESPNSportsFeed.fightCard(from: Data(text.utf8), leagueKey: "mma/ufc", name: name, start: start)
    }

    func testCardReadsBoutsInOrderWeightClassFlagBroadcastsAndMainEvent() throws {
        let card = try XCTUnwrap(card(card, "UFC Fight Night"))
        XCTAssertEqual(card.bouts.count, 2)
        XCTAssertEqual(card.mainEvent?.id, "11")
        let bout = card.bouts[0]
        XCTAssertEqual(bout.weightClass, "LW")
        XCTAssertEqual(bout.red.name, "Red One")
        XCTAssertEqual(bout.blue.name, "Blue One")
        XCTAssertEqual(bout.red.flagURL, "https://example.com/flag.png")
        XCTAssertEqual(bout.winnerID, "101")
        XCTAssertEqual(card.broadcasts, ["ESPN+"])
        XCTAssertEqual(card.start, time("2026-11-21T18:00Z"))
        XCTAssertEqual(bout.red.headshotURL, "https://a.espncdn.com/i/headshots/mma/players/full/101.png")
    }

    func testUnreadableCardIsNil() {
        XCTAssertNil(card("nope", "x"))
        XCTAssertNil(card(#"{"events":[]}"#, "x"))
    }

    func testFeedDayIsTheStartMinusSixHours() {
        XCTAssertEqual(FightCalendarEntry.feedDay(of: time("2026-12-13T01:00Z")), "20261212")
        XCTAssertEqual(FightCalendarEntry.feedDay(of: time("2026-11-21T18:00Z")), "20261121")
    }

    func testArtworkOrderUsesTheFlagOnlyWhenThereIsOne() {
        XCTAssertEqual(Fighter(id: "1", name: "A", flagURL: "u").images, [.headshot, .flag, .glove])
        XCTAssertEqual(Fighter(id: "1", name: "A").images, [.headshot, .glove])
    }

    private func events(_ text: String) -> [TheSportsDBFeed.Event] {
        TheSportsDBFeed.events(from: Data(text.utf8))
    }

    func testTheSportsDBEventsReadTheTimestampAsUTCAndBadBodiesAreEmpty() {
        let read = events(#"{"events":[{"strEvent":"Ray Stone vs Lee Marsh","strTimestamp":"2026-11-20T22:00:00"}]}"#)
        XCTAssertEqual(read.map(\.title), ["Ray Stone vs Lee Marsh"])
        XCTAssertEqual(read.first?.start, time("2026-11-20T22:00Z"))
        XCTAssertEqual(events(#"{"events":null}"#), [])
        XCTAssertEqual(events("garbage"), [])
        XCTAssertEqual(
            TheSportsDBFeed.nextEventsURL(.boxing)?.absoluteString.hasSuffix("/123/eventsnextleague.php?id=4445"), true
        )
    }

    func testAMidnightTheSportsDBTimeWithNoLocalTimeIsNotAKnownTime() {
        let placeholder = events(#"{"events":[{"strEvent":"RAW","strTimestamp":"2026-11-17T00:00:00","strTimeLocal":null}]}"#)
        XCTAssertEqual(placeholder.map(\.isTimeKnown), [false])
        XCTAssertEqual(placeholder.first?.start, time("2026-11-17T00:00Z"))
        let evening = events(#"{"events":[{"strEvent":"X","strTimestamp":"2026-11-14T01:00:00","strTimeLocal":"20:00:00"}]}"#)
        XCTAssertEqual(evening.map(\.isTimeKnown), [true])
        let midnight = events(#"{"events":[{"strEvent":"X","strTimestamp":"2026-11-14T00:00:00","strTimeLocal":"19:00:00"}]}"#)
        XCTAssertEqual(midnight.map(\.isTimeKnown), [true])
        XCTAssertEqual(events(#"{"events":[{"strEvent":"Y"}]}"#).map(\.isTimeKnown), [false])
    }

    func testReplaysAddedInTheSameSecondSortByTheDateInTheTitleNewestFirst() {
        let shows = [
            "WWE 2026-06-15 RAW #1725 (2026)", "WWE 2026-06-22 RAW #1726 (2026)",
            "WWE 2026-06-29 RAW #1727 (2026)", "WWE 2026-07-06 RAW #1728 (2026)",
        ]
        let replays = shows.map { replay($0, added: 1_700_000_000, in: "Replays · WWE · Alpha TV") }
        XCTAssertEqual(titles(replays, [.wwe]), shows.reversed())
        XCTAssertEqual(FightReplayTitle("WWE 2026-06-15 RAW #1725").date, 20_260_615)
        XCTAssertEqual(FightReplayTitle("UFC 334: Stone vs. Marsh (2026)").date, 0)
    }

    func testReplayFoldersRankByTheOrderOfTheNamesInBothNameForms() {
        XCTAssertEqual(order.rank(ofFolder: "Replays · NHL · Alpha TV").source, 0)
        XCTAssertEqual(order.rank(ofFolder: "Replays · NHL - Monthly · Beta TV New").source, 1)
        XCTAssertEqual(order.rank(ofFolder: "Replays · NHL · Gamma TV").source, 2)
        XCTAssertFalse(order.rank(ofFolder: "NHL Game Replays").isArchive)
        XCTAssertTrue(order.rank(ofFolder: "NHL Game Replays - Monthly").isArchive)
        XCTAssertTrue(order.rank(ofFolder: "Racing Show Replays - Yearly").isArchive)
        XCTAssertTrue(order.rank(ofFolder: "Fighting Replays - All Time").isArchive)
        XCTAssertLessThan(order.rank(ofFolder: "NHL Game Replays"), order.rank(ofFolder: "NHL Game Replays - Monthly"))
    }

    func testOwnFoldersMatchByExactName() {
        XCTAssertTrue(isFolder("UFC Replays", of: .ufc))
        XCTAssertFalse(isFolder("UFC PPV", of: .ufc))
        XCTAssertTrue(isFolder("UFC PPV", of: .ufcPPV))
        XCTAssertFalse(isFolder("ONE Friday Fights", of: .oneFC))
        XCTAssertFalse(isFolder("ONE FC Replays", of: .oneFridayFights))
        XCTAssertTrue(isFolder("ONE Friday Fights", of: .oneFridayFights))
        XCTAssertTrue(isFolder("PFL/Bellator Replays", of: .pflBellator))
        XCTAssertTrue(isFolder("   boxing  REPLAYS ", of: .boxing))
        XCTAssertTrue(isFolder("WWE Replays", of: .wwe))
        XCTAssertTrue(isFolder("BKFC Replays", of: .bkfc))
    }

    func testMixedFoldersAreSplitByTitle() {
        let folder = "Fighting Replays - All Time"
        XCTAssertEqual(category(folder, "UFC Fight Night 293 (2026)"), .ufc)
        XCTAssertEqual(category(folder, "Bellator 300"), .pflBellator)
        XCTAssertEqual(category(folder, "PFL Lyon"), .pflBellator)
        XCTAssertEqual(category(folder, "ONE Friday Fights 100"), .oneFridayFights)
        XCTAssertEqual(category(folder, "ONE 170"), .oneFC)
        XCTAssertEqual(category(folder, "BKFC 70"), .bkfc)
        XCTAssertEqual(category(folder, "Stone vs. Marsh (2026)"), .boxing)
        XCTAssertEqual(category("Wrestling Replays - All Time", "WWE Crown Jewel 2026"), .wwe)
        XCTAssertEqual(category("UFC Replays", "anything"), .ufc)
        XCTAssertNil(category("MLB Game Replays", "UFC 1"))
    }

    func testProvidersFollowTheOrderOfTheNamesThenTheRest() {
        XCTAssertEqual(order.sorted(["Gamma TV", "Beta TV New", "Alpha TV"]) { $0 }, ["Alpha TV", "Beta TV New", "Gamma TV"])
    }

    func testAReplayMatchesACardByEventNameOrByBothMainEventLastNames() throws {
        let numbered = try XCTUnwrap(card(card, "UFC 334: Stone vs. Marsh"))
        XCTAssertTrue(numbered.matches(replayTitle: "UFC 334: Stone vs. Marsh (2026)"))
        // The card's main event is Red Two against Blue Two.
        XCTAssertFalse(numbered.matches(replayTitle: "UFC Fight Night 293 (2026)"))
        let named = mainCard("UFC Fight Night: Nováček vs. Hill", "Jiří Nováček", "Sam Hill")
        XCTAssertTrue(named.matches(replayTitle: "UFC Fight Night 293: Novacek vs. Hill (2026)"))
        XCTAssertFalse(named.matches(replayTitle: "UFC Fight Night 292: Smith vs. Jones"))
    }

    private func mainCard(_ name: String, _ red: String, _ blue: String) -> FightCard {
        let start = Date(timeIntervalSince1970: 0)
        let bout = FightBout(id: "1", start: start, red: Fighter(id: "1", name: red), blue: Fighter(id: "2", name: blue))
        return FightCard(leagueKey: "mma/ufc", name: name, start: start, bouts: [bout])
    }

    func testESPNCardsMapToFightPageCategories() {
        XCTAssertEqual(FightCategory.categories(forLeagueKey: "mma/ufc"), [.ufc, .ufcPPV])
        XCTAssertEqual(FightCategory.categories(forLeagueKey: "mma/pfl"), [.pflBellator])
    }

    func testRelabelledCategoryNamesMatchTheirFolder() {
        XCTAssertTrue(isFolder("Replays · UFC · Alpha TV", of: .ufc))
        XCTAssertFalse(isFolder("Replays · UFC PPV · Alpha TV", of: .ufc))
        XCTAssertTrue(isFolder("Replays · UFC PPV · Alpha TV", of: .ufcPPV))
        XCTAssertTrue(isFolder("Replays · ONE Friday Fights · Alpha TV", of: .oneFridayFights))
        XCTAssertTrue(isFolder("Replays · PFL/Bellator · Alpha TV", of: .pflBellator))
        XCTAssertTrue(isFolder("Replays · WWE · Alpha TV", of: .wwe))
        let mixed = "Replays · Fighting - All Time · Beta TV New"
        let wrestling = "Replays · Wrestling - All Time · Beta TV New"
        XCTAssertEqual(category(mixed, "UFC 333: Stone vs. Marsh (2026)"), .ufc)
        XCTAssertEqual(category(wrestling, "WWE Crown Jewel 2026 (2026)"), .wwe)
        XCTAssertEqual(category(mixed, "Ray Stone vs. Lee Marsh II (2026)"), .boxing)
        XCTAssertTrue(SportsReplayFolder(name: wrestling).isFightFolder)
        XCTAssertFalse(SportsReplayFolder(name: "Replays · MLB · Alpha TV").isFightFolder)
    }

    func testTheAccountDecidesTheFolderRankAndMixedFoldersNameTheirCategories() {
        XCTAssertEqual(order.rank(ofFolder: "Replays · UFC · Alpha TV").source, 0)
        XCTAssertEqual(order.rank(ofFolder: "Replays · Fighting - All Time · Beta TV New").source, 1)
        XCTAssertLessThan(order.rank(ofFolder: "UFC Replays"), order.rank(ofFolder: "Fighting Replays - All Time"))
        XCTAssertEqual(SportsReplayFolder(name: "Replays · Wrestling - All Time · Beta TV New").fightCategories, [.wwe])
        XCTAssertEqual(
            SportsReplayFolder(name: "Fighting Replays - All Time").fightCategories, Set(FightCategory.allCases).subtracting([.wwe])
        )
        XCTAssertEqual(SportsReplayFolder(name: "UFC Replays").fightCategories, [.ufc])
    }

    func testReplayMatchingUsesWholeTokensTheNumberedPrefixLastNamesAndAdded() {
        let title = "UFC 333: Stone vs. Marsh (2026)"
        XCTAssertTrue(mainCard("UFC 333: Stone vs. Marsh", "Ray Stone", "Lee Marsh").matches(replayTitle: title))
        XCTAssertFalse(
            FightCard(leagueKey: "mma/ufc", name: "UFC 33: A vs. B", start: .distantPast).matches(replayTitle: title)
        )
        let night = FightCard(leagueKey: "mma/ufc", name: "UFC Fight Night: One vs. Two", start: time("2026-11-07T18:00Z"))
        let other = "UFC Fight Night 293: Frost-Rivers vs. Hill (2026)"
        XCTAssertTrue(night.matches(replayTitle: other, added: time("2026-11-08T12:00Z")))
        XCTAssertFalse(night.matches(replayTitle: other, added: time("2026-11-20T12:00Z")))
        XCTAssertFalse(night.matches(replayTitle: other))
    }

    func testACardIsPickedByNameOrByStartAndTheMainCardTimeReplacesTheFirstBout() throws {
        func bout(_ id: String, _ date: String, _ red: String, _ blue: String) -> String {
            """
            {"id":"\(id)"\(date),"competitors":[{"id":"\(red)","athlete":{"displayName":"\(red) \(red)"}},\
            {"id":"\(blue)","athlete":{"displayName":"\(blue) \(blue)"}}]}
            """
        }
        let first = bout("10", #","date":"2026-11-21T15:00Z""#, "C", "D")
        let text = """
            {"events":[
            {"name":"Other Card","date":"2026-11-21T10:00Z","competitions":[\(bout("9", "", "A", "B"))]},
            {"name":"UFC Wanted","date":"2026-11-21T15:00Z","competitions":[
              \(first),\(first),\(bout("11", #","date":"2026-11-21T18:00Z""#, "E", "F"))]}]}
            """
        let card = try XCTUnwrap(card(text, "UFC Wanted", start: time("2026-11-21T18:00Z")))
        XCTAssertEqual(card.bouts.count, 2)
        XCTAssertEqual(card.start, time("2026-11-21T18:00Z"))
        XCTAssertEqual(card.prelimsStart, time("2026-11-21T15:00Z"))
        XCTAssertNil(self.card(text, "Nothing"))
        // Not one of Android's checks: the start alone picks the first event within 18 hours.
        XCTAssertEqual(self.card(text, "Nothing", start: time("2026-11-22T06:00Z"))?.bouts.map(\.id), ["10", "11"])
    }

    // MARK: - FightReplayOrderTest

    func testYearAndEventNumberOrderReplaysThatHaveNoAddedTime() {
        let sorted = titles([
            replay("UFC 289: Hill vs. Brook (2023)"),
            replay("UFC 326: Lake vs. Field (2026)"),
            replay("UFC Fight Night 293: Frost-Rivers vs. Hill (2026)"),
            replay("UFC 327: Someone vs. Other (2026)"),
        ])
        // By number whatever the series: only the added time would know that Fight Night 293 is the newest.
        XCTAssertEqual(sorted, [
            "UFC 327: Someone vs. Other (2026)",
            "UFC 326: Lake vs. Field (2026)",
            "UFC Fight Night 293: Frost-Rivers vs. Hill (2026)",
            "UFC 289: Hill vs. Brook (2023)",
        ])
    }

    func testATrailingYearWithoutParenthesesCountsAndWWE2026BeatsAnOtherShowOf2025() {
        let folder = "Replays · WWE · Alpha TV"
        let older = "Harbour Brawl: Open Door 2025 - Zero Hour - 2025", newer = "WWE Crown Jewel 2026 (2026)"
        XCTAssertEqual(titles([replay(older, in: folder), replay(newer, in: folder)], [.wwe]), [newer, older])
        XCTAssertEqual(FightReplayTitle(older).year, 2025)
        XCTAssertEqual(FightReplayTitle(newer).year, 2026)
        XCTAssertEqual(FightReplayTitle("UFC Fight Night 293: Frost-Rivers vs. Hill (2026)").eventNumber, 293)
        XCTAssertEqual(FightReplayTitle("UFC 289: Hill vs. Brook (2023)").eventNumber, 289)
    }

    func testAddedTimeComesFirstAndAMissingOneSortsLast() {
        let sorted = titles([replay("UFC 400 (2030)"), replay("UFC 289 (2023)", added: 2000), replay("UFC 100 (2016)", added: 1000)])
        XCTAssertEqual(sorted, ["UFC 289 (2023)", "UFC 100 (2016)", "UFC 400 (2030)"])
    }

    // MARK: - FightReplayLimitTest

    func testTheNewestTitleSurvivesThePerCategoryCutHoweverTheProviderListsThem() {
        let older = (100..<140).map { replay("UFC \($0): A vs. B (2024)") }
        let sorted = titles(older + [replay("UFC 334: Stone vs. Marsh (2026)")])
        XCTAssertEqual(sorted.count, 30)
        XCTAssertEqual(sorted.first, "UFC 334: Stone vs. Marsh (2026)")
    }

    func testEachCategoryIsCutOnItsOwn() {
        let replays = (1...5).map { replay("UFC \($0) (2026)") }
            + (1...5).map { replay("PFL \($0) (2026)", in: "Replays · PFL/Bellator · Alpha TV") }
        XCTAssertEqual(
            titles(replays, [.ufc, .pflBellator], limit: 2),
            ["UFC 5 (2026)", "UFC 4 (2026)", "PFL 5 (2026)", "PFL 4 (2026)"]
        )
    }

    // MARK: - FightReplayDedupeTest

    private var alpha293: FightReplay<String> { replay("UFC Fight Night 293: Frost-Rivers vs. Hill (2026)", added: 1008) }
    private var beta293: FightReplay<String> { replay("UFC Fight Night 293: Frost-Rivers vs. Hill - 2026", added: 1009, in: beta) }
    private var alpha289: FightReplay<String> { replay("UFC 289: Hill vs. Brook (2023)", added: 1001) }
    private var beta289: FightReplay<String> { replay("UFC 289: Hill vs. Brook (2023)", added: 1013, in: beta) }

    func testTheYearSuffixFormsShareOneDedupeKey() {
        XCTAssertEqual(SportsReplayYear.eventKey(of: alpha293.title), SportsReplayYear.eventKey(of: beta293.title))
        let key = SportsReplayYear.eventKey(of: "Nováček (2026)")
        XCTAssertEqual(key, "novacek")
        XCTAssertEqual(SportsReplayYear.eventKey(of: "NOVÁČEK - 2026"), key)
        XCTAssertEqual(SportsReplayYear.eventKey(of: "Nováček 2026"), key)
        XCTAssertEqual(SportsReplayYear.eventKey(of: "Novacek - 2026"), key)
    }

    func testTheFirstNamesCopyIsKeptEvenWhenTheOtherIsNewer() {
        let kept = FightReplay.list([beta293, beta289, alpha289, alpha293], categories: [.ufc])
        XCTAssertEqual(kept.count, 2)
        XCTAssertTrue(kept.allSatisfy { $0.rank.source == 0 })
    }

    func testWithTheFirstNamesCopiesKeptUFC289SortsBelowFightNight293() {
        XCTAssertEqual(titles([beta289, alpha289, beta293, alpha293]), [alpha293.title, alpha289.title])
    }

    func testTheAccountLabelNamesTheAccountAFolderCameFrom() {
        XCTAssertEqual(order.sourceLabel(ofFolder: "Replays · Fighting - All Time · Beta TV New"), "Beta TV")
        XCTAssertEqual(order.sourceLabel(ofFolder: "Replays · UFC · Alpha TV"), "Alpha TV")
        XCTAssertNil(order.sourceLabel(ofFolder: "UFC Replays"))
    }

    // MARK: - FightReplayAccountOrderTest

    private var twoAccounts: [FightReplay<String>] {
        [
            replay("UFC 079: Old Days (2007)", added: 9000, in: beta),
            replay("ONE Fight Night 42 (2026)", added: 9500, in: beta),
            replay("UFC 327: A vs. B (2026)", added: 1000),
            replay("UFC Fight Night 293: C vs. D (2026)", added: 2000),
        ]
    }

    func testTheFirstNamesRowsComeBeforeNewerOnesNewestFirstInsideEachAccount() {
        XCTAssertEqual(titles(twoAccounts), [
            "UFC Fight Night 293: C vs. D (2026)", "UFC 327: A vs. B (2026)",
            "ONE Fight Night 42 (2026)", "UFC 079: Old Days (2007)",
        ])
    }

    func testThePerCategoryCutKeepsTheFirstNamesRowsFirst() {
        XCTAssertEqual(titles(twoAccounts, limit: 2), ["UFC Fight Night 293: C vs. D (2026)", "UFC 327: A vs. B (2026)"])
    }

    // MARK: - Several categories

    func testSeveralCategoriesAreSortedAgainBySourceThenNewest() {
        let pfl = "Replays · PFL/Bellator · Alpha TV"
        let replays = [
            replay("UFC 300", added: 100), replay("UFC 301", added: 300), replay("UFC 302", added: 900, in: beta),
            replay("PFL 5", added: 200, in: pfl), replay("PFL 6", added: 400, in: pfl),
        ]
        let listed = FightReplay.list(replays, categories: [.ufc, .pflBellator])
        XCTAssertEqual(listed.map(\.title), ["UFC 301", "UFC 300", "UFC 302", "PFL 6", "PFL 5"])
        let all = FightReplay.newestFirst(listed)
        XCTAssertEqual(all.map(\.title), ["PFL 6", "UFC 301", "PFL 5", "UFC 300", "UFC 302"])
        // The page sorts once and filters after that.
        XCTAssertEqual(all.filter { $0.category == .ufc }, FightReplay.newestFirst(listed.filter { $0.category == .ufc }))
    }
}
