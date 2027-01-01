import Foundation
import Combine

/// One provider's reload (2.2.1 T3), outside any screen: the glass menu's "Refresh playlist and guide" (moved
/// here from `LiveTVGlassModel.runProviderRefresh`) and Settings > Live TV's card Reload and guide-only update.
/// Runs nothing with the switch off (`LiveTVGlassSwitch`); one run per profile and provider at a time (REFRESH-16:
/// a second start is ignored). A run writes the disk caches and refresh times itself and hands its payload (and
/// guide) to the model through `pending` and `didUpdate`; the model ingests it only for an enabled source.
/// No `isEnabled` check: Android's card Reload works on a turned-off provider.
@MainActor final class LiveTVGlassReloader: ObservableObject {
    enum Mode: Equatable, Sendable {
        case channelsAndGuide
        case guideOnly
    }

    struct Key: Hashable, Sendable {
        let profileID: String
        let sourceID: UUID
    }

    /// A run's result as plain values; the lines are computed from them.
    struct Outcome: Equatable, Sendable {
        let mode: Mode
        var channels: Int?
        var folders: Int?
        var guideChannels: Int?
        var programmes: Int?
        var elapsedSeconds: Int64
        /// The run failed (channels-and-guide: step 1; guide-only: any step).
        var failed: Bool
        var failureMessage: String?
        var guideFailureMessage: String?

        /// The glass menu's result line (today's resultLine / guideFailureLine / refreshFailureMessage text).
        var menuLine: String {
            if mode == .guideOnly { return guideOnlyLine }
            if failed { return failureMessage ?? LiveTVGlassRefreshFormat.reloadFailed }
            let line = LiveTVGlassRefreshFormat.resultLine(
                channels: channels ?? 0, folders: folders ?? 0, guideChannels: guideChannels, programmes: programmes,
                elapsedSeconds: elapsedSeconds
            )
            guard let guideFailureMessage else { return line }
            return LiveTVGlassRefreshFormat.guideFailureLine(line, message: guideFailureMessage)
        }

        /// A Settings card's line: the menu line on success, else "Reload failed" or "Reload failed: <reason>".
        var cardLine: String {
            guard failed else { return menuLine }
            let failedText = LiveTVGlassRefreshFormat.reloadFailed
            guard let reason = failureMessage ?? guideFailureMessage, !reason.isEmpty else { return failedText }
            return reason.hasPrefix(failedText) ? reason : failedText + ": " + reason
        }

        /// The guide-only result (Android pages_guide_result_guide / pages_guide_result_failed).
        var guideOnlyLine: String {
            if failed || guideFailureMessage != nil {
                let reason = guideFailureMessage ?? failureMessage ?? LiveTVGlassRefreshFormat.reloadFailed
                return L10n.format("pages_guide_result_failed", fallback: "Guide update failed: %1$s", reason)
            }
            return L10n.format(
                "pages_guide_result_guide",
                fallback: "Guide updated: %1$d channels with guide, %2$d programmes",
                guideChannels ?? 0,
                programmes ?? 0
            )
        }
    }

    struct Run: Equatable {
        let runID: UUID
        let mode: Mode
        /// The step while running, else the result (what the glass menu shows).
        var state: LiveTVGlassModel.ProviderRefresh
        var outcome: Outcome?
    }

    /// A run's latest payload for the model, with its guide's scoped programmes once the guide step succeeded.
    struct PendingResult: Sendable {
        let payload: IPTVLoadedSourcePayload
        let guideProgrammes: [IPTVProgramme]?
    }

    /// Posted when a pending result is kept: object the profile id (String), userInfo `sourceID` (UUID).
    nonisolated static let didUpdate = Notification.Name("LiveTVGlassReloaderDidUpdate")
    static let shared = LiveTVGlassReloader()

    @Published private(set) var runs: [Key: Run] = [:]
    private var running: Set<Key> = []
    private var pending: [Key: PendingResult] = [:]

    private init() {}

    // MARK: - Runs

