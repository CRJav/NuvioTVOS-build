import Foundation
import Combine

/// 2.5 T6: runs the film refreshes (`IPTVFilmRefresh`), by hand and by themselves. One run per profile and provider at a
/// time, never together with that provider's channel or guide reload (`LiveTVGlassProviderLock`). Runs nothing with the
/// profile's Live TV switch off. Kept apart from `LiveTVGlassReloader`'s runs, as on Android: each has its own result line.
@MainActor final class LiveTVGlassFilmRefresher: ObservableObject {
    typealias Key = LiveTVGlassReloader.Key
    typealias Work = @Sendable (
        _ source: IPTVSource,
        _ profileID: String,
        _ remembered: IPTVFilmRemembered,
        _ nowMs: Int64,
        _ isStillWanted: @escaping @Sendable () -> Bool
    ) async -> IPTVFilmRefresh.Result

    struct Run: Equatable {
        /// Also while it waits for the provider's channel or guide reload.
        var isRunning: Bool
        var outcome: IPTVFilmRefresh.Outcome?
    }

    /// Everything outside this class; tests put in their own.
    @MainActor struct Parts {
        var store: IPTVFilmStore = .shared
        var servers = IPTVFilmServerStore()
        var lock: LiveTVGlassProviderLock = .shared
        /// Nil: `IPTVFilmRefresh` with `store` and `servers`.
        var work: Work?
        /// False when the recording login could not be read.
        var rememberLogin: @MainActor () -> Bool = { LiveTVGlassFilmServers.rememberSavedLogin() }
        /// Continue Watching may show a number for a film that a new list has a title for (2.5 T9).
        var repairTitles: @MainActor () -> Void = {
            ContinueWatchingBuilder.repairProviderTitlesIfNeeded(reason: "film list arrived")
        }
        var isVideoOpen: @MainActor () -> Bool = { LiveTVGlassFilmGate.isVideoOpen }
        var sleep: @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
        var nowMs: @MainActor () -> Int64 = { LiveTVGlassStores.epochMs(Date()) }
    }

    /// Posted when a provider's films, what is remembered about them or its "Use VOD" changed, and when the player measured a copy:
    /// object the profile id (String), userInfo `sourceID` (UUID).
    nonisolated static let didUpdate = Notification.Name("LiveTVGlassFilmRefresherDidUpdate")
    static let shared = LiveTVGlassFilmRefresher()

    /// From the start of the app, or the return to it, to the first look for films that are due.
    static let startDelay: TimeInterval = 15
    /// Between two looks whether the video is still open.
    static let lookInterval: TimeInterval = 30

    /// A result stays until the next run or `clearResult`.
    @Published private(set) var runs: [Key: Run] = [:]

    private struct Active {
        let runID: UUID
        let task: Task<IPTVFilmRefresh.Outcome?, Never>
    }

    private let parts: Parts
    private var active: [Key: Active] = [:]
    /// Automatic runs that wait for their turn, first come first served.
    private var queue: [Key] = []
    private var queueTask: Task<Void, Never>?
    /// The running ones that began by themselves: one that waited for a reload looks again whether a video is open.
    private var automatic: Set<Key> = []
    /// The profiles whose look at app start was made in this process.
    private var startedProfiles: Set<String> = []
    /// The profiles whose first look still waits for `startDelay`.
    private var waitingChecks: Set<String> = []

    init(parts: Parts? = nil) { self.parts = parts ?? Parts() }

    // MARK: - Starting

    /// By hand: runs whatever plays. False when that provider's film run is running or waiting, or the switch is off.
    @discardableResult
    func start(profileID: String, source: IPTVSource) -> Bool {
        let key = Key(profileID: profileID, sourceID: source.id)
        automatic.remove(key)
        return begin(key, source: source) != nil
    }

