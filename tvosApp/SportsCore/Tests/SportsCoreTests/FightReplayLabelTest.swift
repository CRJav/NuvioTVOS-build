import XCTest
@testable import SportsCore

/// What a fight replay is called while scores are hidden. All fighters are made up.
final class FightReplayLabelTest: XCTestCase {
    private let added = ESPNSportsFeed.date(from: "2026-11-22T03:00Z")!
    /// The day `added` falls on in `zone`.
    private let addedDay = SportsDay(year: 2026, month: 11, day: 21)
    private let zone = TimeZone(identifier: "America/New_York")!
    private let ufc = "UFC Replays", boxing = "Boxing Replays", wwe = "WWE Replays"

    private func label(
        _ title: String, in folder: String, cards: [FightCard] = [], added: Date?? = .none, showsAllScores: Bool = false
    ) -> FightReplayLabel {
        FightReplay(
            id: title, title: title, added: added ?? self.added, folderName: folder, order: SportsReplayOrder(providerNames: [])
        )!.label(showsAllScores: showsAllScores, cards: cards, zone: zone)
    }

    private func named(
        _ event: String?, _ red: String? = nil, _ blue: String? = nil, _ parts: [FightReplayPart] = [], date: SportsDay? = nil
    ) -> FightReplayLabel {
        let fighters = red.flatMap { red in blue.map { FightReplayLabel.Fighters(red: red, blue: $0) } }
        return .named(event: event, fighters: fighters, parts: parts, date: date)
    }

    private func card(_ name: String, _ red: String = "Ray Stone", _ blue: String = "Lee Marsh") -> FightCard {
        let bout = FightBout(id: "1", start: added, red: Fighter(id: "1", name: red), blue: Fighter(id: "2", name: blue))
        return FightCard(leagueKey: "mma/ufc", name: name, start: added - 3600, bouts: [bout])
    }

    func testShownScoresGiveTheTitleAsSent() {
        let title = "Stone vs Marsh - Stone wins by KO"
        XCTAssertEqual(label(title, in: boxing, showsAllScores: true), .title(title))
    }

    // MARK: Two fighters

    func testBothFightersAreReadWithTheEvent() {
        let titles: [(String, String, FightReplayLabel)] = [
            ("UFC 289: Hill vs. Brook (2023)", ufc, named("UFC 289", "Hill", "Brook")),
            ("UFC 289 - Ray Stone v Lee Marsh - Main Card 1080p", ufc, named("UFC 289", "Ray Stone", "Lee Marsh", [.mainCard])),
            ("UFC 079 Stone vs Marsh Early Prelims", ufc, named("UFC 79", "Stone", "Marsh", [.earlyPrelims])),
            ("UFC Fight Night 293: Frost-Rivers vs. Hill (2026)", ufc, named("UFC Fight Night 293", "Frost-Rivers", "Hill")),
            ("UFC Fight Night: Frost vs. Hill", ufc, named("UFC Fight Night", "Frost", "Hill")),
            ("Ray Stone Jr. vs Óscar de la Nováček Full Fight HD", boxing, .category(.boxing, parts: [], date: addedDay)),
            ("Ray Stone Jr. VS. Van der Marsh Full Fight HD", boxing, named(nil, "Ray Stone Jr.", "Van der Marsh")),
            ("J. O'Stone v. Nováček II (Part 2)", boxing, named(nil, "J. O'Stone", "Nováček II", [.part(2)])),
            ("2026-11-14 Stone vs Marsh 4K Replay", boxing, named(nil, "Stone", "Marsh")),
            ("Stone vs Marsh 14th November 2026", boxing, named(nil, "Stone", "Marsh")),
            ("WWE RAW #1725 Stone vs Marsh", wwe, named("WWE Raw #1725", "Stone", "Marsh")),
        ]
        for (title, folder, expected) in titles { XCTAssertEqual(label(title, in: folder), expected, title) }
    }

