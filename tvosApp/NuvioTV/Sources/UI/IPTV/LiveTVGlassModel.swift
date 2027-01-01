import Foundation
import Combine

/// Data model of the glass Live TV screen (generation 2): IPTVLiveView's source, lineup and guide
/// load path copied over published state, plus the providers/folders, selection, channels, programmes
/// and search the glass screen reads. Same Core calls in the same order as the view; the view's
/// `isActive && scenePhase == .active` guards become `isActive` (`setActive(_:)`).
/// No VOD, no sports preferences; the only store writes are the view's own (favourite order,
/// LoadedCache, home snapshot, disk lineup and guide caches), plus (2.2) the channel menu's writes
/// (favourites, hide, rename, Recent) and the device-local `LiveTVGlassStores`.
@MainActor final class LiveTVGlassModel: ObservableObject {
    enum Selection: Equatable {
        case favorites
        case recent
        case folder(sourceID: UUID, folderID: String)
        case group(id: String)
    }

    struct Folder: Identifiable, Equatable {
        /// The channel group.
        let id: String
        let name: String
        let channelCount: Int
        let isLocked: Bool
    }

    struct ProviderSection: Identifiable, Equatable {
        let id: UUID
        let name: String
        let folders: [Folder]
    }

    /// Start on the last channel's play (2.2.1 T7).
    struct StartLastPlay: Equatable {
        let channel: IPTVBaseChannel
        /// The channel's folder's visible channels (hidden and locked-out ones dropped), the player's channel list.
        let channels: [IPTVBaseChannel]
    }

    struct Group: Identifiable, Equatable {
        let id: String
        let name: String
        let channelCount: Int
        let isLocked: Bool
    }

    enum PanelEntry: Equatable {
        case group(String)
        case myGroups
        case folder(sourceID: UUID, folderID: String)
        case provider(UUID)
    }

    /// A provider's "Refresh playlist and guide" (2.2 T6; Android LiveTvViewModel.refreshProviderPlaylist):
    /// the step while it runs, else the last result until `clearRefreshResult(sourceID:)`.
    struct ProviderRefresh: Equatable {
        enum Step: Equatable {
            /// Step 1; `totalBytes` > 0 only for an M3U download whose length is known.
            case channels(bytesRead: Int64, totalBytes: Int64)
            /// Step 2, with the programmes the guide loader has reported so far.
            case guide(programmes: Int)
        }

        var step: Step?
        var failed = false
        var resultLine: String?

        var isRunning: Bool { step != nil }
    }

    struct ProgrammeBox: Equatable {
        let programme: IPTVProgramme?
        let next: IPTVProgramme?
        let isFuture: Bool
        let minutesLeft: Int?
    }

    /// Guide window shown at once, in minutes.
    static let windowMinutes = 150
    /// Android RECENTLY_WATCHED_LIMIT.
    private static let recentLimit = 20
    /// Hits kept per search pass.
    private static let searchPassLimit = 50
    /// The model most recently made (Settings > Live TV reads it when its profile matches, 2.2 T5).
    private(set) static weak var current: LiveTVGlassModel?
    /// "Open Live TV to" ran in this process (once per launch, Android _openToHandled); "Where I left off" is saved
    /// only after it, so the first empty provider list never overwrites it (Android LiveTvScreen.kt:258-263).
    /// Not private: each test starts as a new launch.
    static var openToHandled = false
    /// Per profile, for this launch (2.2.1 T25): the open place and the last focused channel, which Android's view
    /// model keeps across a tab change; the screen and this model are rebuilt when the tab leaves the tree.
    private static var rememberedSelections: [String: Selection] = [:]
    private static var rememberedChannelIDs: [String: String] = [:]
    /// Profiles whose lineup or guide changed while only Sports read it (2.6 T7): the favourites order is not reconciled
    /// and Home's snapshot not published yet. Static, as the `LoadedCache` entry outlives the model.
    private static var skippedForSports: Set<String> = []
    /// A provider version's last failed fetch: `refreshChannelNames` leaves it alone for `failurePause`.
    private static var failedFetches: [UUID: (source: IPTVSource, at: Date)] = [:]
    private static let failurePause: TimeInterval = 10 * 60
    /// The network calls; tests put in their own.
    static var fetchPayload: @Sendable (IPTVSource, URL) async throws -> IPTVLoadedSourcePayload = {
        try await LiveTVGlassReloader.fetchSourcePayload(for: $0, url: $1)
    }
    static var fetchGuide: @Sendable (
        IPTVLoadedSourcePayload, Range<Date>, IPTVGuideLoader, @escaping @MainActor @Sendable ([IPTVProgramme]) async -> Void
    ) async throws -> IPTVGuideBatch = {
        try await LiveTVGlassReloader.loadGuide(for: $0, window: $1, guideLoader: $2, onBatch: $3)
    }
    /// This visit is Start on the last channel's (2.2.1 T7): "Open Live TV to" waits for the user's own visit.
    private var startLastVisit = false

    let profileID: String
    private let loadedCache: IPTVLiveView.LoadedCache

    private let sourceStore = IPTVSourceStore()
    private let guideLoader = IPTVGuideLoader()

    private(set) var isActive = false
    /// The Sports tab reads this model (2.6 T7): it then loads without Live TV, but runs none of Live TV's arrival steps.
    private(set) var isReadBySports = false
    /// No Live TV screen holds this model.
    private var heldOnlyBySports = false
    private var wasReadBySports = false
    /// A newer model took over from this one, which only Sports held.
    private var isRetired = false
    /// The Live TV screen that appeared last, until it disappears.
    private var shownScreenID: UUID?
    private var isAdopting = false
    /// Rises with every change of the lineup, guide, hidden channels, locks, guide overrides or sources.
    private(set) var lineupRevision = 0

    @Published private(set) var sources: [IPTVSource] = [] {
        didSet { if sources != oldValue { lineupRevision &+= 1 } }
    }
    @Published private(set) var sourcesLoaded = false
    /// A pending auto-tune (Home's row, a reminder's Watch) is skipped while loading (its consume runs inside the
    /// rebuild, before `loading` clears), so it is taken when loading ends (2.2.1 T23; build 97 evidence 3 A-C:
    /// "Starting…" with no stream asked until the next `restoreSources`).
    @Published private(set) var loading = false {
        didSet { if oldValue, !loading { consumePendingAutoTuneIfNeeded() } }
    }
    @Published private(set) var errorMessage: String?
    @Published private(set) var loadingSourceIDs: Set<UUID> = []
    @Published private(set) var preparedLineup = IPTVPreparedLineup.empty {
        didSet { lineupRevision &+= 1 }
    }
    @Published private(set) var favoriteKeys: [String: String] = [:]
    @Published private(set) var favorites: Set<String> = []
    @Published private(set) var favoriteOrder: [String] = []
    @Published private(set) var channelPreferences = IPTVChannelPreferences.empty {
        didSet { if channelPreferences.hiddenChannelKeys != oldValue.hiddenChannelKeys { lineupRevision &+= 1 } }
    }
    @Published private(set) var recentChannelKeys: [String] = []
    @Published private(set) var guideByChannel: [String: [IPTVProgramme]] = [:] {
        didSet { lineupRevision &+= 1 }
    }
    @Published private(set) var guideRevision = 0
    @Published private(set) var guideNow = Date()
    @Published private(set) var guideNextRefresh: Date?
    @Published private(set) var guideFailures = 0
    @Published private(set) var guideUnavailable = false
    @Published private(set) var providerSections: [ProviderSection] = []
    /// Every change after "Open Live TV to" ran is saved as "Where I left off" (2.2.1 T7).
    @Published private(set) var selection: Selection? {
        didSet {
            guard !isAdopting else { return }
            Self.rememberedSelections[profileID] = selection
            saveLastDestination(previous: oldValue)
        }
    }
    @Published private(set) var channels: [IPTVIndexedChannel] = []
    @Published private(set) var autoTuneChannelID: String?
    /// Start on the last channel (2.2.1 T7): the channel to play full screen and its folder's visible channels.
    @Published private(set) var startLastPlay: StartLastPlay?
    /// My Groups (filled in 2.2).
    @Published private(set) var groups: [Group] = []
    /// "Show locked" is on for this profile (`LiveTVGlassLockSession`).
    @Published private(set) var showingLocked = false {
        didSet { if showingLocked != oldValue { lineupRevision &+= 1 } }
    }
    @Published private(set) var reminders: [LiveTVGlassReminder] = []
    @Published private(set) var isPinSet = false
    /// Guide-source overrides, channel key to EPG id (`LiveTVGlassGuideOverrideStore`), kept in memory so
    /// `programmes(for:)` reads no store and rows redraw on a change.
    @Published private(set) var guideOverrides: [String: String] = [:] {
        didSet { if guideOverrides != oldValue { lineupRevision &+= 1 } }
    }
    /// Per-provider refresh state (2.2 T6), keyed by source id: this profile's `LiveTVGlassReloader` runs.
    @Published private(set) var providerRefresh: [UUID: ProviderRefresh] = [:]
    /// This profile's film refreshes (2.5 T7, `LiveTVGlassFilmRefresher`), keyed by source id. Apart from
    /// `providerRefresh`: both can run and show their result at the same time.
    @Published private(set) var filmRuns: [UUID: LiveTVGlassFilmRefresher.Run] = [:]
    /// The Live TV options (2.2.1, `LiveTVGlassDisplayOptions`), reloaded when a setter posts.
    @Published private(set) var displaySettings = LiveTVGlassDisplaySettings()

    private var loadedSourcesByID: [UUID: IPTVLoadedSourcePayload] = [:]
    private var loadTask: Task<Void, Never>?
    private var requestID = UUID()
    private var guideTask: Task<Void, Never>?
    private var guideRequestID: UUID?
    /// `refreshChannelNames`' run (2.6 T7).
    private var namesRun: (id: UUID, task: Task<Bool, Never>)?
    private var rebuildSerial = 0
    /// The providers in `preparedLineup`, in order, as they were saved when it was built.
    private var lineupSources: [IPTVSource] = []
    /// Lineups being built from payloads already in memory (no `loadTask`).
    private var memoryRebuilds = 0
    private var categoryPreferencesBySource: [UUID: IPTVCategoryPreferences] = [:]
    /// Payload channel names keyed "\(sourceID.uuidString)|\(rawChannelID)", for search by original name.
    private var originalNamesByKey: [String: String] = [:]
    /// Stored My Groups, ordered (`LiveTVGlassGroupStore`).
    private var glassGroups: [LiveTVGlassGroup] = [] {
        didSet { if glassGroups != oldValue { lineupRevision &+= 1 } }
    }
    private var lockedFolders: Set<LiveTVGlassLockedFolder> = [] {
        didSet { if lockedFolders != oldValue { lineupRevision &+= 1 } }
    }
    private var lockSessionObserver: AnyCancellable?
    /// Reloads `reminders` when the store saves (this model, or the reminder pop-up's Dismiss/Watch; 2.2 T8).
    private var reminderStoreObserver: AnyCancellable?
    /// Settings > Live TV writes (2.2.1): the source list, favourites or a removed provider's data, and the options.
    private var sourcesObserver: AnyCancellable?
    private var settingsDataObserver: AnyCancellable?
    private var displayOptionsObserver: AnyCancellable?
    /// Set while this model writes "Where I left off"; its own `displayOptionsObserver` skips that post.
    private var writingLastDestination = false
    /// `LiveTVGlassReloader` (2.2.1 T3): its runs mirrored into `providerRefresh`, its results applied.
    private var reloaderRunsObserver: AnyCancellable?
    private var reloaderResultObserver: AnyCancellable?
    private var filmRunsObserver: AnyCancellable?
    /// `favoritesDidChange` (2.3 T4): a toggle here or on the glass player's star.
    private var favoritesObserver: AnyCancellable?
    /// Reloader runs whose result the provider menu has closed over (`clearRefreshResult`).
    private var dismissedRefreshRunIDs: Set<UUID> = []

