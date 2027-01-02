import SwiftUI
import Combine
import AetherEngine

/// Android GuidePreviewNoPictureWatch (LiveTvPreviewNoPicture.kt): fires once after `limitMs` of
/// continuous waiting; a sample that is not waiting re-arms it.
struct LiveTVGlassNoPictureWatch {
    let limitMs: Int64
    private var since: Int64?
    private var fired = false

    init(limitMs: Int64) {
        self.limitMs = limitMs
    }

    /// The time waited when the watch fires, else nil.
    mutating func sample(nowMs: Int64, waiting: Bool) -> Int64? {
        guard waiting else {
            since = nil
            fired = false
            return nil
        }
        let start = since ?? nowMs
        since = start
        let waited = nowMs - start
        if fired || waited < limitMs { return nil }
        fired = true
        return waited
    }
}

/// 2.3 T20: the idle gap between stopping one live stream and opening the next, so the provider has closed the old
/// client before the new one connects (root's build 100: old and new client overlapped at most 0.88 s).
/// 2.4 T29 (F3): the gap is no longer fixed: an open waits until the stopped glass URL's in-flight source requests
/// report `.completed`/`.abandoned` (`LiveTVGlassLiveTrace`), capped at `capSeconds` from the stop.
/// 2.4 T74: a Multiview tile's open also waits `serverCloseSeconds` from the stop.
enum LiveTVGlassStreamSettle {
    static let capSeconds = 2.0 // was seconds = 1.0 (fixed wait)
    /// The poll step while requests are pending.
    static let pollSeconds = 0.05
    /// 2.4 T74 (device check 5 new fault 5): the least time from the stop to a Multiview tile's open. The app's own
    /// close report comes a few ms after the stop, but the server sees that close later (0.1-0.9 s on a playing channel).
    static let serverCloseSeconds = 1.0

    /// What a wait does next, `elapsed` seconds after the stop.
    enum Step: Equatable {
        /// Nothing is pending and the minimum passed: open.
        case closed
        /// The cap passed: open, `pending` requests or not.
        case capped
        /// Sleep this long, then look again.
        case wait(TimeInterval)
    }

    /// The one rule every glass open waits by. `minimumSeconds` is 0 for an open that needs only the app's own close.
    static func step(elapsed: TimeInterval, pending: Int, minimumSeconds: TimeInterval) -> Step {
        if elapsed >= capSeconds { return .capped }
        if pending > 0 { return .wait(min(pollSeconds, capSeconds - elapsed)) }
        if elapsed >= minimumSeconds { return .closed }
        return .wait(min(pollSeconds, minimumSeconds - elapsed))
    }

    static var nowUptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// 2.3 T24 (R4-3): the last glass live stop, shared by the preview and the glass player (`systemUptime`).
    @MainActor static var lastStopUptime: TimeInterval?

    /// 2.4 T32 (R6-4): the last glass stop that closed something (it marked a pending close: a request started and
    /// not ended, 2.4 T35 (R7-3): was also an opened URL with no terminal event); F4's "own stop" anchor (`LiveTVGlassRefusalRetry`). `lastStopUptime` keeps
    /// the settle role.
    @MainActor static var lastOwnStopUptime: TimeInterval?

    /// 2.5 T4 (D191): the last glass stop of a stream that held a connection of the provider: an own stop whose URL was
    /// not itself refused (Android `guidePreviewHoldsConnection`); `LiveTVGlassRefusalRetry.lateDelay`'s anchor.
    @MainActor static var lastHeldStopUptime: TimeInterval?

