import Foundation
import Combine

// 2.5 T10: Library > one choice per Live TV provider with films (Android's film rows). Only with the Live TV switch on.

/// A provider whose films the Library offers.
struct LiveTVGlassFilmChoice: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let count: Int

    /// By name. The count is the remembered one, so a provider stays when tvOS cleared its films. Reads the Keychain.
    static func all(profileID: String) -> [Self] {
        let sources = LiveTVGlassFilmRefresher.eligibleSources(profileID: profileID)
        guard !sources.isEmpty, let states = LiveTVGlassFilmStateStore(profileID: profileID)?.load() else { return [] }
        return sources
            .map { Self(id: $0.id, name: $0.name, count: states[$0.id.uuidString]?.count ?? 0) }
            .filter { $0.count > 0 }
            .sorted { ($0.name.lowercased(), $0.id.uuidString) < ($1.name.lowercased(), $1.id.uuidString) }
    }
}

/// The names the highlight finds its places by. A film can be in several rows, so its row is part of its name.
enum LiveTVGlassFilmFocusKey {
    static func film(_ provider: UUID, row: Int, streamID: String) -> String { "film:\(provider.uuidString):\(row):\(streamID)" }
    static func seeAll(_ provider: UUID, row: Int) -> String { "film:\(provider.uuidString):\(row):seeall" }
    static func browseAll(_ provider: UUID) -> String { "film:\(provider.uuidString):browseall" }
    static func retry(_ provider: UUID) -> String { "film:\(provider.uuidString):retry" }
    // The grid behind "See all" and "Browse all".
    static func gridFilm(_ provider: UUID, position: Int) -> String { "film:\(provider.uuidString):grid:\(position)" }
    static func gridSort(_ provider: UUID) -> String { "film:\(provider.uuidString):gridsort" }
    /// Where the highlight stands while there is no film to stand on.
    static func gridState(_ provider: UUID) -> String { "film:\(provider.uuidString):gridstate" }
}

/// A film to play. The address holds the login: never log it.
struct LiveTVGlassFilmPlayRequest: Equatable, Sendable {
    let url: URL
    let meta: NuvioMeta
    /// Whether its place is resumed and saved; not without a usable TMDB id.
    let isTracked: Bool
    var fromStart = false

    /// Nil when the provider or the film is gone or has no address. The server picks the copy, as on Android. Asks the film
    /// store: never on the main actor.
    static func make(
        streamID: String,
        poster: String?,
        profileID: String,
        sourceID: UUID,
        store: IPTVFilmStore = .shared,
        contentID: (String?) async -> String? = { await IPTVFilmProgress.contentID(tmdbID: $0) }
    ) async -> Self? {
        guard let source = LiveTVGlassFilmRefresher.eligibleSources(profileID: profileID).first(where: { $0.id == sourceID }),
              let server = URL(string: source.playlistURL),
              let username = source.username, !username.isEmpty,
              let password = source.password, !password.isEmpty,
              let film = store.film(streamID: streamID, profileID: profileID, sourceID: sourceID),
              let url = IPTVXtreamClient.vodURL(
                  credentials: IPTVXtreamCredentials(
                      server: server, username: username, password: password, userAgent: source.customUserAgent
                  ),
                  streamID: streamID, containerExtension: film.containerExtension
              ) else { return nil }
        let id = await contentID(film.tmdbID)
        return Self(
            url: url,
            meta: NuvioMeta(
                id: id ?? IPTVVODItem.makeContentID(sourceID: sourceID, kind: .movie, providerID: streamID),
                name: IPTVFilmTitle.cleanedForDisplay(film.name),
                description: nil,
                posterUrl: poster,
                backgroundUrl: nil,
                logoUrl: nil,
                imdbId: nil,
                tmdbId: nil,
                type: "movie",
                year: film.year > 0 ? film.year : nil,
                genres: nil,
                rating: nil,
                releaseInfo: nil,
                runtime: nil,
                cast: nil,
                director: nil,
                writer: nil,
                certification: nil,
                country: nil,
                released: nil
            ),
            isTracked: id != nil
        )
    }
}

/// The start of a film, for the rows page and the grid. The film's id can take up to five seconds.
@MainActor final class LiveTVGlassFilmStart: ObservableObject {
    /// The last film pressed could not be started.
    @Published var hasFailed = false
    private var task: Task<Void, Never>?