    /// A result anywhere in the title, in many forms: either only the names are read, or not even they.
    func testNoWordOfAResultIsEverInTheName() {
        let results = [
            "Stone wins by KO", "Stone Wins", "STONE BEATS MARSH", "Marsh KO'd in Round 3", "Marsh K.O.", "TKO", "Stone def. Marsh",
            "Stone Submission Victory", "Shocking Upset", "And New Champion", "Stone Retains Title", "Split Decision", "Draw",
            "Stone Stops Marsh", "Marsh Knocked Out", "W", "Stone's Night", "Crazy Ending", "Result", "Stone", "2-1", "wins!",
            "New Champ Ray Stone", "Full Fight Stone Wins", "HD Marsh Loses", "UFC 5 Round War", "Marsh Stunned",
            "UD", "SD", "Slept", "Sleeper", "Flattened", "Forfeit", "Overturned", "Avenged", "Trilogy", "Repeat", "Outclasses", "Ruthless",
        ]
        let spoiled = results.flatMap { result in
            [
                "Stone vs Marsh \(result)", "Stone vs Marsh - \(result)", "Stone vs Marsh: \(result)", "Stone vs Marsh (\(result))",
                "Stone vs Marsh | \(result)", "Stone vs Marsh, \(result)", "Stone vs Marsh. \(result)", "Stone vs Marsh- \(result)",
                "Stone vs Marsh-\(result)", "\(result) Stone vs Marsh", "\(result) - Stone vs Marsh", "\(result): Stone vs Marsh",
                "Stone \(result) vs Marsh", "Stone (\(result)) vs Marsh", "Stone vs \(result) Marsh", "UFC 289 \(result) Stone vs Marsh",
                "UFC 289 Stone vs Marsh \(result)", "UFC 289: \(result)", "UFC 289 \(result)", "\(result)", "\(result) (2026)",
                "Stone vs Marsh 2026 \(result)", "Stone vs Marsh Full Fight \(result)", "Main Card Stone vs Marsh \(result)",
            ]
        }
        let pair = FightReplayLabel.Fighters(red: "Stone", blue: "Marsh")
        for title in spoiled {
            for folder in [ufc, boxing, wwe, "ONE FC Replays"] {
                switch label(title, in: folder) {
                case .title: XCTFail(title)
                case .named(let event, let fighters, let parts, _):
                    XCTAssertTrue([nil, "UFC 289"].contains(event), "\(title): \(event ?? "")")
                    XCTAssertTrue([nil, pair].contains(fighters), "\(title): \(String(describing: fighters))")
                    XCTAssertTrue([[], [.mainCard]].contains(parts), title)
                case .category(_, let parts, let date):
                    XCTAssertTrue([[], [.mainCard]].contains(parts), title)
                    XCTAssertEqual(date, addedDay, title)
                }
            }
        }
        // And what is clearly apart does not cost the names.
        XCTAssertEqual(label("Stone vs Marsh - Stone wins by KO", in: boxing), named(nil, "Stone", "Marsh"))
        XCTAssertEqual(label("Stone wins by KO | Stone vs Marsh", in: boxing), named(nil, "Stone", "Marsh"))
    }

    func testWhatIsNoClearPairGivesNoFighters() {
        let titles = [
            "Stone vs", "vs Marsh", "stone vs marsh", "Stone vs Marsh vs Hill", "Stone vs Stone", "Ray Stone vs Lee Stone",
            "Stone vs The Great Big Marsh", "Stone & Hill vs Marsh & Brook", "Stone vs Marsh 2", "Stone W vs Marsh L", "Stone vs De La",
        ]
        for title in titles {
            XCTAssertEqual(label(title, in: boxing), .category(.boxing, parts: [], date: addedDay), title)
        }
    }

    // MARK: A card

    func testACardGivesItsName() {
        let night = card("UFC Fight Night: Stone vs. Marsh")
        XCTAssertEqual(
            label("UFC stone marsh Prelims", in: ufc, cards: [card("UFC 300: Hill vs. Brook", "Hill", "Brook"), night]),
            named(night.name, nil, nil, [.prelims])
        )
        XCTAssertEqual(label("UFC Fight Night Stone wins", in: ufc, cards: [night]), named(night.name))
    }