    /// 2.3 T24 (R4-2, R4-3): records a stop that ended (or abandoned) a glass live stream. 2.4 T29: `url`'s in-flight
    /// source requests join the pending-close set (nil: every registered one); `reason` is the trace's.
    @MainActor static func noteStop(reason: String, url: URL?) {
        let now = nowUptime
        lastStopUptime = now
        let pending = LiveTVGlassLiveTrace.markPendingClose(url: url, stopUptime: now) // 2.4 T32 (R6-1, R6-2)
        // 2.4 T32 (R6-4). 2.4 T35 (R7-1): also own when the stopped URL got a source response since its latest open.
        if pending.marked > 0 || url.map(LiveTVGlassLiveTrace.respondedSinceOpen) == true {
            lastOwnStopUptime = now
            if url.map(LiveTVGlassLiveTrace.refusedSinceOpen) != true { lastHeldStopUptime = now } // 2.5 T4
        }
        // 2.4 T35 (R7-1): `marked=` shows whether this stop marked anything (run 8).
        LiveTVGlassLiveTrace.log(
            "stop reason=\(reason) \(url.map(LiveTVGlassLiveTrace.urlLabel) ?? "u=-") pending=\(pending.total)"
                + " marked=\(pending.marked)"
        )
    }

    /// Returns once the pending-close set is empty and `minimumSeconds` from `stopUptime` passed, or `capSeconds` from
    /// it passed (polls every `pollSeconds`); a cancelled task returns early (callers re-check `Task.isCancelled`).
    static func waitRemainder(since stopUptime: TimeInterval?, minimumSeconds: TimeInterval = 0) async {
        guard let stopUptime else { return }
        while true {
            let pending = LiveTVGlassLiveTrace.pendingCloseCount
            let elapsed = nowUptime - stopUptime
            switch step(elapsed: elapsed, pending: pending, minimumSeconds: minimumSeconds) {
            case .capped:
                if pending > 0 {
                    LiveTVGlassLiveTrace.log("settle cap hit \(Int(capSeconds * 1_000))ms pending=\(pending)")
                    // 2.4 T32 (R6-2): only pendings stopped at or before this wait's stop.
                    LiveTVGlassLiveTrace.clearPendingClose(stoppedAtOrBefore: stopUptime)
                }
                return
            case .closed:
                LiveTVGlassLiveTrace.log("settle closed after \(Int(elapsed * 1_000))ms")
                return
            case .wait(let seconds):
                do {
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                } catch {
                    return
                }
            }
        }
    }
}

/// The glass screen's live preview (Android LiveTvScreen.kt:3679-3732): one Aether preview controller,
/// resolved through `LiveTVGlassModel`, with the no-picture clocks. Start/stop copy IPTVLiveView's
/// startInlinePreview (.aether, :3009-3036) and stopInlinePreview (:3113-3132).
@MainActor final class LiveTVGlassPreview: ObservableObject {
    struct Target {
        let url: URL
        let headers: [String: String]
    }

    @Published private(set) var channelID: String?
    @Published private(set) var hasFrame = false
    @Published private(set) var errorMessage: String?
    /// The controller the surface shows.
    @Published private(set) var controller: IPTVInlineAetherPreviewController?
    /// Set when the picture ended as "No picture"; the surface hides until the next start.
    @Published private(set) var pictureCleared = false
    /// Screen active (isActive && scenePhase == .active); part of the waiting clock.
    var screenActive = false

    private var target: Target?
    /// The channel's provider name for the error words (GUIDE-18).
    private var providerName = ""
    private var startedAt: Date?
    private var generation: UInt64 = 0
    private var resolveTask: Task<Void, Never>?
    private var clock: AnyCancellable?
    // Android LiveTvScreen.kt:3679-3732: 20 s without a first frame, 15 s ended.
    private var waitingWatch = LiveTVGlassNoPictureWatch(limitMs: 20_000)
    private var endedWatch = LiveTVGlassNoPictureWatch(limitMs: 15_000)
    /// 2.4 T29 (F4): the refusal retry chain of this start's open (`LiveTVGlassRefusalRetry`): the uptime of its first
    /// open with the glass stop seen then, the channel's name and lock check, and the tries so far.
    private struct RefusalChain {
        let openUptime: TimeInterval
        let lastStop: TimeInterval?
        let lastHeldStop: TimeInterval? // 2.5 T4 (D191)
        let channelName: String
        let isLockedOut: @MainActor () -> Bool
        /// 2.5 T4 (D191): the one late try was used, and it still waits for its time.
        var askedLate = false
        var waitsForLateTry = false
    }
    private var refusalChain: RefusalChain?
    private var refusalTries = 0
    /// 2.5 T4 (D190): the channel to open again after a frozen picture; nil channel: none known, so no reopen.
    private struct Opened {
        let channel: IPTVBaseChannel
        weak var model: LiveTVGlassModel?
    }
    private var opened: Opened?
    private let stall = LiveTVGlassPreviewStall(enabled: LiveTVGlassGapJump.isOn(.glassPreview))
    private let frames = LiveTVGlassFrameCounter()

