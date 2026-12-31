import SQLite3
import XCTest
@testable import NuvioTV

/// 2.5 T6: the film store. Its answers are compared with a small in-memory one that follows the questions' description word
/// by word. All films are invented.
final class IPTVFilmStoreTests: XCTestCase {
    private struct Film {
        var id: Int64 = 0
        let streamID: String
        let title: String
        var year: Int
        var popularity: Double?
        var language: String?
        var categories: Set<Int>
        var hasTMDBData: Bool
        let normTitle: String

        init(
            streamID: String, title: String, year: Int = 2020, popularity: Double? = nil, language: String? = "en",
            categories: Set<Int> = [], hasTMDBData: Bool = true
        ) {
            self.streamID = streamID
            self.title = title
            self.year = year
            self.popularity = popularity
            self.language = language
            self.categories = categories
            self.hasTMDBData = hasTMDBData
            normTitle = IPTVFilmTitle.normalized(title)
        }

        var tmdbID: String? { hasTMDBData ? "t\(streamID)" : nil }
        var entry: IPTVFilmEntry {
            IPTVFilmEntry(streamID: streamID, tmdbID: tmdbID, name: title, year: year, containerExtension: "mkv")
        }
        var summary: IPTVFilmSummary { IPTVFilmSummary(streamID: streamID, tmdbID: tmdbID, title: title, year: year) }
        var isShown: Bool {
            hasTMDBData && IPTVFilmQuestion.isEnglishAndPopular(language: language, popularity: popularity)
        }
        var rank: Double { hasTMDBData ? popularity ?? -1 : -1 }
    }

