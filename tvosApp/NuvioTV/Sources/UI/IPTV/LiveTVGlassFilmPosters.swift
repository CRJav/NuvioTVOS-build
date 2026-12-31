import Foundation

/// 2.5 T10: the posters of a provider's films, asked of TMDB by id when a card comes on screen (Android fetchPoster). What
/// TMDB said is kept in one small file in Caches, so a film is asked for once.
actor LiveTVGlassFilmPosters {
    /// Everything outside this class; tests put in their own.
    struct Parts: Sendable {
        /// The language of the profile's posters; nil when it shows none (TMDB or its artwork off, no key).
        var language: @Sendable () -> String? = { LiveTVGlassFilmPosters.profileLanguage() }
        var ask: @Sendable (Int) async -> TmdbDetailsService.FilmPoster = { await TmdbDetailsService.filmPoster(tmdbId: $0) }
        var now: @Sendable () -> Date = { Date() }
        var file = LiveTVGlassFilmPosters.defaultFile
        var writeDelay: TimeInterval = 2
        var limit = 5_000
    }

    private struct Entry: Codable {
        /// Nil: TMDB has no poster of the film.
        var url: String?
        var asked: Date
    }

    static let shared = LiveTVGlassFilmPosters()
    /// As on Android.
    static let requestsAtOnce = 4
    static let askAgainAfter: TimeInterval = 30 * 24 * 3_600

    private static var defaultFile: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("LiveTVGlassFilmPosters.json")
    }

    private let parts: Parts
    /// By language and TMDB id; nil until the file was read.
    private var entries: [String: Entry]?
    private var asking: [String: Task<TmdbDetailsService.FilmPoster, Never>] = [:]
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    private var writing: Task<Void, Never>?

    init(parts: Parts = Parts()) { self.parts = parts }

    /// Nil without a TMDB id, without a poster and while nothing is known. A caller cancelled before its request started asks
    /// nothing; a started request goes on and is remembered.
    func poster(tmdbID: String?) async -> String? {
        guard let id = tmdbID.flatMap({ Int(IPTVFilmText.trimmed($0)) }), id > 0,
              let language = parts.language() else { return nil }
        let key = "\(language)|\(id)"
        while !Task.isCancelled {
            if let known = remembered(key) { return known.url }
            if let request = asking[key] { return Self.url(await request.value) }
            if asking.count < Self.requestsAtOnce {
                let request = Task { await self.ask(id, key: key, language: language) }
                asking[key] = request
                return Self.url(await request.value)
            }
            await waitForARequestToEnd()
        }
        return nil
    }

    private static func profileLanguage() -> String? {
        let store = ProfileSettings.current
        guard (store.object(forKey: SettingsKey.tmdbEnabled) as? Bool) ?? false, TmdbDetailsService.useArtwork,
              TmdbDetailsService.resolvedApiKey(in: store) != nil else { return nil }
        return TmdbMetadataLanguage.resolvedLanguage(in: store)
    }

    private static func url(_ poster: TmdbDetailsService.FilmPoster) -> String? {
        if case .url(let url) = poster { return url }
        return nil
    }

    // MARK: - Asking

    private func ask(_ id: Int, key: String, language: String) async -> TmdbDetailsService.FilmPoster {
        let answer = await parts.ask(id)
        asking[key] = nil
        // Another profile or language meanwhile: the answer may be in that one.
        if answer != .unavailable, parts.language() == language { remember(Self.url(answer), key) }
        // All of them: one alone may have left or find its answer, and would wake no other.
        let waiters = waiting
        waiting = []
        waiters.forEach { $0.continuation.resume() }
        return answer
    }

    private func waitForARequestToEnd() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() } else { waiting.append((id, continuation)) }
            }
        } onCancel: {
            Task { await self.stopWaiting(id) }
        }
    }

    private func stopWaiting(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume()
    }

    // MARK: - Remembering

    private func loaded() -> [String: Entry] {
        if let entries { return entries }
        let stored = (try? Data(contentsOf: parts.file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        entries = stored
        return stored
    }

    private func remembered(_ key: String) -> Entry? {
        guard let entry = loaded()[key] else { return nil }
        if entry.url == nil, parts.now().timeIntervalSince(entry.asked) >= Self.askAgainAfter { return nil }
        return entry
    }

    private func remember(_ url: String?, _ key: String) {
        var all = loaded()
        all[key] = Entry(url: url, asked: parts.now())
        while all.count > parts.limit, let oldest = all.min(by: { ($0.value.asked, $0.key) < ($1.value.asked, $1.key) }) {
            all[oldest.key] = nil
        }
        entries = all
        guard writing == nil else { return }
        writing = Task {
            try? await Task.sleep(nanoseconds: UInt64(parts.writeDelay * 1_000_000_000))
            writing = nil
            guard let data = try? JSONEncoder().encode(loaded()) else { return }
            try? data.write(to: parts.file, options: .atomic)
        }
    }
}
