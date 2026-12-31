import Foundation

/// One category of a provider's film list.
struct IPTVFilmCategory: Equatable, Sendable {
    let id: Int
    let name: String
}

/// A film as a row or a grid shows it.
struct IPTVFilmSummary: Equatable, Sendable {
    let streamID: String
    let tmdbID: String?
    let title: String
    /// 0 = unknown.
    let year: Int
}

/// What a row holds, so "see all" can open the same films without the row's limit.
enum IPTVFilmRowFilter: Equatable, Sendable {
    case categories(Set<Int>, englishPopularOnly: Bool)
    case popularNow(primaryCategoryID: Int?)

    /// The filter as a short text, the same as Android's.
    var encoded: String {
        switch self {
        case .categories(let ids, let englishPopularOnly):
            return "cat_\(ids.sorted().map(String.init).joined(separator: ","))_\(englishPopularOnly ? "en1" : "en0")"
        case .popularNow(let id):
            return "popular_\(id.map(String.init) ?? "none")"
        }
    }

    /// Nil for a text that is no filter. As on Android, "popular_" with an unreadable id means no primary category.
    init?(encoded: String) {
        if encoded.hasPrefix("popular_") {
            self = .popularNow(primaryCategoryID: IPTVFilmText.int(String(encoded.dropFirst("popular_".count))))
            return
        }
        guard encoded.hasPrefix("cat_") else { return nil }
        let rest = encoded.dropFirst("cat_".count)
        guard let separator = rest.lastIndex(of: "_") else { return nil }
        let ids = Set(rest[..<separator].split(separator: ",").compactMap { IPTVFilmText.int(String($0)) })
        guard !ids.isEmpty else { return nil }
        switch rest[rest.index(after: separator)...] {
        case "en1": self = .categories(ids, englishPopularOnly: true)
        case "en0": self = .categories(ids, englishPopularOnly: false)
        default: return nil
        }
    }
}

/// The definition of one category row.
struct IPTVFilmRowSpec: Equatable, Sendable {
    /// How the row finds its categories. Case and outer spaces never matter.
    enum Match: Equatable, Sendable {
        case exact(Set<String>)
        case startsWith(String)
        case allOf([String])

        func matches(_ name: String) -> Bool {
            let name = Self.folded(name)
            switch self {
            case .exact(let names): return names.contains { Self.folded($0) == name }
            case .startsWith(let prefix): return name.hasPrefix(Self.folded(prefix))
            case .allOf(let parts): return parts.allSatisfy { name.contains(Self.folded($0)) }
            }
        }

        static func folded(_ text: String) -> String { IPTVFilmText.trimmed(text).lowercased() }
    }

    let title: String
    let match: Match
    /// A list somebody put together by hand: never filtered.
    var isCurated = false
    /// The row is called like its category; `title` is then only a label.
    var usesCategoryName = false

    static let genres = [
        "Action", "Comedy", "Drama", "Thriller", "Science Fiction", "Horror", "Crime", "Animation", "Family",
        "Adventure", "Romance", "Mystery", "Fantasy", "Documentary", "War", "Western", "History", "Music"
    ]

    /// Every row under "Popular now", top to bottom.
    static let defaults: [IPTVFilmRowSpec] = [
        IPTVFilmRowSpec(title: "New: 2026", match: .exact(["2026 Movies"])),
        IPTVFilmRowSpec(title: "New: 2025", match: .exact(["2025 Movies"])),
        IPTVFilmRowSpec(title: "In 4K", match: .exact(["4K Movies (No Requests)"]))
    ] + genres.map {
        IPTVFilmRowSpec(title: $0, match: .exact([$0]))
    } + ["1970s", "1980s", "1990s", "2000s", "2010s"].map {
        IPTVFilmRowSpec(
            title: "Top 100 Movies From \($0)", match: .allOf(["top 100", $0]), isCurated: true, usesCategoryName: true
        )
    }
}

