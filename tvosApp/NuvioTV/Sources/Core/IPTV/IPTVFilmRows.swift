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
    /// Every film, by normalised title, then store id.
    case titleAZ(limit: Int?)
    /// Every film, by year from new to old, then normalised title, then store id.
    case newestYear(limit: Int?)

    /// The same question for `limit` films at most.
    func limited(to limit: Int) -> Self {
        switch self {
        case .inCategories(let ids, let englishPopularOnly, _):
            return .inCategories(ids, englishPopularOnly: englishPopularOnly, limit: limit)
        case .popularBackfill(let excluded, let hidden, _):
            return .popularBackfill(excludingCategory: excluded, hiddenCategories: hidden, limit: limit)
        case .titleAZ: return .titleAZ(limit: limit)
        case .newestYear: return .newestYear(limit: limit)
        }
    }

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
        var hidden: Set<Int> = []
        if case .popular(_, let ids) = plan { hidden = ids }
        var items: [IPTVFilmSummary] = []
        for question in questions(plan.filter, hidden: hidden) where items.count < limit {
            items += try ask(question.limited(to: limit - items.count))
        }
        return items.isEmpty ? nil : IPTVFilmRow(title: plan.title, items: items, filter: plan.filter)
    }

    /// The unlimited questions whose films, one after the other, are every film of a row. The filter may come from an earlier
    /// visit, so the hidden categories are worked out again.
    static func seeAll(_ filter: IPTVFilmRowFilter, categories: [IPTVFilmCategory]) -> [IPTVFilmQuestion] {
        questions(filter, hidden: hiddenCategoryIDs(categories))
    }

    /// For the row and for "see all", so the two can't differ. No film is in two of them.
    private static func questions(_ filter: IPTVFilmRowFilter, hidden: Set<Int>) -> [IPTVFilmQuestion] {
        switch filter {
        case .popularNow(let primaryCategoryID):
            // The provider's own popular list first, unfiltered, then other popular films for what is missing.
            return (primaryCategoryID.map { [.inCategories([$0], englishPopularOnly: false, limit: nil)] } ?? [])
                + [.popularBackfill(excludingCategory: primaryCategoryID, hiddenCategories: hidden, limit: nil)]
        case .categories(let ids, let englishPopularOnly):
            return [.inCategories(ids, englishPopularOnly: englishPopularOnly, limit: nil)]
        }
    }
}

enum IPTVFilmSort: Equatable, Sendable {
    case titleAZ
    case newestYear
}

/// How a long list is cut into pages: a small first one to show quickly, then large ones. A position is a film's place in the
/// whole list, from 0.
enum IPTVFilmPages {
    static let firstPageSize = 300
    static let pageSize = 4_000

    static func page(of position: Int) -> Int {
        position < firstPageSize ? 0 : 1 + (position - firstPageSize) / pageSize
    }

    /// The positions of a page in a list of `count` films.
    static func range(of page: Int, count: Int) -> Range<Int> {
        let start = page == 0 ? 0 : firstPageSize + (page - 1) * pageSize
        return min(start, count)..<min(start + (page == 0 ? firstPageSize : pageSize), count)
    }

    /// The pages a viewer at `position` needs now or very soon.
    static func toLoad(around position: Int, count: Int) -> ClosedRange<Int> { pages(within: 200, of: position, count: count) }

    /// The pages worth their memory: three at most, however long the list is.
    static func toKeep(around position: Int, count: Int) -> ClosedRange<Int> { pages(within: pageSize, of: position, count: count) }

    private static func pages(within distance: Int, of position: Int, count: Int) -> ClosedRange<Int> {
        let last = max(0, count - 1)
        let position = min(max(0, position), last)
        return page(of: max(0, position - distance))...page(of: min(last, position + distance))
    }
}