    /// Starts a run and returns at once; false when ignored (switch off, or that provider already running).
    @discardableResult
    func start(profileID: String, source: IPTVSource, mode: Mode) -> Bool {
        guard let begun = begin(profileID: profileID, source: source, mode: mode) else { return false }
        Task { @MainActor in
            _ = await self.perform(begun.key, runID: begun.runID, source: source, mode: mode)
        }
        return true
    }

    /// Runs and awaits; nil when ignored (switch off, or already running) or when the provider was removed meanwhile.
    func run(profileID: String, source: IPTVSource, mode: Mode) async -> Outcome? {
        guard let begun = begin(profileID: profileID, source: source, mode: mode) else { return nil }
        return await perform(begun.key, runID: begun.runID, source: source, mode: mode)
    }

    func isRunning(profileID: String) -> Bool {
        running.contains { $0.profileID == profileID }
    }

    func isRunning(profileID: String, sourceID: UUID) -> Bool {
        running.contains(Key(profileID: profileID, sourceID: sourceID))
    }

    /// Forgets a finished run's result; a running one keeps its progress.
    func clearResult(profileID: String, sourceID: UUID) {
        let key = Key(profileID: profileID, sourceID: sourceID)
        guard !running.contains(key) else { return }
        runs[key] = nil
    }

    // MARK: - Hand-off

    func pendingResult(profileID: String, sourceID: UUID) -> PendingResult? {
        pending[Key(profileID: profileID, sourceID: sourceID)]
    }

    @discardableResult
    func takeResult(profileID: String, sourceID: UUID) -> PendingResult? {
        pending.removeValue(forKey: Key(profileID: profileID, sourceID: sourceID))
    }

    func takeResults(profileID: String) -> [UUID: PendingResult] {
        var taken: [UUID: PendingResult] = [:]
        for key in pending.keys where key.profileID == profileID {
            taken[key.sourceID] = pending.removeValue(forKey: key)
        }
        return taken
    }

    private func handOff(_ key: Key, _ result: PendingResult) {
        pending[key] = result
        NotificationCenter.default.post(name: Self.didUpdate, object: key.profileID, userInfo: ["sourceID": key.sourceID])
    }

    // MARK: - Run body

    private func begin(profileID: String, source: IPTVSource, mode: Mode) -> (key: Key, runID: UUID)? {
        let key = Key(profileID: profileID, sourceID: source.id)
        guard LiveTVGlassSwitch.isOn(profileID: profileID), !running.contains(key) else { return nil }
        running.insert(key)
        let runID = UUID()
        let step: LiveTVGlassModel.ProviderRefresh.Step = mode == .guideOnly
            ? .guide(programmes: 0)
            : .channels(bytesRead: 0, totalBytes: -1)
        runs[key] = Run(runID: runID, mode: mode, state: LiveTVGlassModel.ProviderRefresh(step: step), outcome: nil)
        return (key, runID)
    }

    private func perform(_ key: Key, runID: UUID, source: IPTVSource, mode: Mode) async -> Outcome? {
        // 2.5 T6: never together with this provider's film refresh (Android `LiveTvProviderRefreshLock`).
        do {
            try await LiveTVGlassProviderLock.shared.acquire(key)
        } catch {
            running.remove(key)
            if runs[key]?.runID == runID { runs[key] = nil }
            return nil
        }
        defer { LiveTVGlassProviderLock.shared.release(key) }
        let started = Date()
        let outcome: Outcome?
        switch mode {
        case .channelsAndGuide:
            outcome = await reloadChannelsAndGuide(key, runID: runID, source: source, started: started)
        case .guideOnly:
            outcome = await reloadGuideOnly(key, runID: runID, source: source, started: started)
        }
        running.remove(key)
        guard var run = runs[key], run.runID == runID else { return outcome }
        if let outcome {
            run.state = LiveTVGlassModel.ProviderRefresh(step: nil, failed: outcome.failed, resultLine: outcome.menuLine)
            run.outcome = outcome
            runs[key] = run
        } else {
            runs[key] = nil
        }
        return outcome
    }

