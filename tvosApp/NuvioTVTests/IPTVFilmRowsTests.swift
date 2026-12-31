import XCTest
@testable import NuvioTV

/// 2.5 T5: the rows of the films page. The questions are answered by a small in-memory store that follows their description
/// word by word. All films are invented; the category names are the ones the rule itself looks for.
final class IPTVFilmRowsTests: XCTestCase {
    private struct Film {
        var id: Int64 = 0
        let streamID: String
        let title: String
        var year = 2020
        var popularity: Double?
        var language: String? = "en"
        var categories: Set<Int> = []

        var normTitle: String { IPTVFilmTitle.normalized(title) }
        var summary: IPTVFilmSummary { IPTVFilmSummary(streamID: streamID, tmdbID: nil, title: title, year: year) }
        var isEnglishAndPopular: Bool { IPTVFilmQuestion.isEnglishAndPopular(language: language, popularity: popularity) }
    }

    private struct Store {
        var films: [Film]

        init(_ films: [Film]) {
            self.films = films
            for index in films.indices { self.films[index].id = Int64(index + 1) }
        }

        func answer(_ question: IPTVFilmQuestion) -> [IPTVFilmSummary] {
            switch question {
            case .inCategories(let ids, let englishPopularOnly, let limit):
                return byPopularity(limit) { !$0.categories.isDisjoint(with: ids) && (!englishPopularOnly || $0.isEnglishAndPopular) }
            case .popularBackfill(let excluded, let hidden, let limit):
                return byPopularity(limit) { film in
                    film.isEnglishAndPopular && !(excluded.map(film.categories.contains) ?? false)
                        && (film.categories.isEmpty || !film.categories.isSubset(of: hidden))
                }
            case .titleAZ(let limit):
                return films.sorted { ($0.normTitle, $0.id) < ($1.normTitle, $1.id) }.prefix(limit ?? .max).map(\.summary)
            case .newestYear(let limit):
                return films.sorted { (-$0.year, $0.normTitle, $0.id) < (-$1.year, $1.normTitle, $1.id) }
                    .prefix(limit ?? .max).map(\.summary)
            }
        }

        private func byPopularity(_ limit: Int?, _ isIncluded: (Film) -> Bool) -> [IPTVFilmSummary] {
            let sorted = films.filter(isIncluded).sorted {
                (-($0.popularity ?? -1), $0.normTitle, $0.id) < (-($1.popularity ?? -1), $1.normTitle, $1.id)
            }
            return sorted.prefix(limit ?? .max).map(\.summary)
        }
    }

    private func category(_ id: Int, _ name: String) -> IPTVFilmCategory { IPTVFilmCategory(id: id, name: name) }

    private let popularList = IPTVFilmCategory(id: 1, name: "25 Current Most Popular Movies (May)")

    private func rows(
        _ films: [Film],
        _ categories: [IPTVFilmCategory],
        tmdbAvailable: Bool = true,
        limit: Int = IPTVFilmRows.rowLimit,
        specs: [IPTVFilmRowSpec] = IPTVFilmRowSpec.defaults
    ) -> [IPTVFilmRow] {
        let store = Store(films)
        return IPTVFilmRows.plans(categories: categories, tmdbAvailable: tmdbAvailable, specs: specs).compactMap {
            IPTVFilmRows.row(for: $0, limit: limit, ask: store.answer)
        }
    }

    private func popularRow(_ films: [Film], _ categories: [IPTVFilmCategory], limit: Int = IPTVFilmRows.rowLimit) -> IPTVFilmRow? {
        rows(films, categories, limit: limit, specs: []).first
    }

    private func ids(_ row: IPTVFilmRow?) -> [String]? { row?.items.map(\.streamID) }

    // MARK: - Popular now

    func testTheProvidersOwnListComesFirstByPopularity() {
        let row = popularRow([
            Film(streamID: "1", title: "Low", popularity: 1, categories: [1]),
            Film(streamID: "2", title: "High", popularity: 50, categories: [1]),
            Film(streamID: "3", title: "Not listed", popularity: 900)
        ], [popularList])
        XCTAssertEqual(ids(row), ["2", "1", "3"])
        XCTAssertEqual(row?.title, "Popular now")
        XCTAssertEqual(row?.filter, .popularNow(primaryCategoryID: 1))
    }

    func testAShortListIsFilledWithPopularEnglishFilms() {
        XCTAssertEqual(ids(popularRow([
            Film(streamID: "1", title: "Listed", popularity: 5, categories: [1]),
            Film(streamID: "2", title: "Fill high", popularity: 80),
            Film(streamID: "3", title: "Fill low", popularity: 2),
            Film(streamID: "4", title: "Foreign", popularity: 900, language: "fr"),
            Film(streamID: "5", title: "Unknown popularity")
        ], [popularList])), ["1", "2", "3"])
    }

