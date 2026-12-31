import XCTest
@testable import NuvioTV

/// 2.5 T11: the grid behind "See all" and "Browse all": which films stand where, and how few of them are in memory.
@MainActor final class LiveTVGlassFilmGridTests: XCTestCase {
    private var profile: FilmTestProfile!
    private let source = UUID()

    override func setUp() async throws {
        profile = FilmTestProfile()
        addTeardownBlock { @MainActor [profile = profile!] in profile.remove() }
    }

    private func model(_ filter: IPTVFilmRowFilter? = nil) -> LiveTVGlassFilmGridModel {
        LiveTVGlassFilmGridModel(profileID: profile.id, sourceID: source, filter: filter, store: profile.store)
    }

    /// Films "0", "1" and so on, by title in that order and by year the other way round.
    private func install(_ numbers: some Sequence<Int>, listed: Int = 0) throws {
        let builder = try profile.store.makeBuilder(profileID: profile.id, sourceID: source)
        for number in numbers {
            try builder.add(.film(IPTVFilmEntry(
                streamID: "\(number)", tmdbID: "\(number)", name: "Lantern \(1_000_000 + number)", year: 1900 + number / 2_000,
                containerExtension: "mkv"
            )))
            if listed > 0 {
                try builder.add(.filmCategories(streamID: "\(number)", [number < listed ? 1 : 2]))
                try builder.add(.tmdb(id: "\(number)", IPTVFilmTMDBEntry(
                    originalLanguage: "en", genreIDs: [], rating: nil, popularity: Double(number + 1)
                )))
            }
        }
        if listed > 0 {
            try builder.add(.category(id: 1, name: "25 Current Most Popular Movies (May)"))
            try builder.add(.category(id: 2, name: "Drama"))
        }
        _ = try builder.finish(state: IPTVFilmStoreState(lastSuccessMs: 1, origin: "a"))
        _ = try profile.store.install(builder, profileID: profile.id, sourceID: source) { true }
    }

    /// Goes to a place as the grid does and waits for its film.
    private func film(_ position: Int, _ model: LiveTVGlassFilmGridModel) async -> String? {
        model.show(position)
        await waitUntil("film \(position)") { model.film(at: position) != nil }
        return model.film(at: position)?.streamID
    }

    func testNoListAndNoFilmOfTheRowAreEmpty() async throws {
        let none = model()
        none.start()
        XCTAssertEqual(none.state, .loading)
        await waitUntil("empty") { none.state == .empty }
        try install(0..<3, listed: 1)
        let other = model(.categories([99], englishPopularOnly: false))
        other.start()
        await waitUntil("empty") { other.state == .empty }
        other.show(0)
        other.toggleSort()
        XCTAssertNil(other.film(at: 0))
    }

    func testAListInstalledWhileTheGridIsOpenShowsNoFilmTwice() async throws {
        try install(0..<1_000)
        let model = model()
        model.start()
        await waitUntil("films") { model.state == .films(1_000) }
        XCTAssertEqual(model.film(at: 0)?.streamID, "0")
        XCTAssertNil(model.film(at: 300))
        try install((0..<1_400).reversed())
        var shown: [String?] = []
        for position in 0..<1_000 { guard let next = await film(position, model) else { return }; shown.append(next) }
        XCTAssertEqual(shown, (0..<1_000).map { "\($0)" })
        XCTAssertNil(model.film(at: 1_000))
        XCTAssertEqual(model.state, .films(1_000))
        model.start()
        await settle()
        XCTAssertEqual(model.state, .films(1_000))
    }

