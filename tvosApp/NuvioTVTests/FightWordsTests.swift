import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T14: the words of a fight page, above all that no result gets into the name of a replay. All fights are made up. Not
/// named `Sports…`, as `MyTeamsSpokenTests`.
final class FightWordsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_795_291_200)
    private let day = SportsDay(year: 2026, month: 6, day: 15)

    /// As the words write a day with its year.
    private func text(_ day: SportsDay) -> String {
        SportsWords.date(of: SportsGame(
            id: "1", eventID: "1", leagueKey: "", title: "", start: day.start(in: .current), state: .finished
        ))
    }

    private func replay(_ title: String, _ folder: String = "UFC", added: Date? = nil) throws -> SportsFightReplay {
        try XCTUnwrap(FightReplay(
            id: SportsFightFilm(
                replay: SportsReplay(sourceID: UUID(), streamID: "9", containerExtension: nil), sourceLabel: "Alpha"
            ),
            title: title, added: added, folderName: folder, order: SportsReplayOrder(providerNames: ["Alpha"])
        ))
    }

    private func bout(weightClass: String? = "Lightweight") -> FightBout {
        FightBout(
            id: "b", weightClass: weightClass, start: start, red: Fighter(id: "1", name: "Ada Stone"),
            blue: Fighter(id: "2", name: "Bea Marsh"), winnerID: "1"
        )
    }

    private func card(_ name: String = "UFC 335: Stone vs Marsh", league: String = "mma/ufc") -> FightCard {
        FightCard(leagueKey: league, name: name, start: start, bouts: [bout()])
    }

    // MARK: The name of a replay

    func testEveryFormOfALabel() throws {
        // Only the package makes them.
        let read = try replay("Stone vs Marsh").label(showsAllScores: false, cards: [], zone: .current)
        guard case .named(_, let fighters?, _, _) = read else { return XCTFail("no fighters") }
        let cases: [(FightReplayLabel, String)] = [
            (.title("As it was sent"), "As it was sent"),
            (.named(event: "UFC 289", fighters: fighters, parts: [.prelims], date: nil), "UFC 289: Stone vs Marsh · Prelims"),
            (.named(event: "UFC 289", fighters: nil, parts: [], date: nil), "UFC 289"),
            (.named(event: nil, fighters: fighters, parts: [], date: nil), "Stone vs Marsh"),
            (.named(event: "WWE Raw", fighters: nil, parts: [], date: day), "WWE Raw · " + text(day)),
            (
                .named(event: "UFC 289", fighters: nil, parts: [.earlyPrelims, .mainCard, .part(2), .night(1)], date: nil),
                "UFC 289 · Early Prelims · Main Card · Part 2 · Night 1"
            ),
            (.category(.bkfc, parts: [], date: day), "BKFC · " + text(day)),
            (.category(.ufcPPV, parts: [.prelims], date: nil), "UFC PPV · Prelims"),
        ]
        for (label, expected) in cases { XCTAssertEqual(SportsWords.text(for: label), expected) }
        XCTAssertTrue(text(day).contains("15") && text(day).contains("2026"))
    }

    func testAResultNeverShowsWhileScoresAreHidden() throws {
        let titles = [
            ("UFC 289: Stone vs Marsh - Stone wins by KO", "UFC"), ("Stone defeats Marsh by submission UFC 289", "UFC"),
            ("Marsh shocks Stone in round 2", "UFC"), ("UFC 335 Stone beats Marsh", "UFC"),
            ("Stone knocks out Marsh", "Boxing"), ("WWE Raw 2026-06-15 Stone wins the title", "WWE"),
        ]
        for (title, folder) in titles {
            let replay = try replay(title, folder, added: start)
            let name = SportsWords.title(of: replay, showsAllScores: false, cards: [card()])
            let spoken = SportsWords.spoken(
                recentFight: name, source: SportsWords.source(of: replay), status: SportsWords.watchReplay
            )
            for word in ["wins", "ko", "defeats", "submission", "shocks", "round", "beats", "knocks", "title"] {
                XCTAssertFalse(spoken.lowercased().split(whereSeparator: { !$0.isLetter }).contains(Substring(word)), spoken)
            }
            XCTAssertFalse(name.isEmpty)
            XCTAssertEqual(SportsWords.title(of: replay, showsAllScores: true, cards: [card()]), title)
        }
    }

    func testAReplayOfAKnownCardHasItsName() throws {
        let replay = try replay("UFC 335 Stone beats Marsh")
        XCTAssertEqual(
            SportsWords.title(of: replay, showsAllScores: false, cards: [card()]), "UFC 335: Stone vs Marsh"
        )
    }

    // MARK: The start

    private func startText(prelims: TimeInterval?) -> String? {
        SportsWords.start(
            ofFight: start, prelims: prelims.map { start.addingTimeInterval(-$0 * 60) }, isTimeKnown: true,
            now: start.addingTimeInterval(-86_400 * 9)
        )
    }

    func testPrelimsAreNamedFrom31Minutes() throws {
        let plain = try XCTUnwrap(startText(prelims: nil))
        XCTAssertEqual(startText(prelims: 0), plain)
        XCTAssertEqual(startText(prelims: 30), plain)
        XCTAssertTrue(try XCTUnwrap(startText(prelims: 31)).hasPrefix(plain + " · Prelims "))
    }

    /// Sent as midnight UTC: it is that day in every zone.
    func testWithoutATimeOnlyTheDay() throws {
        let midnight = SportsDay(year: 2026, month: 11, day: 28).start(in: .gmt)
        let now = midnight.addingTimeInterval(-86_400 * 9)
        let text = try XCTUnwrap(SportsWords.start(ofFight: midnight, prelims: nil, isTimeKnown: false, now: now))
        XCTAssertTrue(text.contains("28"), text)
        XCTAssertFalse(text.contains(":"), text)

        let noon = SportsDay(year: 2026, month: 11, day: 27).start(in: .current).addingTimeInterval(12 * 3600)
        XCTAssertEqual(SportsWords.badge(ofFight: midnight, isTimeKnown: false, now: noon), "Tomorrow")
    }

    func testWithoutAStartNothing() {
        XCTAssertNil(SportsWords.start(ofFight: nil, prelims: nil, isTimeKnown: false, now: start))
        XCTAssertNil(SportsWords.badge(ofFight: nil, isTimeKnown: false, now: start))
    }

    func testTheBadgeGoesWithTheStart() {
        let before = start.addingTimeInterval(-20 * 60)
        XCTAssertEqual(SportsWords.badge(ofFight: start, isTimeKnown: true, now: before), "in 20 min")
        XCTAssertNil(SportsWords.badge(ofFight: start, isTimeKnown: true, now: start))
    }

    // MARK: Names and VoiceOver

    func testTheCategoriesAndOrganisations() {
        XCTAssertEqual(
            FightCategory.allCases.map { SportsWords.name(of: $0) },
            ["UFC", "UFC PPV", "PFL / Bellator", "ONE FC", "ONE Friday Fights", "BKFC", "Boxing", "WWE"]
        )
        XCTAssertEqual(SportsWords.organisation(of: card()), "UFC")
        XCTAssertEqual(SportsWords.organisation(of: card("PFL 9", league: "mma/pfl")), "PFL / Bellator")
    }

    func testVoiceOverSaysWhatIsShown() throws {
        XCTAssertEqual(
            SportsWords.spoken(fight: "Show", organisation: "WWE", mainEvent: nil, badge: nil, start: nil), "Show, WWE"
        )
        XCTAssertEqual(
            SportsWords.spoken(fight: "UFC 335", organisation: "UFC", mainEvent: bout(), badge: "Today", start: "Sat"),
            "UFC 335, Ada Stone vs Bea Marsh, UFC, Today, Sat"
        )
        XCTAssertEqual(SportsWords.spoken(bout()), "Lightweight, Ada Stone vs Bea Marsh")
        XCTAssertEqual(SportsWords.spoken(bout(weightClass: nil)), "Ada Stone vs Bea Marsh")
        XCTAssertEqual(SportsWords.source(of: try replay("UFC 289")), "UFC · Alpha")
    }
}