    func testANumberedEventOnlyTakesACardOfThatNumber() {
        let new = card("UFC 334: Stone vs. Marsh 2")
        let old = "UFC 289 stone beats marsh"
        XCTAssertTrue(new.matches(replayTitle: old, added: added), "the same two fighters")
        XCTAssertEqual(label(old, in: ufc, cards: [new]), named("UFC 289"))
        XCTAssertEqual(label("UFC 334 stone beats marsh", in: ufc, cards: [new]), named(new.name))
        XCTAssertEqual(label("UFC 33 stone beats marsh", in: ufc, cards: [new]), named("UFC 33"))
    }

    // MARK: An event

    func testEventsWithANumberNeedNoDate() {
        let titles: [(String, String, String)] = [
            ("UFC 289 (2023)", ufc, "UFC 289"), ("ufc fight night 293", ufc, "UFC Fight Night 293"),
            ("UFC on ESPN 60", ufc, "UFC on ESPN 60"), ("ONE Friday Fights 101", "ONE Friday Fights", "ONE Friday Fights 101"),
            ("ONE 170", "ONE FC Replays", "ONE 170"), ("ONE Championship 170", "ONE FC Replays", "ONE 170"),
            ("BKFC 70", "BKFC Replays", "BKFC 70"), ("PFL 5 (2026)", "PFL/Bellator Replays", "PFL 5"),
            ("Bellator MMA 300", "PFL/Bellator Replays", "Bellator 300"), ("WWE RAW #1725", wwe, "WWE Raw #1725"),
            ("WWE 2026-06-15 RAW #1725 (2026)", wwe, "WWE Raw #1725"), ("SmackDown 1400", wwe, "WWE SmackDown #1400"),
            ("WrestleMania 42 (2026)", wwe, "WWE WrestleMania 42"),
        ]
        for (title, folder, event) in titles { XCTAssertEqual(label(title, in: folder), named(event), title) }
        XCTAssertEqual(label("WWE WrestleMania 42 Night 2", in: wwe), named("WWE WrestleMania 42", nil, nil, [.night(2)]))
        XCTAssertEqual(label("WWE WrestleMania 42 Night One", in: wwe), named("WWE WrestleMania 42", nil, nil, [.night(1)]))
    }

    func testAShowWithoutANumberHasItsDateOrYear() {
        let june = SportsDay(year: 2026, month: 6, day: 15)
        XCTAssertEqual(label("WWE 2026-06-15 RAW (2026)", in: wwe), named("WWE Raw", date: june))
        XCTAssertEqual(label("WWE RAW 2026", in: wwe), named("WWE Raw", date: addedDay))
        XCTAssertEqual(label("Saturday Night’s Main Event", in: wwe), named("WWE Saturday Night's Main Event", date: addedDay))
        XCTAssertEqual(label("UFC Fight Night", in: ufc), named("UFC Fight Night", date: addedDay))
        XCTAssertEqual(label("UFC Fight Night 5 round war", in: ufc), named("UFC Fight Night", date: addedDay))
        XCTAssertEqual(label("WWE Crown Jewel 2026 (2026)", in: wwe), named("WWE Crown Jewel 2026"))
        XCTAssertEqual(label("Royal Rumble - Stone wins - 2026", in: wwe), named("WWE Royal Rumble 2026"))
        XCTAssertEqual(label("Royal Rumble", in: wwe), named("WWE Royal Rumble", date: addedDay))
    }

    // MARK: Nothing known

    func testTheLastResortIsTheCategoryAndADate() {
        XCTAssertEqual(
            label("Stone KO 2026-11-14 Main Card Part 2", in: boxing),
            .category(.boxing, parts: [.mainCard, .part(2)], date: SportsDay(year: 2026, month: 11, day: 14))
        )
        XCTAssertEqual(label("Big upset 2026-02-30", in: boxing), .category(.boxing, parts: [], date: addedDay), "no such day")
        XCTAssertEqual(label("Round One 3", in: "ONE FC Replays"), .category(.oneFC, parts: [], date: addedDay))
        XCTAssertEqual(label("Big upset", in: boxing, added: .some(nil)), .category(.boxing, parts: [], date: nil))
        XCTAssertEqual(label("", in: ufc), .category(.ufc, parts: [], date: addedDay))
    }
}