    func testAListedFilmIsNotFilledInAgain() {
        XCTAssertEqual(ids(popularRow([Film(streamID: "1", title: "Both", popularity: 80, categories: [1])], [popularList])), ["1"])
    }

    func testNothingToShowIsNoRow() {
        XCTAssertNil(popularRow([Film(streamID: "1", title: "Foreign", popularity: 10, language: "fr")], []))
    }

    func testTheLimitHoldsForListAndFillTogether() {
        let listed = (1...3).map { Film(streamID: "c\($0)", title: "Listed \($0)", popularity: 10, categories: [1]) }
        let fill = (1...5).map { Film(streamID: "b\($0)", title: "Fill \($0)", popularity: Double($0)) }
        XCTAssertEqual(ids(popularRow(listed + fill, [popularList], limit: 4)), ["c1", "c2", "c3", "b5"])
    }

    func testOnlyWhatIsMissingIsAskedFor() {
        let plan = IPTVFilmRowPlan.popular(primaryCategoryID: 1, hiddenCategoryIDs: [2])
        let film = Film(streamID: "1", title: "A").summary
        var asked: [IPTVFilmQuestion] = []
        _ = IPTVFilmRows.row(for: plan, limit: 3) { asked.append($0); return [film] }
        XCTAssertEqual(asked, [
            .inCategories([1], englishPopularOnly: false, limit: 3),
            .popularBackfill(excludingCategory: 1, hiddenCategories: [2], limit: 2)
        ])
        asked = []
        _ = IPTVFilmRows.row(for: plan, limit: 1) { asked.append($0); return [film] }
        XCTAssertEqual(asked, [.inCategories([1], englishPopularOnly: false, limit: 1)])
    }

    func testAnErrorOfTheStoreGoesOut() {
        struct Closed: Error {}
        XCTAssertThrowsError(try IPTVFilmRows.row(for: .popular(primaryCategoryID: nil, hiddenCategoryIDs: [])) { _ in throw Closed() })
    }

    // MARK: - Category rows

    func testAGenreWithoutACategoryHasNoRow() {
        let titles = rows([Film(streamID: "1", title: "A", popularity: 10, categories: [1])], [category(1, "Comedy")]).map(\.title)
        XCTAssertEqual(titles, ["Popular now", "Comedy"])
    }

    func testAPrefixMatchToleratesTheMonth() {
        let spec = IPTVFilmRowSpec(title: "Popular", match: .startsWith("25 current most popular movies"))
        let found = rows([Film(streamID: "1", title: "A", popularity: 10, categories: [1])], [category(1, " 25 CURRENT Most Popular Movies (June)")], specs: [spec])
        XCTAssertEqual(found.map(\.title), ["Popular now", "Popular"])
    }

    func testTheClassicsAreCalledLikeTheirCategoryAndNeverFiltered() {
        let found = rows([
            Film(streamID: "1", title: "Old", language: nil, categories: [10]),
            Film(streamID: "2", title: "New", language: nil, categories: [11])
        ], [category(11, "The Top 100 Movies From 2010s"), category(10, "Top 100 Movies From 1970s")])
        XCTAssertEqual(found.map(\.title), ["Top 100 Movies From 1970s", "The Top 100 Movies From 2010s"])
        XCTAssertEqual(found.map { $0.items.count }, [1, 1])
        XCTAssertEqual(found.first?.filter, .categories([10], englishPopularOnly: false))
    }

    func testOnlyEnglishAndPopularFilmsWithTMDBData() {
        let films = [
            Film(streamID: "1", title: "A", popularity: 5, language: " EN\n", categories: [1]),
            Film(streamID: "2", title: "B", popularity: 5, language: "fr", categories: [1]),
            Film(streamID: "3", title: "C", popularity: 0.5, categories: [1]),
            Film(streamID: "4", title: "D", popularity: 1, categories: [1]),
            Film(streamID: "5", title: "E", categories: [1])
        ]
        XCTAssertEqual(ids(rows(films, [category(1, "Action")]).last), ["1", "4"])
    }

    func testEveryFilmWithoutTMDBData() {
        let found = rows([
            Film(streamID: "1", title: "A", popularity: 5, categories: [1]),
            Film(streamID: "2", title: "B", language: nil, categories: [1])
        ], [category(1, "Action")], tmdbAvailable: false)
        XCTAssertEqual(ids(found.last), ["1", "2"])
        XCTAssertEqual(found.last?.filter, .categories([1], englishPopularOnly: false))
    }

    func testARowThatTheFilterEmptiesIsLeftOut() {
        XCTAssertTrue(rows([Film(streamID: "1", title: "A", popularity: 5, language: "fr", categories: [1])], [category(1, "Action")]).isEmpty)
    }