    /// A second press while one is on its way does nothing.
    func start(
        make: @escaping @Sendable () async -> LiveTVGlassFilmPlayRequest?, play: @escaping (LiveTVGlassFilmPlayRequest) -> Void
    ) {
        guard task == nil else { return }
        hasFailed = false
        task = Task {
            let work = Task.detached(priority: .userInitiated) { await make() }
            let request = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            task = nil
            if let request { play(request) } else { hasFailed = true }
        }
    }

    /// The viewer left meanwhile: nothing starts any more.
    func stop() {
        task?.cancel()
        task = nil
    }
}

/// The film rows of one provider. Another provider gets a model of its own.
@MainActor final class LiveTVGlassFilmRowsModel: ObservableObject {
    enum State: Equatable {
        case loading
        /// With the refresh's own words, when it had any.
        case failed(String?)
        case rows([IPTVFilmRow])
    }

    @Published private(set) var state: State = .loading

    private let profileID: String
    private let sourceID: UUID
    private let store: IPTVFilmStore
    private let refresher: LiveTVGlassFilmRefresher
    private var loading: Task<Void, Never>?
    /// The store's revision the state was read at.
    private var revision: Int?

    init(profileID: String, sourceID: UUID, store: IPTVFilmStore = .shared, refresher: LiveTVGlassFilmRefresher? = nil) {
        self.profileID = profileID
        self.sourceID = sourceID
        self.store = store
        self.refresher = refresher ?? .shared
    }

    /// The first time the page is there. Not again when it comes back from under another one: the highlight would jump.
    func start() {
        guard loading == nil else { return }
        load()
    }

    /// The viewer came back to the Library: reads again when a new list arrived meanwhile.
    func visit() {
        let store = store, profileID = profileID, shown = revision
        Task {
            let current = await Task.detached(priority: .userInitiated) { store.revision(for: profileID) }.value
            // Nil while the first load runs.
            guard let shown, shown == revision, current != shown else { return }
            load()
        }
    }

    func retry() {
        state = .loading
        load()
    }

    private func load() {
        loading?.cancel()
        loading = Task {
            if await showRows() { return }
            guard !Task.isCancelled else { return }
            // Never loaded, damaged or cleared by tvOS: load the list again.
            state = .loading
            let outcome = await refresh()
            guard !Task.isCancelled else { return }
            if let outcome, !outcome.failed, await showRows() { return }
            guard !Task.isCancelled else { return }
            state = .failed(outcome.flatMap { $0.failed && !$0.message.isEmpty ? $0.message : nil })
        }
    }

    /// False when there is no list.
    private func showRows() async -> Bool {
        let store = store, profileID = profileID, sourceID = sourceID
        let read = await Task.detached(priority: .userInitiated) {
            // First: a list that comes in between is then read at the next visit.
            (revision: store.revision(for: profileID), rows: Self.rows(store: store, profileID: profileID, sourceID: sourceID))
        }.value
        guard !Task.isCancelled else { return false }
        revision = read.revision
        guard let rows = read.rows else { return false }
        state = .rows(rows)
        return true
    }

    /// Nil when there is no readable list. Never on the main actor.
    nonisolated static func rows(store: IPTVFilmStore, profileID: String, sourceID: UUID) -> [IPTVFilmRow]? {
        guard store.state(profileID: profileID, sourceID: sourceID) != nil else { return nil }
        return rows(
            categories: store.categories(profileID: profileID, sourceID: sourceID),
            tmdbAvailable: store.hasPopularity(profileID: profileID, sourceID: sourceID)
        ) { store.answer($0, profileID: profileID, sourceID: sourceID) }
    }

    /// Asks for `IPTVFilmRows.rowLimit` films a row at most, never for a whole list.
    nonisolated static func rows(
        categories: [IPTVFilmCategory], tmdbAvailable: Bool, ask: (IPTVFilmQuestion) -> [IPTVFilmSummary]
    ) -> [IPTVFilmRow] {
        IPTVFilmRows.plans(categories: categories, tmdbAvailable: tmdbAvailable)
            .compactMap { IPTVFilmRows.row(for: $0, ask: ask) }
    }

    /// Waits for the run under way, else for one of its own. Nil when it ended without a result or could not start.
    private func refresh() async -> IPTVFilmRefresh.Outcome? {
        let key = LiveTVGlassFilmRefresher.Key(profileID: profileID, sourceID: sourceID)
        if refresher.runs[key]?.isRunning != true {
            guard let source = refresher.eligibleSources(profileID: profileID).first(where: { $0.id == sourceID }),
                  refresher.start(profileID: profileID, source: source) else { return nil }
        }
        while refresher.runs[key]?.isRunning == true {
            guard !Task.isCancelled else { return nil }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return refresher.runs[key]?.outcome
    }
}