    /// 2.5 T6: the preview last opened, for `LiveTVGlassFilmGate`.
    private(set) static weak var current: LiveTVGlassPreview?
    /// 2.5 T6: a channel plays or is being opened; not one that ended as "No picture" or with an error.
    var isChannelOpen: Bool { channelID != nil && !pictureCleared && errorMessage == nil }

    /// 2.6.1 T5: the provider the preview has a stream open with; nil while it has none.
    var connectedSourceID: UUID? {
        guard isChannelOpen, target != nil else { return nil }
        return opened?.channel.sourceID
    }

    private static var unavailableText: String {
        L10n.string("livetv_preview_unavailable", fallback: "Preview unavailable")
    }

    /// GUIDE-18 (Android LiveTvScreen.kt:3855-3880, DispatcharrLiveStreamError.kt:82-105): the provider's HTTP
    /// answer, or unreachable, from the engine's `errorInfo`; anything else stays "Preview unavailable".
    static func errorWords(_ info: PlaybackErrorInfo?, providerName: String) -> String {
        guard let info else { return unavailableText }
        if info.kind == .sourceRefused || info.kind == .sourceRateLimited, let status = info.underlyingCode {
            switch status {
            case 401, 403:
                return L10n.format(
                    "live_tv_error_auth_failed",
                    fallback: "%1$s rejected this login. Check the username and password in Settings.",
                    providerName
                )
            case 404:
                return L10n.format(
                    "live_tv_error_stream_not_found",
                    fallback: "%1$s has no channel at this id. Try reloading the playlist.",
                    providerName
                )
            case 429:
                return L10n.string(
                    "live_tv_error_user_stream_limit",
                    fallback: "You are already watching the maximum number of streams for this login."
                )
            case 503:
                return L10n.format(
                    "live_tv_error_connections_in_use",
                    fallback: "All connections for %1$s are in use. Stop another stream and try again.",
                    providerName
                )
            default:
                return L10n.format(
                    "live_tv_error_other",
                    fallback: "%1$s returned an error (HTTP %2$d). Try again in a moment.",
                    providerName, status
                )
            }
        }
        if info.kind == .sourceOpenFailed || info.kind == .liveSourceUnavailable || info.kind == .sourceCertificateRejected {
            return L10n.format(
                "live_tv_error_unreachable",
                fallback: "Could not reach %1$s. Check the network connection and try again.",
                providerName
            )
        }
        return unavailableText
    }