/// A row before its films are asked for.
enum IPTVFilmRowPlan: Equatable, Sendable {
    case popular(primaryCategoryID: Int?, hiddenCategoryIDs: Set<Int>)
    case category(title: String, ids: Set<Int>, englishPopularOnly: Bool)

    var title: String {
        switch self {
        case .popular: return "Popular now"
        case .category(let title, _, _): return title
        }
    }

    var filter: IPTVFilmRowFilter {
        switch self {
        case .popular(let id, _): return .popularNow(primaryCategoryID: id)
        case .category(_, let ids, let englishPopularOnly): return .categories(ids, englishPopularOnly: englishPopularOnly)
        }
    }
}

struct IPTVFilmRow: Equatable, Sendable {
    let title: String
    let items: [IPTVFilmSummary]
    let filter: IPTVFilmRowFilter
}

/// The place in "all films" after which the next page starts. `id` is the store's own row id, which settles ties.
struct IPTVFilmCursor: Equatable, Sendable {
    let year: Int
    let normTitle: String
    let id: Int64
}

/// Everything the film pages ask of the store, for one provider. A `limit` of nil means all.
///
/// "By popularity" below means: popularity from high to low with an unknown one as -1, then normalised title, then store id.
/// "English and popular" is `isEnglishAndPopular`.
enum IPTVFilmQuestion: Equatable, Sendable {
    /// Every film in at least one of the categories, each once, by popularity. With `englishPopularOnly` only the English and
    /// popular ones.
    case inCategories(Set<Int>, englishPopularOnly: Bool, limit: Int?)
    /// Every English and popular film that is not in `excludingCategory` and does not sit in hidden categories only, by
    /// popularity. A film without any category counts as visible.
    case popularBackfill(excludingCategory: Int?, hiddenCategories: Set<Int>, limit: Int?)
    /// Every film, by normalised title, then store id. With a cursor only those after its title and id.
    case titleAZ(after: IPTVFilmCursor?, limit: Int)
    /// Every film, by year from new to old, then normalised title, then store id. With a cursor only those after it in that
    /// order.
    case newestYear(after: IPTVFilmCursor?, limit: Int)

    /// The language, trimmed and in lower case, is "en" and the popularity is known and at least 1.
    static func isEnglishAndPopular(language: String?, popularity: Double?) -> Bool {
        guard let language, let popularity else { return false }
        return IPTVFilmText.trimmed(language).lowercased() == "en" && popularity >= 1
    }
}

/// The rows of the films page: which there are, and which films each one shows.
enum IPTVFilmRows {
    static let rowLimit = 30

    private static let popularNow = IPTVFilmRowSpec.Match.startsWith("25 current most popular movies")

    /// Categories that never get a row and never fill "Popular now".
    static func isHidden(categoryName: String) -> Bool {
        let name = IPTVFilmRowSpec.Match.folded(categoryName)
        return name == "tv movies" || name == "unsorted movies" || name.hasSuffix("replays")
    }

    static func hiddenCategoryIDs(_ categories: [IPTVFilmCategory]) -> Set<Int> {
        Set(categories.filter { isHidden(categoryName: $0.name) }.map(\.id))
    }

    /// The rows this provider's categories allow, in order. `tmdbAvailable`: at least one of its films has both a popularity
    /// and a language. Without that the English-and-popular filter would empty every row, so it is left off.
    static func plans(
        categories: [IPTVFilmCategory],
        tmdbAvailable: Bool,
        specs: [IPTVFilmRowSpec] = IPTVFilmRowSpec.defaults
    ) -> [IPTVFilmRowPlan] {
        let visible = categories.filter { !isHidden(categoryName: $0.name) }
        let popular = IPTVFilmRowPlan.popular(
            primaryCategoryID: visible.first { popularNow.matches($0.name) }?.id,
            hiddenCategoryIDs: hiddenCategoryIDs(categories)
        )
        return [popular] + specs.compactMap { spec in
            let matched = visible.filter { spec.match.matches($0.name) }
            guard let first = matched.first else { return nil }
            return .category(
                title: spec.usesCategoryName ? first.name : spec.title,
                ids: Set(matched.map(\.id)),
                englishPopularOnly: !spec.isCurated && tmdbAvailable
            )
        }
    }