    /// 150 listed, then 850 others: the first page holds the end of the one and the start of the other.
    func testPopularNowGoesOnOverItsTwoQuestions() async throws {
        try install(0..<1_000, listed: 150)
        let rows = try XCTUnwrap(LiveTVGlassFilmRowsModel.rows(store: profile.store, profileID: profile.id, sourceID: source))
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.filter, .popularNow(primaryCategoryID: 1))
        let model = model(row.filter)
        model.start()
        await waitUntil("films") { model.state == .films(1_000) }
        XCTAssertEqual((0..<30).map { model.film(at: $0) }, row.items)
        var shown: [String?] = []
        for position in 0..<1_000 { guard let next = await film(position, model) else { return }; shown.append(next) }
        XCTAssertEqual(shown, ((0..<150).reversed() + (150..<1_000).reversed()).map { "\($0)" })
        XCTAssertFalse(model.canSort)
        model.toggleSort()
        XCTAssertEqual(model.sort, .titleAZ)
    }

    func testAnotherSortDropsLatePages() async throws {
        try install(0..<9_000)
        let model = model()
        model.start()
        await waitUntil("films") { model.state == .films(9_000) }
        // Asked for, and the sort changes before it is there. Its page is near the top, so only the sort keeps it out.
        model.show(1_000)
        model.toggleSort()
        XCTAssertEqual(model.sort, .newestYear)
        XCTAssertTrue(model.pages.isEmpty)
        await waitUntil("the first page") { model.film(at: 0) != nil }
        await settle()
        XCTAssertEqual(model.film(at: 0)?.streamID, "8000", "the newest year, then by title")
        XCTAssertEqual(model.pages.keys.sorted(), [0])
        // There and back again at once: only the last one counts.
        model.toggleSort()
        model.toggleSort()
        model.toggleSort()
        let deep = await film(5_000, model)
        XCTAssertEqual(deep, "5000")
        XCTAssertEqual(model.sort, .titleAZ)
    }

    func testAPageTheViewerHasLeftMeanwhileIsNotKept() async throws {
        try install(0..<9_000)
        let model = model()
        model.start()
        await waitUntil("films") { model.state == .films(9_000) }
        model.show(8_500)
        model.show(0)
        await settle()
        XCTAssertEqual(model.pages.keys.sorted(), [0])
    }

    func testAPageThatCannotBeReadIsAskedForAgain() async throws {
        try install(0..<9_000)
        let model = model()
        model.start()
        await waitUntil("films") { model.state == .films(9_000) }
        let folder = try XCTUnwrap(FileManager.default.subpaths(atPath: profile.folder.path)?.first { $0.hasPrefix("open/") })
        let url = profile.folder.appendingPathComponent(folder)
        let good = try Data(contentsOf: url)
        func write(_ data: Data) throws {
            let file = try FileHandle(forWritingTo: url)
            try file.write(contentsOf: data)
            try file.close()
        }
        try write(Data(repeating: 7, count: good.count))
        model.show(5_000)
        await settle()
        XCTAssertNil(model.film(at: 5_000))
        try write(good)
        let again = await film(5_001, model)
        XCTAssertEqual(again, "5001")
    }

    func testALongListNeverHoldsMoreThanThreePages() async throws {
        let count = 200_000
        try install(0..<count)
        func timed<T>(_ what: String, _ work: () throws -> T) rethrows -> T {
            let start = Date()
            defer { print("200,000 films: \(what) in \(Int(Date().timeIntervalSince(start) * 1_000_000)) microseconds") }
            return try work()
        }
        let store = profile.store
        try timed("opened, counted and the first page") {
            let snapshot = try XCTUnwrap(store.snapshot(profileID: profile.id, sourceID: source))
            XCTAssertEqual(store.count(.titleAZ(limit: nil), in: snapshot), count)
            XCTAssertEqual(store.films(.titleAZ(limit: 300), offset: 0, in: snapshot)?.count, 300)
        }
        let snapshot = try XCTUnwrap(store.snapshot(profileID: profile.id, sourceID: source))
        for question in [IPTVFilmQuestion.titleAZ(limit: 4_000), .newestYear(limit: 4_000)] {
            timed("4,000 from place 190,000, \(question)") {
                XCTAssertEqual(store.films(question, offset: 190_000, in: snapshot)?.count, 4_000)
            }
        }

        let model = model()
        model.start()
        await waitUntil("films") { model.state == .films(count) }
        var most = 0
        for position in Array(stride(from: 0, to: count, by: 97)) + Array(stride(from: count - 1, through: 0, by: -97)) {
            model.show(position)
            await waitUntil("the pages around \(position)") {
                IPTVFilmPages.toLoad(around: position, count: count).allSatisfy { model.pages[$0] != nil }
            }
            guard model.film(at: position)?.streamID == "\(position)" else { return XCTFail("\(position)") }
            most = max(most, model.pages.count)
        }
        XCTAssertEqual(most, 3)
        XCTAssertLessThanOrEqual(model.pages.values.reduce(0) { $0 + $1.count }, 12_000)
    }
}
