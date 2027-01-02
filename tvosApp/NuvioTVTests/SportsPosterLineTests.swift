import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T10: what a poster of the start page says of its sport, and its logo. All teams are made up.
final class SportsPosterLineTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_795_000_000)

    private func game(_ state: SportsGameState) -> SportsGame {
        SportsGame(id: "1", eventID: "1", leagueKey: "football/nfl", title: "Otters at Herons", start: date, state: state)
    }

    private func mark(failed: Bool, read: Bool) -> SportsReadMark {
        SportsReadMark(source: .league("football/nfl"), readAt: read ? date : nil, failed: failed, holdsActiveGames: false)
    }

    private func line(_ marks: [SportsReadMark]) -> SportsPosterLine { SportsPosterLine(SportsPosterNext(marks: marks)) }

    func testAGameAndAnEvent() {
        XCTAssertEqual(SportsPosterLine(SportsPosterNext(next: .game(game(.live)))), .live(game(.live)))
        XCTAssertEqual(SportsPosterLine(SportsPosterNext(next: .game(game(.scheduled)))), .game(game(.scheduled)))
        XCTAssertEqual(
            SportsPosterLine(SportsPosterNext(next: .event(title: "Card", start: date, isTimeKnown: false))),
            .event(title: "Card", start: date, isTimeKnown: false)
        )
    }

    func testNoGamesOnlyAfterAnAnswer() {
        XCTAssertEqual(SportsPosterLine(nil), .empty)
        XCTAssertEqual(line([]), .empty)
        XCTAssertEqual(line([mark(failed: false, read: false)]), .empty, "cancelled")
        XCTAssertEqual(line([mark(failed: true, read: false), mark(failed: true, read: true)]), .empty)
        XCTAssertEqual(line([mark(failed: true, read: false), mark(failed: false, read: true)]), .empty)
        XCTAssertEqual(line([mark(failed: false, read: true), mark(failed: false, read: true)]), .noGames)
    }

    // MARK: The game on the large card

    private func game(
        _ id: String, _ state: SportsGameState, league: String = "football/nfl", hours: TimeInterval = 0
    ) -> SportsGame {
        SportsGame(
            id: id, eventID: id, leagueKey: league, title: "Otters at Herons", start: date.addingTimeInterval(hours * 3600),
            state: state
        )
    }

    /// As the reader brings it: `games[0]` is the one it chose.
    private func line(_ games: [SportsGame], without id: String?, starred: Set<String> = []) -> SportsPosterLine {
        SportsPosterLine(
            SportsPosterNext(next: games.first.map { .game($0) }, games: games, marks: [mark(failed: false, read: true)]),
            without: id, starredSoccer: starred
        )
    }

    func testTheNextGameTakesThePlaceOfTheLargeCards() {
        let a = game("a", .live), b = game("b", .live), late = game("c", .scheduled, hours: 5), soon = game("d", .scheduled, hours: 2)
        XCTAssertEqual(line([a, late, b], without: "a"), .live(b), "another live one comes first")
        XCTAssertEqual(line([a, late, soon], without: "a"), .game(soon), "the earliest to come")
    }

    func testWithoutAnotherGameTheSportStandsAlone() {
        XCTAssertEqual(line([game("a", .live)], without: "a"), .empty)
        XCTAssertEqual(line([game("a", .live), game("b", .finished)], without: "a"), .empty)
    }

    func testThePosterFollowsTheLargeCard() {
        let a = game("a", .live), b = game("b", .live)
        XCTAssertEqual(line([a, b], without: "a"), .live(b))
        XCTAssertEqual(line([a, b], without: "b"), .live(a))
        XCTAssertEqual(line([a, b], without: nil), .live(a))
    }

    /// The league comes before the state, as in the reader.
    func testSoccerKeepsTheOrderOfItsLeagues() {
        let card = game("a", .live, league: "soccer/usa.1")
        let first = game("b", .scheduled, league: "soccer/mex.1", hours: 3), second = game("c", .live, league: "soccer/eng.1")
        XCTAssertEqual(line([card, second, first], without: "a"), .game(first))
        XCTAssertEqual(line([card, second, first], without: "a", starred: ["soccer/eng.1"]), .live(second))
    }

    func testACardOfAnotherSportChangesNothing() {
        let games = [game("a", .live), game("b", .live)]
        XCTAssertEqual(line(games, without: "other"), .live(games[0]))
        XCTAssertEqual(SportsPosterLine(SportsPosterNext(marks: [mark(failed: false, read: true)]), without: "a"), .noGames)
        XCTAssertEqual(SportsPosterLine(nil, without: "a"), .empty)
    }

    // MARK: A later day, when the large card has the day's only game

    private let feed = SportsFeedFake()

    private func path(_ day: String) -> String { "football/nfl/scoreboard?dates=202611\(day)" }

    /// What the poster shows, read while the large card has the game `id`.
    private func read(_ reader: SportsFeedReader, without id: String?) async throws -> SportsPosterLine {
        let poster = try XCTUnwrap(SportsPoster.poster(forKey: "nfl"))
        let next = await reader.posterNext(
            poster, starredSoccer: [], zone: TimeZone(identifier: "America/New_York")!
        ) { id }
        return SportsPosterLine(next, without: id)
    }

    private func id(_ line: SportsPosterLine) -> String? {
        switch line {
        case .live(let game), .game(let game): game.id
        default: nil
        }
    }

    /// Game `a` is on today, the 21st; the 22nd has none and the 23rd has `b`.
    private func setUpFeed() -> SportsFeedReader {
        feed[path("21")] = SportsFeedText.games(SportsFeedText.game("a", .live, "2026-11-21T19:00Z"))
        feed[path("22")] = SportsFeedText.games()
        feed[path("23")] = SportsFeedText.games(SportsFeedText.game("b", .scheduled, "2026-11-23T19:00Z"))
        return feed.makeReader()
    }

    func testTheGameOfALaterDay() async throws {
        let reader = setUpFeed()
        let shown = try await read(reader, without: "a")
        XCTAssertEqual(id(shown), "b")
        XCTAssertEqual(feed.takeAsked(), [path("21"), path("22"), path("23")])
        feed.now += 60
        let again = try await read(reader, without: "a")
        XCTAssertEqual(id(again), "b")
        XCTAssertEqual(feed.asked, [path("21")], "the days without a live game are an hour old at most")
    }

    func testNoLaterDayIsReadForAnyOtherReason() async throws {
        let reader = setUpFeed()
        for card in [nil, "other"] {
            let shown = try await read(reader, without: card)
            XCTAssertEqual(id(shown), "a")
        }
        XCTAssertEqual(feed.takeAsked(), [path("21")])
        feed[path("21")] = SportsFeedText.games(
            SportsFeedText.game("a", .live, "2026-11-21T19:00Z"), SportsFeedText.game("c", .scheduled, "2026-11-21T23:00Z")
        )
        feed.now += 60
        let sameDay = try await read(reader, without: "a")
        XCTAssertEqual(id(sameDay), "c")
        XCTAssertEqual(feed.asked, [path("21")])
    }

    func testNoGameOnAnyLaterDay() async throws {
        let reader = setUpFeed()
        let days = SportsFixtureFilter.all.feedDays(now: feed.now, zone: TimeZone(identifier: "America/New_York")!)
        for day in days.dropFirst() { feed["football/nfl/scoreboard?dates=\(day)"] = SportsFeedText.games() }
        let shown = try await read(reader, without: "a")
        XCTAssertEqual(shown, .empty)
        XCTAssertEqual(feed.asked, days.map { "football/nfl/scoreboard?dates=\($0)" }, "no day past those it may read")
    }

    func testAFailedLaterDayEndsTheSearch() async throws {
        let reader = setUpFeed()
        feed[path("22")] = nil
        let shown = try await read(reader, without: "a")
        XCTAssertEqual(shown, .empty)
        XCTAssertEqual(feed.asked, [path("21"), path("22")])
        feed[path("22")] = SportsFeedText.games()
        let again = try await read(reader, without: "a")
        XCTAssertEqual(id(again), "b")
    }

    func testTheLargeCardsGameEnds() async throws {
        let reader = setUpFeed()
        _ = try await read(reader, without: "a")
        feed[path("21")] = SportsFeedText.games(SportsFeedText.game("a", .finished, "2026-11-21T19:00Z"))
        feed.now += 60
        for card in ["a", nil] {
            let shown = try await read(reader, without: card)
            XCTAssertEqual(id(shown), "b")
        }
    }

    // MARK: Logos

    func testLogos() {
        let pictures = SportsPoster.all.compactMap { poster in
            SportsPosterPicture(posterKey: poster.key).map { (key: poster.key, picture: $0) }
        }
        XCTAssertEqual(pictures.map(\.key), ["nfl", "cfb", "nba", "mlb", "nhl", "f1"], "Fútbol shows a ball")
        XCTAssertEqual(pictures.filter(\.picture.hasPlate).map(\.key), ["f1"])
        XCTAssertEqual(
            SportsPosterPicture(posterKey: "nhl")?.url.absoluteString,
            "https://a.espncdn.com/i/teamlogos/leagues/500/nhl.png"
        )
    }

    /// The "26 LEAGUES" on the page of Fútbol is a fixed text.
    func testTheNumberOfSoccerLeagues() {
        XCTAssertEqual(SportsPoster.poster(forKey: "futbol")?.leagueKeys.count, 26)
    }
}
