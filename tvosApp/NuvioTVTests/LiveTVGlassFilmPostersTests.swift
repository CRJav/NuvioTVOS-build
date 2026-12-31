import XCTest
@testable import NuvioTV

/// 2.5 T10: which posters are asked of TMDB, and what is remembered.
final class LiveTVGlassFilmPostersTests: XCTestCase {
    /// TMDB, the clock and the profile's settings.
    private final class World: @unchecked Sendable {
        private let lock = NSLock()
        private var state = (asked: [Int](), running: 0, most: 0, holding: false, language: String?.some("en-US"), days: 0.0)
        private var answer: @Sendable (Int) -> TmdbDetailsService.FilmPoster = { .url("https://example.com/\($0).jpg") }

        var asked: [Int] { lock.withLock { state.asked } }
        var most: Int { lock.withLock { state.most } }
        var language: String? {
            get { lock.withLock { state.language } }
            set { lock.withLock { state.language = newValue } }
        }
        var now: Date { lock.withLock { Date(timeIntervalSince1970: 1_800_000_000 + state.days * 86_400) } }
        func hold(_ on: Bool) { lock.withLock { state.holding = on } }
        func pass(days: Double) { lock.withLock { state.days += days } }
        func answers(_ new: @escaping @Sendable (Int) -> TmdbDetailsService.FilmPoster) { lock.withLock { answer = new } }

        func ask(_ id: Int) async -> TmdbDetailsService.FilmPoster {
            lock.withLock {
                state.asked.append(id)
                state.running += 1
                state.most = max(state.most, state.running)
            }
            repeat { try? await Task.sleep(nanoseconds: 2_000_000) } while lock.withLock { state.holding }
            return lock.withLock {
                state.running -= 1
                return answer(id)
            }
        }
    }

    private let world = World()
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("posters-\(UUID().uuidString).json")

    override func tearDown() {
        world.hold(false)
        try? FileManager.default.removeItem(at: file)
        super.tearDown()
    }

    private func posters(limit: Int = 5_000) -> LiveTVGlassFilmPosters {
        var parts = LiveTVGlassFilmPosters.Parts()
        parts.language = { [world] in world.language }
        parts.ask = { [world] in await world.ask($0) }
        parts.now = { [world] in world.now }
        parts.file = file
        parts.writeDelay = 0.01
        parts.limit = limit
        return LiveTVGlassFilmPosters(parts: parts)
    }

    private func waitForFile() async {
        for _ in 0..<500 where !FileManager.default.fileExists(atPath: file.path) { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    func testAFilmIsAskedForOnceAlsoAfterARestart() async {
        let first = await posters().poster(tmdbID: " 17 ")
        XCTAssertEqual(first, "https://example.com/17.jpg")
        await waitForFile()
        let second = await posters().poster(tmdbID: "17")
        XCTAssertEqual(second, first)
        XCTAssertEqual(world.asked, [17])
    }

    func testAFilmWithoutAUsableIDAsksNothing() async {
        let posters = posters()
        for id in [nil, "", "abc", "0", "-3"] as [String?] {
            let poster = await posters.poster(tmdbID: id)
            XCTAssertNil(poster)
        }
        XCTAssertEqual(world.asked, [])
    }

    func testNoPosterIsRememberedForThirtyDays() async {
        world.answers { _ in .missing }
        let posters = posters()
        for days in [0.0, 29, 2] {
            world.pass(days: days)
            let poster = await posters.poster(tmdbID: "17")
            XCTAssertNil(poster)
        }
        XCTAssertEqual(world.asked, [17, 17])
    }

    func testAFailureIsNotRemembered() async {
        world.answers { _ in .unavailable }
        let posters = posters()
        let failed = await posters.poster(tmdbID: "17")
        XCTAssertNil(failed)
        world.answers { .url("https://example.com/\($0).jpg") }
        let later = await posters.poster(tmdbID: "17")
        XCTAssertNotNil(later)
    }

    func testTheOldestGoesFirst() async {
        let posters = posters(limit: 2)
        for id in ["1", "2", "3", "2", "1"] {
            world.pass(days: 1)
            _ = await posters.poster(tmdbID: id)
        }
        XCTAssertEqual(world.asked, [1, 2, 3, 1])
    }

    func testAProfileWithoutPostersShowsNoneOfTheRememberedOnes() async {
        let posters = posters()
        _ = await posters.poster(tmdbID: "17")
        world.language = nil
        let off = await posters.poster(tmdbID: "17")
        XCTAssertNil(off)
        world.language = "de-DE"
        _ = await posters.poster(tmdbID: "17")
        XCTAssertEqual(world.asked, [17, 17], "another language has other posters")
    }

    func testFourAtOnceAndOnePerFilm() async {
        world.hold(true)
        let posters = posters()
        let cards = (0..<20).map { number in Task { await posters.poster(tmdbID: "\(number % 10 + 1)") } }
        for _ in 0..<500 where world.asked.count < 4 { try? await Task.sleep(nanoseconds: 5_000_000) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(world.asked.count, 4)
        world.hold(false)
        for card in cards {
            let poster = await card.value
            XCTAssertNotNil(poster)
        }
        XCTAssertEqual(world.asked.sorted(), Array(1...10))
        XCTAssertEqual(world.most, 4)
    }

    func testACardThatLeftBeforeItsTurnAsksNothing() async {
        world.hold(true)
        let posters = posters()
        let shown = (1...4).map { number in Task { await posters.poster(tmdbID: "\(number)") } }
        for _ in 0..<500 where world.asked.count < 4 { try? await Task.sleep(nanoseconds: 5_000_000) }
        let gone = Task { await posters.poster(tmdbID: "5") }
        try? await Task.sleep(nanoseconds: 50_000_000)
        gone.cancel()
        let none = await gone.value
        XCTAssertNil(none)
        world.hold(false)
        for card in shown { _ = await card.value }
        XCTAssertEqual(world.asked.sorted(), [1, 2, 3, 4])
    }
}
