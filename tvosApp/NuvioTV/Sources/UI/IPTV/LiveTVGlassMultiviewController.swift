import AVFoundation
import AetherEngine
import Combine
import Foundation
import UIKit

/// 2.4 T2: the glass Multiview's controller (Android `A/livetv/player/MultiviewController.kt`). Holds the pure
/// `LiveTVGlassMultiviewState`, a tile record per id and one `IPTVMultiviewPanePlayer` per tile. Every open waits the
/// shared settle clock (`LiveTVGlassStreamSettle`), only the selected tile has sound, and every open, failure and stop
/// writes one Export Diagnostics line (no URL, no headers). 2.4 T4: each tile has its own live record (Android
/// `TileLive`): end policy, stall watch, open timeout and retry rounds (`LiveTVGlassMultiviewFailure.swift`).
@MainActor
final class LiveTVGlassMultiviewController: ObservableObject {
    /// What the screen draws on a tile.
    enum TileStatus: Equatable {
        case loading
        case playing
        case failed(TileFailure)
        /// `releaseForBackground` stopped it; `reconnectAllForBackground` reopens it.
        case released
        /// Android `MultiviewController.kt:1211` `multiviewTileReconnectFailed`: no URL on return.
        case unresolved
    }

    /// A tile's failure: the engine's `errorInfo` fields, or `loadThrew` when `load` itself threw.
    struct TileFailure: Equatable {
        let kind: String?
        let underlyingDomain: String?
        let underlyingCode: Int?
        let loadThrew: Bool

        /// 2.4 T64 (factored out of the tile's `onLoadError`, 2.4 T58): `load` threw; `info` is the engine's typed
        /// error at that moment, nil when it has none.
        static func ofLoadError(_ info: PlaybackErrorInfo?) -> TileFailure {
            TileFailure(
                kind: info?.kind.rawValue,
                underlyingDomain: info?.underlyingDomain,
                underlyingCode: info?.underlyingCode,
                loadThrew: true
            )
        }
    }

    /// One tile (Android `MultiviewController.kt:111-139` `Tile`, without the player).
    struct Tile: Identifiable, Equatable {
        let id: Int
        fileprivate(set) var channel: IPTVBaseChannel
        fileprivate(set) var backupIndex: Int
        fileprivate(set) var addonAttempt: Int
        /// nil once a return found no URL (`unresolved`).
        fileprivate(set) var url: URL?
        fileprivate(set) var headers: [String: String]
        fileprivate(set) var status: TileStatus
        /// A picture was drawn since this tile got this channel; kept across a background release.
        fileprivate(set) var drewPicture: Bool
        /// Android `Tile.liveStatus`: the tile's own reconnect, retry wait or end.
        fileprivate(set) var liveStatus: LiveTVGlassMultiviewTileLiveStatus = .normal
        /// Android `Tile.slowRetry`: the retry wait is the 5-minute one.
        fileprivate(set) var slowRetry = false
        /// Android `errorHttpStatusCode`: the HTTP answer of the shown failure (or a busy give-up).
        fileprivate(set) var httpStatus: Int? = nil
        /// Android `isMultiviewDecoderError(playbackErrorCode)`: the failure is "out of decoders".
        fileprivate(set) var decoderError = false
    }

    /// Android `MultiviewController.TileLive` (`:264-305`): one tile's own live reconnect state. A new record per
    /// add, replace, adopt and background return; a pending try checks the record's identity.
    @MainActor
    private final class TileLive {
        let rescue: LiveTVGlassMultiviewTileRescue
        let stallWatch = LiveTVGlassStallWatch()
        /// A tile has no backup and no Sources screen: the 4-closes bound is off (3 failed tries still give up).
        let policy = LiveTVGlassStreamEndPolicy(closeBoundEnabled: false)
        let frameCounter = LiveTVGlassFrameCounter()
        var playedSinceOpen = false
        var awaiting = false
        /// When the first ready after a reconnect try came (0 = none): the policy's "played well" reset.
        var firstFrameAtMs: Int64 = 0
        var gaveUp = false
        /// The end policy's last try number (0 = none since the last picture).
        var tryNumber = 0
        /// The pending reconnect try (Android `job`); nil when none is running.
        var job: Task<Void, Never>?
        var jobSerial = 0
        /// The last state callback saw `playbackPhase == .playing` (Android READY fires on the change only).
        var ready = false
        /// The open generation whose failure or end was handled (the pane reports `.failed` on every emission).
        var downGeneration: Int?

        init(nowMs: Int64) {
            rescue = LiveTVGlassMultiviewTileRescue(nowMs: nowMs)
        }
    }

    @Published private(set) var state = LiveTVGlassMultiviewState()
    @Published private(set) var tiles: [Int: Tile] = [:]

    /// The tiles in `state.tileIDs` order.
    var orderedTiles: [Tile] { state.tileIDs.compactMap { tiles[$0] } }

    private var panes: [Int: IPTVMultiviewPanePlayer] = [:]
    /// Tiles whose pane has a stream loaded or loading (a stop of one notes the settle clock).
    private var activePanes: Set<Int> = []
    /// 2.4 T29: each active pane's loaded stream, for the glass live trace's stop lines (`tiles[id].url` moves first).
    private var paneURLs: [Int: URL] = [:]
    private var openTasks: [Int: Task<Void, Never>] = [:]
    private var openGenerations: [Int: Int] = [:]
    /// 2.4 T29 (F4): per tile the refusal retry chain (`LiveTVGlassRefusalRetry`): the uptime of its first open with
    /// the glass stop seen then, and the tries so far; a non-retry open starts a new one, a first frame ends it.
    private var refusalChains: [Int: (openUptime: TimeInterval, lastStop: TimeInterval?)] = [:]
    private var refusalTries: [Int: Int] = [:]
    /// Android `MultiviewController.kt:638` `generation`: bumped by every tile-set change. 2.4 T14 (R1-5): a reconnect
    /// no longer stops on a change; it opens only the tiles still `released` (a new or replaced tile is not).
    private var generation = 0
    private var reconnectTask: Task<Void, Never>?
    /// 2.4 T14 (R1-5): the reconnect's identity; a finished reconnect clears `reconnectTask` only while it is the newest.
    private var reconnectSerial = 0
    private var nextTileID = 1
    /// 2.4 T4: per tile its live record (Android `tileLive`).
    private var tileLive: [Int: TileLive] = [:]
    /// Android `suspended || isAppInBackground()`: true from `releaseForBackground` / `releaseAll` /
    /// `endForFullScreen` until `reconnectAllForBackground` opens (and when a new session begins).
    private var away = false
    /// Tiles that had given up when `releaseForBackground` ran: their return open counts as a reconnect try.
    private var gaveUpAtRelease: Set<Int> = []
    /// Android `sampleTileStalls` every `TILE_STALL_POLL_MS` (1 s), only while tiles exist.
    private var pollTask: Task<Void, Never>?
    /// Android `TILE_STAGGER_MS`: tries of tiles that ended together open a few hundred ms apart.
    private static let tileStaggerMs: Int64 = 300
    private let lockCheck: (@MainActor (IPTVBaseChannel) -> Bool)?
    /// 2.4 T3: the guide's already-resolved first stream, taken once by `takeInitialStream(for:)`.
    private var initialStream: IPTVResolvedLiveStream?