    func testTheRowLimit() {
        let films = (1...40).map { Film(streamID: "\($0)", title: "Film \($0)", popularity: Double($0), categories: [1]) }
        let row = rows(films, [category(1, "Action")]).last
        XCTAssertEqual(row?.items.count, 30)
        XCTAssertEqual(row?.items.first?.streamID, "40")
    }

    // MARK: - Hidden categories

    private let withHidden = [
        IPTVFilmCategory(id: 1, name: "TV Movies"), IPTVFilmCategory(id: 2, name: " unsorted movies"),
        IPTVFilmCategory(id: 3, name: "Curling Replays"), IPTVFilmCategory(id: 4, name: "Action")
    ]

    func testHiddenCategoriesHaveNoRowAndFillNone() {
        let films = (1...4).map { Film(streamID: "\($0)", title: "Film \($0)", popularity: 10, categories: [$0]) }
        let found = rows(films, withHidden)
        XCTAssertEqual(found.map(\.title), ["Popular now", "Action"])
        XCTAssertEqual(ids(found.first), ["4"])
    }

    func testAFilmInHiddenCategoriesOnlyIsNoPopularFilm() {
        XCTAssertNil(popularRow([Film(streamID: "1", title: "A", popularity: 10, categories: [1])], [category(1, "TV Movies")]))
    }

    func testAFilmInAHiddenAndAVisibleCategoryIs() {
        let film = Film(streamID: "1", title: "A", popularity: 10, categories: [1, 4])
        XCTAssertEqual(ids(popularRow([film], withHidden)), ["1"])
    }

    func testWhichCategoriesAreHidden() {
        XCTAssertEqual(IPTVFilmRows.hiddenCategoryIDs(withHidden), [1, 2, 3])
    }

    // MARK: - Plans

    func testAllRowsInOrder() {
        XCTAssertEqual(IPTVFilmRowSpec.defaults.map(\.title), [
            "New: 2026", "New: 2025", "In 4K",
            "Action", "Comedy", "Drama", "Thriller", "Science Fiction", "Horror", "Crime", "Animation", "Family",
            "Adventure", "Romance", "Mystery", "Fantasy", "Documentary", "War", "Western", "History", "Music",
            "Top 100 Movies From 1970s", "Top 100 Movies From 1980s", "Top 100 Movies From 1990s",
            "Top 100 Movies From 2000s", "Top 100 Movies From 2010s"
        ])
        // Each finds its own category and no other.
        let names = ["2026 Movies", "2025 Movies", "4K Movies (No Requests)"] + IPTVFilmRowSpec.defaults.dropFirst(3).map(\.title)
        let categories = names.enumerated().map { category($0.offset + 1, $0.element) }
        let plans = IPTVFilmRows.plans(categories: categories, tmdbAvailable: true)
        XCTAssertEqual(plans.first, .popular(primaryCategoryID: nil, hiddenCategoryIDs: []))
        XCTAssertEqual(Array(plans.dropFirst()), IPTVFilmRowSpec.defaults.enumerated().map {
            .category(title: $0.element.title, ids: [$0.offset + 1], englishPopularOnly: $0.offset < 21)
        })
    }

    func testThePopularPlanIsAlwaysThere() {
        XCTAssertEqual(
            IPTVFilmRows.plans(categories: [popularList, category(2, "TV Movies")], tmdbAvailable: true, specs: []),
            [.popular(primaryCategoryID: 1, hiddenCategoryIDs: [2])]
        )
    }

    func testAGenrePlanFiltersOnlyWithTMDBData() {
        for available in [true, false] {
            XCTAssertEqual(
                IPTVFilmRows.plans(categories: [category(1, "Action"), category(2, "action ")], tmdbAvailable: available).last,
                .category(title: "Action", ids: [1, 2], englishPopularOnly: available)
            )
        }
    }

    func testRowsComeInTheOrderOfTheirPlans() {
        let categories = [popularList, category(3, "Comedy"), category(2, "Action")]
        let films = (1...3).map { Film(streamID: "\($0)", title: "Film \($0)", popularity: 10, categories: [$0]) }
        let plans = IPTVFilmRows.plans(categories: categories, tmdbAvailable: true)
        XCTAssertEqual(plans.map(\.title), ["Popular now", "Action", "Comedy"])
        XCTAssertEqual(rows(films, categories).map(\.title), plans.map(\.title))
    }

    // MARK: - See all