    /// Step 1 fetches the playlist past the memory and disk caches and saves it; step 2 loads its guide alone.
    private func reloadChannelsAndGuide(_ key: Key, runID: UUID, source: IPTVSource, started: Date) async -> Outcome? {
        let payload: IPTVLoadedSourcePayload
        do {
            guard let url = URL(string: source.playlistURL) else { throw IPTVSourceStoreError.invalidSource }
            var progress: (@Sendable (Int64, Int64) -> Void)?
            if source.kind == .m3u {
                progress = { bytesRead, totalBytes in
                    Task { @MainActor in
                        self.updateChannelProgress(key, runID: runID, bytesRead: bytesRead, totalBytes: totalBytes)
                    }
                }
            }
            payload = try await Self.fetchSourcePayload(for: source, url: url, progress: progress)
        } catch {
            return Outcome(
                mode: .channelsAndGuide, elapsedSeconds: Self.elapsedSeconds(since: started),
                failed: true, failureMessage: Self.refreshFailureMessage(error)
            )
        }
        let profileID = key.profileID
        // The provider was removed meanwhile: nothing to store or show.
        let stored = (try? IPTVSourceStore().load(profileID: profileID)) ?? []
        guard stored.contains(where: { $0.id == source.id }) else { return nil }

        await Task.detached(priority: .utility) {
            IPTVLineupDiskCache.shared.saveLineup(
                profileID: profileID,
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
        }.value
        LiveTVGlassRefreshStore(profileID: profileID)?.recordPlaylist(sourceID: source.id, at: payload.loadedAt)

        let channelCount = payload.channels.count + payload.stalkerChannels.count + payload.addonChannels.count
        let folderCount = await folderCount(of: payload, profileID: profileID)
        handOff(key, PendingResult(payload: payload, guideProgrammes: nil))

        var outcome = Outcome(
            mode: .channelsAndGuide, channels: channelCount, folders: folderCount,
            elapsedSeconds: 0, failed: false
        )
        guard payload.hasGuideSource else {
            outcome.guideFailureMessage = LiveTVGlassRefreshFormat.noGuideMessage
            outcome.elapsedSeconds = Self.elapsedSeconds(since: started)
            return outcome
        }

        switch await runGuideStep(key, runID: runID, payload: payload) {
        case .success(let programmes):
            let counts = await Self.guideCounts(programmes, at: Date())
            outcome.guideChannels = counts.channels
            outcome.programmes = counts.programmes
            // Android L1323: a failed guide step keeps the channels' success; only a loaded guide is handed off again.
            handOff(key, PendingResult(payload: payload, guideProgrammes: programmes))
        case .failure(let error):
            outcome.guideFailureMessage = Self.refreshFailureMessage(error)
        }
        outcome.elapsedSeconds = Self.elapsedSeconds(since: started)
        return outcome
    }

    /// The guide step alone, for the channels of the pending result, else the disk lineup (stale allowed).
    private func reloadGuideOnly(_ key: Key, runID: UUID, source: IPTVSource, started: Date) async -> Outcome? {
        let profileID = key.profileID
        let diskPayload: IPTVLoadedSourcePayload?
        if pending[key] == nil {
            diskPayload = await Task.detached(priority: .userInitiated) { () -> IPTVLoadedSourcePayload? in
                guard let cached = IPTVLineupDiskCache.shared.loadLineup(profileID: profileID, source: source) else {
                    return nil
                }
                return LiveTVGlassReloader.makePayloadFromDiskSnapshot(cached.snapshot, source: source)
            }.value
        } else {
            diskPayload = nil
        }
        guard let payload = pending[key]?.payload ?? diskPayload else {
            return Outcome(
                mode: .guideOnly, elapsedSeconds: Self.elapsedSeconds(since: started),
                failed: true, failureMessage: "no channels loaded"
            )
        }
        guard payload.hasGuideSource else {
            return Outcome(
                mode: .guideOnly, elapsedSeconds: Self.elapsedSeconds(since: started),
                failed: true, guideFailureMessage: LiveTVGlassRefreshFormat.noGuideMessage
            )
        }
        switch await runGuideStep(key, runID: runID, payload: payload) {
        case .success(let programmes):
            let counts = await Self.guideCounts(programmes, at: Date())
            handOff(key, PendingResult(payload: payload, guideProgrammes: programmes))
            return Outcome(
                mode: .guideOnly, guideChannels: counts.channels, programmes: counts.programmes,
                elapsedSeconds: Self.elapsedSeconds(since: started), failed: false
            )
        case .failure(let error):
            return Outcome(
                mode: .guideOnly, elapsedSeconds: Self.elapsedSeconds(since: started),
                failed: true, guideFailureMessage: Self.refreshFailureMessage(error)
            )
        }
    }

    /// One payload's guide on the reloader's own task; saves it and records the time when it is not empty
    /// (as `LiveTVGlassModel.loadGuides` does per source).
    private func runGuideStep(
        _ key: Key,
        runID: UUID,
        payload: IPTVLoadedSourcePayload
    ) async -> Result<[IPTVProgramme], Error> {
        if var run = runs[key], run.runID == runID {
            run.state.step = .guide(programmes: 0)
            runs[key] = run
        }
        let window = IPTVGuideRefreshPolicy.window(around: Date())
        do {
            let batch = try await Self.loadGuide(for: payload, window: window, guideLoader: IPTVGuideLoader()) { scoped in
                self.updateGuideProgress(key, runID: runID, count: scoped.count)
            }
            if !batch.programmes.isEmpty {
                LiveTVGlassRefreshStore(profileID: key.profileID)?.recordGuide(sourceID: key.sourceID, at: Date())
                let profileID = key.profileID
                let source = payload.source
                let programmes = batch.programmes
                await Task.detached(priority: .utility) {
                    IPTVLineupDiskCache.shared.saveGuide(profileID: profileID, source: source, programmes: programmes)
                }.value
            }
            return .success(batch.programmes)
        } catch {
            return .failure(error)
        }
    }

    /// Publishes step 1's bytes only when the bar can move: a whole percent of a known total.
    private func updateChannelProgress(_ key: Key, runID: UUID, bytesRead: Int64, totalBytes: Int64) {
        guard running.contains(key), var run = runs[key], run.runID == runID,
              case .channels(let oldRead, let oldTotal)? = run.state.step,
              totalBytes > 0 else { return }
        if oldTotal == totalBytes {
            guard bytesRead > oldRead, bytesRead * 100 / totalBytes != oldRead * 100 / totalBytes else { return }
        }
        run.state.step = .channels(bytesRead: bytesRead, totalBytes: totalBytes)
        runs[key] = run
    }

    private func updateGuideProgress(_ key: Key, runID: UUID, count: Int) {
        guard running.contains(key), var run = runs[key], run.runID == runID,
              case .guide(let saved)? = run.state.step, count > saved else { return }
        run.state.step = .guide(programmes: count)
        runs[key] = run
    }

    /// Folders of this source alone, as `LiveTVGlassModel.rebuildLineupFromLoadedSources` builds a lineup.
    private func folderCount(of payload: IPTVLoadedSourcePayload, profileID: String) async -> Int {
        let liveBadge = L10n.string("iptv_live_badge", fallback: "Live")
        let miscCategory = L10n.string("iptv_category_misc", fallback: "Other")
        // The view's @AppStorage("iptv.groupDuplicateChannels") reads .standard.
        let shouldGroupDuplicates = UserDefaults.standard.object(forKey: "iptv.groupDuplicateChannels") as? Bool ?? true
        let preferences = IPTVChannelPreferencesStore.load(
            defaults: ProfileSettings.store(for: profileID),
            profileID: profileID
        )
        let input = IPTVPreparedSourceInput(
            source: payload.source,
            channels: payload.channels,
            stalkerChannels: payload.stalkerChannels,
            addonChannels: payload.addonChannels
        )
        return await Task.detached(priority: .userInitiated) {
            let lineup = IPTVPreparedLineup.build(
                sources: [input],
                liveBadge: liveBadge,
                miscCategory: miscCategory,
                groupDuplicates: shouldGroupDuplicates,
                channelPreferences: preferences
            )
            return Set(lineup.baseChannels.map(\.group)).count
        }.value
    }

    /// Channels with guide and programmes in the guide window, one programme per channel and start
    /// (as `LiveTVGlassModel.mergedGuide` keeps them).
    private nonisolated static func guideCounts(_ programmes: [IPTVProgramme], at now: Date) async -> (channels: Int, programmes: Int) {
        await Task.detached(priority: .utility) {
            let lowerBound = now.addingTimeInterval(-IPTVGuideRefreshPolicy.lookBehind)
            let upperBound = now.addingTimeInterval(IPTVGuideRefreshPolicy.lookAhead)
            var startsByChannel: [String: Set<Date>] = [:]
            for programme in programmes where programme.end > lowerBound && programme.start < upperBound {
                startsByChannel[programme.channelID, default: []].insert(programme.start)
            }
            return (startsByChannel.count, startsByChannel.values.reduce(0) { $0 + $1.count })
        }.value
    }

    private nonisolated static func elapsedSeconds(since started: Date) -> Int64 {
        Int64(max(0, Date().timeIntervalSince(started)))
    }

    /// The tvOS failure words (IPTVFailureKind) where Android prints its exception message.
    nonisolated static func refreshFailureMessage(_ error: Error?) -> String {
        guard let error else { return LiveTVGlassRefreshFormat.reloadFailed }
        let failure = IPTVFailureKind.classify(error)
        guard failure != .other else { return LiveTVGlassRefreshFormat.reloadFailedLine(typeName: "\(type(of: error))") }
        return L10n.string(failure.localizationKey, fallback: failure.fallbackMessage)
    }

    // MARK: - Fetch (moved from LiveTVGlassModel; the model's loads call these)

    // Copied from IPTVLiveView.swift:4176
    /// `progress` (2.2 T6): the M3U download's bytes for the provider refresh; nil from loadEnabledSources.
    nonisolated static func fetchSourcePayload(
        for source: IPTVSource,
        url: URL,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> IPTVLoadedSourcePayload {
        var loaded: [IPTVChannel] = []
        var loadedStalkerChannels: [IPTVStalkerChannel] = []
        var loadedStalkerClient: IPTVStalkerClient?
        var loadedAddonChannels: [IPTVAddonChannel] = []
        var loadedAddonClient: IPTVAddonClient?
        var loadedAddonHasGuide = false
        var loadedAddonSupportsLimit = false
        var guideURLs: [URL] = []
        var guideNeedsSameOrigin = false

        switch source.kind {
        case .m3u:
            let playlist = try await IPTVPlaylistLoader().loadPlaylist(
                url: url,
                sourceID: source.id.uuidString,
                userAgent: source.customUserAgent,
                progress: progress
            )
            loaded = playlist.channels
            guideURLs = playlist.guideURLs
        case .xtream:
            guard let u = source.username, let p = source.password else { throw IPTVSourceStoreError.invalidSource }
            let credentials = IPTVXtreamCredentials(
                server: url,
                username: u,
                password: p,
                output: source.xtreamOutput,
                userAgent: source.customUserAgent
            )
            loaded = try await IPTVXtreamClient().loadChannels(credentials: credentials, sourceID: source.id.uuidString)
            if let guideURL = IPTVXtreamClient.guideURL(credentials: credentials) {
                guideURLs = [guideURL]
            }
            guideNeedsSameOrigin = true
        case .stalker:
            guard let m = source.mac else { throw IPTVSourceStoreError.invalidSource }
            let client = try IPTVStalkerClient(portal: url, mac: m, customUserAgent: source.customUserAgent)
            let portalChannels = try await client.loadChannels()
            loadedStalkerChannels = portalChannels
            loadedStalkerClient = client
        case .addon:
            guard let catalogID = source.addonCatalogID,
                  let catalogType = source.addonCatalogType else {
                throw IPTVSourceStoreError.invalidSource
            }
            let client = try IPTVAddonClient(
                manifestURL: url,
                catalogID: catalogID,
                catalogType: catalogType,
                sourceID: source.id.uuidString,
                sourceName: source.name
            )
            let addonLineup = try await client.loadLineup()
            loadedAddonChannels = addonLineup.channels
            loadedAddonClient = client
            loadedAddonHasGuide = addonLineup.hasGuide
            loadedAddonSupportsLimit = addonLineup.supportsLimit
        }

        return IPTVLoadedSourcePayload(
            source: source,
            loadedAt: Date(),
            channels: loaded,
            stalkerChannels: loadedStalkerChannels,
            stalkerClient: loadedStalkerClient,
            addonChannels: loadedAddonChannels,
            addonClient: loadedAddonClient,
            addonHasGuide: loadedAddonHasGuide,
            addonSupportsLimit: loadedAddonSupportsLimit,
            guideURLs: Self.mergedGuideURLs(guideURLs, customEPGURL: source.customEPGURL),
            guideNeedsSameOrigin: guideNeedsSameOrigin
        )
    }

    // Copied from IPTVLiveView.swift:4127
    nonisolated static func mergedGuideURLs(_ detected: [URL], customEPGURL: String?) -> [URL] {
        var urls: [URL] = []
        var seen = Set<String>()
        if let rawCustom = customEPGURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawCustom.isEmpty,
           let customURL = URL(string: rawCustom),
           let scheme = customURL.scheme?.lowercased(), ["http", "https"].contains(scheme),
           let host = customURL.host, !host.isEmpty,
           seen.insert(customURL.absoluteString).inserted {
            urls.append(customURL)
        }
        for url in detected where seen.insert(url.absoluteString).inserted {
            urls.append(url)
        }
        return urls
    }

    // Copied from IPTVLiveView.swift:3961
    nonisolated static func makePayloadFromDiskSnapshot(
        _ snapshot: IPTVLineupDiskCache.LineupSnapshot,
        source: IPTVSource
    ) -> IPTVLoadedSourcePayload {
        var stalkerClient: IPTVStalkerClient?
        var addonClient: IPTVAddonClient?
        if let url = URL(string: source.playlistURL) {
            if source.kind == .stalker, let mac = source.mac {
                stalkerClient = try? IPTVStalkerClient(portal: url, mac: mac, customUserAgent: source.customUserAgent)
            } else if source.kind == .addon,
                      let catalogID = source.addonCatalogID,
                      let catalogType = source.addonCatalogType {
                addonClient = try? IPTVAddonClient(
                    manifestURL: url,
                    catalogID: catalogID,
                    catalogType: catalogType,
                    sourceID: source.id.uuidString,
                    sourceName: source.name,
                    initialHasGuide: snapshot.addonHasGuide,
                    initialSupportsLimit: snapshot.addonSupportsLimit
                )
            }
        }
        let resolvedGuideURLs = Self.mergedGuideURLs(snapshot.guideURLs, customEPGURL: source.customEPGURL)
        return IPTVLoadedSourcePayload(
            source: source,
            loadedAt: snapshot.savedAt,
            channels: snapshot.channels,
            stalkerChannels: snapshot.stalkerChannels,
            stalkerClient: stalkerClient,
            addonChannels: snapshot.addonChannels,
            addonClient: addonClient,
            addonHasGuide: snapshot.addonHasGuide,
            addonSupportsLimit: snapshot.addonSupportsLimit,
            guideURLs: resolvedGuideURLs,
            guideNeedsSameOrigin: snapshot.guideNeedsSameOrigin
        )
    }

    // Copied from LiveTVGlassModel.loadGuides' group task (IPTVLiveView.swift:4640)
    /// One payload's guide (XMLTV feeds, else a native add-on EPG), programmes scoped by source id.
    /// `onBatch` gets each loader update's programmes, scoped, on the main actor.
    nonisolated static func loadGuide(
        for payload: IPTVLoadedSourcePayload,
        window: Range<Date>,
        guideLoader: IPTVGuideLoader,
        onBatch: @escaping @MainActor @Sendable ([IPTVProgramme]) async -> Void
    ) async throws -> IPTVGuideBatch {
        let sourceID = payload.source.id
        let batch: IPTVGuideBatch
        let timeOffsetSeconds = (payload.source.epgTimeOffsetHours ?? 0) * 3600
        let nameMatchingEnabled = payload.source.epgNameMatchingEnabled
        if !payload.guideURLs.isEmpty {
            let explicitIDs = Set(
                payload.channels.compactMap(\.guideID) + payload.addonChannels.compactMap(\.guideID)
            )
            var channelNamesByID: [String: [String]] = [:]
            if nameMatchingEnabled {
                for ch in payload.channels {
                    let key = IPTVChannelNameNormalizer.normalizeForEPG(ch.name)
                    guard !key.isEmpty else { continue }
                    let rawKey = ch.guideID ?? "name:\(ch.id)"
                    var list = channelNamesByID[key] ?? []
                    if !list.contains(rawKey) { list.append(rawKey) }
                    channelNamesByID[key] = list
                }
                for stk in payload.stalkerChannels {
                    let key = IPTVChannelNameNormalizer.normalizeForEPG(stk.name)
                    guard !key.isEmpty else { continue }
                    let rawKey = "name:\(stk.id)"
                    var list = channelNamesByID[key] ?? []
                    if !list.contains(rawKey) { list.append(rawKey) }
                    channelNamesByID[key] = list
                }
                for addon in payload.addonChannels {
                    let key = IPTVChannelNameNormalizer.normalizeForEPG(addon.name)
                    guard !key.isEmpty else { continue }
                    let rawKey = addon.guideID ?? "name:\(addon.id)"
                    var list = channelNamesByID[key] ?? []
                    if !list.contains(rawKey) { list.append(rawKey) }
                    channelNamesByID[key] = list
                }
            }
            guard !explicitIDs.isEmpty || !channelNamesByID.isEmpty else {
                return IPTVGuideBatch(programmes: [], failedFeedCount: 0)
            }
            let reader = payload.guideNeedsSameOrigin
                ? IPTVGuideLoader(session: IPTVAuthenticatedSession.shared)
                : guideLoader
            batch = try await reader.load(
                urls: payload.guideURLs,
                channelIDs: explicitIDs,
                window: window,
                userAgent: payload.source.customUserAgent,
                channelNamesByID: channelNamesByID,
                timeOffsetSeconds: timeOffsetSeconds,
                keepsSubtitles: true
            ) { programmes in
                await onBatch(LiveTVGlassReloader.scoped(programmes, sourceID: sourceID))
            }
        } else if payload.addonHasGuide, let client = payload.addonClient {
            let rawIDs = Set(payload.addonChannels.compactMap(\.guideID))
            guard !rawIDs.isEmpty else {
                return IPTVGuideBatch(programmes: [], failedFeedCount: 0)
            }
            batch = try await client.loadGuide(channelIDs: rawIDs, window: window) { programmes in
                await onBatch(LiveTVGlassReloader.scoped(programmes, sourceID: sourceID))
            }
        } else {
            return IPTVGuideBatch(programmes: [], failedFeedCount: 0)
        }
        return IPTVGuideBatch(programmes: scoped(batch.programmes, sourceID: sourceID), failedFeedCount: batch.failedFeedCount)
    }

    private nonisolated static func scoped(_ programmes: [IPTVProgramme], sourceID: UUID) -> [IPTVProgramme] {
        programmes.map {
            IPTVProgramme(
                channelID: IPTVPreparedLineup.scopedGuideID(sourceID: sourceID, rawGuideID: $0.channelID),
                title: $0.title,
                start: $0.start,
                end: $0.end,
                subtitle: $0.subtitle
            )
        }
    }
}