    private static var stagedLockCheck: (@MainActor (IPTVBaseChannel) -> Bool)?
    private static var stagedInitialStream: IPTVResolvedLiveStream?

    /// 2.4 T3: the session's first channel (Android `MultiviewViewModel` origin, the folder rule of the picker);
    /// set when a tile joins an empty session, cleared by `releaseAll`.
    private(set) var sessionOrigin: IPTVBaseChannel?

    /// 2.4 T14 (R1-3): the profile active when the session began; its tiles open only while it stays active with
    /// its Live TV switch on (`ownerIsActive`).
    private(set) var ownerProfileID: String?

    /// The owning profile is still the active one and its switch is on (`LiveTVGlassSwitch.isOn(profileID:)`).
    var ownerIsActive: Bool {
        ProfileSettings.activeProfileID == ownerProfileID && LiveTVGlassSwitch.isOn(profileID: ownerProfileID)
    }

    /// 2.4 T3: the live session (T5's corner hook): set when a first tile is added or adopted, nil after `releaseAll`.
    static private(set) weak var current: LiveTVGlassMultiviewController?

    /// Android `MultiviewController.isReconnecting`: the Home-and-return reconnect is running.
    var isReconnecting: Bool { reconnectTask != nil }

    /// Stages the player's lock check (`LiveTVGlassPlayerSession.shared.channelLockCheck`) while it is still
    /// registered; the next controller takes it at init and uses it on return (Android `:549` `releaseLockedTiles`).
    static func stageLockCheck(_ check: (@MainActor (IPTVBaseChannel) -> Bool)?) {
        stagedLockCheck = check
    }

    /// 2.4 T3: stages an already-resolved first stream (the guide's add); the next controller takes it at init and the
    /// screen adds it instead of resolving the launch channel again.
    static func stageInitialStream(_ stream: IPTVResolvedLiveStream) {
        stagedInitialStream = stream
    }

    init() {
        lockCheck = Self.stagedLockCheck
        Self.stagedLockCheck = nil
        initialStream = Self.stagedInitialStream
        Self.stagedInitialStream = nil
    }

    /// The staged first stream when it is for `channel`; taken once either way.
    func takeInitialStream(for channel: IPTVBaseChannel) -> IPTVResolvedLiveStream? {
        let stream = initialStream
        initialStream = nil
        guard let stream, stream.channel.id == channel.id else { return nil }
        return stream
    }

    /// Android `multiviewTileIdForChannelIdentity`: the tile showing (sourceID, rawChannelID), else nil.
    func existingTileID(for channel: IPTVBaseChannel) -> Int? {
        state.tileIDs.first { id in
            guard let tile = tiles[id] else { return false }
            return tile.channel.sourceID == channel.sourceID && tile.channel.rawChannelID == channel.rawChannelID
        }
    }

    /// 2.6.1 T5: our tiles on provider `sourceID` for `LiveTVGlassFreeConnection`. `id`, the tile a Replace ends, gives a
    /// connection back only while it has one: not when it failed, was released or has not opened yet.
    func ownStreams(sourceID: UUID, replacing id: Int? = nil) -> LiveTVGlassFreeConnection.OwnStreams {
        var own = LiveTVGlassFreeConnection.OwnStreams()
        for tile in tiles.values where tile.channel.sourceID == sourceID {
            if tile.id != id {
                own.staying += 1
            } else if activePanes.contains(tile.id), tile.status == .playing || tile.status == .loading {
                own.ending += 1
            }
        }
        return own
    }

    /// The pane's own view, for the screen to host.
    func playerView(for id: Int) -> AetherPlayerView? {
        panes[id]?.playerView
    }

    /// Binds tile `id`'s engine to `surface`, fit inside the picture (Android RESIZE_FIT).
    func bind(tileID id: Int, surface: AetherPlayerView) {
        guard let pane = panes[id] else { return }
        pane.bind(surface: surface)
        pane.engine.videoGravity = .resizeAspect
    }

    func unbind(tileID id: Int, surface: AetherPlayerView) {
        panes[id]?.unbind(surface: surface)
    }

    // MARK: - Adding

    /// Tile 1 handed over by the player (tvOS `IPTVMultiviewModel.swift:597-627` `adoptSession`), added as Android
    /// `addChannel` (`:619-620`, takes the sound). A duplicate or a full session stops the handed engine instead.
    @discardableResult
    func adopt(_ session: IPTVMultiviewHandoffSession, promptForNextTile: Bool) -> Int? {
        let bridge = IPTVLivePlaybackBridge.shared
        if let existing = existingTileID(channel: session.channel, url: session.url) {
            discardHandedEngine(session)
            select(existing)
            return existing
        }
        let id = nextTileID
        let wasEmpty = state.isEmpty
        guard state.add(id: id, takeSound: true, promptForNextTile: promptForNextTile) else {
            discardHandedEngine(session)
            return nil
        }
        if wasEmpty { beginSession(origin: session.channel) }
        nextTileID += 1
        generation += 1
        let pane = IPTVMultiviewPanePlayer(adopting: session)
        panes[id] = pane
        activePanes.insert(id)
        paneURLs[id] = session.url // 2.4 T29
        bumpOpenGeneration(id)
        let drew = session.engine.hasFirstFrameReadyForDisplay
        tiles[id] = Tile(
            id: id,
            channel: session.channel,
            backupIndex: bridge.currentBackupIndex,
            addonAttempt: bridge.currentAddonAttempt,
            url: session.url,
            headers: session.headers,
            status: drew ? .playing : .loading,
            drewPicture: drew
        )
        startLive(id)
        bind(tileID: id, surface: pane.playerView)
        let openGeneration = openGenerations[id] ?? 0
        pane.attachStateObservers { [weak self] playback in
            self?.handle(playback, tileID: id, openGeneration: openGeneration)
        }
        log(id, "adopted")
        applyVolumes()
        return id
    }