    /// The row with its films, or nil when there are none.
    static func row(
        for plan: IPTVFilmRowPlan,
        limit: Int = rowLimit,
        ask: (IPTVFilmQuestion) throws -> [IPTVFilmSummary]
    ) rethrows -> IPTVFilmRow? {
        let items: [IPTVFilmSummary]
        switch plan {
        case .popular(let primaryCategoryID, let hiddenCategoryIDs):
            items = try popular(primaryCategoryID, hidden: hiddenCategoryIDs, limit: limit, ask: ask)
        case .category(_, let ids, let englishPopularOnly):
            items = try ask(.inCategories(ids, englishPopularOnly: englishPopularOnly, limit: limit))
        }
        return items.isEmpty ? nil : IPTVFilmRow(title: plan.title, items: items, filter: plan.filter)
    }

    /// Every film of a row. The filter may come from an earlier visit, so the hidden categories are worked out again.
    static func seeAll(
        _ filter: IPTVFilmRowFilter,
        categories: [IPTVFilmCategory],
        ask: (IPTVFilmQuestion) throws -> [IPTVFilmSummary]
    ) rethrows -> [IPTVFilmSummary] {
        switch filter {
        case .popularNow(let primaryCategoryID):
            return try popular(primaryCategoryID, hidden: hiddenCategoryIDs(categories), limit: nil, ask: ask)
        case .categories(let ids, let englishPopularOnly):
            return try ask(.inCategories(ids, englishPopularOnly: englishPopularOnly, limit: nil))
        }
    }

    /// The provider's own popular list first, unfiltered, then other popular films for what is missing.
    private static func popular(
        _ primaryCategoryID: Int?,
        hidden: Set<Int>,
        limit: Int?,
        ask: (IPTVFilmQuestion) throws -> [IPTVFilmSummary]
    ) rethrows -> [IPTVFilmSummary] {
        var films: [IPTVFilmSummary] = []
        if let primaryCategoryID {
            films = try ask(.inCategories([primaryCategoryID], englishPopularOnly: false, limit: limit))
        }
        let missing = limit.map { $0 - films.count }
        if let missing, missing <= 0 { return films }
        return try films + ask(
            .popularBackfill(excludingCategory: primaryCategoryID, hiddenCategories: hidden, limit: missing)
        )
    }
}

enum IPTVFilmSort: Equatable, Sendable {
    case titleAZ
    case newestYear
}

struct IPTVFilmPageRow: Equatable, Sendable {
    let id: Int64
    let normTitle: String
    let film: IPTVFilmSummary
}

/// Walks through "all films" page by page: a small first page to show quickly, then large ones. Ask `nextQuestion`, give the
/// answer to `take`, until there is no question left.
struct IPTVFilmPaging {
    static let firstPageSize = 300
    static let pageSize = 4_000

    let sort: IPTVFilmSort
    private(set) var nextQuestion: IPTVFilmQuestion?
    private var askedFor = firstPageSize
    private var seen: Set<String> = []

    init(sort: IPTVFilmSort) {
        self.sort = sort
        nextQuestion = question(after: nil)
    }

    /// The films of the page that were not there before. A refresh between two pages gives every film a new store id, so one
    /// can come back at a later place.
    mutating func take(_ page: [IPTVFilmPageRow]) -> [IPTVFilmSummary] {
        if let last = page.last, page.count >= askedFor {
            askedFor = Self.pageSize
            nextQuestion = question(after: IPTVFilmCursor(year: last.film.year, normTitle: last.normTitle, id: last.id))
        } else {
            nextQuestion = nil
        }
        return page.map(\.film).filter { seen.insert($0.streamID).inserted }
    }

    private func question(after cursor: IPTVFilmCursor?) -> IPTVFilmQuestion {
        switch sort {
        case .titleAZ: return .titleAZ(after: cursor, limit: askedFor)
        case .newestYear: return .newestYear(after: cursor, limit: askedFor)
        }
    }
}