    init(profileID: String, loadedCache: IPTVLiveView.LoadedCache) {
        self.profileID = profileID
        self.loadedCache = loadedCache
        if let previous = Self.current, previous.heldOnlyBySports { previous.retire() }
        Self.current = self
        showingLocked = LiveTVGlassLockSession.shared.isShowingLocked(profileID: profileID)
        lockSessionObserver = LiveTVGlassLockSession.shared.$unlockedProfileID.sink { [weak self] unlockedID in
            MainActor.assumeIsolated {
                guard let self else { return }
                let showing = !self.profileID.isEmpty && unlockedID == self.profileID
                guard showing != self.showingLocked else { return }
                self.showingLocked = showing
                self.recomputeLists()
            }
        }
        reminderStoreObserver = NotificationCenter.default.publisher(for: LiveTVGlassReminderStore.didChange)
            .sink { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let changedID = note.object as? String, changedID == self.profileID else { return }
                    self.reminders = LiveTVGlassReminder.pruned(
                        LiveTVGlassReminderStore(profileID: self.profileID)?.load() ?? [],
                        nowMs: LiveTVGlassStores.epochMs(Date())
                    )
                }
            }
        displaySettings = LiveTVGlassDisplayOptions(profileID: profileID)?.load() ?? LiveTVGlassDisplaySettings()
        sourcesObserver = NotificationCenter.default.publisher(for: .iptvSourcesDidChange)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.isActive || self.isReadBySports { self.restoreSources() } else { self.reloadStoredData() }
                }
            }
        settingsDataObserver = NotificationCenter.default.publisher(for: LiveTVGlassStores.settingsDataDidChange)
            .sink { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let changedID = note.object as? String, changedID == self.profileID else { return }
                    self.reloadStoredData()
                }
            }
        displayOptionsObserver = NotificationCenter.default.publisher(for: LiveTVGlassDisplayOptions.didChange)
            .sink { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let changedID = note.object as? String, changedID == self.profileID,
                          !self.writingLastDestination else { return }
                    self.displaySettings = LiveTVGlassDisplayOptions(profileID: self.profileID)?.load() ?? LiveTVGlassDisplaySettings()
                }
            }
        reloaderRunsObserver = LiveTVGlassReloader.shared.$runs.sink { [weak self] runs in
            MainActor.assumeIsolated {
                self?.mirrorReloaderRuns(runs)
            }
        }
        filmRunsObserver = LiveTVGlassFilmRefresher.shared.$runs.sink { [weak self] runs in
            MainActor.assumeIsolated {
                self?.mirrorFilmRuns(runs)
            }
        }
        reloaderResultObserver = NotificationCenter.default.publisher(for: LiveTVGlassReloader.didUpdate)
            .sink { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let changedID = note.object as? String, changedID == self.profileID,
                          let sourceID = note.userInfo?["sourceID"] as? UUID else { return }
                    self.applyReloadResult(sourceID: sourceID)
                }
            }
        favoritesObserver = NotificationCenter.default.publisher(for: Self.favoritesDidChange)
            .sink { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let changedID = note.object as? String, changedID == self.profileID else { return }
                    self.reloadFavorites()
                }
            }
    }

    // MARK: - Lifecycle

    func setActive(_ active: Bool) {
        if isReadBySports, !isActive {
            guard active else { return }
            // Before `isActive`: the end of `loading` would hand a waiting channel Sports' unfinished lineup.
            cancelSportsWork()
        }
        isActive = active
        if active {
            restoreSources()
        } else {
            startLastVisit = false
            cancelSourceAndGuideWork()
            if isReadBySports { restoreSources() }
        }
    }

    // Copied from IPTVLiveView.swift:836 (guideClock handler, minus sidebar items)
    func tick(now: Date) {
        guard isActive else { return }
        if !guideByChannel.isEmpty {
            guideNow = now
        }
        refreshGuideIfDue(now: now)
    }

    func clearAutoTune() {
        autoTuneChannelID = nil
    }

    func clearStartLastPlay() {
        startLastPlay = nil
    }

    func reloadRecents() {
        recentChannelKeys = IPTVRecentChannelStore(defaults: ProfileSettings.store(for: profileID)).loadAll()
        recomputeChannels()
    }

    // MARK: - One lineup owner per profile (2.6 T7)

    /// Live TV's model: the one Sports is reading, as a new one would look, else a new one.
    static func forScreen(profileID: String, loadedCache: IPTVLiveView.LoadedCache) -> LiveTVGlassModel {
        guard let model = current, model.profileID == profileID, model.loadedCache === loadedCache,
              model.isReadBySports else {
            return LiveTVGlassModel(profileID: profileID, loadedCache: loadedCache)
        }
        model.adoptForScreen()
        return model
    }

    /// Sports' model: also one that a Live TV screen holds. Asked for anew on every visit, then `beginSportsReading()`:
    /// one kept from an earlier visit may have been replaced.
    static func forSports(profileID: String, loadedCache: IPTVLiveView.LoadedCache) -> LiveTVGlassModel {
        if let model = current, model.profileID == profileID, model.loadedCache === loadedCache { return model }
        let model = LiveTVGlassModel(profileID: profileID, loadedCache: loadedCache)
        model.heldOnlyBySports = true
        return model
    }

    func beginSportsReading() {
        guard !isReadBySports, !isRetired else { return }
        isReadBySports = true
        wasReadBySports = true
        if shownScreenID == nil {
            heldOnlyBySports = true
            // Its screen went before Sports came; SwiftUI had not let go of the model yet.
            if isActive {
                setActive(false)
                return
            }
        }
        if !isActive { restoreSources() }
    }

    func endSportsReading() {
        guard isReadBySports else { return }
        isReadBySports = false
        if !isActive { cancelSportsWork() }
    }

    func screenAppeared(_ id: UUID) {
        shownScreenID = id
        heldOnlyBySports = false
    }

    /// A screen that leaves after its successor appeared changes nothing.
    func screenDisappeared(_ id: UUID) {
        guard shownScreenID == id else { return }
        shownScreenID = nil
        guard isReadBySports else { return }
        heldOnlyBySports = true
        setActive(false)
    }

    /// Sports' minute clock: the guide check `tick` makes for Live TV.
    func refreshGuideForSportsIfDue(now: Date) {
        guard isReadBySports else { return }
        refreshGuideIfDue(now: now)
    }

    /// Whether Sports skipped Live TV's part of a rebuild for this profile; forgets it.
    static func takeSkippedForSports(profileID: String) -> Bool {
        skippedForSports.remove(profileID) != nil
    }

    /// Members of locked groups; none while locked ones are shown.
    var hiddenLockedGroupKeys: Set<String> { showingLocked ? [] : lockedGroupKeys }

    /// Locked folders; none while locked ones are shown.
    var hiddenLockedFolders: Set<LiveTVGlassLockedFolder> { showingLocked ? [] : lockedFolders }

    /// Enabled providers whose channels in the lineup belong to the provider as it is saved now.
    var loadedSourceIDs: Set<UUID> {
        Set(enabledSources.filter(lineupSources.contains).map(\.id))
    }

    /// A load is running and some enabled provider has no channels yet.
    var isFirstLoadRunning: Bool {
        guard loadTask != nil || memoryRebuilds > 0 else { return false }
        return preparedLineup.baseChannels.isEmpty || enabledSources.contains { !lineupSources.contains($0) }
    }

    /// The lists here may stand for Live TV's (Settings, Home): with only Sports reading, once every enabled provider is in.
    var answersForLiveTV: Bool {
        guard !preparedLineup.baseChannels.isEmpty else { return false }
        guard isOnlyForSports else { return true }
        return isReadBySports && lineupSources == enabledSources
    }

    private var isOnlyForSports: Bool { !isActive && (isReadBySports || heldOnlyBySports) }

    /// Work begun for Sports stores nothing once this is false.
    private var sportsMayStore: Bool {
        !isRetired && ProfileSettings.activeProfileID == profileID && LiveTVGlassSwitch.isOn(profileID: profileID)
    }

    private func skipsForSports(_ begunForSports: Bool) -> Bool { !isActive && (begunForSports || isOnlyForSports) }

    /// True when a load begun for Sports may not store any more; it is stopped.
    private func stopsForSports(_ begunForSports: Bool) -> Bool {
        guard begunForSports, !sportsMayStore else { return false }
        cancelSourceAndGuideWork()
        return true
    }

    private func cancelSportsWork() {
        namesRun?.task.cancel()
        namesRun = nil
        cancelSourceAndGuideWork()
    }

    /// The view state of a new model, without touching what `selection` stores.
    private func adoptForScreen() {
        heldOnlyBySports = false
        isAdopting = true
        if selection != nil { selection = nil }
        isAdopting = false
        if !channels.isEmpty { channels = [] }
        if autoTuneChannelID != nil { autoTuneChannelID = nil }
        if startLastPlay != nil { startLastPlay = nil }
        startLastVisit = false
        if errorMessage != nil { errorMessage = nil }
        dismissedRefreshRunIDs = []
        mirrorReloaderRuns(LiveTVGlassReloader.shared.runs)
    }

    /// Two models never work for one profile: this one stops listening and loading.
    private func retire() {
        isRetired = true
        isReadBySports = false
        cancelSportsWork()
        lockSessionObserver = nil
        reminderStoreObserver = nil
        sourcesObserver = nil
        settingsDataObserver = nil
        displayOptionsObserver = nil
        reloaderRunsObserver = nil
        reloaderResultObserver = nil
        filmRunsObserver = nil
        favoritesObserver = nil
    }

    /// On Live TV's visit, for a lineup that is not rebuilt: what `rebuildLineupFromLoadedSources` left out for Sports.
    private func finishSkippedForSports() {
        guard isActive, Self.takeSkippedForSports(profileID: profileID) else { return }
        reconcileFavoriteOrder(with: preparedLineup)
        publishHomeLiveSnapshot()
    }

    /// Fetches again the channel names older than `age`, without the guide. True when at least one provider was renewed.
    /// One run at a time; a cancelled caller stops waiting, the run goes on. Does nothing while Live TV is shown.
    func refreshChannelNames(olderThan age: TimeInterval) async -> Bool {
        if let namesRun { return await Self.outcome(of: namesRun.task) }
        guard isReadBySports, !isActive, sportsMayStore else { return false }
        let now = Date()
        let due = enabledSources.compactMap { source -> IPTVLoadedSourcePayload? in
            guard let payload = loadedSourcesByID[source.id], payload.source == source,
                  now.timeIntervalSince(payload.loadedAt) > age,
                  !loadingSourceIDs.contains(source.id),
                  !LiveTVGlassReloader.shared.isRunning(profileID: profileID, sourceID: source.id),
                  !LiveTVGlassProviderLock.shared.isHeld(.init(profileID: profileID, sourceID: source.id)) else { return nil }
            if let failed = Self.failedFetches[source.id], failed.source == source,
               now.timeIntervalSince(failed.at) < Self.failurePause { return nil }
            return payload
        }
        guard !due.isEmpty else { return false }
        let id = UUID()
        let task = Task { @MainActor in
            let renewed = await self.renewNames(of: due)
            if self.namesRun?.id == id { self.namesRun = nil }
            return renewed
        }
        namesRun = (id, task)
        return await Self.outcome(of: task)
    }

    private static func outcome(of task: Task<Bool, Never>) async -> Bool {
        let (stream, continuation) = AsyncStream<Bool>.makeStream()
        Task {
            continuation.yield(await task.value)
            continuation.finish()
        }
        for await renewed in stream { return renewed }
        return false
    }

    private func renewNames(of due: [IPTVLoadedSourcePayload]) async -> Bool {
        let fetch = Self.fetchPayload
        var fetched: [(old: IPTVLoadedSourcePayload, new: IPTVLoadedSourcePayload)] = []
        await withTaskGroup(of: (IPTVLoadedSourcePayload, Result<IPTVLoadedSourcePayload, Error>).self) { group in
            var waiting = due.makeIterator()
            func enqueueNext() {
                guard let old = waiting.next() else { return }
                group.addTask {
                    do {
                        guard let url = URL(string: old.source.playlistURL) else { throw IPTVSourceStoreError.invalidSource }
                        return (old, .success(try await fetch(old.source, url)))
                    } catch {
                        return (old, .failure(error))
                    }
                }
            }
            for _ in 0..<4 { enqueueNext() }
            while let (old, result) = await group.next() {
                switch result {
                case .success(let new): fetched.append((old, new))
                case .failure(let error): if !Task.isCancelled { Self.noteFailedFetch(of: old.source, error) }
                }
                enqueueNext()
            }
        }
        guard !Task.isCancelled, sportsMayStore else { return false }
        var renewed = false
        // Not a provider removed, turned off or changed meanwhile, nor one that another load has renewed.
        for (old, new) in fetched
        where enabledSources.contains(old.source) && loadedSourcesByID[old.source.id]?.loadedAt == old.loadedAt {
            ingestReloadedPayload(new)
            persistLineupToDisk(new)
            LiveTVGlassRefreshStore(profileID: profileID)?.recordPlaylist(sourceID: new.source.id, at: new.loadedAt)
            Self.failedFetches[new.source.id] = nil
            renewed = true
        }
        guard renewed else { return false }
        errorMessage = nil
        await rebuildLineupFromLoadedSources(preserveSelection: true)
        return true
    }

    private static func noteFailedFetch(of source: IPTVSource, _ error: Error) {
        guard !(error is CancellationError) else { return }
        failedFetches[source.id] = (source, Date())
    }

    /// At the end of a load for Sports: providers added or changed while it ran, each version once.
    private func loadChangedSourcesForSports(attempted: [IPTVSource]) -> Bool {
        guard isReadBySports, !isActive else { return false }
        let changed = enabledSources.filter { loadedSourcesByID[$0.id]?.source != $0 && !attempted.contains($0) }
        guard !changed.isEmpty else { return false }
        loadEnabledSources(
            changed, showLoadingSpinner: preparedLineup.baseChannels.isEmpty, attempted: attempted, isSportsFollowUp: true
        )
        return true
    }

    // MARK: - Selection and derived state

    func select(_ s: Selection?) {
        selection = s
        recomputeChannels()
    }

    // MARK: - Open Live TV to (2.2.1 T7; Android LiveTvViewModel.kt:1350-1400 applyOpenTo)

    /// Once per launch, after a finished load and only while nothing is selected: opens the stored destination when
    /// it exists, is visible (a locked folder or group hidden while "Show locked" is off counts as gone) and lists
    /// a channel; else the provider list stays. NFL opens nothing (2.6).
    private func applyOpenToIfNeeded() {
        guard isActive else { return }
        consumeStartLastIfNeeded()
        if Self.openToHandled {
            restoreRememberedSelectionIfNeeded()
            return
        }
        guard !startLastVisit else { return }
        Self.openToHandled = true
        guard selection == nil,
              let destination = LiveTVGlassOpenToRules.destination(
                openTo: displaySettings.openTo,
                lastLeftOff: displaySettings.lastDestination,
                chosenFolder: displaySettings.openToFolder
              ),
              let target = openableSelection(destination) else { return }
        select(target)
    }

    /// A model rebuilt in the same launch (2.2.1 T25): the place this profile had open, if still visible (a gone
    /// or hidden-locked folder or group leaves the provider list).
    private func restoreRememberedSelectionIfNeeded() {
        guard selection == nil, let remembered = Self.rememberedSelections[profileID] else { return }
        switch remembered {
        case .favorites, .recent:
            break
        case .group(let id):
            guard groups.contains(where: { $0.id == id }) else { return }
        case .folder(let sourceID, let folderID):
            guard let section = providerSections.first(where: { $0.id == sourceID }),
                  section.folders.contains(where: { $0.id == folderID }) else { return }
        }
        select(remembered)
    }

    /// The last focused channel of this profile in this launch (2.2.1 T25), focused again on the next visit.
    static func rememberedChannelID(profileID: String) -> String? {
        rememberedChannelIDs[profileID]
    }

    func rememberFocusedChannel(_ id: String?) {
        guard let id else { return }
        Self.rememberedChannelIDs[profileID] = id
    }

    // MARK: - Start on the last channel (2.2.1 T7; Android LiveTvStartOnLastChannel.kt)

    /// The request arrived while Live TV is already shown: taken now if the lineup is loaded, else at the next
    /// finished load (`applyOpenToIfNeeded`).
    func consumeStartLastIfReady() {
        guard isActive, !loading, !preparedLineup.baseChannels.isEmpty else { return }
        consumeStartLastIfNeeded()
    }

    /// After a finished load: the newest recent channel only, if it is listed (not gone, hidden or locked out; no
    /// older fallback), with its folder's visible channels; else nothing to play. `selection`, "Open Live TV to"
    /// and "Where I left off" are untouched.
    private func consumeStartLastIfNeeded() {
        guard isActive, LiveTVGlassStartLast.shared.takePendingStart() else { return }
        startLastVisit = true
        let newestKey = IPTVRecentChannelStore(defaults: ProfileSettings.store(for: profileID)).load()
        guard let newestKey, let channel = channelsByKey(listableChannels())[newestKey] else {
            LiveTVGlassStartLast.shared.reportNothingToPlay()
            return
        }
        startLastPlay = StartLastPlay(
            channel: channel,
            channels: channelList(for: .folder(sourceID: channel.sourceID, folderID: channel.group))
        )
    }

    private func openableSelection(_ destination: LiveTVGlassDestination) -> Selection? {
        let candidate: Selection
        switch destination.kind {
        case .providerList, .nfl:
            return nil
        case .favourites:
            candidate = .favorites
        case .recent:
            candidate = .recent
        case .group:
            guard let id = destination.id, groups.contains(where: { $0.id == id }) else { return nil }
            candidate = .group(id: id)
        case .providerCategory:
            guard let raw = destination.sourceID, let sourceID = UUID(uuidString: raw), let folderID = destination.id,
                  let section = providerSections.first(where: { $0.id == sourceID }),
                  section.folders.contains(where: { $0.id == folderID }) else { return nil }
            candidate = .folder(sourceID: sourceID, folderID: folderID)
        }
        return channelList(for: candidate).isEmpty ? nil : candidate
    }

    /// "Where I left off": the new selection by id, the provider list when none; only after "Open Live TV to" ran.
    private func saveLastDestination(previous: Selection?) {
        guard Self.openToHandled, selection != previous else { return }
        let destination: LiveTVGlassDestination
        switch selection {
        case nil:
            destination = .providerList
        case .favorites?:
            destination = LiveTVGlassDestination(kind: .favourites, sourceID: nil, id: nil)
        case .recent?:
            destination = LiveTVGlassDestination(kind: .recent, sourceID: nil, id: nil)
        case .group(let id)?:
            destination = LiveTVGlassDestination(kind: .group, sourceID: nil, id: id)
        case .folder(let sourceID, let folderID)?:
            destination = LiveTVGlassDestination(kind: .providerCategory, sourceID: sourceID.uuidString, id: folderID)
        }
        writingLastDestination = true
        LiveTVGlassDisplayOptions(profileID: profileID)?.setLastDestination(destination)
        writingLastDestination = false
        displaySettings.lastDestination = destination.normalized
    }

    /// Android liveTvGlassDropdownEntry.
    func panelEntry() -> PanelEntry? {
        switch selection {
        case .group(let id)?:
            return groups.contains(where: { $0.id == id }) ? .group(id) : .myGroups
        case .folder(let sourceID, let folderID)?:
            if let section = providerSections.first(where: { $0.id == sourceID }) {
                if section.folders.contains(where: { $0.id == folderID }) {
                    return .folder(sourceID: sourceID, folderID: folderID)
                }
                return .provider(sourceID)
            }
        default:
            break
        }
        if let first = providerSections.first {
            return .provider(first.id)
        }
        return .myGroups
    }

    private func recomputeDerived() {
        rebuildOriginalNames()
        recomputeLists()
    }

    /// Folders, groups, selection and channels, after a lineup, lock, group or preference change.
    private func recomputeLists() {
        recomputeProviderSections()
        recomputeGroups()
        // A folder whose provider is still loading keeps the selection; it clears once the provider is
        // disabled or loaded without that folder, or the folder is locked and hidden.
        // With only Sports reading, Live TV's place is not judged.
        let keepsSelection = isOnlyForSports
        if !keepsSelection, case .folder(let sourceID, let folderID)? = selection,
           loadedSourcesByID[sourceID] != nil || !sources.contains(where: { $0.id == sourceID && $0.isEnabled })
            || (!showingLocked && isFolderLocked(sourceID: sourceID, folderID: folderID)),
           !providerSections.contains(where: { section in
               section.id == sourceID && section.folders.contains(where: { $0.id == folderID })
           }) {
            selection = nil
        }
        if !keepsSelection, case .group(let id)? = selection, !groups.contains(where: { $0.id == id }) {
            selection = nil
        }
        recomputeChannels()
    }

    /// Members of locked groups (channel keys).
    private var lockedGroupKeys: Set<String> {
        Set(glassGroups.filter(\.locked).flatMap { $0.members.map(\.key) })
    }

    /// Base channels that may be listed: not hidden and, unless locked ones are shown, not in a locked
    /// folder (any of its sources) or a locked group (Android LiveTvRepository.kt:156-159, :957-989).
    /// Not private since 2.3 T5: the player's Sources panel reads it (`LiveTVGlassPlayerSession.sourceCandidates`).
    func listableChannels() -> [IPTVBaseChannel] {
        let hiddenChannelKeys = channelPreferences.hiddenChannelKeys
        let groupKeys = showingLocked ? Set<String>() : lockedGroupKeys
        var foldersBySource: [UUID: Set<String>] = [:]
        if !showingLocked {
            for folder in lockedFolders {
                if let sourceID = UUID(uuidString: folder.sourceID) {
                    foldersBySource[sourceID, default: []].insert(folder.folderID)
                }
            }
        }
        guard !groupKeys.isEmpty || !foldersBySource.isEmpty else {
            return preparedLineup.baseChannels.filter { !hiddenChannelKeys.contains($0.id) }
        }
        return preparedLineup.baseChannels.filter { channel in
            if hiddenChannelKeys.contains(channel.id) { return false }
            if let key = favoriteKeys[channel.id], groupKeys.contains(key) { return false }
            if foldersBySource[channel.sourceID]?.contains(channel.group) == true { return false }
            return !channel.memberSourceIDs.contains { foldersBySource[$0]?.contains(channel.group) == true }
        }
    }

    /// First channel per channel key, among `channels`.
    private func channelsByKey(_ channels: [IPTVBaseChannel]) -> [String: IPTVBaseChannel] {
        var byKey: [String: IPTVBaseChannel] = [:]
        for channel in channels {
            if let key = favoriteKeys[channel.id], byKey[key] == nil {
                byKey[key] = channel
            }
        }
        return byKey
    }

    /// Android LiveTvRepository.kt:759-839: count = resolved members, or stored members when none resolve.
    private func recomputeGroups() {
        let byKey = channelsByKey(listableChannels())
        let result = glassGroups
            .filter { showingLocked || !$0.locked }
            .map { group -> Group in
                let resolved = group.members.reduce(0) { $0 + (byKey[$1.key] == nil ? 0 : 1) }
                return Group(
                    id: group.id,
                    name: group.name,
                    channelCount: resolved == 0 ? group.members.count : resolved,
                    isLocked: group.locked
                )
            }
        if groups != result {
            groups = result
        }
    }

    private func rebuildOriginalNames() {
        var names: [String: String] = [:]
        for payload in loadedSourcesByID.values {
            let prefix = payload.source.id.uuidString
            for ch in payload.channels { names["\(prefix)|\(ch.id)"] = ch.name }
            for stk in payload.stalkerChannels { names["\(prefix)|\(stk.id)"] = stk.name }
            for addon in payload.addonChannels { names["\(prefix)|\(addon.id)"] = addon.name }
        }
        originalNamesByKey = names
    }

    private func recomputeProviderSections() {
        let settings = ProfileSettings.store(for: profileID)
        let uncategorized = L10n.string("livetv_folder_uncategorized", fallback: "Uncategorized")
        var preferencesBySource: [UUID: IPTVCategoryPreferences] = [:]
        var sections: [ProviderSection] = []
        for source in sources.filter(\.isEnabled) {
            let preferences = IPTVCategoryPreferencesStore.load(defaults: settings, sourceID: source.id)
            preferencesBySource[source.id] = preferences
            let folders = Self.folders(
                sourceID: source.id,
                baseChannels: preparedLineup.baseChannels,
                preferences: preferences,
                lockedFolders: lockedFolders,
                showingLocked: showingLocked,
                uncategorized: uncategorized
            )
            sections.append(ProviderSection(id: source.id, name: source.name, folders: folders))
        }
        categoryPreferencesBySource = preferencesBySource
        if providerSections != sections {
            providerSections = sections
        }
    }

    /// One provider's folders as the provider list shows them: stored order, then first appearance; hidden ones
    /// dropped; locked ones dropped unless `showingLocked`. Also Settings' "Folder to open" list (2.2.1 T7).
    nonisolated static func folders(
        sourceID: UUID,
        baseChannels: [IPTVBaseChannel],
        preferences: IPTVCategoryPreferences,
        lockedFolders: Set<LiveTVGlassLockedFolder>,
        showingLocked: Bool,
        uncategorized: String
    ) -> [Folder] {
        var counts: [String: Int] = [:]
        var firstAppearance: [String] = []
        for channel in baseChannels
        where channel.sourceID == sourceID || channel.memberSourceIDs.contains(sourceID) {
            if counts[channel.group] == nil {
                firstAppearance.append(channel.group)
            }
            counts[channel.group, default: 0] += 1
        }
        var orderedIDs: [String] = []
        var seen = Set<String>()
        for id in preferences.order where counts[id] != nil && seen.insert(id).inserted {
            orderedIDs.append(id)
        }
        for id in firstAppearance where seen.insert(id).inserted {
            orderedIDs.append(id)
        }
        return orderedIDs
            .filter { !preferences.hiddenGroupIDs.contains($0) }
            .map { id in
                Folder(
                    id: id,
                    name: preferences.customNames[id] ?? (id.isEmpty ? uncategorized : id),
                    channelCount: counts[id] ?? 0,
                    isLocked: lockedFolders.contains(LiveTVGlassLockedFolder(sourceID: sourceID.uuidString, folderID: id))
                )
            }
            .filter { showingLocked || !$0.isLocked }
    }

    private func recomputeChannels() {
        guard let selection else {
            if !channels.isEmpty { channels = [] }
            return
        }
        let indexed = Self.indexed(channelList(for: selection))
        if channels != indexed {
            channels = indexed
        }
    }

    /// Settings > Live TV "Favorites order" (2.2.1 T8): the Favorites list as (favourite key, name), in its order.
    func favoriteOrderRows() -> [(key: String, name: String)] {
        channelList(for: .favorites).map { (key: favoriteKeys[$0.id] ?? $0.id, name: $0.name) }
    }

    /// 2.4 T3: the glass Multiview picker's default lists (Android `MultiviewViewModel.kt:75-93`), Favorites and
    /// Recently Watched in list order.
    func multiviewPickerLists() -> (favorites: [IPTVBaseChannel], recent: [IPTVBaseChannel]) {
        (favorites: channelList(for: .favorites), recent: channelList(for: .recent))
    }

    /// The channels `selection` lists (hidden and locked-out ones dropped), in list order; `recomputeChannels`
    /// and the "Open Live TV to" emptiness check (2.2.1 T7).
    private func channelList(for selection: Selection) -> [IPTVBaseChannel] {
        let all = listableChannels()
        var result: [IPTVBaseChannel]

        switch selection {
        case .folder(let sourceID, let folderID):
            result = all.filter {
                ($0.sourceID == sourceID || $0.memberSourceIDs.contains(sourceID)) && $0.group == folderID
            }
            result = IPTVChannelPreferencesStore.sortedChannels(result, order: channelPreferences.sortOrder)
        case .favorites:
            result = all.filter { favorites.contains(favoriteKeys[$0.id] ?? $0.id) }
            var positions: [String: Int] = [:]
            positions.reserveCapacity(favoriteOrder.count)
            for (index, key) in favoriteOrder.enumerated() where positions[key] == nil {
                positions[key] = index
            }
            result = result.enumerated().sorted { lhs, rhs in
                let lhsPosition = positions[favoriteKeys[lhs.element.id] ?? lhs.element.id] ?? Int.max
                let rhsPosition = positions[favoriteKeys[rhs.element.id] ?? rhs.element.id] ?? Int.max
                return lhsPosition == rhsPosition ? lhs.offset < rhs.offset : lhsPosition < rhsPosition
            }.map(\.element)
        case .recent:
            var channelsByKey: [String: IPTVBaseChannel] = [:]
            for channel in all where channel.streamURL != nil {
                if let key = favoriteKeys[channel.id], channelsByKey[key] == nil {
                    channelsByKey[key] = channel
                }
            }
            result = Array(recentChannelKeys.compactMap { channelsByKey[$0] }.prefix(Self.recentLimit))
        case .group(let id):
            if let group = glassGroups.first(where: { $0.id == id }) {
                let byKey = channelsByKey(all)
                result = LiveTVGlassGroup.memberKeysNewestFirst(group).compactMap { byKey[$0] }
            } else {
                result = []
            }
        }
        return result
    }

    private static func indexed(_ result: [IPTVBaseChannel]) -> [IPTVIndexedChannel] {
        var indexed: [IPTVIndexedChannel] = []
        indexed.reserveCapacity(result.count)
        for (offset, channel) in result.enumerated() {
            indexed.append(IPTVIndexedChannel(number: offset + 1, channel: channel))
        }
        return indexed
    }

    // MARK: - Programmes and search

    // Copied from IPTVLiveView.swift:2011; (2.2) a guide-source override is tried first.
    func programmes(for channel: IPTVBaseChannel) -> [IPTVProgramme] {
        if let key = favoriteKeys[channel.id], let epgID = guideOverrides[key],
           let entries = guideByChannel[epgID], !entries.isEmpty {
            return entries
        }
        for key in channel.guideLookupKeys() {
            if let entries = guideByChannel[key], !entries.isEmpty {
                return entries
            }
        }
        return []
    }

    func programmes(for channel: IPTVBaseChannel, in window: Range<Date>) -> [IPTVProgramme] {
        programmes(for: channel).filter { $0.end > window.lowerBound && $0.start < window.upperBound }
    }

    /// Android LiveTvCatchup.kt:102-108 over the open folder: the earliest time Left may reach (2.2 T9).
    func earliestGuideCursor(openedAt: Date) -> Date {
        let entries = channels.map { item in
            (
                days: LiveTVGlassCatchup.archiveDays(item.channel),
                earliestStart: programmes(for: item.channel).map(\.start).min()?.timeIntervalSince1970
            )
        }
        let earliest = LiveTVGlassCatchup.earliestCursor(now: openedAt.timeIntervalSince1970, channels: entries)
        return Date(timeIntervalSince1970: earliest)
    }

    /// The channel's name as shown: without a leading country tag when Show Country Prefix is off (2.2.1 T6;
    /// a custom name is already `channel.name`).
    func displayName(_ channel: IPTVBaseChannel) -> String {
        LiveTVGlassChannelName.display(name: channel.name, showCountryPrefix: displaySettings.showCountryPrefix)
    }

    // Copied from IPTVLiveView.swift:3210-3242 (playCatchup's URL and headers); nil when it cannot be built.
    func catchupStream(channel: IPTVBaseChannel, programme: IPTVProgramme) -> (url: URL, headers: [String: String])? {
        guard let streamURL = channel.streamURL,
              let catchup = channel.catchupInfo else { return nil }

        var xtreamCreds: IPTVXtreamCredentials? = nil
        if let source = sourceRecord(for: channel.sourceID),
           source.kind == .xtream,
           let server = URL(string: source.playlistURL),
           let u = source.username,
           let p = source.password {
            xtreamCreds = IPTVXtreamCredentials(
                server: server,
                username: u,
                password: p,
                output: source.xtreamOutput,
                userAgent: source.customUserAgent
            )
        }

        // Catch-up Offset (2.2.1 T6): start and stop sent to the provider move together.
        let offset = displaySettings.catchupOffsetMinutes
        let sentProgramme = offset == 0 ? programme : IPTVProgramme(
            channelID: programme.channelID,
            title: programme.title,
            start: Date(timeIntervalSince1970: LiveTVGlassCatchup.shifted(programme.start.timeIntervalSince1970, offsetMinutes: offset)),
            end: Date(timeIntervalSince1970: LiveTVGlassCatchup.shifted(programme.end.timeIntervalSince1970, offsetMinutes: offset))
        )

        guard let builtURL = IPTVCatchupURLBuilder.buildURL(
            channelStreamURL: streamURL,
            catchup: catchup,
            programme: sentProgramme,
            xtreamCredentials: xtreamCreds
        ) else { return nil }

        return (
            url: resolvedLiveStreamURL(builtURL, sourceID: channel.sourceID),
            headers: playbackHeaders(for: channel.sourceID)
        )
    }

    func programmeBox(for channel: IPTVBaseChannel, at cursor: Date, now: Date = Date()) -> ProgrammeBox {
        let schedule = programmes(for: channel)
        let programme = IPTVChannelGuideLookup.currentProgramme(in: schedule, at: cursor)
        let next = IPTVChannelGuideLookup.upcomingProgrammes(in: schedule, at: programme?.end ?? cursor, limit: 1).first
        return ProgrammeBox(
            programme: programme,
            next: next,
            isFuture: programme.map { $0.start > now } ?? false,
            minutesLeft: programme.map { max(0, Int(floor($0.end.timeIntervalSince(now) / 60))) }
        )
    }

    func search(_ query: String, now: Date = Date()) -> [IPTVIndexedChannel] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let candidates = listableChannels()
        func matches(_ text: String) -> Bool {
            text.range(of: q, options: .caseInsensitive) != nil
        }

        let byOriginalName = candidates.lazy.filter { channel in
            let key = "\(channel.sourceID.uuidString)|\(channel.rawChannelID)"
            guard let name = self.originalNamesByKey[key] else { return false }
            return matches(name)
        }.prefix(Self.searchPassLimit)
        let byCustomName = candidates.lazy.filter { channel in
            guard let custom = self.channelPreferences.customNames[channel.id] else { return false }
            return matches(custom)
        }.prefix(Self.searchPassLimit)
        let byProgramme = candidates.lazy.filter { channel in
            self.programmes(for: channel).contains { $0.end > now && matches($0.title) }
        }.prefix(Self.searchPassLimit)

        var seen = Set<String>()
        var result: [IPTVBaseChannel] = []
        for channel in Array(byOriginalName) + Array(byCustomName) + Array(byProgramme)
        where seen.insert(channel.id).inserted {
            result.append(channel)
        }
        return Self.indexed(result)
    }

    // MARK: - Playback resolve and Recent

    // Copied from IPTVLiveView.swift:2503
    private var activeSourceRecord: IPTVSource? {
        enabledSources.first(where: { $0.kind == .xtream || $0.kind == .stalker })
            ?? enabledSources.first
    }

    // Copied from IPTVLiveView.swift:2508
    private func sourceRecord(for sourceID: UUID?) -> IPTVSource? {
        guard let sourceID else { return activeSourceRecord }
        return sources.first(where: { $0.id == sourceID }) ?? loadedSourcesByID[sourceID]?.source
    }

    // Copied from IPTVLiveView.swift:2513
    func transportPreference(for sourceID: UUID?) -> IPTVTransportPreference {
        sourceRecord(for: sourceID)?.transportPreference ?? .automatic
    }

    // Copied from IPTVLiveView.swift:2517
    private func resolvedLiveStreamURL(_ url: URL, sourceID: UUID?) -> URL {
        transportPreference(for: sourceID).resolvedStreamURL(from: url)
    }

    // Copied from IPTVLiveView.swift:2521
    private func playbackHeaders(for sourceID: UUID?, merging baseHeaders: [String: String] = [:]) -> [String: String] {
        var headers = baseHeaders
        if let customUA = sourceRecord(for: sourceID)?.customUserAgent?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customUA.isEmpty,
           headers.keys.first(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) == nil {
            headers["User-Agent"] = customUA
        }
        return headers
    }

    // Copied from IPTVLiveView.swift:2531
    func resolvePlayableChannel(
        _ channel: IPTVBaseChannel,
        backupIndex: Int = 0,
        addonAttempt: Int = 0
    ) async throws -> IPTVResolvedLiveStream? {
        let targetSourceID: UUID
        let targetSourceName: String
        let targetRawChannelID: String
        let targetURL: URL?
        let backupLabel: String?

        if backupIndex == 0 {
            targetSourceID = channel.sourceID
            targetSourceName = channel.sourceName
            targetRawChannelID = channel.rawChannelID
            targetURL = channel.streamURL
            backupLabel = nil
        } else {
            let arrayIndex = backupIndex - 1
            guard channel.backups.indices.contains(arrayIndex) else { return nil }
            let backup = channel.backups[arrayIndex]
            targetSourceID = backup.sourceID
            targetSourceName = backup.sourceName
            targetRawChannelID = backup.rawChannelID
            targetURL = backup.streamURL
            backupLabel = L10n.format("iptv_backup_source_label", fallback: "Backup · %@", backup.sourceName)
        }

        guard let targetURL else { return nil }
        let programmes = programmes(for: channel)
        let scheme = targetURL.scheme?.lowercased()

        if scheme == IPTVAddonProtocol.channelURLScheme {
            guard let payload = loadedSourcesByID[targetSourceID],
                  let addonChannel = payload.addonChannels.first(where: { $0.id == targetRawChannelID }),
                  let client = payload.addonClient else { return nil }
            let playback = try await client.resolve(addonChannel, attempt: addonAttempt)
            let resolvedURL = resolvedLiveStreamURL(playback.url, sourceID: targetSourceID)
            let mergedHeaders = playbackHeaders(for: targetSourceID, merging: playback.headers)
            let label = addonAttempt > 0
                ? (backupLabel ?? L10n.format("iptv_addon_backup_attempt", fallback: "Link #%d", addonAttempt + 1))
                : backupLabel
            return IPTVResolvedLiveStream(
                url: resolvedURL,
                headers: mergedHeaders,
                channel: channel,
                backupIndex: backupIndex,
                addonAttempt: addonAttempt,
                backupLabel: label,
                programmes: programmes
            )
        }

        if scheme == "stalker" {
            guard let payload = loadedSourcesByID[targetSourceID],
                  let stalker = payload.stalkerChannels.first(where: { $0.id == targetRawChannelID }),
                  let client = payload.stalkerClient else { return nil }
            let playback = try await client.resolve(stalker)
            let resolvedURL = resolvedLiveStreamURL(playback.url, sourceID: targetSourceID)
            let mergedHeaders = playbackHeaders(for: targetSourceID, merging: playback.headers)
            return IPTVResolvedLiveStream(
                url: resolvedURL,
                headers: mergedHeaders,
                channel: channel,
                backupIndex: backupIndex,
                addonAttempt: addonAttempt,
                backupLabel: backupLabel,
                programmes: programmes
            )
        }

        let resolvedURL = resolvedLiveStreamURL(targetURL, sourceID: targetSourceID)
        let mergedHeaders = playbackHeaders(for: targetSourceID)
        return IPTVResolvedLiveStream(
            url: resolvedURL,
            headers: mergedHeaders,
            channel: channel,
            backupIndex: backupIndex,
            addonAttempt: addonAttempt,
            backupLabel: backupLabel ?? (backupIndex > 0 ? targetSourceName : nil),
            programmes: programmes
        )
    }

    // Copied from IPTVLiveView.swift:3719 (selection .recent for the sidebar's .recent)
    func recordRecent(channelID: String) {
        guard let key = favoriteKeys[channelID], recentChannelKeys.first != key else { return }
        let recent = IPTVRecentChannelStore(defaults: ProfileSettings.store(for: profileID))
        recent.save(key)
        recentChannelKeys = recent.loadAll()
        if selection == .recent {
            recomputeChannels()
        }
        publishHomeLiveSnapshot()
    }

    // MARK: - Channel menu, groups, locks, PIN, reminders (2.2)

    /// Device-local stores (`LiveTVGlassStores`), read on restore.
    private func loadGlassStores() {
        glassGroups = LiveTVGlassGroupStore(profileID: profileID)?.load() ?? []
        let lockStore = LiveTVGlassLockStore(profileID: profileID)
        lockedFolders = lockStore?.loadLockedFolders() ?? []
        isPinSet = lockStore?.isPinSet ?? false
        reminders = LiveTVGlassReminder.pruned(
            LiveTVGlassReminderStore(profileID: profileID)?.load() ?? [],
            nowMs: LiveTVGlassStores.epochMs(Date())
        )
        showingLocked = LiveTVGlassLockSession.shared.isShowingLocked(profileID: profileID)
        guideOverrides = LiveTVGlassGuideOverrideStore(profileID: profileID)?.load() ?? [:]
        recomputeGroups()
    }

    // As IPTVLiveView.swift:3687 toggleFavorite, but a new favourite goes first.
    // 2.3 T4: the writes are `toggleStoredFavorite`'s; `favoritesObserver` reloads, recomputes and publishes.
    func toggleFavorite(channelID: String) {
        let key = favoriteKeys[channelID] ?? channelID
        Self.toggleStoredFavorite(key: key, profileID: profileID, favorites: favorites, order: favoriteOrder)
    }

    /// Posted by `toggleStoredFavorite` (object: the profile id) once the favourites stores are written (2.3 T4).
    static let favoritesDidChange = Notification.Name("LiveTVGlassFavoritesDidChange")

    /// The favourite toggle's writes (2.3 T4), shared by the glass screen and the glass player's star: the favourites
    /// set and its order (a new favourite first), `LiveTVGlassFavoriteTimesStore`, `favoritesDidChange`, Home's
    /// snapshot. `favorites`/`order` are the caller's copies (a model's); nil reads the stores. A model of this
    /// profile with a lineup publishes Home from it (its observer); otherwise Home is rebuilt from the disk cache.
    /// Returns whether `key` is a favourite now.
    @discardableResult
    static func toggleStoredFavorite(
        key: String,
        profileID: String,
        favorites currentFavorites: Set<String>? = nil,
        order currentOrder: [String]? = nil
    ) -> Bool {
        let store = IPTVFavoritesStore(defaults: ProfileSettings.store(for: profileID))
        var favorites = currentFavorites ?? store.load()
        var order = currentOrder ?? store.loadOrder()
        let isFavorite: Bool
        if favorites.contains(key) {
            favorites.remove(key)
            order.removeAll { $0 == key }
            LiveTVGlassFavoriteTimesStore(profileID: profileID)?.remove(keys: [key])
            isFavorite = false
        } else {
            favorites.insert(key)
            if !order.contains(key) { order.insert(key, at: 0) }
            LiveTVGlassFavoriteTimesStore(profileID: profileID)?.record(key: key, atMs: LiveTVGlassStores.epochMs(Date()))
            isFavorite = true
        }
        store.save(favorites)
        store.saveOrder(order)
        NotificationCenter.default.post(name: favoritesDidChange, object: profileID)
        let modelPublishes = current.map { $0.profileID == profileID && $0.answersForLiveTV } ?? false
        if !modelPublishes {
            IPTVHomeLiveSnapshotStore.shared.refreshFromDiskCache(profileID: profileID)
        }
        return isFavorite
    }

    /// `favoritesDidChange` for this profile: the stores' favourites, the Favorites list, Home's snapshot.
    private func reloadFavorites() {
        let store = IPTVFavoritesStore(defaults: ProfileSettings.store(for: profileID))
        favorites = store.load()
        favoriteOrder = store.loadOrder()
        if selection == .favorites {
            recomputeChannels()
        }
        if answersForLiveTV { publishHomeLiveSnapshot() }
    }

    // As IPTVLiveView.swift:1728 setChannelHidden.
    func setHidden(_ hidden: Bool, channelID: String) {
        channelPreferences = IPTVChannelPreferencesStore.setHidden(
            hidden,
            channelKey: channelID,
            defaults: ProfileSettings.store(for: profileID),
            profileID: profileID
        )
        recomputeDerived()
    }

    // As IPTVLiveView.swift:1820 commitChannelRename; an empty name restores the original.
    func rename(channelID: String, to name: String?) {
        channelPreferences = IPTVChannelPreferencesStore.rename(
            channelKey: channelID,
            to: name,
            defaults: ProfileSettings.store(for: profileID),
            profileID: profileID
        )
        Task { @MainActor in
            await rebuildLineupFromLoadedSources(preserveSelection: true)
        }
    }

    func removeRecent(channelID: String) {
        let recent = IPTVRecentChannelStore(defaults: ProfileSettings.store(for: profileID))
        recent.remove(favoriteKeys[channelID] ?? channelID)
        recentChannelKeys = recent.loadAll()
        recomputeChannels()
        publishHomeLiveSnapshot()
    }

    func clearRecents() {
        let settings = ProfileSettings.store(for: profileID)
        IPTVRecentChannelStore.remove(from: settings)
        recentChannelKeys = IPTVRecentChannelStore(defaults: settings).loadAll()
        recomputeChannels()
        publishHomeLiveSnapshot()
    }

    /// The new group's id, or nil for an empty name.
    @discardableResult
    func createGroup(name: String) -> String? {
        let id = UUID().uuidString
        guard let updated = LiveTVGlassGroup.creating(name: name, id: id, in: glassGroups) else { return nil }
        saveGroups(updated)
        return id
    }

    /// False for an empty name.
    @discardableResult
    func renameGroup(id: String, to name: String) -> Bool {
        guard let updated = LiveTVGlassGroup.renaming(id: id, to: name, in: glassGroups) else { return false }
        saveGroups(updated)
        return true
    }

    func deleteGroup(id: String) {
        saveGroups(LiveTVGlassGroup.deleting(id: id, in: glassGroups))
    }

    func toggleGroupMembership(groupID: String, channelID: String) {
        guard let key = favoriteKeys[channelID] else { return }
        saveGroups(LiveTVGlassGroup.togglingMembership(
            id: groupID,
            key: key,
            nowMs: LiveTVGlassStores.epochMs(Date()),
            in: glassGroups
        ))
    }

    func groupIDs(containing channelID: String) -> [String] {
        guard let key = favoriteKeys[channelID] else { return [] }
        return LiveTVGlassGroup.groupIDs(containing: key, in: glassGroups)
    }

    func setGroupLocked(id: String, _ locked: Bool) {
        saveGroups(LiveTVGlassGroup.settingLocked(locked, id: id, in: glassGroups))
    }

    private func saveGroups(_ updated: [LiveTVGlassGroup]) {
        glassGroups = updated
        LiveTVGlassGroupStore(profileID: profileID)?.save(updated)
        recomputeLists()
    }

    func setFolderLocked(sourceID: UUID, folderID: String, _ locked: Bool) {
        let folder = LiveTVGlassLockedFolder(sourceID: sourceID.uuidString, folderID: folderID)
        if locked {
            lockedFolders.insert(folder)
        } else {
            lockedFolders.remove(folder)
        }
        LiveTVGlassLockStore(profileID: profileID)?.saveLockedFolders(lockedFolders)
        recomputeLists()
    }

    func isFolderLocked(sourceID: UUID, folderID: String) -> Bool {
        lockedFolders.contains(LiveTVGlassLockedFolder(sourceID: sourceID.uuidString, folderID: folderID))
    }

    /// False (nothing stored) for a PIN that is not four digits.
    @discardableResult
    func setPin(_ pin: String) -> Bool {
        guard let store = LiveTVGlassLockStore(profileID: profileID), store.setPin(pin) else { return false }
        isPinSet = store.isPinSet
        return true
    }

    func verifyPin(_ pin: String) -> Bool {
        LiveTVGlassLockStore(profileID: profileID)?.verifyPin(pin) ?? false
    }

    func removePin() {
        LiveTVGlassLockStore(profileID: profileID)?.removePin()
        isPinSet = false
    }

    /// Shows locked folders and groups for this profile until the scene deactivates.
    func showLocked() {
        LiveTVGlassLockSession.shared.show(profileID: profileID)
    }

    func hideLocked() {
        LiveTVGlassLockSession.shared.hide(profileID: profileID)
    }

    func addReminder(channel: IPTVBaseChannel, programme: IPTVProgramme) {
        guard let key = favoriteKeys[channel.id] else { return }
        let reminder = LiveTVGlassReminder(
            sourceID: channel.sourceID.uuidString,
            channelKey: key,
            channelName: channel.name,
            title: programme.title,
            startMs: LiveTVGlassStores.epochMs(programme.start),
            stopMs: LiveTVGlassStores.epochMs(programme.end),
            channelID: channel.id
        )
        let nowMs = LiveTVGlassStores.epochMs(Date())
        saveReminders(LiveTVGlassReminder.adding(reminder, to: storedReminders(), nowMs: nowMs), nowMs: nowMs)
    }

    func removeReminder(key: String) {
        let nowMs = LiveTVGlassStores.epochMs(Date())
        saveReminders(LiveTVGlassReminder.removing(key: key, from: storedReminders(), nowMs: nowMs), nowMs: nowMs)
    }

    /// The reminder key of a channel's programme (as `addReminder` builds it); nil without a channel key.
    func reminderKey(channel: IPTVBaseChannel, programme: IPTVProgramme) -> String? {
        guard let key = favoriteKeys[channel.id] else { return nil }
        return LiveTVGlassReminder.key(
            sourceID: channel.sourceID.uuidString,
            channelKey: key,
            startMs: LiveTVGlassStores.epochMs(programme.start)
        )
    }

    /// The store's current list (the pop-up may have removed some since `reminders` was read).
    private func storedReminders() -> [LiveTVGlassReminder] {
        LiveTVGlassReminderStore(profileID: profileID)?.load() ?? reminders
    }

    /// Android isChannelLocked (LiveTvRepository.kt:997-1000): in a locked folder (any of its sources) or a
    /// locked group while locked ones are not shown; the rule of `listableChannels()` minus the hidden filter.
    func isChannelLockedOut(_ channel: IPTVBaseChannel) -> Bool {
        if showingLocked { return false }
        if let key = favoriteKeys[channel.id], lockedGroupKeys.contains(key) { return true }
        if isFolderLocked(sourceID: channel.sourceID, folderID: channel.group) { return true }
        return channel.memberSourceIDs.contains { isFolderLocked(sourceID: $0, folderID: channel.group) }
    }

    func dueReminder(now: Date, dismissed: Set<String>) -> LiveTVGlassReminder? {
        LiveTVGlassReminder.due(reminders, nowMs: LiveTVGlassStores.epochMs(now), dismissed: dismissed)
    }

    private func saveReminders(_ updated: [LiveTVGlassReminder], nowMs: Int64) {
        reminders = updated
        LiveTVGlassReminderStore(profileID: profileID)?.save(updated, nowMs: nowMs)
    }

    /// A nil or empty EPG id removes the override.
    func setGuideSource(channelID: String, epgID: String?) {
        guard let key = favoriteKeys[channelID] else { return }
        LiveTVGlassGuideOverrideStore(profileID: profileID)?.set(channelKey: key, epgID: epgID)
        if let epgID, !epgID.isEmpty {
            guideOverrides[key] = epgID
        } else {
            guideOverrides.removeValue(forKey: key)
        }
    }

    func guideSource(channelID: String) -> String? {
        guard let key = favoriteKeys[channelID] else { return nil }
        return guideOverrides[key]
    }

    /// The EPG id to store when `channel` gives its guide data to another channel: its first lookup key
    /// that has programmes, else its first key.
    func guideDonorID(for channel: IPTVBaseChannel) -> String? {
        let keys = channel.guideLookupKeys()
        if let hit = keys.first(where: { !(guideByChannel[$0] ?? []).isEmpty }) {
            return hit
        }
        return keys.first
    }

    /// The name of a listed channel whose guide data `epgID` is, if any (Android channelForEpgId).
    func guideDonorName(epgID: String) -> String? {
        listableChannels().first(where: { $0.guideLookupKeys().contains(epgID) })?.name
    }

    /// Guide-data donors for `channel` (Android LiveTvViewModel.kt:2930-2948): listed channels of the same
    /// provider whose name matches `query`, without the channel itself.
    func guideDonors(for channel: IPTVBaseChannel, matching query: String) -> [IPTVBaseChannel] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return Array(listableChannels().lazy.filter { candidate in
            candidate.sourceID == channel.sourceID && candidate.id != channel.id
                && candidate.name.range(of: q, options: .caseInsensitive) != nil
        }.prefix(Self.searchPassLimit))
    }

    func lastRefreshed(sourceID: UUID) -> (playlist: Date?, guide: Date?) {
        let time = LiveTVGlassRefreshStore(profileID: profileID)?.load()[sourceID.uuidString]
        return (
            playlist: time?.playlistMs.map(LiveTVGlassStores.date(epochMs:)),
            guide: time?.guideMs.map(LiveTVGlassStores.date(epochMs:))
        )
    }

    // MARK: - Provider refresh (2.2 T6; Android LiveTvViewModel.refreshProviderPlaylist)

    /// Starts `LiveTVGlassReloader`'s channels-and-guide run for an enabled provider; its state reaches
    /// `providerRefresh` through the reloader's runs and its payload through `didUpdate` (`applyReloadResult`).
    /// Never touches `requestID`, `loadTask` or `loadingSourceIDs`.
    func refreshProvider(sourceID: UUID) {
        guard let source = enabledSources.first(where: { $0.id == sourceID }) else { return }
        LiveTVGlassReloader.shared.start(profileID: profileID, source: source, mode: .channelsAndGuide)
    }

    // MARK: - Film list (2.5 T7; Android LiveTvViewModel.refreshProviderMovies)

    /// Only an Xtream provider has a film list.
    func hasFilmList(sourceID: UUID) -> Bool {
        enabledSources.contains { $0.id == sourceID && $0.kind == .xtream }
    }

    func rememberedFilms(sourceID: UUID) -> IPTVFilmRemembered? {
        LiveTVGlassFilmStateStore(profileID: profileID)?.load()[sourceID.uuidString]
    }

    /// Also with "Use VOD" off.
    func refreshFilms(sourceID: UUID) {
        guard let source = enabledSources.first(where: { $0.id == sourceID }), source.kind == .xtream else { return }
        LiveTVGlassFilmRefresher.shared.start(profileID: profileID, source: source)
    }

    /// Forgets the film result, so that the menu shows only that of a run it saw; a running one goes on.
    func clearFilmResult(sourceID: UUID) {
        LiveTVGlassFilmRefresher.shared.clearResult(profileID: profileID, sourceID: sourceID)
    }

    private func mirrorFilmRuns(_ runs: [LiveTVGlassFilmRefresher.Key: LiveTVGlassFilmRefresher.Run]) {
        var mirrored: [UUID: LiveTVGlassFilmRefresher.Run] = [:]
        for (key, run) in runs where key.profileID == profileID { mirrored[key.sourceID] = run }
        if mirrored != filmRuns { filmRuns = mirrored }
    }

    /// Hides the result line when the provider menu closes (here only: the reloader keeps it for Settings);
    /// a running refresh keeps its progress.
    func clearRefreshResult(sourceID: UUID) {
        clearFilmResult(sourceID: sourceID)
        let reloader = LiveTVGlassReloader.shared
        guard !reloader.isRunning(profileID: profileID, sourceID: sourceID),
              let run = reloader.runs[LiveTVGlassReloader.Key(profileID: profileID, sourceID: sourceID)] else { return }
        dismissedRefreshRunIDs.insert(run.runID)
        providerRefresh[sourceID] = nil
    }

    /// This profile's reloader runs, less the results the menu has dismissed.
    private func mirrorReloaderRuns(_ runs: [LiveTVGlassReloader.Key: LiveTVGlassReloader.Run]) {
        var mirrored: [UUID: ProviderRefresh] = [:]
        for (key, run) in runs where key.profileID == profileID && !dismissedRefreshRunIDs.contains(run.runID) {
            mirrored[key.sourceID] = run.state
        }
        if mirrored != providerRefresh { providerRefresh = mirrored }
    }

    /// Takes the reloader's pending result for an enabled source when it still matches that source.
    private func takeReloadResult(for source: IPTVSource) -> LiveTVGlassReloader.PendingResult? {
        let reloader = LiveTVGlassReloader.shared
        guard let result = reloader.pendingResult(profileID: profileID, sourceID: source.id),
              result.payload.source == source else { return nil }
        reloader.takeResult(profileID: profileID, sourceID: source.id)
        return result
    }

    /// Stores a reloaded payload as `loadEnabledSources` stores one, without its request bookkeeping.
    private func ingestReloadedPayload(_ payload: IPTVLoadedSourcePayload) {
        loadedSourcesByID[payload.source.id] = payload
        if let stalkerClient = payload.stalkerClient {
            IPTVVODLibraryIndex.shared.registerStalkerClient(
                stalkerClient,
                for: payload.source.id,
                profileID: profileID
            )
        }
    }

    /// `LiveTVGlassReloader.didUpdate` for this profile: once the sources are loaded, an enabled source's
    /// payload replaces its loaded one and the lineup is rebuilt; a guide replaces that source's guide.
    private func applyReloadResult(sourceID: UUID) {
        guard sourcesLoaded,
              let source = enabledSources.first(where: { $0.id == sourceID }),
              let result = takeReloadResult(for: source) else { return }
        ingestReloadedPayload(result.payload)
        errorMessage = nil
        Task { @MainActor in
            await self.rebuildLineupFromLoadedSources(preserveSelection: true)
            if let programmes = result.guideProgrammes {
                await self.replaceSourceGuide(sourceID: sourceID, programmes: programmes)
            }
        }
    }

    /// As `loadGuides(replaceAll: false)`'s success tail with no failed feed: the source's guide prefix is
    /// replaced, the others kept.
    private func replaceSourceGuide(sourceID: UUID, programmes: [IPTVProgramme]) async {
        let begunForSports = isOnlyForSports
        let prefix = IPTVPreparedLineup.guidePrefix(for: sourceID)
        let retainedBase = guideByChannel.filter { key, _ in !key.hasPrefix(prefix) }
        let finishedAt = Date()
        let updatedGuide = retainedBase.isEmpty
            ? await groupedGuide(programmes)
            : await mergedGuide(programmes, retaining: retainedBase, at: finishedAt)
        if begunForSports, !sportsMayStore { return }
        guideNow = finishedAt
        guideByChannel = updatedGuide
        guideRevision &+= 1
        guideFailures = 0
        let allProgrammes = updatedGuide.values.flatMap { $0 }
        guideNextRefresh = IPTVGuideRefreshPolicy.nextRefresh(after: allProgrammes, loadedAt: finishedAt)
        guideUnavailable = false
        storeGuideCache()
        publishHomeAfterGuide(begunForSports: begunForSports)
    }

    private func publishHomeAfterGuide(begunForSports: Bool) {
        if skipsForSports(begunForSports) {
            Self.skippedForSports.insert(profileID)
        } else {
            publishHomeLiveSnapshot()
        }
    }

    // MARK: - Home snapshot and auto-tune

    // Copied from IPTVLiveView.swift:3730
    private func publishHomeLiveSnapshot() {
        guard !profileID.isEmpty else { return }
        let items = IPTVHomeLiveSnapshotStore.buildSnapshotItems(
            lineup: preparedLineup,
            favorites: favorites,
            recentKeys: recentChannelKeys,
            guideByChannel: guideByChannel,
            now: guideNow
        )
        IPTVHomeLiveSnapshotStore.shared.update(profileID: profileID, items: items)
    }

    // Copied from IPTVLiveView.swift:3742
    /// Internal for the reminder pop-up's Watch while Live TV is already shown (2.2 T8).
    func consumePendingAutoTuneIfNeeded() {
        guard isActive, !loading,
              let pendingID = IPTVHomeLiveSnapshotStore.shared.consumePendingAutoTuneChannelID() else { return }
        // Disabled providers are not in the lineup: a reminder's channel there fails its Watch (2.2 T8).
        guard let targetChannel = preparedLineup.channel(matchingID: pendingID) else {
            LiveTVGlassReminderCenter.shared.watchFailed(channelID: pendingID)
            return
        }
        LiveTVGlassReminderCenter.shared.pendingWatchMoved(from: pendingID, to: targetChannel.id)
        autoTuneChannelID = targetChannel.id
    }

    // MARK: - Sources and lineup

    /// Re-reads what Settings > Live TV may have written (favourites, their order, recents, glass stores), so no
    /// in-memory copy is saved back over it.
    private func reloadStoredData() {
        let settings = ProfileSettings.store(for: profileID)
        favorites = IPTVFavoritesStore(defaults: settings).load()
        favoriteOrder = IPTVFavoritesStore(defaults: settings).loadOrder()
        recentChannelKeys = IPTVRecentChannelStore(defaults: settings).loadAll()
        loadGlassStores()
        recomputeLists()
        // A model that never loaded a lineup would publish an empty Home Live TV row.
        if answersForLiveTV { publishHomeLiveSnapshot() }
    }

    // Copied from IPTVLiveView.swift:3762
    private func restoreSources() {
        guard isActive || (isReadBySports && sportsMayStore) else { return }
        do {
            sources = try sourceStore.load(profileID: profileID)
            sourcesLoaded = true
            let settings = ProfileSettings.store(for: profileID)
            favorites = IPTVFavoritesStore(defaults: settings).load()
            favoriteOrder = IPTVFavoritesStore(defaults: settings).loadOrder()
            channelPreferences = IPTVChannelPreferencesStore.load(defaults: settings, profileID: profileID)
            let recent = IPTVRecentChannelStore(defaults: settings)
            recentChannelKeys = recent.loadAll()
            loadGlassStores()

            let enabled = enabledSources
            guard !enabled.isEmpty else {
                resetLoadedStateForEmptySources()
                return
            }

            if !loadingSourceIDs.isEmpty, loadTask != nil { return }

            // 0. Provider reloads that finished while this model was not loaded (LiveTVGlassReloader, 2.2.1 T3):
            // their payloads pass the memory check below; the lineup is rebuilt, never taken from LoadedCache.
            var reloadedGuides: [UUID: [IPTVProgramme]] = [:]
            var appliedReload = false
            for source in enabled {
                guard let result = takeReloadResult(for: source) else { continue }
                ingestReloadedPayload(result.payload)
                appliedReload = true
                if let programmes = result.guideProgrammes { reloadedGuides[source.id] = programmes }
            }

            let now = Date()
            let enabledIDs = Set(enabled.map(\.id))
            // 1. Check fresh in-memory payloads (current model state + tab-level LoadedCache).
            var validPayloads: [UUID: IPTVLoadedSourcePayload] = [:]
            for source in enabled {
                if let existing = loadedSourcesByID[source.id],
                   existing.source == source,
                   now.timeIntervalSince(existing.loadedAt) < IPTVLiveView.LoadedCache.lineupLifetime {
                    validPayloads[source.id] = existing
                }
            }

            let cached = loadedCache.validEntry(profileID: profileID, enabledSources: enabled, now: now)
            if let cached {
                for (id, payload) in cached.payloadsBySourceID where validPayloads[id] == nil && enabledIDs.contains(id) {
                    validPayloads[id] = payload
                }
                if guideByChannel.isEmpty && !cached.guideByChannel.isEmpty {
                    guideByChannel = cached.guideByChannel
                    guideRevision &+= 1
                    guideNextRefresh = cached.guideNextRefresh
                    guideFailures = cached.guideFailures
                    guideUnavailable = cached.guideUnavailable
                }
            }
            if !reloadedGuides.isEmpty {
                Task { @MainActor in
                    for (sourceID, programmes) in reloadedGuides {
                        await self.replaceSourceGuide(sourceID: sourceID, programmes: programmes)
                    }
                }
            }

            let missingFromMemory = enabled.filter { validPayloads[$0.id] == nil }
            if missingFromMemory.isEmpty {
                loadedSourcesByID = validPayloads
                for payload in validPayloads.values {
                    if let stalkerClient = payload.stalkerClient {
                        IPTVVODLibraryIndex.shared.registerStalkerClient(
                            stalkerClient,
                            for: payload.source.id,
                            profileID: profileID
                        )
                    }
                }
                guideNow = now
                // Fast synchronous path when LoadedCache already holds the matching preparedLineup.
                if !appliedReload, preparedLineup.baseChannels.isEmpty, let cachedLineup = cached?.preparedLineup {
                    preparedLineup = cachedLineup
                    favoriteKeys = cachedLineup.favoriteKeys
                    lineupSources = enabled
                    finishSkippedForSports()
                    recomputeDerived()
                    refreshGuideIfDue(now: now)
                    consumePendingAutoTuneIfNeeded()
                    applyOpenToIfNeeded()
                } else if appliedReload || Set(loadedSourcesByID.keys) != enabledIDs || preparedLineup.baseChannels.isEmpty
                            || (wasReadBySports && lineupSources != enabled) {
                    memoryRebuilds += 1
                    Task { @MainActor in
                        await rebuildLineupFromLoadedSources(preserveSelection: true)
                        memoryRebuilds -= 1
                        refreshGuideIfDue(now: Date())
                        applyOpenToIfNeeded()
                    }
                } else {
                    if loadedCache.entry == nil { storeLoadedCache() }
                    finishSkippedForSports()
                    recomputeDerived()
                    refreshGuideIfDue(now: now)
                    consumePendingAutoTuneIfNeeded()
                    applyOpenToIfNeeded()
                }
                return
            }

            // 2. Cold launch or evicted memory: hydrate from persistent disk cache before hitting the network.
            loadedSourcesByID = validPayloads
            restoreFromDiskCacheAndRefreshIfNeeded(
                missingSources: missingFromMemory,
                existingPayloads: validPayloads
            )
        } catch {
            sourcesLoaded = false
            resetLoadedStateForEmptySources()
        }
    }

    // Copied from IPTVLiveView.swift:3862
    private func restoreFromDiskCacheAndRefreshIfNeeded(
        missingSources: [IPTVSource],
        existingPayloads: [UUID: IPTVLoadedSourcePayload]
    ) {
        loadTask?.cancel()
        let token = UUID()
        requestID = token
        loadingSourceIDs = Set(missingSources.map(\.id))
        let currentProfileID = profileID
        let begunForSports = isOnlyForSports
        let shouldShowBlockingSpinner = preparedLineup.baseChannels.isEmpty
        if shouldShowBlockingSpinner {
            loading = true
        }
        errorMessage = nil

        loadTask = Task { @MainActor in
            let now = Date()
            let diskResult = await Task.detached(priority: .userInitiated) {
                var restoredPayloads: [IPTVLoadedSourcePayload] = []
                var staleSources: [IPTVSource] = []
                var uncachedSources: [IPTVSource] = []
                var restoredProgrammes: [IPTVProgramme] = []
                var restoredGuideSourceCount = 0

                for source in missingSources {
                    if let cached = IPTVLineupDiskCache.shared.loadLineup(
                        profileID: currentProfileID,
                        source: source,
                        now: now
                    ) {
                        let payload = LiveTVGlassReloader.makePayloadFromDiskSnapshot(cached.snapshot, source: source)
                        restoredPayloads.append(payload)
                        if !cached.isFresh {
                            staleSources.append(source)
                        }
                        if let cachedGuide = IPTVLineupDiskCache.shared.loadGuide(
                            profileID: currentProfileID,
                            source: source,
                            now: now
                        ) {
                            restoredGuideSourceCount += 1
                            restoredProgrammes.append(contentsOf: cachedGuide)
                        }
                    } else {
                        uncachedSources.append(source)
                    }
                }
                return (restoredPayloads, staleSources, uncachedSources, restoredProgrammes, restoredGuideSourceCount)
            }.value

            guard !Task.isCancelled, requestID == token else { return }
            if stopsForSports(begunForSports) { return }
            let (restoredPayloads, staleSources, uncachedSources, restoredProgrammes, restoredGuideSourceCount) = diskResult

            if !restoredPayloads.isEmpty {
                for payload in restoredPayloads {
                    loadedSourcesByID[payload.source.id] = payload
                    if let stalkerClient = payload.stalkerClient {
                        IPTVVODLibraryIndex.shared.registerStalkerClient(
                            stalkerClient,
                            for: payload.source.id,
                            profileID: profileID
                        )
                    }
                }
                if !restoredProgrammes.isEmpty {
                    let merged = await mergedGuide(restoredProgrammes, retaining: guideByChannel, at: now)
                    guard !Task.isCancelled, requestID == token else { return }
                    guideByChannel = merged
                    guideRevision &+= 1
                    guideUnavailable = false
                    let guideCapableCount = restoredPayloads.filter(\.hasGuideSource).count
                    if guideCapableCount > 0 && restoredGuideSourceCount >= guideCapableCount && guideNextRefresh == nil {
                        // REFRESH-17's nearest match (2.2.1 T9, D90): the restored guide is as old as its oldest
                        // stored guide time, not `now`, so the 12 h guide tick reloads an old disk guide.
                        let storedTimes = LiveTVGlassRefreshStore(profileID: profileID)?.load() ?? [:]
                        let restoredGuideMs = restoredPayloads.compactMap { storedTimes[$0.source.id.uuidString]?.guideMs }
                        let guideLoadedAt = restoredGuideMs.min()
                            .map { min(LiveTVGlassStores.date(epochMs: $0), now) } ?? now
                        guideNextRefresh = IPTVGuideRefreshPolicy.nextRefresh(after: restoredProgrammes, loadedAt: guideLoadedAt)
                    }
                }
                await rebuildLineupFromLoadedSources(preserveSelection: true)
                guard !Task.isCancelled, requestID == token else { return }
                if stopsForSports(begunForSports) { return }
                loading = false
                // Every enabled provider restored from disk: "Open Live TV to" need not wait for the refresh.
                if enabledSources.allSatisfy({ loadedSourcesByID[$0.id] != nil }) { applyOpenToIfNeeded() }
            }

            let sourcesToFetch = uncachedSources + staleSources
            if sourcesToFetch.isEmpty {
                if requestID == token {
                    loading = false
                    loadTask = nil
                    loadingSourceIDs = []
                }
                if begunForSports, loadChangedSourcesForSports(attempted: missingSources) { return }
                refreshGuideIfDue(now: Date())
                return
            }

            // If we already have channels from memory or disk cache, refresh
            // stale/missing sources silently in the background without blanking the UI.
            let showSpinner = preparedLineup.baseChannels.isEmpty && existingPayloads.isEmpty
            loadEnabledSources(sourcesToFetch, showLoadingSpinner: showSpinner, attempted: missingSources)
        }
    }

    // makePayloadFromDiskSnapshot: LiveTVGlassReloader.makePayloadFromDiskSnapshot (2.2.1 T3).

    // Copied from IPTVLiveView.swift:4000
    private func persistLineupToDisk(_ payload: IPTVLoadedSourcePayload) {
        let currentProfileID = profileID
        Task.detached(priority: .utility) {
            IPTVLineupDiskCache.shared.saveLineup(
                profileID: currentProfileID,
                source: payload.source,
                channels: payload.channels,
                stalkerChannels: payload.stalkerChannels,
                addonChannels: payload.addonChannels,
                addonHasGuide: payload.addonHasGuide,
                addonSupportsLimit: payload.addonSupportsLimit,
                guideURLs: payload.guideURLs,
                guideNeedsSameOrigin: payload.guideNeedsSameOrigin,
                savedAt: payload.loadedAt
            )
        }
    }

    // Copied from IPTVLiveView.swift:4025 (Live TV parts)
    private func resetLoadedStateForEmptySources() {
        cancelSourceAndGuideWork()
        loadedCache.clear()
        clearLoadedContent()
    }

    // Copied from IPTVLiveView.swift:4040 (Live TV parts)
    private func clearLoadedContent() {
        loadedSourcesByID = [:]
        preparedLineup = .empty
        favoriteKeys = [:]
        guideByChannel = [:]
        guideRevision &+= 1
        guideUnavailable = false
        guideNextRefresh = nil
        guideFailures = 0
        recomputeDerived()
    }

    // Copied from IPTVLiveView.swift:4070
    private func storeLoadedCache() {
        guard !loadedSourcesByID.isEmpty else {
            loadedCache.clear()
            return
        }
        let orderedEnabledIDs = enabledSources.map(\.id)
        let hasCompleteLineup = orderedEnabledIDs.allSatisfy { loadedSourcesByID[$0] != nil }
        loadedCache.store(.init(
            profileID: profileID,
            payloadsBySourceID: loadedSourcesByID,
            preparedLineup: hasCompleteLineup ? preparedLineup : nil,
            preparedSourceIDs: hasCompleteLineup ? orderedEnabledIDs : [],
            guideByChannel: guideByChannel,
            guideNextRefresh: guideNextRefresh,
            guideFailures: guideFailures,
            guideUnavailable: guideUnavailable
        ))
    }

    // Copied from IPTVLiveView.swift:4089
    private func storeGuideCache() {
        guard !loadedSourcesByID.isEmpty else { return }
        loadedCache.updateGuide(
            profileID: profileID,
            guideByChannel: guideByChannel,
            nextRefresh: guideNextRefresh,
            failures: guideFailures,
            unavailable: guideUnavailable
        )
    }

    // Copied from IPTVLiveView.swift:4100 (Live TV parts)
    private func cancelSourceAndGuideWork() {
        requestID = UUID()
        loadTask?.cancel()
        loadTask = nil
        loadingSourceIDs = []
        loading = false
        if guideTask != nil { guideNextRefresh = nil }
        guideTask?.cancel()
        guideTask = nil
        guideRequestID = nil
    }

    // mergedGuideURLs: LiveTVGlassReloader.mergedGuideURLs (2.2.1 T3).

    // fetchSourcePayload: LiveTVGlassReloader.fetchSourcePayload (2.2.1 T3).

    // Copied from IPTVLiveView.swift:4246
    private func rebuildLineupFromLoadedSources(preserveSelection: Bool) async {
        let begunForSports = isOnlyForSports
        rebuildSerial &+= 1
        let serial = rebuildSerial
        let liveBadge = L10n.string("iptv_live_badge", fallback: "Live")
        let miscCategory = L10n.string("iptv_category_misc", fallback: "Other")
        // The view's @AppStorage("iptv.groupDuplicateChannels") reads .standard.
        let shouldGroupDuplicates = UserDefaults.standard.object(forKey: "iptv.groupDuplicateChannels") as? Bool ?? true
        let preferencesSnapshot = channelPreferences
        let orderedInputs: [IPTVPreparedSourceInput] = enabledSources.compactMap { source in
            guard let payload = loadedSourcesByID[source.id] else { return nil }
            return IPTVPreparedSourceInput(
                source: payload.source,
                channels: payload.channels,
                stalkerChannels: payload.stalkerChannels,
                addonChannels: payload.addonChannels
            )
        }
        let builtSources = orderedInputs.map(\.source)
        let lineup = await Task.detached(priority: .userInitiated) {
            IPTVPreparedLineup.build(
                sources: orderedInputs,
                liveBadge: liveBadge,
                miscCategory: miscCategory,
                groupDuplicates: shouldGroupDuplicates,
                channelPreferences: preferencesSnapshot
            )
        }.value

        // Begun for Sports: nothing for a profile or switch that is gone, nor over a newer build.
        if begunForSports, serial != rebuildSerial || !sportsMayStore { return }
        preparedLineup = lineup
        lineupSources = builtSources
        favoriteKeys = lineup.favoriteKeys
        let skipsLiveTVPart = skipsForSports(begunForSports)
        if !skipsLiveTVPart { reconcileFavoriteOrder(with: lineup) }

        // The view's channel selection and inline preview have no counterpart here;
        // `selection` is kept unless its provider or folder is gone (recomputeDerived).
        recomputeDerived()
        storeLoadedCache()
        if skipsLiveTVPart {
            Self.skippedForSports.insert(profileID)
        } else {
            Self.skippedForSports.remove(profileID)
            publishHomeLiveSnapshot()
        }
        consumePendingAutoTuneIfNeeded()
    }

    private func reconcileFavoriteOrder(with lineup: IPTVPreparedLineup) {
        let favoriteStore = IPTVFavoritesStore(defaults: ProfileSettings.store(for: profileID))
        favoriteOrder = favoriteStore.reconciledOrder(favoriteOrder, playlistOrder: lineup.orderedFavoriteKeys, favorites: favorites)
        favoriteStore.saveOrder(favoriteOrder)
    }

    // Copied from IPTVLiveView.swift:4382
    /// `attempted` and `isSportsFollowUp` (2.6 T7): `loadChangedSourcesForSports`.
    private func loadEnabledSources(
        _ targets: [IPTVSource],
        showLoadingSpinner: Bool = true,
        attempted: [IPTVSource] = [],
        isSportsFollowUp: Bool = false
    ) {
        guard !targets.isEmpty else { return }
        let begunForSports = isOnlyForSports
        let fetch = Self.fetchPayload
        loadTask?.cancel()
        let token = UUID()
        requestID = token
        loadingSourceIDs = Set(targets.map(\.id))
        if showLoadingSpinner {
            loading = true
        }
        errorMessage = nil

        loadTask = Task { @MainActor in
            var loadedPayloads: [IPTVLoadedSourcePayload] = []
            var firstError: Error?

            await withTaskGroup(of: (IPTVSource, Result<IPTVLoadedSourcePayload, Error>).self) { group in
                let maxConcurrent = 4
                var nextIndex = 0

                func enqueue(_ index: Int) {
                    let source = targets[index]
                    group.addTask {
                        do {
                            guard let url = URL(string: source.playlistURL) else {
                                throw IPTVSourceStoreError.invalidSource
                            }
                            let payload = try await fetch(source, url)
                            return (source, .success(payload))
                        } catch {
                            return (source, .failure(error))
                        }
                    }
                }

                while nextIndex < min(targets.count, maxConcurrent) {
                    enqueue(nextIndex)
                    nextIndex += 1
                }

                while let (completedSource, result) = await group.next() {
                    loadingSourceIDs.remove(completedSource.id)
                    switch result {
                    case .success(let payload):
                        // Begun for Sports: not for a provider removed, turned off or changed meanwhile.
                        if begunForSports, !sportsMayStore || !enabledSources.contains(payload.source) { break }
                        loadedPayloads.append(payload)
                        if !Task.isCancelled && requestID == token {
                            loadedSourcesByID[payload.source.id] = payload
                            persistLineupToDisk(payload)
                            LiveTVGlassRefreshStore(profileID: profileID)?.recordPlaylist(sourceID: payload.source.id, at: payload.loadedAt)
                            if let stalkerClient = payload.stalkerClient {
                                IPTVVODLibraryIndex.shared.registerStalkerClient(
                                    stalkerClient,
                                    for: payload.source.id,
                                    profileID: profileID
                                )
                            }
                            errorMessage = nil
                            await rebuildLineupFromLoadedSources(preserveSelection: true)
                            if preparedLineup.baseChannels.isEmpty == false {
                                loading = false
                            }
                        }
                    case .failure(let error):
                        if !(error is CancellationError), firstError == nil {
                            firstError = error
                        }
                        if !Task.isCancelled { Self.noteFailedFetch(of: completedSource, error) }
                    }
                    if nextIndex < targets.count {
                        enqueue(nextIndex)
                        nextIndex += 1
                    }
                }
            }

            guard !Task.isCancelled, requestID == token else { return }

            if loadedPayloads.isEmpty && loadedSourcesByID.isEmpty, let firstError {
                let failure = IPTVFailureKind.classify(firstError)
                errorMessage = L10n.string(failure.localizationKey, fallback: failure.fallbackMessage)
            } else {
                errorMessage = nil
            }

            await rebuildLineupFromLoadedSources(preserveSelection: true)
            guard !Task.isCancelled, requestID == token else { return }
            if stopsForSports(begunForSports) { return }
            if begunForSports, loadChangedSourcesForSports(attempted: attempted + targets) { return }

            // A follow-up also loads the guides its first load left to it.
            let guideTargets = isSportsFollowUp ? activeGuidePayloads : loadedPayloads.filter(\.hasGuideSource)
            if !guideTargets.isEmpty {
                loadGuides(for: guideTargets, replaceAll: guideByChannel.isEmpty)
            } else {
                refreshGuideIfDue(now: Date())
            }

            if requestID == token {
                loading = false
                loadTask = nil
                loadingSourceIDs = []
                applyOpenToIfNeeded()
            }
        }
    }

    // MARK: - Guide

    // Copied from IPTVLiveView.swift:2054
    private var enabledSources: [IPTVSource] {
        sources.filter(\.isEnabled)
    }

    // Copied from IPTVLiveView.swift:4609
    private var activeGuidePayloads: [IPTVLoadedSourcePayload] {
        enabledSources.compactMap { source in
            guard let payload = loadedSourcesByID[source.id], payload.hasGuideSource else { return nil }
            return payload
        }
    }

    /// Fetches guides across all enabled sources when IPTVGuideRefreshPolicy.shouldLoad says so.
    // Copied from IPTVLiveView.swift:4621
    private func refreshGuideIfDue(now: Date) {
        let payloads = activeGuidePayloads
        let hasMatchableChannels = preparedLineup.hasGuideIDs || payloads.contains { $0.source.epgNameMatchingEnabled }
        // A provider reload of this profile also loads a guide: the scheduled load waits, the tick retries.
        guard isActive || (isReadBySports && sportsMayStore), !loading,
              !LiveTVGlassReloader.shared.isRunning(profileID: profileID),
              !payloads.isEmpty,
              hasMatchableChannels,
              IPTVGuideRefreshPolicy.shouldLoad(isLoading: guideTask != nil, nextRefresh: guideNextRefresh, now: now)
        else { return }
        loadGuides(for: payloads, replaceAll: true)
    }

    /// Loads XMLTV and native add-on EPG feeds across one or more enabled sources.
    /// Every programme's channelID is scoped by its sourceID so multiple sources
    /// coexist in `guideByChannel` without colliding.
    /// 2.2 T6: returns its task so a caller can await it; `onProgrammes` gets a loader update's cumulative
    /// programme count; `onSourceResult` each source's outcome (nil error = success). Since 2.2.1 T3 the provider
    /// refresh runs in `LiveTVGlassReloader` and no caller passes them; kept, default nil.
    // Copied from IPTVLiveView.swift:4640
    @discardableResult
    private func loadGuides(
        for payloads: [IPTVLoadedSourcePayload],
        replaceAll: Bool,
        onProgrammes: (@MainActor @Sendable (Int) -> Void)? = nil,
        onSourceResult: (@MainActor @Sendable (UUID, Error?) -> Void)? = nil
    ) -> Task<Void, Never>? {
        let validPayloads = payloads.filter(\.hasGuideSource)
        guard !validPayloads.isEmpty else { return nil }
        let now = Date()
        let window = IPTVGuideRefreshPolicy.window(around: now)
        let previousGuideByChannel = guideByChannel
        let token = UUID()
        let guideLoader = self.guideLoader
        let fetchGuide = Self.fetchGuide
        let begunForSports = isOnlyForSports
        guideRequestID = token
        guideTask?.cancel()
        let targetSourceIDs = Set(validPayloads.map(\.source.id))

        guideTask = Task { @MainActor in
            @MainActor func stillCurrent() -> Bool {
                !Task.isCancelled && self.guideRequestID == token
                    && ProfileSettings.activeProfileID == self.profileID
                    && (!begunForSports || self.sportsMayStore)
            }

            var accumulatedScopedProgrammes: [IPTVProgramme] = []
            var totalFailedFeeds = 0
            var succeededSources = 0

            await withTaskGroup(of: (UUID, Result<IPTVGuideBatch, Error>).self) { group in
                let maxConcurrentSources = 2
                var nextIndex = 0

                func enqueue(_ index: Int) {
                    let payload = validPayloads[index]
                    let sourceID = payload.source.id
                    group.addTask {
                        do {
                            let batch = try await fetchGuide(payload, window, guideLoader) { scoped in
                                guard stillCurrent() else { return }
                                let merged = await self.mergedGuide(scoped, retaining: self.guideByChannel, at: Date())
                                guard stillCurrent() else { return }
                                self.guideByChannel = merged
                                self.guideRevision &+= 1
                                if !self.guideByChannel.isEmpty { self.guideUnavailable = false }
                                self.storeGuideCache()
                                onProgrammes?(scoped.count)
                            }
                            return (sourceID, .success(batch))
                        } catch {
                            return (sourceID, .failure(error))
                        }
                    }
                }

                while nextIndex < min(validPayloads.count, maxConcurrentSources) {
                    enqueue(nextIndex)
                    nextIndex += 1
                }

                while let (sourceID, result) = await group.next() {
                    switch result {
                    case .success(let batch):
                        onSourceResult?(sourceID, nil)
                        succeededSources += 1
                        totalFailedFeeds += batch.failedFeedCount
                        accumulatedScopedProgrammes.append(contentsOf: batch.programmes)
                        if let payload = validPayloads.first(where: { $0.source.id == sourceID }),
                           !batch.programmes.isEmpty, !begunForSports || stillCurrent() {
                            LiveTVGlassRefreshStore(profileID: profileID)?.recordGuide(sourceID: sourceID, at: Date())
                            let currentProfileID = profileID
                            let source = payload.source
                            let programmesToCache = batch.programmes
                            Task.detached(priority: .utility) {
                                IPTVLineupDiskCache.shared.saveGuide(
                                    profileID: currentProfileID,
                                    source: source,
                                    programmes: programmesToCache
                                )
                            }
                        }
                    case .failure(let error):
                        onSourceResult?(sourceID, error)
                        if !(error is CancellationError) {
                            totalFailedFeeds += 1
                        }
                    }
                    if nextIndex < validPayloads.count {
                        enqueue(nextIndex)
                        nextIndex += 1
                    }
                }
            }

            guard stillCurrent() else { return }
            let finishedAt = Date()
            guideNow = finishedAt

            if succeededSources == 0 {
                guideFailures += 1
                guideNextRefresh = IPTVGuideRefreshPolicy.retry(afterFailures: guideFailures, at: finishedAt)
                guideUnavailable = guideByChannel.isEmpty
                storeGuideCache()
                guideTask = nil
                return
            }

            let retainedBase: [String: [IPTVProgramme]]
            if replaceAll && totalFailedFeeds == 0 {
                retainedBase = [:]
            } else if !replaceAll && totalFailedFeeds == 0 {
                let targetPrefixes = targetSourceIDs.map { IPTVPreparedLineup.guidePrefix(for: $0) }
                retainedBase = previousGuideByChannel.filter { key, _ in
                    !targetPrefixes.contains { key.hasPrefix($0) }
                }
            } else {
                retainedBase = previousGuideByChannel
            }

            let updatedGuide = retainedBase.isEmpty
                ? await groupedGuide(accumulatedScopedProgrammes)
                : await mergedGuide(accumulatedScopedProgrammes, retaining: retainedBase, at: finishedAt)
            guard stillCurrent() else { return }
            guideByChannel = updatedGuide
            guideRevision &+= 1
            if totalFailedFeeds == 0 {
                guideFailures = 0
                let allProgrammes = updatedGuide.values.flatMap { $0 }
                guideNextRefresh = IPTVGuideRefreshPolicy.nextRefresh(after: allProgrammes, loadedAt: now)
                guideUnavailable = false
            } else {
                guideFailures += 1
                let retry = IPTVGuideRefreshPolicy.retry(afterFailures: guideFailures, at: finishedAt)
                guideNextRefresh = max(retry, finishedAt.addingTimeInterval(IPTVGuideRefreshPolicy.minInterval))
                guideUnavailable = guideByChannel.isEmpty
            }
            storeGuideCache()
            publishHomeAfterGuide(begunForSports: begunForSports)
            guideTask = nil
        }
        return guideTask
    }

    // Copied from IPTVLiveView.swift:4895
    private func mergedGuide(
        _ programmes: [IPTVProgramme],
        retaining previous: [String: [IPTVProgramme]],
        at now: Date
    ) async -> [String: [IPTVProgramme]] {
        await Task.detached(priority: .utility) {
            let lowerBound = now.addingTimeInterval(-IPTVGuideRefreshPolicy.lookBehind)
            let upperBound = now.addingTimeInterval(IPTVGuideRefreshPolicy.lookAhead)
            if previous.isEmpty {
                return Dictionary(grouping: programmes.filter {
                    $0.end > lowerBound && $0.start < upperBound
                }, by: \.channelID)
            }
            var byChannel: [String: [Date: IPTVProgramme]] = [:]
            for (channelID, schedules) in previous {
                for programme in schedules where programme.end > lowerBound && programme.start < upperBound {
                    byChannel[channelID, default: [:]][programme.start] = programme
                }
            }
            for programme in programmes where programme.end > lowerBound && programme.start < upperBound {
                byChannel[programme.channelID, default: [:]][programme.start] = programme
            }
            return byChannel.mapValues { $0.values.sorted { $0.start < $1.start } }
        }
        .value
    }

    // Copied from IPTVLiveView.swift:4922
    private func groupedGuide(_ programmes: [IPTVProgramme]) async -> [String: [IPTVProgramme]] {
        await Task.detached(priority: .utility) {
            Dictionary(grouping: programmes, by: \.channelID)
        }.value
    }
}