    /// `$errorInfo` publishes in willSet: the words are read one main-actor turn later, when `errorInfo` is set.
    /// 2.4 T29 (F4): a refusal `LiveTVGlassRefusalRetry` retries reloads the same target instead of the words.
    private func showEngineError(controller: IPTVInlineAetherPreviewController, generation gen: UInt64, channelID id: String) {
        Task { @MainActor [weak self] in
            guard let self, self.generation == gen, self.channelID == id, self.controller === controller else { return }
            let info = controller.engine.errorInfo
            let status = info.flatMap {
                LiveTVGlassOpenFailureKind.httpStatus(kind: $0.kind, underlyingCode: $0.underlyingCode)
            }
            if let target = self.target,
               let delay = LiveTVGlassRefusalRetry.decide(
                   status: status,
                   triesSoFar: self.refusalTries,
                   chainOpenUptime: self.refusalChain?.openUptime,
                   lastStopUptime: self.refusalChain?.lastStop,
                   url: target.url,
                   site: "preview"
               ) {
                self.refusalTries += 1
                self.retryRefused(
                    target, controller: controller, generation: gen, channelID: id, after: delay, site: "preview-refusal-retry"
                )
                return
            }
            // 2.5 T4 (D191): once more when the provider has let go of the stream we stopped.
            if let target = self.target, let chain = self.refusalChain,
               let delay = LiveTVGlassRefusalRetry.lateDelay(
                   status: status, alreadyAsked: chain.askedLate, lastHeldStopUptime: chain.lastHeldStop,
                   nowUptime: LiveTVGlassStreamSettle.nowUptime
               ) {
                self.refusalChain?.askedLate = true
                self.refusalChain?.waitsForLateTry = true
                self.retryRefused(
                    target, controller: controller, generation: gen, channelID: id, after: delay, site: "preview-refusal-late"
                )
                return
            }
            self.errorMessage = Self.errorWords(info, providerName: self.providerName)
        }
    }