    /// Android `MultiviewController.kt:619-667` `addChannel` / `addChannelKeepingSelection`: a channel that already has
    /// a tile is selected (when `takeSound`) and its id returned; nil at the cap.
    @discardableResult
    func add(_ stream: IPTVResolvedLiveStream, takeSound: Bool = true, promptForNextTile: Bool = false) -> Int? {
        if let existing = existingTileID(channel: stream.channel, url: stream.url) {
            if takeSound { select(existing) }
            return existing
        }
        let id = nextTileID
        let wasEmpty = state.isEmpty
        guard state.add(id: id, takeSound: takeSound, promptForNextTile: promptForNextTile) else { return nil }
        if wasEmpty { beginSession(origin: stream.channel) }
        nextTileID += 1
        generation += 1
        tiles[id] = Tile(
            id: id,
            channel: stream.channel,
            backupIndex: stream.backupIndex,
            addonAttempt: stream.addonAttempt,
            url: stream.url,
            headers: stream.headers,
            status: .loading,
            drewPicture: false
        )
        startLive(id)
        scheduleOpen(id)
        applyVolumes()
        return id
    }

    /// Android `MultiviewController.kt:680-699` `replaceChannel`: same position and role; a channel that already has
    /// a tile (this one included) is only selected.
    func replace(tileID id: Int, with stream: IPTVResolvedLiveStream) {
        guard tiles[id] != nil else { return }
        if let existing = existingTileID(channel: stream.channel, url: stream.url) {
            select(existing)
            return
        }
        generation += 1
        stopPane(id, reason: "replace")
        tiles[id] = Tile(
            id: id,
            channel: stream.channel,
            backupIndex: stream.backupIndex,
            addonAttempt: stream.addonAttempt,
            url: stream.url,
            headers: stream.headers,
            status: .loading,
            drewPicture: false
        )
        startLive(id)
        scheduleOpen(id)
        applyVolumes()
    }

    // MARK: - Tile operations

    /// Android `MultiviewController.kt:702-728` `removeTile`. Removing the last tile empties `state` (the screen exits).
    func remove(_ id: Int) {
        guard tiles[id] != nil else { return }
        generation += 1
        stopPane(id, reason: "remove")
        dropLive(id)
        panes[id] = nil
        tiles[id] = nil
        openGenerations[id] = nil
        refusalChains[id] = nil // 2.4 T29 (F4)
        refusalTries[id] = nil
        _ = state.remove(id: id)
        if state.isEmpty { stopPoll() }
        applyVolumes()
    }

    /// Android `MultiviewController.kt:731-735` `selectTile`: the selected tile alone has sound.
    func select(_ id: Int) {
        guard state.select(id: id) else { return }
        applyVolumes()
    }

    /// Android `MultiviewController.kt:744-757` `makeLarge`.
    func makeLarge(_ id: Int) {
        state.makeLarge(id: id)
    }

    /// Android `MultiviewController.kt:760-764` `consumePromptForNextTile`.
    func consumePromptForNextTile() {
        guard state.promptForNextTile else { return }
        state.consumePromptForNextTile()
    }

    /// Android `MultiviewController.kt:791` `cycleLayout`.
    func cycleLayout() {
        state.cycleLayout()
    }

    /// Android `MultiviewController.kt:797` `selectLayout`.
    func selectLayout(_ kind: LiveTVGlassMultiviewLayoutKind) {
        state.selectLayout(kind)
    }

    // MARK: - Lifecycle

    /// Android `MultiviewController.kt:804-817` `releaseAll`: cancels every pending open and the reconnect, stops
    /// every pane, empties the state.
    func releaseAll() {
        reconnectTask?.cancel()
        reconnectTask = nil
        generation += 1
        away = true
        cancelTileReconnects()
        gaveUpAtRelease = []
        stopPoll()
        for id in state.tileIDs {
            stopPane(id, reason: "releaseAll")
        }
        openTasks.values.forEach { $0.cancel() }
        openTasks = [:]
        panes = [:]
        tiles = [:]
        openGenerations = [:]
        refusalChains = [:] // 2.4 T29 (F4)
        refusalTries = [:]
        activePanes = []
        paneURLs = [:]
        state = LiveTVGlassMultiviewState()
        sessionOrigin = nil
        if Self.current === self { Self.current = nil }
    }

    /// How the full-screen player starts from a tile: the tile's own engine, or its stream opened again.
    enum FullScreenStart {
        case handOff(IPTVMultiviewHandoffSession)
        case reopen(channel: IPTVBaseChannel, url: URL, headers: [String: String])
    }

    /// Android `MultiviewScreen.kt:182-208` `goFullScreen` / `endForSingleChannel`: ends the session for tile `id`'s
    /// channel. A playing tile with a picture hands its engine over (the others are released); otherwise every tile is
    /// released and the stream is opened again. nil (nothing ended) when the tile is gone, has no URL, or the
    /// Home-and-return reconnect is running.
    func endForFullScreen(_ id: Int) -> FullScreenStart? {
        guard !isReconnecting, let tile = tiles[id], let url = tile.url else { return nil }
        if tile.status == .playing, let pane = panes[id], pane.engine.hasFirstFrameReadyForDisplay {
            let detached = pane.detachForFullscreenHandoff()
            panes[id] = nil
            activePanes.remove(id)
            paneURLs[id] = nil
            log(id, "full screen handoff")
            releaseAll()
            return .handOff(IPTVMultiviewHandoffSession(
                channel: tile.channel,
                engine: detached.engine,
                url: url,
                headers: tile.headers,
                probe: detached.probe,
                startedAt: Date()
            ))
        }
        log(id, "full screen reopen")
        releaseAll()
        return .reopen(channel: tile.channel, url: url, headers: tile.headers)
    }