    func testSeeAllHasNoLimit() {
        let films = (1...64).map { Film(streamID: "\($0)", title: "Film \($0)", popularity: Double($0), categories: [$0 % 2 + 1]) }
            + [Film(streamID: "hidden", title: "Hidden", popularity: 99, categories: [5])]
        let categories = [popularList, category(2, "Action"), category(5, "TV Movies")]
        let store = Store(films)
        let popular = IPTVFilmRows.seeAll(.popularNow(primaryCategoryID: 1), categories: categories).flatMap(store.answer)
        XCTAssertEqual(popular.map(\.streamID), (stride(from: 64, to: 0, by: -2).map { $0 } + stride(from: 63, to: 0, by: -2)).map(String.init))
        let action = IPTVFilmRows.seeAll(.categories([2], englishPopularOnly: true), categories: categories).flatMap(store.answer)
        XCTAssertEqual(action.count, 32)
    }

    /// "Popular now" with a list of its own that is too short, long enough, or not there: the row is the start of its grid.
    func testARowIsTheStartOfItsSeeAll() {
        for listed in [0, 12, 30, 45] {
            let films = (1...120).map {
                Film(streamID: "\($0)", title: "Film \($0 % 7)", popularity: Double($0 % 9), categories: [$0 <= listed ? 1 : $0 % 3 + 2])
            }
            let categories = [popularList, category(2, "Action"), category(3, "TV Movies"), category(4, "Top 100 Movies From 1990s")]
            let found = rows(films, categories)
            XCTAssertEqual(found.map(\.title), ["Popular now", "Action", "Top 100 Movies From 1990s"])
            for row in found {
                let all = IPTVFilmRows.seeAll(row.filter, categories: categories).flatMap(Store(films).answer)
                XCTAssertEqual(row.items, Array(all.prefix(30)), "\(row.title), \(listed) listed")
                XCTAssertEqual(Set(all.map(\.streamID)).count, all.count)
            }
        }
    }

    func testAFilterSurvivesItsText() {
        let filters: [(IPTVFilmRowFilter, String)] = [
            (.categories([3, 1, 2], englishPopularOnly: true), "cat_1,2,3_en1"),
            (.categories([5], englishPopularOnly: false), "cat_5_en0"),
            (.popularNow(primaryCategoryID: 7), "popular_7"),
            (.popularNow(primaryCategoryID: nil), "popular_none")
        ]
        for (filter, text) in filters {
            XCTAssertEqual(filter.encoded, text)
            XCTAssertEqual(IPTVFilmRowFilter(encoded: text), filter)
        }
    }

    func testATextThatIsNoFilter() {
        for text in ["", "not_a_filter", "cat_", "cat_abc_en1", "cat_1,2_maybe", "cat_1"] {
            XCTAssertNil(IPTVFilmRowFilter(encoded: text), text)
        }
    }

    // MARK: - All films, page by page

    func testPagesAreThreeHundredThenFourThousand() {
        XCTAssertEqual(IPTVFilmPages.range(of: 0, count: 9_000), 0..<300)
        XCTAssertEqual(IPTVFilmPages.range(of: 1, count: 9_000), 300..<4_300)
        XCTAssertEqual(IPTVFilmPages.range(of: 2, count: 9_000), 4_300..<8_300)
        XCTAssertEqual(IPTVFilmPages.range(of: 3, count: 9_000), 8_300..<9_000)
        XCTAssertEqual(IPTVFilmPages.range(of: 4, count: 9_000), 9_000..<9_000)
        XCTAssertEqual(IPTVFilmPages.range(of: 0, count: 5), 0..<5)
        for position in [0, 299, 300, 4_299, 4_300, 8_299, 8_300, 8_999] {
            XCTAssertTrue(IPTVFilmPages.range(of: IPTVFilmPages.page(of: position), count: 9_000).contains(position), "\(position)")
        }
    }

    func testWhichPagesAreNeeded() {
        XCTAssertEqual(IPTVFilmPages.toLoad(around: 0, count: 200_000), 0...0)
        XCTAssertEqual(IPTVFilmPages.toLoad(around: 99, count: 200_000), 0...0)
        XCTAssertEqual(IPTVFilmPages.toLoad(around: 100, count: 200_000), 0...1)
        XCTAssertEqual(IPTVFilmPages.toLoad(around: 500, count: 200_000), 1...1)
        XCTAssertEqual(IPTVFilmPages.toLoad(around: 4_100, count: 200_000), 1...2)
        XCTAssertEqual(IPTVFilmPages.toLoad(around: 290, count: 300), 0...0, "no page behind the last film")
        XCTAssertEqual(IPTVFilmPages.toLoad(around: 0, count: 0), 0...0)
    }

    func testNeverMoreThanThreePagesAreKept() {
        for count in [1, 300, 301, 4_301, 12_500, 200_000] {
            for position in 0..<count {
                let kept = IPTVFilmPages.toKeep(around: position, count: count), needed = IPTVFilmPages.toLoad(around: position, count: count)
                guard kept.count <= 3, kept.contains(needed.lowerBound), kept.contains(needed.upperBound) else {
                    return XCTFail("\(position) of \(count): \(kept), \(needed)")
                }
            }
        }
    }
}
