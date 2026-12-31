import Foundation
import Combine

/// 2.5 T11: every film behind "See all" (a row's filter) or "Browse all" (no filter), by its place in the list. The list is one
/// `IPTVFilmListSnapshot` for as long as the grid is open, and only the pages near the viewer are in memory.
@MainActor final class LiveTVGlassFilmGridModel: ObservableObject {
    enum State: Equatable {
        case loading
        /// No list, none that can be read, or no film in it.
        case empty
        case films(_ count: Int)
    }

    /// One question of the list and how many films it has. "Popular now" is two, one after the other.
    private struct Part: Sendable {
        let question: IPTVFilmQuestion
        let count: Int
    }

    private struct List: Sendable {
        let snapshot: IPTVFilmListSnapshot
        var parts: [Part]
        var count: Int { parts.reduce(0) { $0 + $1.count } }
    }

    @Published private(set) var state: State = .loading
    @Published private(set) var sort: IPTVFilmSort = .titleAZ
    @Published private(set) var pages: [Int: [IPTVFilmSummary]] = [:]

    /// A row's films have one order.
    var canSort: Bool { filter == nil }

    private let profileID: String
    private let sourceID: UUID
    private let filter: IPTVFilmRowFilter?
    private let store: IPTVFilmStore
    private var list: List?
    private var hasStarted = false
    /// The pages being read.
    private var asked: Set<Int> = []
    /// Moves on with the sort: a page asked for before has no place any more.
    private var generation = 0
    private var position = 0

    init(profileID: String, sourceID: UUID, filter: IPTVFilmRowFilter?, store: IPTVFilmStore = .shared) {
        self.profileID = profileID
        self.sourceID = sourceID
        self.filter = filter
        self.store = store
    }

    /// The first time only: the grid keeps its list when it comes back from under another page.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        let store = store, profileID = profileID, sourceID = sourceID, filter = filter
        Task {
            let opened = await Task.detached(priority: .userInitiated) { () -> (list: List, films: [IPTVFilmSummary])? in
                guard let snapshot = store.snapshot(profileID: profileID, sourceID: sourceID) else { return nil }
                let questions = filter.map { IPTVFilmRows.seeAll($0, categories: snapshot.categories) } ?? [.titleAZ(limit: nil)]
                let list = List(snapshot: snapshot, parts: questions.map {
                    Part(question: $0, count: store.count($0, in: snapshot) ?? 0)
                })
                guard list.count > 0, let films = Self.films(ofPage: 0, in: list, store: store) else { return nil }
                return (list, films)
            }.value
            guard let opened else {
                state = .empty
                return
            }
            list = opened.list
            pages = [0: opened.films]
            state = .films(opened.list.count)
        }
    }

    /// Nil while its page is not there.
    func film(at position: Int) -> IPTVFilmSummary? {
        let page = IPTVFilmPages.page(of: position)
        guard let list, let films = pages[page] else { return nil }
        let index = position - IPTVFilmPages.range(of: page, count: list.count).lowerBound
        return films.indices.contains(index) ? films[index] : nil
    }

    /// A place came on screen. Publishes nothing by itself: this is called for every card.
    func show(_ position: Int) {
        guard let list else { return }
        self.position = position
        for page in IPTVFilmPages.toLoad(around: position, count: list.count) { load(page) }
    }

    func toggleSort() {
        guard canSort, var list else { return }
        sort = sort == .titleAZ ? .newestYear : .titleAZ
        let question: IPTVFilmQuestion = sort == .titleAZ ? .titleAZ(limit: nil) : .newestYear(limit: nil)
        list.parts = [Part(question: question, count: list.count)]
        self.list = list
        generation += 1
        asked = []
        pages = [:]
        show(0)
    }

    /// Once at a time for each page. One that can't be read is asked for again when the next place near it is shown.
    private func load(_ page: Int) {
        guard let list, pages[page] == nil, asked.insert(page).inserted else { return }
        let store = store, generation = generation
        Task {
            let films = await Task.detached(priority: .userInitiated) { Self.films(ofPage: page, in: list, store: store) }.value
            guard generation == self.generation else { return }
            asked.remove(page)
            // The viewer may be far away by now.
            let near = IPTVFilmPages.toKeep(around: position, count: list.count)
            guard let films, near.contains(page) else { return }
            var kept = pages.filter { near.contains($0.key) }
            kept[page] = films
            pages = kept
        }
    }

    /// Nil when they can't be read. Never on the main actor.
    nonisolated private static func films(ofPage page: Int, in list: List, store: IPTVFilmStore) -> [IPTVFilmSummary]? {
        let wanted = IPTVFilmPages.range(of: page, count: list.count)
        var films: [IPTVFilmSummary] = []
        var start = 0
        for part in list.parts {
            let here = wanted.clamped(to: start..<start + part.count)
            if !here.isEmpty {
                guard let found = store.films(
                    part.question.limited(to: here.count), offset: here.lowerBound - start, in: list.snapshot
                ), found.count == here.count else { return nil }
                films += found
            }
            start += part.count
        }
        return films
    }
}