    /// Saves the address of the film list of `source`'s server, then loads the films of `source` and of the profile's other
    /// providers on that server. A run under way still has the old address: it is given up. False when the text is no
    /// address; nothing changes then.
    func saveListAddress(_ typed: String, profileID: String, source: IPTVSource) -> Bool {
        guard LiveTVGlassSwitch.isOn(profileID: profileID), !IPTVFilmText.isBlank(typed),
              parts.servers.setAddress(typed, forServer: source.playlistURL) else { return false }
        let server = LiveTVGlassDvr.normalizeServerUrl(source.playlistURL)
        let others = eligibleSources(profileID: profileID).filter {
            $0.id != source.id && LiveTVGlassDvr.normalizeServerUrl($0.playlistURL) == server
        }
        for source in [source] + others {
            active.removeValue(forKey: Key(profileID: profileID, sourceID: source.id))?.task.cancel()
            start(profileID: profileID, source: source)
        }
        return true
    }

    /// Forgets that address. The films stay.
    func clearListAddress(of source: IPTVSource) {
        _ = parts.servers.setAddress(nil, forServer: source.playlistURL)
    }

    /// "Use VOD" of a provider.
    func setUseVod(_ on: Bool, profileID: String, sourceID: UUID) {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return }
        LiveTVGlassUseVodStore(profileID: profileID)?.set(on, sourceID: sourceID)
        NotificationCenter.default.post(name: Self.didUpdate, object: profileID, userInfo: ["sourceID": sourceID])
    }

    /// By itself: once no video is open, one provider after another. Ignored when that provider is running or queued.
    func startWhenIdle(profileID: String, sourceID: UUID) {
        let key = Key(profileID: profileID, sourceID: sourceID)
        guard LiveTVGlassSwitch.isOn(profileID: profileID), active[key] == nil, !queue.contains(key) else { return }
        queue.append(key)
        guard queueTask == nil else { return }
        queueTask = Task { await self.workQueue() }
    }

    /// At app start, on a return to the foreground and when the switch goes on: refreshes what is due. The task ends when
    /// the due providers are queued; nil with the switch off or while an earlier check still waits.
    @discardableResult
    func checkAtStart(profileID: String) -> Task<Void, Never>? {
        guard !profileID.isEmpty, LiveTVGlassSwitch.isOn(profileID: profileID) else { return nil }
        _ = parts.rememberLogin()
        prune(profileID: profileID)
        guard waitingChecks.insert(profileID).inserted else { return nil }
        return Task {
            await parts.sleep(Self.startDelay)
            waitingChecks.remove(profileID)
            guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return }
            let isFirst = startedProfiles.insert(profileID).inserted
            for source in await dueSources(profileID: profileID, moment: isFirst ? .appStart : .job) {
                startWhenIdle(profileID: profileID, sourceID: source.id)
            }
        }
    }

    /// The background task's part: what is due, one after another; ends when the task is cancelled or a video opens.
    func runDueJobs(profileID: String) async -> (failed: Int, done: Int) {
        var result = (failed: 0, done: 0)
        guard !profileID.isEmpty, LiveTVGlassSwitch.isOn(profileID: profileID) else { return result }
        // The app may have been launched in the background, without the check at its start.
        _ = parts.rememberLogin()
        for due in await dueSources(profileID: profileID, moment: .job) {
            guard !Task.isCancelled, !parts.isVideoOpen() else { break }
            let key = Key(profileID: profileID, sourceID: due.id)
            // Read again: an earlier one may have taken minutes.
            guard let source = eligibleSources(profileID: profileID).first(where: { $0.id == due.id }),
                  let task = begin(key, source: source) else { continue }
            automatic.insert(key)
            let outcome = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard let outcome else { continue }
            if outcome.failed { result.failed += 1 } else { result.done += 1 }
        }
        return result
    }

    /// The providers whose films are refreshed by themselves ("Use VOD" on); none when the switch is off or the list can't be read.
    func eligibleSources(profileID: String) -> [IPTVSource] { Self.eligibleSources(profileID: profileID) }

    /// The same from any thread, in the viewer's order; the source list of a film's page asks it too.
    nonisolated static func eligibleSources(profileID: String) -> [IPTVSource] {
        guard LiveTVGlassSwitch.isOn(profileID: profileID),
              let sources = try? IPTVSourceStore().load(profileID: profileID) else { return [] }
        let useVod = LiveTVGlassUseVodStore(profileID: profileID)
        return sources.filter { $0.isEnabled && $0.kind == .xtream && useVod?.isOn(sourceID: $0.id) != false }
    }

    // MARK: - Ending

    /// Forgets a finished run's result; a running one goes on.
    func clearResult(profileID: String, sourceID: UUID) {
        let key = Key(profileID: profileID, sourceID: sourceID)
        guard active[key] == nil else { return }
        runs[key] = nil
    }

    /// Forgets everything about a provider that was removed or is another account now: its run, result, films and state.
    /// Call it after the provider's change is saved, so that a run just finishing can't put its films back.
    func forget(profileID: String, sourceID: UUID) {
        let key = Key(profileID: profileID, sourceID: sourceID)
        queue.removeAll { $0 == key }
        active.removeValue(forKey: key)?.task.cancel()
        automatic.remove(key)
        runs[key] = nil
        LiveTVGlassFilmStateStore(profileID: profileID)?.remove(sourceID: sourceID)
        // Here and not in the background: a later delete could hit the films of the next run.
        parts.store.removeSource(profileID: profileID, sourceID: sourceID)
    }

    // MARK: - What is due

    private func prune(profileID: String) {
        // An unreadable list must not look like an empty one.
        guard let sources = try? IPTVSourceStore().load(profileID: profileID) else { return }
        let ids = Set(sources.map(\.id))
        Task.detached(priority: .utility) { [store = parts.store] in store.prune(profileID: profileID, keeping: ids) }
    }

    private func dueSources(profileID: String, moment: IPTVFilmRefreshPolicy.Moment) async -> [IPTVSource] {
        guard let states = LiveTVGlassFilmStateStore(profileID: profileID) else { return [] }
        let remembered = states.load()
        let nowMs = parts.nowMs()
        let candidates = eligibleSources(profileID: profileID).map { source in
            (source: source,
             remembered: remembered[source.id.uuidString] ?? IPTVFilmRemembered(),
             route: LiveTVGlassFilmServers.route(of: source, servers: parts.servers))
        }
        // The store must not be asked on the main actor.
        let reasons = await Task.detached(priority: .utility) { [store = parts.store] in
            candidates.map { candidate in
                IPTVFilmRefreshPolicy.isDue(
                    moment: moment,
                    remembered: candidate.remembered,
                    fileExists: store.exists(profileID: profileID, sourceID: candidate.source.id),
                    route: candidate.route,
                    hasCategories: !store.categories(profileID: profileID, sourceID: candidate.source.id).isEmpty,
                    nowMs: nowMs
                )
            }
        }.value
        var due: [IPTVSource] = []
        for (candidate, reason) in zip(candidates, reasons) {
            guard let reason else { continue }
            if reason == .noCategories {
                // At once, as Android: another start of the app within the pause does not choose it again.
                var state = states.load()[candidate.source.id.uuidString] ?? candidate.remembered
                state.categoryAttemptMs = nowMs
                states.save(state, sourceID: candidate.source.id)
            }
            due.append(candidate.source)
        }
        return due
    }

    // MARK: - Running

    private func workQueue() async {
        while !queue.isEmpty {
            guard !parts.isVideoOpen() else {
                await parts.sleep(Self.lookInterval)
                continue
            }
            let key = queue.removeFirst()
            // Removed, turned off or without the switch meanwhile: dropped.
            guard let source = eligibleSources(profileID: key.profileID).first(where: { $0.id == key.sourceID }),
                  let task = begin(key, source: source) else { continue }
            automatic.insert(key)
            // A video was opened while it waited for the provider: back into the queue.
            if await task.value == nil, parts.isVideoOpen(), active[key] == nil, !queue.contains(key) { queue.append(key) }
        }
        queueTask = nil
    }

    /// Nil when that provider is running already or the switch is off.
    private func begin(_ key: Key, source: IPTVSource) -> Task<IPTVFilmRefresh.Outcome?, Never>? {
        guard LiveTVGlassSwitch.isOn(profileID: key.profileID), active[key] == nil else { return nil }
        queue.removeAll { $0 == key }
        let runID = UUID()
        let generation = IPTVSourceStore.generation(for: key.profileID)
        runs[key] = Run(isRunning: true, outcome: nil)
        let task = Task { await self.perform(key, runID: runID, source: source, generation: generation) }
        active[key] = Active(runID: runID, task: task)
        return task
    }

    private func perform(
        _ key: Key,
        runID: UUID,
        source: IPTVSource,
        generation: UInt64
    ) async -> IPTVFilmRefresh.Outcome? {
        let outcome = await refresh(key, runID: runID, source: source, generation: generation)
        // Forgotten meanwhile: another run may be there now.
        guard active[key]?.runID == runID else { return nil }
        active[key] = nil
        automatic.remove(key)
        runs[key] = outcome.map { Run(isRunning: false, outcome: $0) }
        return outcome
    }

    private func refresh(
        _ key: Key,
        runID: UUID,
        source: IPTVSource,
        generation: UInt64
    ) async -> IPTVFilmRefresh.Outcome? {
        do {
            try await parts.lock.acquire(key)
        } catch {
            return nil
        }
        defer { parts.lock.release(key) }
        if automatic.contains(key), parts.isVideoOpen() { return nil }
        let profileID = key.profileID
        let isStillWanted: @Sendable () -> Bool = {
            Self.isStored(source, profileID: profileID, generation: generation)
        }
        // The wait may have been long.
        guard isStillWanted(), let states = LiveTVGlassFilmStateStore(profileID: profileID) else { return nil }
        let isLoginKnown = parts.rememberLogin()
        // Without the login this may be the recording server, which must never be asked itself.
        let isRefused = !isLoginKnown && LiveTVGlassFilmServers.route(of: source, servers: parts.servers).mayAskServer
        let work = isRefused
            ? Self.loginUnreadable
            : parts.work ?? Self.filmRefresh(store: parts.store, servers: parts.servers)
        let remembered = states.load()[source.id.uuidString] ?? IPTVFilmRemembered()
        let nowMs = parts.nowMs()
        let download = Task.detached(priority: .utility) {
            await work(source, profileID, remembered, nowMs, isStillWanted)
        }
        let result = await withTaskCancellationHandler { await download.value } onCancel: { download.cancel() }
        guard let outcome = result.outcome, active[key]?.runID == runID, isStillWanted() else { return nil }
        states.save(result.remembered, sourceID: source.id)
        // Every attempt changes what is remembered.
        NotificationCenter.default.post(name: Self.didUpdate, object: profileID, userInfo: ["sourceID": source.id])
        if !outcome.failed, profileID == WatchProgressLedger.activeProfileId {
            parts.repairTitles()
        }
        return outcome
    }

    /// Asks nobody. Not noted as an attempt, so that the next look tries again.
    nonisolated private static let loginUnreadable: Work = { _, _, remembered, _, _ in
        let reason = "Saved recording login could not be read"
        var new = remembered
        new.lastError = reason
        let outcome = IPTVFilmRefresh.Outcome(
            count: 0, failed: true, message: "Movie list refresh failed: \(reason)", isTransient: true
        )
        return IPTVFilmRefresh.Result(outcome: outcome, remembered: new)
    }

    private static func filmRefresh(store: IPTVFilmStore, servers: IPTVFilmServerStore) -> Work {
        let refresh = IPTVFilmRefresh(store: store, servers: servers)
        return { source, profileID, remembered, nowMs, isStillWanted in
            await refresh.run(
                source: source, profileID: profileID, remembered: remembered, nowMs: nowMs, isStillWanted: isStillWanted
            )
        }
    }

    /// Whether the profile, with the switch on, still has this provider with the same server and user. Asked while the
    /// film store is locked, on any thread: it uses neither the store nor the main actor.
    nonisolated private static func isStored(_ source: IPTVSource, profileID: String, generation: UInt64) -> Bool {
        guard LiveTVGlassSwitch.isOn(profileID: profileID),
              IPTVSourceStore.generation(for: profileID) == generation,
              let stored = try? IPTVSourceStore().load(profileID: profileID) else { return false }
        return stored.contains {
            $0.id == source.id && $0.kind == source.kind
                && $0.playlistURL == source.playlistURL && $0.username == source.username
        }
    }
}
