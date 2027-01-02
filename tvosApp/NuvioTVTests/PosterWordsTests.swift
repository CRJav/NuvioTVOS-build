import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6.1 T11: what a poster of the start page shows and VoiceOver says of it, above all no score while scores are hidden. All
/// teams and events are made up. Not named `Sports…`, as `MyTeamsSpokenTests`.
final class PosterWordsTests: XCTestCase {
    private let now = PosterWordsTests.date(18, hour: 10)
    private let hidden = SportsScoreVisibility(showsAllScores: false)

    /// Of November 2026, on the clock of this device.
    private static func date(_ day: Int, hour: Double) -> Date {
        SportsDay(year: 2026, month: 11, day: day).start(in: .current).addingTimeInterval(hour * 3600)
    }

    private func game(
        _ start: Date, _ state: SportsGameState = .scheduled, league: String = "football/nfl", competition: String? = nil,
        isTimeConfirmed: Bool = true
    ) -> SportsGame {
        SportsGame(
            id: "1", eventID: "1", leagueKey: league, competitionName: competition, title: "Otters at Herons", start: start,
            isTimeConfirmed: isTimeConfirmed, state: state,
            competitors: [
                SportsCompetitor(teamID: "3", name: "Rivertown Otters", shortName: "Otters", isHome: false, score: "41"),
                SportsCompetitor(teamID: "4", name: "Lakeside Herons", shortName: "Herons", isHome: true, score: "38"),
            ]
        )
    }

    private func race(_ state: SportsGameState) -> SportsGame {
        SportsGame(
            id: "2", eventID: "2", leagueKey: "racing/f1", title: "Harbour Grand Prix", start: Self.date(18, hour: 15.5),
            state: state, sessionCode: "Qual"
        )
    }

    private func face(_ line: SportsPosterLine, _ visibility: SportsScoreVisibility? = nil) -> SportsPosterFace {
        SportsWords.face(of: line, visibility: visibility ?? hidden, now: now)
    }

    /// Newer systems write a narrow space before "PM".
    private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{202F}", with: " ") }

    private func spoken(_ key: String, _ face: SportsPosterFace, isStarred: Bool = false) throws -> String? {
        let poster = try XCTUnwrap(SportsPoster.poster(forKey: key))
        return plain(SportsWords.spoken(poster, face: face, isStarred: isStarred))
    }

    // MARK: Teams

    func testAGameOfToday() throws {
        let face = face(.game(game(Self.date(18, hour: 15.5))))
        XCTAssertEqual(face.teams?.first.shortName, "Otters")
        XCTAssertEqual(face.teams?.second.shortName, "Herons")
        XCTAssertEqual(plain(face.when), "Today 3:30 PM")
        XCTAssertNil(face.event)
        XCTAssertNil(face.competition, "soccer only")
        XCTAssertFalse(face.isLive)
        XCTAssertEqual(
            try spoken("nfl", face, isStarred: true), "NFL, Rivertown Otters at Lakeside Herons, Today 3:30 PM, Starred"
        )
    }

    func testAGameOfTomorrow() {
        XCTAssertEqual(plain(face(.game(game(Self.date(19, hour: 15.5)))).when), "Tomorrow 3:30 PM")
    }

    func testALaterGameHasItsDate() throws {
        let when = try XCTUnwrap(plain(face(.game(game(Self.date(28, hour: 15.5)))).when))
        XCTAssertTrue(when.hasPrefix("Sat, Nov 28") && when.hasSuffix("3:30 PM"), when)
    }

    func testWithoutAConfirmedTimeOnlyTheDay() {
        let game = game(Self.date(28, hour: 15.5), isTimeConfirmed: false)
        XCTAssertEqual(face(.game(game)).when, "Sat, Nov 28 · time TBC")
    }

    func testSoccerNamesItsCompetition() throws {
        let start = Self.date(18, hour: 15.5)
        let named = face(.game(game(start, league: "soccer/eng.1", competition: "Harbour Cup")))
        XCTAssertEqual(named.competition, "Harbour Cup")
        XCTAssertEqual(named.leagueKey, "soccer/eng.1", "its logo is the badge")
        XCTAssertEqual(
            try spoken("futbol", named), "Fútbol, Rivertown Otters at Lakeside Herons, Harbour Cup, Today 3:30 PM"
        )
        XCTAssertNil(face(.game(game(start, league: "soccer/none"))).competition)
    }

    // MARK: Live

    func testALiveGameHidesItsScore() throws {
        let face = face(.live(game(now, .live)))
        XCTAssertTrue(face.isLive)
        XCTAssertNil(face.score)
        XCTAssertNil(face.when)
        XCTAssertEqual(try spoken("nfl", face), "NFL, LIVE, Rivertown Otters at Lakeside Herons")
    }

    func testALiveGameShowsItsScoreWhenItMay() throws {
        let face = face(.live(game(now, .live)), SportsScoreVisibility(showsAllScores: true))
        XCTAssertEqual(face.score, "41 – 38")
        XCTAssertEqual(try spoken("nfl", face), "NFL, LIVE, Rivertown Otters at Lakeside Herons, 41 – 38")
    }

    // MARK: Events

    func testARace() throws {
        let coming = face(.game(race(.scheduled))), live = face(.live(race(.live)))
        XCTAssertNil(coming.teams)
        XCTAssertEqual(coming.event, "Harbour Grand Prix")
        XCTAssertEqual(try spoken("f1", coming), "F1, Harbour Grand Prix, Today 3:30 PM")
        XCTAssertEqual(try spoken("f1", live), "F1, LIVE, Harbour Grand Prix")
    }

    func testAFightWithItsTime() throws {
        let face = face(.event(title: "Stone vs Marsh", start: Self.date(19, hour: 19), isTimeKnown: true))
        XCTAssertEqual(face.event, "Stone vs Marsh")
        XCTAssertNil(face.colors, "those of the poster")
        XCTAssertEqual(try spoken("boxing", face), "Boxing, Stone vs Marsh, Tomorrow 7:00 PM")
    }

    /// Sent as midnight UTC: it is that day in every zone.
    func testAFightWithOnlyItsDay() {
        let midnight = SportsDay(year: 2026, month: 11, day: 28).start(in: .gmt)
        XCTAssertEqual(face(.event(title: "Stone vs Marsh", start: midnight, isTimeKnown: false)).when, "Sat, Nov 28")
    }

    func testAFightWithoutAStart() throws {
        let face = face(.event(title: "Stone vs Marsh", start: nil, isTimeKnown: false))
        XCTAssertNil(face.when)
        XCTAssertEqual(try spoken("boxing", face), "Boxing, Stone vs Marsh")
    }

    // MARK: The sport alone

    func testNoGames() throws {
        XCTAssertEqual(face(.noGames), SportsPosterFace(when: "No games this week"))
        XCTAssertEqual(try spoken("nhl", face(.noGames)), "NHL, No games this week")
    }

    func testNothingToSay() throws {
        XCTAssertEqual(face(.empty), SportsPosterFace())
        XCTAssertEqual(try spoken("nhl", face(.empty)), "NHL")
    }
}