    private var folder: URL!
    private var store: IPTVFilmStore!
    private let profile = "profile-1"
    private let source = UUID()

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("films-\(UUID().uuidString)", isDirectory: true)
        store = IPTVFilmStore(baseDirectory: folder)
    }

    override func tearDown() {
        store = nil
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    // MARK: - Helpers

    private func state(_ origin: String = "a", at ms: Int64 = 1_000) -> IPTVFilmStoreState {
        IPTVFilmStoreState(lastSuccessMs: ms, etag: "\"e\"", lastModified: "Mon", origin: origin)
    }

    private func builder(_ films: [Film], categories: [Int: String] = [:], source: UUID? = nil) throws -> IPTVFilmStoreBuilder {
        let builder = try store.makeBuilder(profileID: profile, sourceID: source ?? self.source)
        for film in films { try builder.add(.film(film.entry)) }
        // The members of a companion file come in any order.
        for film in films where !film.categories.isEmpty {
            try builder.add(.filmCategories(streamID: film.streamID, film.categories.sorted()))
        }
        for (id, name) in categories { try builder.add(.category(id: id, name: name)) }
        for film in films where film.hasTMDBData {
            try builder.add(.tmdb(id: "t\(film.streamID)", IPTVFilmTMDBEntry(
                originalLanguage: film.language, genreIDs: [], rating: nil, popularity: film.popularity
            )))
        }
        return builder
    }

    @discardableResult
    private func install(_ builder: IPTVFilmStoreBuilder, _ state: IPTVFilmStoreState? = nil, source: UUID? = nil) throws -> Int {
        let count = try builder.finish(state: state ?? self.state())
        XCTAssertTrue(try store.install(builder, profileID: profile, sourceID: source ?? self.source) { true })
        return count
    }

    private func ask(_ question: IPTVFilmQuestion) -> [IPTVFilmSummary] {
        store.answer(question, profileID: profile, sourceID: source)
    }

    private func titles() -> [String] { ask(.titleAZ(limit: 100)).map(\.title) }

    private func files() -> [String] {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return folders.flatMap {
            (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent($0).path)) ?? []
        }.sorted()
    }

    /// While a build is open: SQLite may keep a `-journal` file beside the new one until its transaction ends.
    private func filesWithoutJournal() -> [String] { files().filter { !$0.hasSuffix("-journal") } }

    private var installedFile: URL {
        get throws {
            let name = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: folder.path).first)
            return folder.appendingPathComponent(name).appendingPathComponent("\(source.uuidString.lowercased()).sqlite")
        }
    }

    private func expected(_ question: IPTVFilmQuestion, of films: [Film]) -> [IPTVFilmSummary] {
        func byPopularity(_ limit: Int?, _ isIncluded: (Film) -> Bool) -> [IPTVFilmSummary] {
            films.filter(isIncluded)
                .sorted { (-$0.rank, $0.normTitle, $0.id) < (-$1.rank, $1.normTitle, $1.id) }
                .prefix(limit ?? .max).map(\.summary)
        }
        switch question {
        case .inCategories(let ids, let isOnlyShown, let limit):
            return byPopularity(limit) { !$0.categories.isDisjoint(with: ids) && (!isOnlyShown || $0.isShown) }
        case .popularBackfill(let excluded, let hidden, let limit):
            return byPopularity(limit) { film in
                film.isShown && !(excluded.map(film.categories.contains) ?? false)
                    && (film.categories.isEmpty || !film.categories.isSubset(of: hidden))
            }
        case .titleAZ(let limit):
            return films.sorted { ($0.normTitle, $0.id) < ($1.normTitle, $1.id) }.prefix(limit ?? .max).map(\.summary)
        case .newestYear(let limit):
            return films.sorted { (-$0.year, $0.normTitle, $0.id) < (-$1.year, $1.normTitle, $1.id) }
                .prefix(limit ?? .max).map(\.summary)
        }
    }

    // MARK: - Questions

    func testEveryQuestionIsAnsweredAsDescribed() throws {
        let names = ["Paper Lanterns", "Copper Harbour", "Élan", "Quiet Meadow", "4K Amber", "Лодка", "Winter's Signal"]
        let popularities: [Double?] = [nil, 0.5, 1, 1, 42.25, 7]
        let languages: [String?] = ["en", " EN\n", "fr", nil, "en"]
        let years = [0, 1999, 2020, 2021]
        var films: [Film] = []
        for index in 0..<420 {
            var film = Film(streamID: String(9_000 - index), title: "\(names[index % 7]) \(index % 11)")
            film.id = Int64(index + 1)
            film.year = years[index % 4]
            film.popularity = popularities[index % 6]
            film.language = languages[index % 5]
            film.hasTMDBData = index % 9 != 0
            // Some films are in no category at all.
            film.categories = Set([index % 3, index % 8 + 3]).subtracting([0, 6, 7])
            films.append(film)
        }
        let categoryNames = Dictionary(uniqueKeysWithValues: (1...10).map { ($0, "Category \($0)") })
        XCTAssertEqual(try install(builder(films, categories: categoryNames)), 420)

        var questions: [IPTVFilmQuestion] = []
        for limit in [nil, 0, 1, 30, 1_000] as [Int?] {
            for ids in [[1], [2, 5], [99], [], Set(1...10)] as [Set<Int>] {
                questions += [true, false].map { .inCategories(ids, englishPopularOnly: $0, limit: limit) }
            }
            for hidden in [[], [1], [1, 4, 7], Set(1...10)] as [Set<Int>] {
                questions += [nil, 2].map { .popularBackfill(excludingCategory: $0, hiddenCategories: hidden, limit: limit) }
            }
        }
        questions += [nil, 0, 7, 420, 1_000].flatMap { [.titleAZ(limit: $0), .newestYear(limit: $0)] }
        let snapshot = try XCTUnwrap(store.snapshot(profileID: profile, sourceID: source))
        for question in questions {
            let films = expected(question, of: films)
            XCTAssertEqual(ask(question), films, "\(question)")
            // Every place of an order is one film's, ties included: read in pieces it is the same list.
            for size in [7, 50] {
                let pieces = stride(from: 0, through: films.count, by: size).map {
                    store.films(question.limited(to: min(size, films.count - $0)), offset: $0, in: snapshot) ?? []
                }
                XCTAssertEqual(pieces.flatMap { $0 }, films, "\(question)")
            }
        }
        for question in questions {
            XCTAssertEqual(store.count(question, in: snapshot), expected(question.limited(to: .max), of: films).count, "\(question)")
        }
    }

    func testAllFilmsAreReadAlongAnIndex() throws {
        try install(builder([Film(streamID: "1", title: "Amber")]))
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(try installedFile.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        for (question, index) in [(IPTVFilmQuestion.titleAZ(limit: 9), "film_by_title"), (.newestYear(limit: 9), "film_by_year")] {
            var statement: OpaquePointer?
            let sql = "EXPLAIN QUERY PLAN " + IPTVFilmQuery(question, offset: 5).sql
            XCTAssertEqual(sqlite3_prepare_v2(handle, sql, -1, &statement, nil), SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            var plan = ""
            while sqlite3_step(statement) == SQLITE_ROW { plan += String(cString: sqlite3_column_text(statement, 3)) + "\n" }
            XCTAssertTrue(plan.contains(index), plan)
            XCTAssertFalse(plan.contains("TEMP B-TREE"), plan)
        }
    }

    // MARK: - A list that stays as it was

    private func manyFilms(_ count: Int) -> [Film] {
        // Five titles and three years: every page ends inside a tie.
        (0..<count).map { Film(streamID: "\($0)", title: "Title \($0 % 5)", year: 2000 + $0 % 3, hasTMDBData: false) }
    }

    func testAListInstalledBetweenTwoPagesChangesNothing() throws {
        let films = manyFilms(1_000)
        try install(builder(films))
        for question in [IPTVFilmQuestion.titleAZ(limit: 300), .newestYear(limit: 300)] {
            let whole = ask(question.limited(to: .max))
            let snapshot = try XCTUnwrap(store.snapshot(profileID: profile, sourceID: source))
            var shown = store.films(question, offset: 0, in: snapshot) ?? []
            // The same films with other store ids, and more of them.
            try install(builder(manyFilms(1_500).reversed()))
            XCTAssertNotEqual(ask(question.limited(to: .max)).prefix(300), whole.prefix(300))
            XCTAssertEqual(store.count(question, in: snapshot), 1_000)
            for offset in stride(from: 300, to: 1_200, by: 300) { shown += store.films(question, offset: offset, in: snapshot) ?? [] }
            XCTAssertEqual(shown, whole)
            XCTAssertEqual(Set(shown.map(\.streamID)).count, 1_000)
            try install(builder(films))
        }
    }

    func testAnOpenListOutlivesItsFile() throws {
        try install(builder(manyFilms(400)))
        let whole = ask(.titleAZ(limit: nil))
        let snapshot = try XCTUnwrap(store.snapshot(profileID: profile, sourceID: source))
        XCTAssertEqual(store.films(.titleAZ(limit: 300), offset: 0, in: snapshot), Array(whole.prefix(300)))
        store.removeSource(profileID: profile, sourceID: source)
        XCTAssertEqual(store.films(.titleAZ(limit: 300), offset: 300, in: snapshot), Array(whole.suffix(100)))
        XCTAssertNil(store.snapshot(profileID: profile, sourceID: source))
    }

    func testAnOpenListDoesNotBlockTheState() throws {
        try install(builder(manyFilms(400), categories: [4: "Drama"]))
        let snapshot = try XCTUnwrap(store.snapshot(profileID: profile, sourceID: source))
        let store = store!, profile = profile, source = source
        DispatchQueue.concurrentPerform(iterations: 200) { turn in
            if turn % 2 == 0 {
                XCTAssertEqual(store.films(.newestYear(limit: 100), offset: turn, in: snapshot)?.count, 100)
            } else {
                XCTAssertTrue(store.updateState(profileID: profile, sourceID: source, lastSuccessMs: Int64(turn)))
            }
        }
        XCTAssertEqual(store.count(.titleAZ(limit: nil), in: snapshot), 400)
    }

    // Files are checked too: only Apple's SQLite refuses to read on when the file under an open list is unlinked.

    private func openCopies() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("open").path)) ?? []
    }

    func testAnOpenListHasAFileOfItsOwn() throws {
        try install(builder(manyFilms(400)))
        let whole = ask(.titleAZ(limit: nil))
        var snapshot = store.snapshot(profileID: profile, sourceID: source)
        let copies = openCopies()
        XCTAssertEqual(copies.count, 1)
        try install(builder(manyFilms(50)))
        XCTAssertEqual(openCopies(), copies)
        XCTAssertEqual(store.films(.titleAZ(limit: nil), offset: 0, in: try XCTUnwrap(snapshot)), whole)
        store.removeSource(profileID: profile, sourceID: source)
        XCTAssertEqual(openCopies(), copies)
        XCTAssertEqual(store.films(.titleAZ(limit: nil), offset: 0, in: try XCTUnwrap(snapshot)), whole)
        snapshot = nil
        XCTAssertEqual(openCopies(), [])
    }

    func testRemovalsLeaveAnOpenListReadable() throws {
        let store = store!, profile = profile
        let removals: [() -> Void] = [
            { store.removeAll() }, { store.removeProfile(profile) }, { store.prune(profileID: profile, keeping: []) }
        ]
        for (index, remove) in removals.enumerated() {
            try install(builder(manyFilms(400)))
            let whole = ask(.titleAZ(limit: nil))
            let snapshot = try XCTUnwrap(store.snapshot(profileID: profile, sourceID: source))
            remove()
            XCTAssertFalse(store.exists(profileID: profile, sourceID: source), "\(index)")
            XCTAssertEqual(files(), openCopies(), "\(index)")
            XCTAssertEqual(openCopies().count, 1, "\(index)")
            XCTAssertEqual(store.films(.titleAZ(limit: nil), offset: 0, in: snapshot), whole, "\(index)")
        }
    }

    func testACopyOfAnEarlierLaunchIsDeleted() throws {
        try install(builder([Film(streamID: "1", title: "Amber")]))
        let open = folder.appendingPathComponent("open", isDirectory: true)
        let earlier = open.appendingPathComponent("earlier-1.sqlite")
        for turn in 0..<3 {
            try FileManager.default.createDirectory(at: open, withIntermediateDirectories: true)
            try Data([1]).write(to: earlier)
            let snapshot = turn == 0 ? nil : store.snapshot(profileID: profile, sourceID: source)
            if turn == 0 { store.prune(profileID: profile, keeping: [source]) }
            if turn == 2 {
                try Data([1]).write(to: earlier)
                store.removeAll()
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: earlier.path), "\(turn)")
            XCTAssertEqual(openCopies().count, turn == 0 ? 0 : 1, "\(turn)")
            withExtendedLifetime(snapshot) {}
        }
    }

    func testADamagedFileHasNoList() throws {
        try install(builder([Film(streamID: "1", title: "Amber")]))
        try Data(repeating: 7, count: 9_000).write(to: installedFile)
        let fresh = IPTVFilmStore(baseDirectory: folder)
        XCTAssertNil(fresh.snapshot(profileID: profile, sourceID: source))
        XCTAssertFalse(fresh.exists(profileID: profile, sourceID: source))
    }

    func testCategoriesAndPopularity() throws {
        let film = Film(streamID: "1", title: "Amber", popularity: 3, categories: [2])
        try install(builder([film], categories: [12: "Drama", 2: "Comedy"]))
        XCTAssertEqual(store.categories(profileID: profile, sourceID: source), [
            IPTVFilmCategory(id: 2, name: "Comedy"), IPTVFilmCategory(id: 12, name: "Drama")
        ])
        XCTAssertTrue(store.hasPopularity(profileID: profile, sourceID: source))
    }

    func testPopularityCountsOnlyWithALanguageOnTheSameFilm() throws {
        try install(builder([
            Film(streamID: "1", title: "Amber", popularity: 3, language: nil),
            Film(streamID: "2", title: "Copper", popularity: nil, language: "en")
        ]))
        XCTAssertFalse(store.hasPopularity(profileID: profile, sourceID: source))
    }

    func testCandidatesByIDOrByTitleAndYear() throws {
        try install(builder([
            Film(streamID: "1", title: "Amber (2020)", hasTMDBData: true),
            Film(streamID: "2", title: "EN - Amber", hasTMDBData: false),
            Film(streamID: "3", title: "Amber", year: 1999, hasTMDBData: false),
            Film(streamID: "4", title: "Amber", year: 0, hasTMDBData: false),
            Film(streamID: "5", title: "Лодка", hasTMDBData: false)
        ]))
        func found(_ id: String?, _ title: String, _ year: Int?) -> [String] {
            store.candidates(
                tmdbID: id, normTitle: title, year: year, providerName: "Example", profileID: profile, sourceID: source
            ).map(\.streamID)
        }
        XCTAssertEqual(found("t1", "", nil), ["1"])
        XCTAssertEqual(found(" t1 ", "amber", 1999), ["1", "3"])
        XCTAssertEqual(found(nil, "amber", 2020), ["1", "2"])
        XCTAssertEqual(found("", "amber", 0), [])
        XCTAssertEqual(found(nil, "amber", nil), [])
        XCTAssertEqual(found(nil, "", 2020), [])
        XCTAssertEqual(
            store.candidates(
                tmdbID: "t1", normTitle: "", year: nil, providerName: "Example", profileID: profile, sourceID: source
            ),
            [IPTVFilmCandidate(
                providerID: source, streamID: "1", providerName: "Example", tmdbID: "t1", title: "Amber (2020)",
                normTitle: "amber", year: 2020, containerExtension: "mkv"
            )]
        )
    }

    func testFilmCopiesAndAccounts() throws {
        let film = Film(streamID: "1", title: "Zero \0 and \"quotes\" 🎬")
        let copies = [
            IPTVFilmCopy(accountID: 8, streamID: "80", containerExtension: "mp4", category: "Drama"),
            IPTVFilmCopy(accountID: 7, streamID: "70", containerExtension: "mkv", category: "")
        ]
        let builder = try builder([film])
        try builder.add(.account(IPTVFilmAccount(id: 7, name: "My TV", priority: 2)))
        try builder.add(.copies(streamID: "1", copies.reversed() + copies))
        try builder.add(.copies(streamID: "1", copies))
        try builder.add(.copies(streamID: "unknown", copies))
        try install(builder)
        XCTAssertEqual(store.film(streamID: "1", profileID: profile, sourceID: source), film.entry)
        XCTAssertNil(store.film(streamID: "unknown", profileID: profile, sourceID: source))
        XCTAssertEqual(store.copies(streamID: "1", profileID: profile, sourceID: source), copies)
        XCTAssertEqual(store.copies(streamID: "unknown", profileID: profile, sourceID: source), [])
        XCTAssertEqual(store.accountName(7, profileID: profile, sourceID: source), "My TV")
        XCTAssertNil(store.accountName(8, profileID: profile, sourceID: source))
    }

    func testDiscardedCopiesAndCompanionLeaveTheFilms() throws {
        let builder = try builder([Film(streamID: "1", title: "Amber", popularity: 9, categories: [1])], categories: [1: "Drama"])
        try builder.add(.account(IPTVFilmAccount(id: 7, name: "My TV", priority: 2)))
        try builder.add(.copies(streamID: "1", [
            IPTVFilmCopy(accountID: 7, streamID: "70", containerExtension: "mkv", category: "")
        ]))
        XCTAssertTrue(builder.hasCategories)
        try builder.discardCopies()
        try builder.discardCompanion()
        XCTAssertFalse(builder.hasCategories)
        try install(builder)
        XCTAssertEqual(titles(), ["Amber"])
        XCTAssertEqual(store.copies(streamID: "1", profileID: profile, sourceID: source), [])
        XCTAssertNil(store.accountName(7, profileID: profile, sourceID: source))
        XCTAssertEqual(store.categories(profileID: profile, sourceID: source), [])
        XCTAssertFalse(store.hasPopularity(profileID: profile, sourceID: source))
    }

    // MARK: - Joins

    func testTheFirstFilmOfARepeatedStreamIDWins() throws {
        XCTAssertEqual(try install(builder([
            Film(streamID: "1", title: "First"), Film(streamID: "1", title: "Second"), Film(streamID: "2", title: "Third")
        ])), 2)
        XCTAssertEqual(titles(), ["First", "Third"])
        XCTAssertEqual(store.count(profileID: profile, sourceID: source), 2)
    }

    func testCategoriesNeedAFilmAndAName() throws {
        let builder = try builder([Film(streamID: "1", title: "Amber", categories: [1, 2])], categories: [1: "Drama"])
        try builder.add(.filmCategories(streamID: "gone", [1]))
        try install(builder)
        XCTAssertEqual(ask(.inCategories([1], englishPopularOnly: false, limit: nil)).map(\.streamID), ["1"])
        XCTAssertEqual(ask(.inCategories([2], englishPopularOnly: false, limit: nil)), [])
    }

    func testOldCategoriesAreKeptByStreamID() throws {
        try install(builder([
            Film(streamID: "1", title: "Amber", categories: [1]), Film(streamID: "2", title: "Copper", categories: [1])
        ], categories: [1: "Drama"]))
        let next = try builder([
            Film(streamID: "3", title: "New"), Film(streamID: "2", title: "Copper"), Film(streamID: "4", title: "Other", categories: [5])
        ])
        try next.keepCategoriesFromInstalled(origin: "a")
        try install(next)
        XCTAssertEqual(store.categories(profileID: profile, sourceID: source), [IPTVFilmCategory(id: 1, name: "Drama")])
        XCTAssertEqual(ask(.inCategories([1, 5], englishPopularOnly: false, limit: nil)).map(\.streamID), ["2"])
    }

    func testCategoriesOfAnotherOriginAreNotKept() throws {
        let film = Film(streamID: "1", title: "Amber", categories: [1])
        try install(builder([film], categories: [1: "Drama"]))
        let next = try builder([Film(streamID: "1", title: "Something else")])
        try next.keepCategoriesFromInstalled(origin: "b")
        try install(next, state("b"))
        XCTAssertEqual(store.categories(profileID: profile, sourceID: source), [])
    }

    func testKeepingCategoriesWithoutOrWithADamagedOldFile() throws {
        let first = try builder([Film(streamID: "1", title: "Amber")])
        try first.keepCategoriesFromInstalled(origin: "a")
        try install(first)
        try Data(repeating: 7, count: 5_000).write(to: installedFile)
        let next = try builder([Film(streamID: "1", title: "Copper")])
        try next.keepCategoriesFromInstalled(origin: "a")
        try install(next)
        XCTAssertEqual(titles(), ["Copper"])
    }

    // MARK: - Replacing

    func testTheOldFilmsAreReadUntilTheInstall() throws {
        try install(builder([Film(streamID: "1", title: "Old")]))
        let next = try builder([Film(streamID: "1", title: "New")])
        XCTAssertEqual(titles(), ["Old"])
        _ = try next.finish(state: state(at: 2_000))
        XCTAssertEqual(titles(), ["Old"])
        XCTAssertTrue(try store.install(next, profileID: profile, sourceID: source) { true })
        XCTAssertEqual(titles(), ["New"])
        XCTAssertEqual(files().count, 1)
    }

    func testAnAbandonedBuildLeavesTheOldFilmsAndNoFile() throws {
        try install(builder([Film(streamID: "1", title: "Old")]))
        do {
            let next = try builder([Film(streamID: "1", title: "New")])
            print("FILM-STORE FILES while building: \(files())")
            XCTAssertEqual(filesWithoutJournal().count, 2, "\(files())")
            withExtendedLifetime(next) {}
        }
        XCTAssertEqual(files().count, 1, "\(files())")
        XCTAssertEqual(titles(), ["Old"])
    }

    func testAnUnfinishedBuildCannotBeInstalled() throws {
        let next = try builder([Film(streamID: "1", title: "New")])
        XCTAssertThrowsError(try store.install(next, profileID: profile, sourceID: source) { true })
        XCTAssertFalse(store.exists(profileID: profile, sourceID: source))
    }

    func testFilmsNoLongerWantedAreNotInstalled() throws {
        do {
            let next = try builder([Film(streamID: "1", title: "New")])
            _ = try next.finish(state: state())
            XCTAssertFalse(try store.install(next, profileID: profile, sourceID: source) { false })
        }
        XCTAssertEqual(files(), [])
    }

    func testTheState() throws {
        XCTAssertNil(store.state(profileID: profile, sourceID: source))
        XCTAssertFalse(store.updateState(profileID: profile, sourceID: source, lastSuccessMs: 5))
        try install(builder([Film(streamID: "1", title: "Amber")]))
        var expected = state()
        expected.rowCount = 1
        XCTAssertEqual(store.state(profileID: profile, sourceID: source), expected)
        XCTAssertTrue(store.updateState(profileID: profile, sourceID: source, lastSuccessMs: 5_000))
        expected.lastSuccessMs = 5_000
        XCTAssertEqual(store.state(profileID: profile, sourceID: source), expected)
        XCTAssertEqual(IPTVFilmStore(baseDirectory: folder).state(profileID: profile, sourceID: source), expected)
        XCTAssertEqual(files().count, 1)
    }

    // MARK: - Files that go away

    func testAClearedFileReadsAsEmpty() throws {
        try install(builder([Film(streamID: "1", title: "Amber")]))
        XCTAssertEqual(titles(), ["Amber"])
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(titles(), [])
        XCTAssertFalse(store.exists(profileID: profile, sourceID: source))
        XCTAssertEqual(store.count(profileID: profile, sourceID: source), 0)
        try install(builder([Film(streamID: "2", title: "Again")]))
        XCTAssertEqual(titles(), ["Again"])
    }

    func testADamagedFileIsDeletedAndReadsAsEmpty() throws {
        for damage in [Data(), Data(repeating: 7, count: 9_000)] {
            try install(builder([Film(streamID: "1", title: "Amber")]))
            try damage.write(to: installedFile)
            let fresh = IPTVFilmStore(baseDirectory: folder)
            XCTAssertEqual(fresh.answer(.titleAZ(limit: 9), profileID: profile, sourceID: source), [])
            XCTAssertFalse(fresh.exists(profileID: profile, sourceID: source))
        }
    }

    func testRemovalOfProvidersAndProfiles() throws {
        let other = UUID()
        try install(builder([Film(streamID: "1", title: "Amber")]))
        try install(builder([Film(streamID: "1", title: "Amber")], source: other), source: other)
        XCTAssertGreaterThan(store.byteCount(profileID: profile), 0)
        XCTAssertEqual(store.byteCount(profileID: "profile-2"), 0)

        store.removeSource(profileID: profile, sourceID: source)
        XCTAssertFalse(store.exists(profileID: profile, sourceID: source))
        XCTAssertEqual(titles(), [])
        XCTAssertEqual(store.count(profileID: profile, sourceID: other), 1)

        store.removeProfile("profile-2")
        XCTAssertTrue(store.exists(profileID: profile, sourceID: other))
        store.removeProfile(profile)
        XCTAssertFalse(store.exists(profileID: profile, sourceID: other))
        XCTAssertEqual(store.count(profileID: profile, sourceID: other), 0)

        try install(builder([Film(streamID: "1", title: "Amber")]))
        store.removeAll()
        XCTAssertEqual(titles(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testPruneKeepsWantedFilmsAndRunningBuilds() throws {
        let gone = UUID()
        try install(builder([Film(streamID: "1", title: "Amber")]))
        try install(builder([Film(streamID: "1", title: "Amber")], source: gone), source: gone)
        let running = try builder([Film(streamID: "2", title: "New")])
        let earlier = try installedFile.deletingLastPathComponent().appendingPathComponent("\(source).new-earlier")
        try Data([1]).write(to: earlier)
        store.prune(profileID: profile, keeping: [source])
        XCTAssertEqual(filesWithoutJournal().count, 2, "\(files())")
        XCTAssertFalse(store.exists(profileID: profile, sourceID: gone))
        XCTAssertFalse(FileManager.default.fileExists(atPath: earlier.path))
        XCTAssertEqual(titles(), ["Amber"])
        try install(running)
        XCTAssertEqual(files().count, 1, "\(files())")
        XCTAssertEqual(titles(), ["New"])
    }

    func testProfilesDoNotShareFilms() throws {
        try install(builder([Film(streamID: "1", title: "Amber")]))
        XCTAssertEqual(store.count(profileID: "profile-2", sourceID: source), 0)
    }
}