    /// 2.4 T29 (F4): reloads `target` on the same controller after `delay` and the settle; a stop, a new start, a
    /// handoff, the screen going inactive (the background) or a lock meanwhile ends it.
    private func retryRefused(
        _ target: Target,
        controller: IPTVInlineAetherPreviewController,
        generation gen: UInt64,
        channelID id: String,
        after delay: TimeInterval,
        site: String
    ) {
        resolveTask?.cancel()
        resolveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.generation == gen else { return }
            await LiveTVGlassStreamSettle.waitRemainder(since: LiveTVGlassStreamSettle.lastStopUptime)
            guard !Task.isCancelled, self.generation == gen, self.channelID == id, self.controller === controller,
                  self.screenActive, let chain = self.refusalChain else { return }
            self.resolveTask = nil
            self.refusalChain?.waitsForLateTry = false
            guard !chain.isLockedOut() else {
                self.stop(release: false)
                return
            }
            LiveTVGlassLiveTrace.noteOpen(url: target.url, site: site, channel: chain.channelName)
            self.loadTarget(target, controller: controller, channelID: id, generation: gen)
        }
    }

    /// Resolve, then load the controller as IPTVLiveView.swift:3009-3036 (no Recent write on first frame).
    func start(channel: IPTVBaseChannel, model: LiveTVGlassModel) {
        // 2.4 T14 (R1-7): a locked channel is not resolved.
        guard !model.isChannelLockedOut(channel) else {
            stop(release: false)
            return
        }
        stall.reset()
        open(channel: channel, model: model, stopReason: "preview-switch", site: "preview")
    }

    /// The one open of a channel: stop, resolve, close gate, lock check, load. 2.5 T4: also a frozen picture's reopen.
    private func open(channel: IPTVBaseChannel, model: LiveTVGlassModel, stopReason: String, site: String) {
        Self.current = self // 2.5 T6
        generation &+= 1
        let gen = generation
        resolveTask?.cancel()
        resolveTask = nil
        // 2.3 T20: only a stop that ended a stream restarts the settle; an idle engine keeps the earlier time.
        LiveTVGlassLiveTrace.start() // 2.4 T29: a glass load site
        if let controller, controller.engine.state != .idle {
            LiveTVGlassStreamSettle.noteStop(reason: stopReason, url: target?.url) // 2.3 T24 (R4-3)
        }
        controller?.stop()
        opened = Opened(channel: channel, model: model) // 2.5 T4
        channelID = channel.id
        hasFrame = false
        errorMessage = nil
        pictureCleared = false
        target = nil
        refusalChain = nil // 2.4 T29 (F4)
        refusalTries = 0
        providerName = model.sources.first(where: { $0.id == channel.sourceID })?.name ?? channel.sourceName
        startedAt = Date()
        startClock()

        let channelID = channel.id
        let sourceID = channel.sourceID
        resolveTask = Task { @MainActor [weak self] in
            let resolved: IPTVResolvedLiveStream?
            do {
                resolved = try await model.resolvePlayableChannel(channel)
            } catch {
                resolved = nil
            }
            guard let self, !Task.isCancelled, self.generation == gen else { return }
            if resolved != nil {
                // 2.3 T20: the old preview stream's client goes before this one connects.
                await LiveTVGlassStreamSettle.waitRemainder(since: LiveTVGlassStreamSettle.lastStopUptime) // 2.3 T24 (R4-3)
                guard !Task.isCancelled, self.generation == gen else { return }
            }
            self.resolveTask = nil
            guard let resolved else {
                self.errorMessage = Self.unavailableText
                return
            }
            // 2.4 T14 (R1-7): locked while resolving or settling: nothing opens.
            guard !model.isChannelLockedOut(channel) else {
                self.stop(release: false)
                return
            }
            LiveTVGlassLiveTrace.noteOpen(url: resolved.url, site: site, channel: channel.name) // 2.4 T29
            self.refusalChain = RefusalChain( // 2.4 T29 (F4): this start's chain
                openUptime: LiveTVGlassStreamSettle.nowUptime,
                lastStop: LiveTVGlassStreamSettle.lastOwnStopUptime, // 2.4 T32 (R6-4): was lastStopUptime
                lastHeldStop: LiveTVGlassStreamSettle.lastHeldStopUptime, // 2.5 T4
                channelName: channel.name,
                isLockedOut: { [weak model] in model?.isChannelLockedOut(channel) ?? true }
            )
            self.refusalTries = 0
            self.load(resolved, channelID: channelID, sourceID: sourceID, model: model, generation: gen)
        }
    }

    private func load(
        _ resolved: IPTVResolvedLiveStream,
        channelID: String,
        sourceID: UUID,
        model: LiveTVGlassModel,
        generation gen: UInt64
    ) {
        PlaybackDiagnosticsSnapshotStore.shared.setActiveTransportPreference(model.transportPreference(for: sourceID).rawValue)
        guard let controller = openController() else {
            errorMessage = Self.unavailableText
            return
        }
        LiveTVGlassEdgeTrace.shared.follow(controller.engine) // 2.4 T109: trace only
        // 2.3 T9: the preview's open is a new open on the app's one sid list (Android LiveTvPreviewVideo).
        let headers = LiveTVGlassOpenSids.merged(resolved.headers, with: LiveTVGlassOpenSids.shared.nextOpenHeaders())
        let target = Target(url: resolved.url, headers: headers)
        self.target = target
        loadTarget(target, controller: controller, channelID: channelID, generation: gen)
    }

    /// This preview's controller, made at the first open and kept across channels; nil when no engine can be made.
    /// 2.5 T3: its engine steps over a stretch the source lost. Later loads and stops leave that as it is.
    func openController() -> IPTVInlineAetherPreviewController? {
        guard let controller = self.controller ?? IPTVInlineAetherPreviewController() else { return nil }
        LiveTVGlassGapJump.apply(.glassPreview, to: controller.engine)
        self.controller = controller
        return controller
    }

    /// The controller load of `target` (2.4 T29: shared by the first open and a refusal retry).
    private func loadTarget(
        _ target: Target,
        controller: IPTVInlineAetherPreviewController,
        channelID: String,
        generation gen: UInt64
    ) {
        controller.load(
            url: target.url,
            headers: target.headers,
            channelID: channelID,
            onFirstFrame: { [weak self] in
                guard let self, self.generation == gen, self.channelID == channelID,
                      self.controller === controller else { return }
                self.errorMessage = nil
                self.hasFrame = true
                self.refusalChain = nil // 2.4 T29 (F4): a picture ends the chain
                self.refusalTries = 0
            },
            onError: { [weak self] in
                guard let self, self.generation == gen, self.channelID == channelID,
                      self.controller === controller, !self.hasFrame else { return }
                self.showEngineError(controller: controller, generation: gen, channelID: channelID)
            }
        )
    }

    /// As IPTVLiveView.swift:3113-3132.
    func stop(release: Bool) {
        generation &+= 1
        resolveTask?.cancel()
        resolveTask = nil
        // 2.3 T20: a start within the settle after this stop waits too (the old client closes asynchronously).
        if let controller, controller.engine.state != .idle {
            LiveTVGlassStreamSettle.noteStop(reason: "preview-stop", url: target?.url) // 2.3 T24 (R4-3)
        }
        controller?.stop()
        if release {
            controller = nil
        }
        opened = nil
        channelID = nil
        hasFrame = false
        errorMessage = nil
        pictureCleared = false
        target = nil
        refusalChain = nil // 2.4 T29 (F4)
        refusalTries = 0
        startedAt = nil
        stopClock()
    }

    /// IPTVLiveView.swift:2659-2685: hands the playing engine to fullscreen when it shows a picture
    /// for `channelID`; nil leaves the preview as it is.
    func detachForHandoff(channelID id: String) -> IPTVLivePreviewHandoffStore.Session? {
        guard hasFrame, channelID == id,
              let controller,
              controller.activeChannelID == id,
              let target,
              controller.engine.hasFirstFrameReadyForDisplay,
              controller.engine.errorInfo == nil,
              controller.engine.playbackPhase != .ended else { return nil }
        let handoffStartedAt = startedAt ?? Date()
        let detached = controller.detachForFullscreenHandoff()
        generation &+= 1
        resolveTask?.cancel()
        resolveTask = nil
        self.controller = nil
        opened = nil
        channelID = nil
        hasFrame = false
        errorMessage = nil
        pictureCleared = false
        self.target = nil
        startedAt = nil
        stopClock()
        return IPTVLivePreviewHandoffStore.Session(
            engine: detached.engine,
            url: target.url,
            headers: target.headers,
            probe: detached.probe,
            startedAt: handoffStartedAt
        )
    }

    /// IPTVLiveView.swift:3151-3182: adopts the engine fullscreen handed back. 2.5 T4: `channel` and `model` open it again
    /// after a frozen picture; without a channel (no longer in the lineup) that ends as "No picture".
    func adopt(
        _ returned: IPTVLivePreviewHandoffStore.ReturnSession,
        providerName: String,
        channel: IPTVBaseChannel?,
        model: LiveTVGlassModel?
    ) {
        Self.current = self // 2.5 T6
        generation &+= 1
        let gen = generation
        resolveTask?.cancel()
        resolveTask = nil
        controller?.stop()
        let id = returned.channelID
        self.providerName = providerName
        LiveTVGlassGapJump.apply(.glassPreview, to: returned.engine) // 2.5 T3: on already from the player, off from Multiview
        stall.reset(unknownGapsMs: LiveTVGlassGapJump.unknownGapsMs(of: returned.engine)) // 2.5 T4
        opened = channel.map { Opened(channel: $0, model: model) }
        let adopted = IPTVInlineAetherPreviewController(
            adopting: returned.engine,
            probe: returned.probe,
            channelID: id,
            onError: { [weak self] in
                guard let self, self.generation == gen, self.channelID == id, let controller = self.controller else { return }
                self.showEngineError(controller: controller, generation: gen, channelID: id)
            }
        )
        controller = adopted
        channelID = id
        hasFrame = true
        errorMessage = nil
        pictureCleared = false
        target = Target(url: returned.url, headers: returned.headers)
        refusalChain = nil // 2.4 T29 (F4): an adopted engine has no open chain here
        refusalTries = 0
        startedAt = returned.startedAt
        startClock()
    }

    // MARK: - No-picture clocks (Android LiveTvScreen.kt:3679-3732)

    private func startClock() {
        waitingWatch = LiveTVGlassNoPictureWatch(limitMs: 20_000)
        endedWatch = LiveTVGlassNoPictureWatch(limitMs: 15_000)
        clock = Timer.publish(every: 1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.sampleClocks()
            }
    }

    private func stopClock() {
        clock?.cancel()
        clock = nil
    }

    private func sampleClocks() {
        guard channelID != nil else { return }
        let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1000)
        let engine = controller?.engine
        let soundOnly = engine?.state == .playing && controller?.lastProbe?.videoCodecID == 0
        // 2.5 T4 (D191): waiting for the late try is not "no picture"; the 20 s start at its open.
        let waiting = !hasFrame && errorMessage == nil && screenActive && !soundOnly
            && refusalChain?.waitsForLateTry != true
        if waitingWatch.sample(nowMs: nowMs, waiting: waiting) != nil {
            endAsNoPicture()
            return
        }
        let ended = hasFrame && (engine?.playbackPhase == .ended || engine?.state == .ended) && errorMessage == nil
        if endedWatch.sample(nowMs: nowMs, waiting: ended) != nil {
            endAsNoPicture()
            return
        }
        if let engine { sampleStall(engine, nowMs: nowMs, ended: ended) }
    }

    /// 2.5 T4 (D190): a picture that froze after it had shown. Before the first picture, a reopen's too, only the 20 s
    /// clock above counts.
    private func sampleStall(_ engine: AetherEngine, nowMs: Int64, ended: Bool) {
        let seconds = engine.currentTime
        let action = stall.sample(nowMs: nowMs, LiveTVGlassPreviewStall.Reading(
            renderedFrames: frames.sample(engine: engine, loadGeneration: generation, nowMs: nowMs),
            positionMs: seconds.isFinite ? Int64(seconds * 1_000) : 0,
            eligible: hasFrame && errorMessage == nil && screenActive && !ended,
            playing: engine.playbackPhase == .playing,
            hasVideo: engine.videoRoute != .audio && engine.videoRoute != .none,
            insideGap: engine.isInsideLiveSourceGap,
            seeking: engine.state == .seeking
        ))
        switch action {
        case .none:
            return
        case .reopen(let stalledMs, let tryNumber, _, _):
            let path = stalledMs != nil ? "frozen-sound" : "no-frames"
            reopenStalled(stopReason: "preview-stall-\(path)-\(tryNumber)/\(LiveTVGlassStallPolicy.MAX_TRIES)")
        case .giveUp:
            endAsNoPicture(stopReason: "preview-stall-gave-up")
        }
    }

    private func reopenStalled(stopReason: String) {
        guard let opened, let model = opened.model else {
            endAsNoPicture(stopReason: "preview-stall-no-channel")
            return
        }
        guard !model.isChannelLockedOut(opened.channel) else {
            stop(release: false)
            return
        }
        stall.noteReopened()
        open(channel: opened.channel, model: model, stopReason: stopReason, site: "preview-stall")
    }

    /// Android LiveTvScreen.kt endAsNoPicture: stop, clear the picture, say "No picture"; the channel
    /// stays chosen so nothing reopens until another start.
    private func endAsNoPicture(stopReason: String = "preview-nopicture") {
        generation &+= 1
        resolveTask?.cancel()
        resolveTask = nil
        // 2.3 T25 (review 5 R5-2): this teardown closes a client too, so the next open waits the shared settle.
        if let controller, controller.engine.state != .idle {
            LiveTVGlassStreamSettle.noteStop(reason: stopReason, url: target?.url)
        }
        controller?.stop()
        hasFrame = false
        pictureCleared = true
        errorMessage = L10n.string("livetv_preview_no_picture", fallback: "No picture")
        stopClock()
    }
}

/// Layer 1's picture: the preview surface while a controller is loaded and the picture was not cleared.
struct LiveTVGlassPreviewSurface: View {
    @ObservedObject var preview: LiveTVGlassPreview

    var body: some View {
        if let controller = preview.controller, !preview.pictureCleared {
            IPTVAetherVideoSurface(controller: controller)
                .id(ObjectIdentifier(controller))
        }
    }
}