    /// Android `MultiviewController.kt:841-860` `releaseForBackground`: stops every pane but keeps each tile's
    /// channel, layout and selection (and `drewPicture`) for `reconnectAllForBackground`.
    func releaseForBackground() {
        LiveTVGlassLiveTrace.log("release background site=multiview") // 2.4 T29
        reconnectTask?.cancel()
        reconnectTask = nil
        generation += 1
        away = true
        // A second release before the reconnect keeps the earlier given-up ids.
        for (id, live) in tileLive where live.gaveUp { gaveUpAtRelease.insert(id) }
        cancelTileReconnects()
        for id in state.tileIDs {
            stopPane(id, reason: "background")
            tiles[id]?.status = .released
            tiles[id]?.httpStatus = nil
            tiles[id]?.decoderError = false
            tiles[id]?.liveStatus = .normal
        }
    }

    /// Android `MultiviewController.kt:889-933` `reconnectAllForBackground`: drops locked tiles, re-resolves every
    /// tile, and opens them only when no tile-set change happened meanwhile. A tile with no URL becomes `unresolved`.
    func reconnectAllForBackground() {
        reconnectTask?.cancel()
        reconnectTask = nil
        // 2.4 T14 (R1-3): another profile, or this one's switch off: nothing reconnects (the corner ends the session).
        guard ownerIsActive else { return }
        reconnectSerial += 1
        let serial = reconnectSerial
        reconnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // 2.4 T14 (R1-5): every exit clears this reconnect's task, never a newer one.
            defer { if self.reconnectSerial == serial { self.reconnectTask = nil } }
            self.releaseLockedTiles()
            let retained = self.state.tileIDs
            var resolved: [Int: IPTVResolvedLiveStream] = [:]
            for id in retained {
                guard let tile = self.tiles[id] else { continue }
                resolved[id] = await IPTVLivePlaybackBridge.shared.resolve(
                    channel: tile.channel,
                    backupIndex: tile.backupIndex,
                    addonAttempt: tile.addonAttempt
                )
                if Task.isCancelled { return }
            }
            guard !Task.isCancelled else { return }
            self.away = false
            // 2.4 T14 (R1-5): after an Add, Replace or Remove meanwhile, the retained tiles still `released` open all
            // the same (a removed tile is gone, a replaced or new one is already loading), so none stays stranded.
            for id in retained {
                guard var tile = self.tiles[id], tile.status == .released else { continue }
                if let stream = resolved[id] {
                    tile.url = stream.url
                    tile.headers = stream.headers
                    tile.status = .loading
                    self.tiles[id] = tile
                    // Android builds a new player: a fresh live record. A tile that had given up gets a fresh try
                    // cycle: this open counts as a reconnect try.
                    self.startLive(id)
                    if self.gaveUpAtRelease.contains(id), let live = self.tileLive[id] {
                        live.awaiting = true
                        live.playedSinceOpen = false
                    }
                    self.scheduleOpen(id)
                } else {
                    tile.url = nil
                    tile.status = .unresolved
                    self.tiles[id] = tile
                    self.log(id, "unresolved")
                }
            }
            self.gaveUpAtRelease = []
            self.applyVolumes()
        }
    }

    // MARK: - Private

    /// Android `MultiviewController.kt:549` `releaseLockedTiles`, with the staged glass lock check.
    private func releaseLockedTiles() {
        guard let lockCheck else { return }
        for id in state.tileIDs {
            guard let tile = tiles[id], lockCheck(tile.channel) else { continue }
            log(id, "removed locked")
            remove(id)
        }
    }

    /// Android `MultiviewController.kt:1384` `multiviewExistingTileId`: same (sourceID, rawChannelID), else the same
    /// resolved URL.
    private func existingTileID(channel: IPTVBaseChannel, url: URL) -> Int? {
        for id in state.tileIDs {
            guard let tile = tiles[id] else { continue }
            if tile.channel.sourceID == channel.sourceID && tile.channel.rawChannelID == channel.rawChannelID {
                return id
            }
        }
        guard !url.absoluteString.isEmpty else { return nil }
        return state.tileIDs.first { tiles[$0]?.url == url }
    }

    /// A first tile joined: the session's origin and the live controller.
    private func beginSession(origin: IPTVBaseChannel) {
        sessionOrigin = origin
        ownerProfileID = ProfileSettings.activeProfileID
        Self.current = self
        away = false
    }

    private func discardHandedEngine(_ session: IPTVMultiviewHandoffSession) {
        // 2.4 T35 (R7-1): note before the engine stop, so the cancel's completion cannot clear the marks first.
        LiveTVGlassStreamSettle.noteStop(reason: "multiview-discard", url: session.url)
        session.engine.stop(resetDisplayCriteria: false)
    }

    @discardableResult
    private func bumpOpenGeneration(_ id: Int) -> Int {
        let next = (openGenerations[id] ?? 0) + 1
        openGenerations[id] = next
        return next
    }

    /// Opens tile `id`'s stream after the settle clock; a cancelled or superseded open does nothing. 2.4 T29 (F4): a
    /// refusal retry keeps its chain; any other open starts a new one.
    private func scheduleOpen(_ id: Int, refusalRetry: Bool = false) {
        openTasks[id]?.cancel()
        let openGeneration = bumpOpenGeneration(id)
        openTasks[id] = Task { @MainActor [weak self] in
            // 2.4 T74: also `serverCloseSeconds` from the stop, so Replace's old client is gone at the server too.
            await LiveTVGlassStreamSettle.waitRemainder(
                since: LiveTVGlassStreamSettle.lastStopUptime,
                minimumSeconds: LiveTVGlassStreamSettle.serverCloseSeconds
            )
            guard let self, !Task.isCancelled, self.openGenerations[id] == openGeneration else { return }
            self.openTasks[id] = nil
            guard let tile = self.tiles[id], let url = tile.url else { return }
            // 2.4 T14 (R1-3): no load for another profile or with the owner's switch off.
            guard self.ownerIsActive else { return }
            // 2.4 T14 (R1-4): the app went away meanwhile: the tile waits released for the return's reconnect.
            guard UIApplication.shared.applicationState != .background else {
                self.tiles[id]?.status = .released
                return
            }
            guard let pane = self.panes[id] ?? IPTVMultiviewPanePlayer() else {
                self.fail(
                    id,
                    TileFailure(kind: nil, underlyingDomain: nil, underlyingCode: nil, loadThrew: true),
                    openGeneration: openGeneration
                )
                return
            }
            self.panes[id] = pane
            self.activePanes.insert(id)
            self.paneURLs[id] = url // 2.4 T29
            // Android `onOpened` after every `prepare()`: this open has 20 s to draw a new picture.
            if let live = self.tileLive[id] {
                live.ready = false
                live.rescue.onOpened(nowMs: Self.nowMs)
            }
            self.log(id, "open")
            LiveTVGlassLiveTrace.noteOpen(
                url: url,
                site: refusalRetry ? "tile-refusal-retry" : "tile",
                channel: tile.channel.name
            ) // 2.4 T29
            if !refusalRetry { // 2.4 T29 (F4)
                self.refusalChains[id] = (
                    openUptime: LiveTVGlassStreamSettle.nowUptime,
                    lastStop: LiveTVGlassStreamSettle.lastOwnStopUptime // 2.4 T32 (R6-4): was lastStopUptime
                )
                self.refusalTries[id] = 0
            }
            pane.load(
                url: url,
                headers: tile.headers,
                muted: id != self.state.selectedTileID,
                reportsDecoderUnavailable: true, // 2.4 T30 (F6)
                // 2.4 T58 (device check 4 fault 5): never wait for an origin slot. The other tiles'
                // pumps hold the host's one slot for their whole session, so a wait only delays this
                // open 10 s and then proceeds anyway; the waits that matter are the app's settle
                // clock, the refusal retry and the retry rounds.
                pumpSlotWaitSeconds: 0,
                onStateChange: { [weak self] playback in
                    self?.handle(playback, tileID: id, openGeneration: openGeneration)
                },
                onLoadError: { [weak self] in
                    guard let self, self.openGenerations[id] == openGeneration else { return }
                    // 2.4 T58: the engine types the failure (503 -> sourceRateLimited/503) before it
                    // throws; read it here, since fail()'s once-per-open guard drops the later sink
                    // event. Looked up by id, not the captured pane (no strong capture).
                    let info = self.panes[id]?.engine.errorInfo
                    self.fail(id, .ofLoadError(info), openGeneration: openGeneration)
                }
            )
            // The pane's `load` binds with aspect-fill; the tile fits the picture instead.
            pane.engine.videoGravity = .resizeAspect
            LiveTVGlassEdgeTrace.shared.follow(pane.engine) // 2.4 T109: trace only
        }
    }

    private func handle(_ playback: IPTVMultiviewPlaybackState, tileID id: Int, openGeneration: Int) {
        guard openGenerations[id] == openGeneration, let pane = panes[id], var tile = tiles[id] else { return }
        // `load` re-applies the mute it was opened with; the selection may have moved since.
        pane.setMuted(id != state.selectedTileID)
        switch playback {
        case .failed:
            let info = pane.engine.errorInfo
            // The pane maps a live end to `.failed` too: Android STATE_ENDED is the provider closing the stream.
            if info == nil && pane.engine.playbackPhase == .ended {
                ended(id, openGeneration: openGeneration)
                return
            }
            fail(id, TileFailure(
                kind: info?.kind.rawValue,
                underlyingDomain: info?.underlyingDomain,
                underlyingCode: info?.underlyingCode,
                loadThrew: false
            ), openGeneration: openGeneration)
            return
        case .playing, .paused:
            tile.status = .playing
            if pane.engine.hasFirstFrameReadyForDisplay { tile.drewPicture = true }
        case .loading, .buffering:
            tile.status = .loading
        }
        if tiles[id] != tile { tiles[id] = tile }
        // Android `onPlaybackStateChanged(STATE_READY)`: on the change to ready only.
        guard let live = tileLive[id] else { return }
        let ready = pane.engine.playbackPhase == .playing
        let becameReady = ready && !live.ready
        live.ready = ready
        if becameReady { onTilePlaying(id, live) }
    }

    /// Android `STATE_ENDED -> onTileDown(tileId, live, "ended")`, once per open.
    private func ended(_ id: Int, openGeneration: Int) {
        guard tiles[id] != nil, let live = tileLive[id], live.downGeneration != openGeneration else { return }
        live.downGeneration = openGeneration
        onTileDown(id, live, reason: "ended")
    }

    /// Android `onPlayerError` (`MultiviewController.kt:963-1001`), once per open.
    private func fail(_ id: Int, _ failure: TileFailure, openGeneration: Int) {
        guard let tile = tiles[id] else { return }
        let live = tileLive[id]
        if let live {
            guard live.downGeneration != openGeneration else { return }
            live.downGeneration = openGeneration
        } else if case .failed = tile.status {
            return
        }
        let status = failure.kind.flatMap {
            LiveTVGlassOpenFailureKind.httpStatus(kind: PlaybackErrorKind(rawValue: $0), underlyingCode: failure.underlyingCode)
        }
        let decoderError = status == nil
            && LiveTVGlassMultiviewFailureRules.isDecoderError(domain: failure.underlyingDomain, code: failure.underlyingCode)
        // The response body is never available here: a 503 reads as connections in use (as the glass player).
        let busy = LiveTVGlassMultiviewFailureRules.isConnectionsBusyResponse(httpStatus: status, responseBody: nil)
        let noRetry = LiveTVGlassMultiviewFailureRules.isNoRetryResponse(httpStatus: status, responseBody: nil)
        let action: LiveTVGlassMultiviewFailureAction
        if let live {
            action = LiveTVGlassMultiviewFailureRules.action(
                playedSinceOpen: live.playedSinceOpen,
                awaitingReconnect: live.awaiting,
                finalResponse: noRetry && !busy,
                connectionsBusy: busy,
                decoderError: decoderError
            )
        } else {
            action = .showError
        }
        log(id, "failed kind=\(failure.kind ?? "-") domain=\(failure.underlyingDomain ?? "-") "
            + "code=\(failure.underlyingCode.map { String($0) } ?? "-") http=\(status.map { String($0) } ?? "-") "
            + "class=\(LiveTVGlassMultiviewFailureRules.failureClass(httpStatus: status, decoderError: decoderError)) "
            + "action=\(action == .reconnect ? "reconnect" : "showError") loadThrew=\(failure.loadThrew)")
        // 2.4 T29 (F4): connections busy right after our own glass stop is likely our old client still held: the
        // same stream again after Retry-After, before the failure action.
        if busy {
            let tries = refusalTries[id] ?? 0
            if let delay = LiveTVGlassRefusalRetry.decide(
                status: status,
                triesSoFar: tries,
                chainOpenUptime: refusalChains[id]?.openUptime,
                lastStopUptime: refusalChains[id]?.lastStop,
                url: tile.url,
                site: "tile"
            ) {
                refusalTries[id] = tries + 1
                log(id, "refused \(status.map { String($0) } ?? "-") retry \(tries + 1)/\(LiveTVGlassRefusalRetry.maxTries) "
                    + "after \(Int(delay * 1_000))ms")
                openTasks[id]?.cancel()
                openTasks[id] = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard let self, !Task.isCancelled, self.openGenerations[id] == openGeneration else { return }
                    self.openTasks[id] = nil
                    // As the open's guards: gone, another profile, away or background, or locked meanwhile.
                    guard let tile = self.tiles[id], self.ownerIsActive, !self.away,
                          UIApplication.shared.applicationState != .background else { return }
                    if let lockCheck = self.lockCheck, lockCheck(tile.channel) {
                        self.log(id, "refusal retry dropped (locked)")
                        return
                    }
                    self.scheduleOpen(id, refusalRetry: true)
                }
                return
            }
        }
        if let live, action == .reconnect {
            onTileDown(id, live, reason: "error=\(failure.kind ?? "-")\(status.map { " http=\($0)" } ?? "")", httpStatus: status)
            return
        }
        // A final answer ends this tile's cycle; a first-open error that is neither out of decoders nor a final
        // answer tries again in a minute (R3).
        let giveUpFinal = decoderError || noRetry
        if let live {
            live.awaiting = false
            live.gaveUp = true
        }
        guard var updated = tiles[id] else { return }
        updated.status = .failed(failure)
        updated.httpStatus = status
        updated.decoderError = decoderError
        // The final answer replaces a "Reconnecting…" line (the error message shows instead).
        if updated.liveStatus == .reconnecting { updated.liveStatus = .ended }
        tiles[id] = updated
        if let live { markGaveUp(id, live, finalAnswer: giveUpFinal) }
        // 2.4 T32 (R6-5): a decoder give-up leaves the engine loaded (VT session, read window, source reader): stop
        // the pane. `stopPane` leaves `tiles[id]` (the decoder words) as set above; its generation bump and the
        // pane's dropped state subscriptions keep later engine states from changing them.
        if decoderError { stopPane(id, reason: "decoder") }
    }

    // MARK: - Tile rescue (Android `MultiviewController.kt:353-498`, `:1039-1184`)

    private static var nowMs: Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1_000) }

    /// A new live record for tile `id` (a replaced tile's pending try is dropped); the poll runs while tiles exist.
    private func startLive(_ id: Int) {
        dropLive(id)
        tileLive[id] = TileLive(nowMs: Self.nowMs)
        ensurePoll()
    }

    private func dropLive(_ id: Int) {
        tileLive[id]?.job?.cancel()
        tileLive[id] = nil
    }

    /// Android `cancelTileReconnects`.
    private func cancelTileReconnects() {
        tileLive.values.forEach { $0.job?.cancel() }
        tileLive = [:]
    }

    private func ensurePoll() {
        guard pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.state.isEmpty {
                    self.stopPoll()
                    return
                }
                self.sampleTileStalls()
            }
        }
    }

    private func stopPoll() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func cancelJob(_ live: TileLive) {
        live.job?.cancel()
        live.job = nil
    }

    /// Starts tile `id`'s reconnect try as the record's job (Android `live.job = scope.launch { reconnectTile(...) }`).
    private func startReconnect(_ id: Int, _ live: TileLive, tryNumber: Int, delayMs: Int64) {
        cancelJob(live)
        live.jobSerial += 1
        let serial = live.jobSerial
        live.job = Task { @MainActor [weak self] in
            await self?.reconnectTile(id, live, tryNumber: tryNumber, delayMs: delayMs)
            if live.jobSerial == serial { live.job = nil }
        }
    }

    /// Android `sampleTileStalls` (`:353-461`) without the VPN gate: R2 open timeout, R3 retry rounds, and the stall
    /// watch's 3 s / 15 s reopen (3 in 2 minutes per tile, then a give-up that retries in a minute).
    private func sampleTileStalls() {
        let ids = state.tileIDs
        guard !ids.isEmpty else { return }
        let nowMs = Self.nowMs
        for (index, id) in ids.enumerated() {
            guard let live = tileLive[id], let tile = tiles[id] else { continue }
            if away {
                // Time away counts toward neither the 20 s open timeout nor a frozen picture.
                live.stallWatch.reset()
                live.rescue.onAway(nowMs: nowMs)
                continue
            }
            // C0025 signals; no pane yet (the settle wait) reads as nothing drawn, not ready.
            let engine = panes[id]?.engine
            var frames: Int64 = 0
            var positionMs: Int64 = 0
            var ready = false
            var hasVideo = false
            if let engine {
                frames = live.frameCounter.sample(
                    engine: engine, loadGeneration: UInt64(openGenerations[id] ?? 0), nowMs: nowMs
                )
                let seconds = engine.currentTime
                positionMs = seconds.isFinite ? Int64(seconds * 1_000) : 0
                ready = engine.playbackPhase == .playing
                hasVideo = engine.videoRoute != .audio && engine.videoRoute != .none
            }
            live.rescue.sample(nowMs: nowMs, frames: frames, positionMs: positionMs, ready: ready, hasVideo: hasVideo)
            // The first drawn picture is copied to the Tile once (never back to false).
            if live.rescue.drewPicture && !tile.drewPicture { tiles[id]?.drewPicture = true }
            var showsError = tile.httpStatus != nil
            if case .failed = tile.status { showsError = true }
            let position = "pos=\(index + 1)"
            // R2: no playing picture 20 s after an open or a reconnect try: a failed try.
            if live.rescue.openTimedOut(nowMs: nowMs) && live.job == nil && !live.gaveUp && !showsError {
                // 2.4 T41 (G5): another tile draws meanwhile: the decoder class is inferred (a final answer, no
                // retry). When `fail` would return silently (this generation already handled), today's path stays.
                // 2.4 T46 (C10-1): only a first open of a channel this tile never drew, with a URL and no reconnect
                // awaited; a reconnect try or a tile that drew before keeps the counted failed try below.
                // 2.4 T77 (device check 5 new fault 4): and only when the engine read a video track from this stream
                // (its probe sets the codec name, every load and stop clears it); a channel that sends nothing keeps
                // the counted failed try and its own words.
                let generation = openGenerations[id] ?? 0
                let videoCodec = engine?.sourceVideoCodecName
                let other = ids.first { o in
                    o != id && tiles[o]?.drewPicture == true && tiles[o]?.status == .playing && tileLive[o]?.ready == true
                }
                if tile.url != nil, live.downGeneration != generation,
                   LiveTVGlassMultiviewFailureRules.infersDecoderLimit(
                       reconnectAwaited: live.awaiting,
                       drewBefore: tiles[id]?.drewPicture == true,
                       sourceHasVideo: videoCodec != nil,
                       otherTileDraws: other != nil
                   ) {
                    log(id, "no picture 20 s while tile=\(other.map { String($0) } ?? "-") draws: decoder class inferred, no retry "
                        + "video=\(videoCodec ?? "none") \(position)")
                    live.rescue.clearOpen()
                    fail(id, TileFailure(
                        kind: nil,
                        underlyingDomain: "NSOSStatusErrorDomain",
                        underlyingCode: -12913,
                        loadThrew: false
                    ), openGeneration: generation)
                    continue
                }
                log(id, "no picture 20 s after the open, counted as a failed try "
                    + "video=\(videoCodec ?? "none") \(position)")
                live.rescue.clearOpen()
                onTileDown(id, live, reason: "no-picture 20s")
                continue
            }
            // R3: the wait after a give-up is over: try again (one round = the end policy's tries).
            if live.rescue.retryDue(nowMs: nowMs) {
                let round = live.rescue.startRetryRound()
                let label = LiveTVGlassMultiviewRescueRules.retryRoundLabel(round)
                live.gaveUp = false
                live.stallWatch.reset()
                log(id, "retry \(label) \(position)")
                onTileDown(id, live, reason: "retry \(label)")
                continue
            }
            let eligible = live.job == nil && !live.awaiting && !live.gaveUp && !showsError && engine != nil
            let playing = eligible && ready && hasVideo
            let action = live.stallWatch.sample(
                nowMs: nowMs,
                renderedFrames: frames,
                positionMs: positionMs,
                eligible: eligible,
                playing: playing,
                armAtOpen: false,
                noBytesMs: nil
            )
            let maxTries = LiveTVGlassStallPolicy.MAX_TRIES
            func stalledSeconds(_ stalledMs: Int64?) -> Int64 { (stalledMs ?? LiveTVGlassStallPolicy.STALL_MS) / 1_000 }
            func kind(_ stalledMs: Int64?) -> String { stalledMs != nil ? "frozen-sound" : "no-frames" }
            switch action {
            case .none:
                break
            case .reopen(let stalledMs, let tryNumber, _, _):
                guard tileLive[id] === live, !away, !live.awaiting, live.job == nil else { continue }
                log(id, "video stall reopen stalled=\(stalledSeconds(stalledMs))s kind=\(kind(stalledMs)) "
                    + "count=\(tryNumber)/\(maxTries) \(position)")
                live.awaiting = true
                live.playedSinceOpen = false
                tiles[id]?.liveStatus = .reconnecting
                startReconnect(id, live, tryNumber: tryNumber, delayMs: 0)
            case .giveUp(let stalledMs, _, _):
                log(id, "video stall reopen limit stalled=\(stalledSeconds(stalledMs))s kind=\(kind(stalledMs)) "
                    + "count=\(maxTries)/\(maxTries) in \(LiveTVGlassStallPolicy.WINDOW_MS / 1_000)s, "
                    + "no more reopens for this tile \(position)")
                // R3: the stall limit is not a final answer: the tile tries again in a minute.
                markGaveUp(id, live, finalAnswer: false)
            }
        }
    }

    /// Android `markGaveUp` (`:479-498`): every place a tile gives up. A final answer waits for the viewer (ENDED);
    /// otherwise RETRY_WAIT and the poll tries again after `retryWaitMs`. A pending try is cancelled.
    private func markGaveUp(_ id: Int, _ live: TileLive, finalAnswer: Bool) {
        cancelJob(live)
        live.awaiting = false
        live.gaveUp = true
        let retryScheduled = live.rescue.onGaveUp(nowMs: Self.nowMs, finalAnswer: finalAnswer)
        let wait = LiveTVGlassMultiviewRescueRules.retryWaitMs(retryRound: live.rescue.retryRound)
        let slowRetry = retryScheduled && wait == LiveTVGlassMultiviewRescueRules.slowRetryWaitMs
        tiles[id]?.liveStatus = LiveTVGlassMultiviewRescueRules.giveUpStatus(retryScheduled: retryScheduled)
        tiles[id]?.slowRetry = slowRetry
        if retryScheduled {
            let next = LiveTVGlassMultiviewRescueRules.retryRoundLabel(live.rescue.retryRound + 1)
            log(id, "gave up, retry \(next) in \(wait / 1_000)s")
        } else {
            log(id, "gave up on a final answer, waits for the viewer")
        }
    }

    /// Android `onTilePlaying` (`:1039-1060`): the tile reached ready; a try waiting for its outcome worked.
    private func onTilePlaying(_ id: Int, _ live: TileLive) {
        live.playedSinceOpen = true
        refusalChains[id] = nil // 2.4 T29 (F4): playing ends the refusal chain
        refusalTries[id] = 0
        // Playing again ends a retry wait and the try count.
        live.rescue.onPlaying()
        live.tryNumber = 0
        guard let tile = tiles[id] else { return }
        live.gaveUp = false
        if live.awaiting {
            live.awaiting = false
            // The first ready after a reconnect: the policy's "played well" reset runs from here.
            live.firstFrameAtMs = Self.nowMs
            log(id, "reconnect outcome=playing")
        }
        if tile.liveStatus != .normal || tile.slowRetry {
            tiles[id]?.liveStatus = .normal
            tiles[id]?.slowRetry = false
        }
    }

    /// Android `onTileDown` (`:1069-1125`): every failure of the tile, a failed try included (`awaiting`: it uses a
    /// try but is not a new close). Up to 3 tries at 2 / 5 / 10 s; the third failed try gives up (RETRY_WAIT, or
    /// ENDED with the busy words when the last answer was connections in use). No channel-status record on tvOS.
    private func onTileDown(_ id: Int, _ live: TileLive, reason: String, httpStatus: Int? = nil) {
        guard tiles[id] != nil else { return }
        let decision = live.policy.onEnded(
            nowMs: Self.nowMs,
            isLive: true,
            inBackground: away,
            viewerLeft: false,
            firstFrameAtMs: live.firstFrameAtMs,
            countsAsClose: !live.awaiting
        )
        switch decision {
        case .natural:
            break
        case .ignore:
            live.awaiting = false
            log(id, "\(reason) ignored (background or full screen)")
            live.gaveUp = true
            tiles[id]?.liveStatus = .ended
            markGaveUp(id, live, finalAnswer: true)
        case .reconnect(let tryNumber, let delayMs):
            log(id, "provider close (\(reason)), reconnect try=\(tryNumber) in \(delayMs) ms")
            live.tryNumber = tryNumber
            live.awaiting = true
            live.playedSinceOpen = false
            if var tile = tiles[id] {
                tile.httpStatus = nil
                tile.decoderError = false
                if case .failed = tile.status { tile.status = .loading }
                tile.liveStatus = .reconnecting
                tiles[id] = tile
            }
            startReconnect(id, live, tryNumber: tryNumber, delayMs: delayMs)
        case .giveUp:
            let busy = LiveTVGlassMultiviewFailureRules.isConnectionsBusyResponse(httpStatus: httpStatus, responseBody: nil)
            let tries = LiveTVGlassStreamEndPolicy.BACKOFF_MS.count
            log(id, busy
                ? "\(reason), gave up after \(tries) failed tries, last answer http=\(httpStatus.map { String($0) } ?? "-") connections in use"
                : "\(reason), gave up after \(tries) failed tries")
            live.awaiting = false
            live.gaveUp = true
            if var tile = tiles[id] {
                // Keep the HTTP answer so the tile shows the connections-in-use words instead of "stopped streaming".
                if busy {
                    tile.httpStatus = httpStatus
                    tile.decoderError = false
                }
                tile.liveStatus = .ended
                tiles[id] = tile
            }
            // Connections in use waits for the viewer; the third failed try otherwise tries again in a minute.
            markGaveUp(id, live, finalAnswer: busy)
        }
    }

    /// Android `reconnectTile` (`:1127-1184`): after the try's wait plus 300 ms per tile position, re-resolves the
    /// channel and reopens the same pane (stop, settle, load). A try that finds the tile gone, replaced or away ends.
    private func reconnectTile(_ id: Int, _ live: TileLive, tryNumber: Int, delayMs: Int64) async {
        let position = Int64(max(0, state.tileIDs.firstIndex(of: id) ?? 0))
        let waitMs = max(0, delayMs + position * Self.tileStaggerMs)
        try? await Task.sleep(nanoseconds: UInt64(waitMs) * 1_000_000)
        if Task.isCancelled { return }
        func mayOpen() -> Tile? {
            let tile = tiles[id]
            let ok = LiveTVGlassMultiviewFailureRules.pendingTryMayOpen(
                tileStillThere: tile != nil, samePlayer: tileLive[id] === live, suspended: false, inBackground: away
            )
            return ok ? tile : nil
        }
        // A try skipped while away must not leave "Reconnecting…" on the tile.
        func skipped(_ stage: String) {
            log(id, "reconnect try=\(tryNumber) cancelled \(stage) (tile gone, full screen or background)")
            guard tileLive[id] === live else { return }
            live.awaiting = false
            live.gaveUp = true
            tiles[id]?.liveStatus = .ended
            markGaveUp(id, live, finalAnswer: true)
        }
        guard let before = mayOpen() else {
            skipped("before resolve")
            return
        }
        let resolved = await IPTVLivePlaybackBridge.shared.resolve(
            channel: before.channel,
            backupIndex: before.backupIndex,
            addonAttempt: before.addonAttempt
        )
        if Task.isCancelled { return }
        guard let tile = mayOpen() else {
            skipped("after resolve")
            return
        }
        guard let url = resolved?.url ?? tile.url else {
            log(id, "reconnect try=\(tryNumber) outcome=no url, gave up")
            live.awaiting = false
            live.gaveUp = true
            tiles[id]?.liveStatus = .ended
            // No stream address now is not a final answer: the tile tries again in a minute.
            markGaveUp(id, live, finalAnswer: false)
            return
        }
        // A final answer, a give-up or a newer record since this try was queued: it does not open the channel.
        if Task.isCancelled { return }
        if live.gaveUp || tileLive[id] !== live {
            log(id, "reconnect try=\(tryNumber) dropped before the open (gave up or replaced)")
            return
        }
        tiles[id]?.url = url
        tiles[id]?.headers = resolved?.headers ?? tile.headers
        // Keep the settle clock: the old stream stops (noteStop) and the open waits `LiveTVGlassStreamSettle` (C0031).
        stopPane(id, reason: "reconnect")
        scheduleOpen(id)
        log(id, "reconnect try=\(tryNumber) opened")
    }

    /// Cancels tile `id`'s pending open and stops its pane; a stop of a loaded pane notes the settle clock.
    private func stopPane(_ id: Int, reason: String) {
        openTasks[id]?.cancel()
        openTasks[id] = nil
        bumpOpenGeneration(id)
        guard activePanes.remove(id) != nil, let pane = panes[id] else { return }
        // 2.4 T35 (R7-1): note before the engine stop, so the cancel's completion cannot clear the marks first.
        LiveTVGlassStreamSettle.noteStop(reason: "tile-\(reason)", url: paneURLs.removeValue(forKey: id))
        pane.stop()
        log(id, "stop reason=\(reason)")
    }

    /// Android `MultiviewController.kt:1191` `applyVolumes`: only the selected tile has sound.
    private func applyVolumes() {
        for (id, pane) in panes {
            pane.setMuted(id != state.selectedTileID)
        }
    }

    /// One Export Diagnostics line: tile id, channel name, backup index; never a URL or headers.
    private func log(_ id: Int, _ event: String) {
        let channel = tiles[id]?.channel.name ?? "-"
        let backup = tiles[id].map { String($0.backupIndex) } ?? "-"
        let message = "tile=\(id) \(event) channel=\(channel) backup=\(backup)"
        PlaybackDiagnosticLogStore.shared.append(
            source: "LiveTVMultiview",
            message: message
        )
        // 2.4 T41 (G5): the same line in the glass live trace (silent with the switch off).
        LiveTVGlassLiveTrace.log("mv " + message)
    }
}
