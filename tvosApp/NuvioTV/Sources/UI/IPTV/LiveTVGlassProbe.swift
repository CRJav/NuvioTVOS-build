import SwiftUI
import Combine
import AetherEngine

// The glass screen's stream probe and quality line (phase 2.2 T7): Android LiveTvStreamQuality.kt (samples,
// merge, labels, StreamProbeMachine) and LiveTvStreamQualityUi.kt (runner, quality line, progress box).
// The pure part (sample, merge, labels, machine) uses the standard library only.

// MARK: - Sample, merge and labels (Android LiveTvStreamQuality.kt:17-176)

/// A channel's last known quality: what the probe or playback saw. Persisted per profile, no expiry.
struct LiveTVGlassStreamQuality: Codable, Equatable {
    enum Result: String, Codable {
        case ok = "OK"
        case failed = "FAILED"
    }

    enum Source: String, Codable {
        case playback = "PLAYBACK"
        case probe = "PROBE"
    }

    /// One pill of the quality line: its text and its tone (0xRRGGBB).
    struct Badge: Equatable {
        let text: String
        let tone: UInt32
    }

    var width: Int?
    var height: Int?
    var frameRate: Float?
    var result: Result
    var source: Source

    // Android tones (LiveTvStreamQuality.kt).
    static let toneSD: UInt32 = 0xB3B3B3
    static let toneHD: UInt32 = 0x66BB6A
    static let toneFHD: UInt32 = 0x42A5F5
    static let tone4K: UInt32 = 0xAB47BC
    static let toneFps60: UInt32 = 0xFFA726
    static let toneFps50: UInt32 = 0xFFD54F
    static let toneFpsOther: UInt32 = 0xB3B3B3
    static let toneFailed: UInt32 = 0xCF6679

    /// Lines = max(height, width x 9/16); none at 0.
    static func sizeLabel(width: Int?, height: Int?) -> String? {
        let fromHeight = (height ?? 0) > 0 ? (height ?? 0) : 0
        let fromWidth = (width ?? 0) > 0 ? (width ?? 0) * 9 / 16 : 0
        let lines = max(fromHeight, fromWidth)
        if lines <= 0 { return nil }
        if lines < 720 { return "SD" }
        if lines < 1080 { return "HD" }
        if lines < 2160 { return "FHD" }
        return "4K"
    }

    var sizeLabel: String? {
        Self.sizeLabel(width: width, height: height)
    }

    /// The declared rate rounded half up (Math.round); nil when NaN or outside 5...240.
    static func fps(_ rate: Float?) -> Int? {
        guard let rate, !rate.isNaN, rate >= 5, rate <= 240 else { return nil }
        return Int((rate + 0.5).rounded(.down))
    }

    static func sizeTone(_ label: String) -> UInt32 {
        switch label {
        case "4K": return tone4K
        case "FHD": return toneFHD
        case "HD": return toneHD
        default: return toneSD
        }
    }

    static func fpsTone(_ fps: Int) -> UInt32 {
        if fps >= 59 { return toneFps60 }
        if fps >= 49 && fps <= 51 { return toneFps50 }
        return toneFpsOther
    }

    /// No sample: no pills; FAILED: one pill; else the size pill, then the fps pill, each only when known.
    static func badges(
        for sample: LiveTVGlassStreamQuality?,
        failedText: String,
        fpsText: (Int) -> String
    ) -> [Badge] {
        guard let sample else { return [] }
        if sample.result == .failed {
            return [Badge(text: failedText, tone: toneFailed)]
        }
        var badges: [Badge] = []
        if let size = sample.sizeLabel {
            badges.append(Badge(text: size, tone: sizeTone(size)))
        }
        if let fps = fps(sample.frameRate) {
            badges.append(Badge(text: fpsText(fps), tone: fpsTone(fps)))
        }
        return badges
    }

    /// Android merge (LiveTvStreamQuality.kt:155-176): what to store for `incoming` over `existing`; nil = write nothing.
    static func merge(existing: LiveTVGlassStreamQuality?, incoming: LiveTVGlassStreamQuality) -> LiveTVGlassStreamQuality? {
        let merged: LiveTVGlassStreamQuality
        switch incoming.result {
        case .failed:
            if incoming.source == .playback { return nil }
            merged = LiveTVGlassStreamQuality(width: nil, height: nil, frameRate: nil, result: .failed, source: incoming.source)
        case .ok:
            guard incoming.sizeLabel != nil else { return nil }
            let stored = existing?.result == .ok ? existing : nil
            let probeRate = stored?.source == .probe ? stored?.frameRate : nil
            if incoming.source == .playback, let probeRate {
                var copy = incoming
                copy.frameRate = probeRate
                copy.source = .probe
                merged = copy
            } else if incoming.frameRate == nil, let stored,
                      stored.width == incoming.width, stored.height == incoming.height {
                var copy = incoming
                copy.frameRate = stored.frameRate
                merged = copy
            } else {
                merged = incoming
            }
        }
        if merged == existing { return nil }
        return merged
    }
}

// MARK: - Probe machine (Android StreamProbeMachine, LiveTvStreamQuality.kt:239-345)

/// One pass over a channel list: failures before any channel started are held, so a dead connection marks nothing.
struct LiveTVGlassProbeMachine {
    enum Outcome {
        case ok, failed, refused, skipped
    }

    enum Step: Equatable {
        case probe(Int)
        case completed
        case couldNotConnect
    }

    /// Android GUARD_COUNT.
    static let guardCount = 2

    let total: Int
    private(set) var attempted = 0
    private(set) var anyStarted = false
    /// FAILED indexes not yet committed.
    private(set) var held: [Int] = []
    private(set) var done = 0

    init(total: Int) {
        self.total = total
    }

    /// Records `index`'s outcome; returns the indexes to write now, in order.
    mutating func record(index: Int, outcome: Outcome) -> [Int] {
        done = index + 1
        switch outcome {
        case .ok:
            attempted += 1
            anyStarted = true
            let committed = held + [index]
            held = []
            return committed
        case .failed:
            attempted += 1
            if anyStarted { return [index] }
            held.append(index)
            return []
        case .refused:
            attempted += 1
            return []
        case .skipped:
            return []
        }
    }

    mutating func next(after index: Int) -> Step {
        if !anyStarted && attempted >= min(Self.guardCount, total) {
            held = []
            return .couldNotConnect
        }
        if index >= total - 1 {
            if !anyStarted && attempted > 0 {
                held = []
                return .couldNotConnect
            }
            return .completed
        }
        return .probe(index + 1)
    }

    mutating func stop() {
        held = []
    }
}

// MARK: - Store

/// The quality samples, JSON in the profile's suite under `LiveTVGlassStores.streamQualityKey`, keyed
/// "<sourceID>/<channel id>" (Android providerId/streamId).
struct LiveTVGlassStreamQualityStore {
    let defaults: UserDefaults

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
    }

    func load() -> [String: LiveTVGlassStreamQuality] {
        LiveTVGlassStores.loadJSON(
            [String: LiveTVGlassStreamQuality].self, key: LiveTVGlassStores.streamQualityKey, defaults: defaults
        ) ?? [:]
    }

    func save(_ samples: [String: LiveTVGlassStreamQuality]) {
        LiveTVGlassStores.saveJSON(samples, isEmpty: samples.isEmpty, key: LiveTVGlassStores.streamQualityKey, defaults: defaults)
    }
}

// MARK: - Runner (Android LiveTvStreamQualityUi.kt:562-692)

/// One attempt's end.
private enum LiveTVGlassProbeAttempt {
    case picture(width: Int32, height: Int32, frameRate: Double?)
    case failed
    case refused
    case cancelled
}

/// Ends an attempt once: the first of picture, error, ceiling or stop wins.
@MainActor private final class LiveTVGlassProbeGate {
    private var continuation: CheckedContinuation<LiveTVGlassProbeAttempt, Never>?
    private var early: LiveTVGlassProbeAttempt?
    private(set) var isFinished = false
    var onFinish: (() -> Void)?

    func install(_ continuation: CheckedContinuation<LiveTVGlassProbeAttempt, Never>) {
        if let early {
            self.early = nil
            continuation.resume(returning: early)
            return
        }
        self.continuation = continuation
    }

    func finish(_ attempt: LiveTVGlassProbeAttempt) {
        guard !isFinished else { return }
        isFinished = true
        let cleanup = onFinish
        onFinish = nil
        cleanup?()
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: attempt)
        } else {
            early = attempt
        }
    }
}

/// The probe runner and the quality samples the screen shows. One channel at a time on one headless engine,
/// no retries, no cap; `running` stays true until the engine is stopped.
@MainActor final class LiveTVGlassProbe: ObservableObject {
    @Published private(set) var running = false
    /// The dropdown label of the probed folder.
    @Published private(set) var label = ""
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    /// Shown in the progress box when not running; nil = no box.
    @Published private(set) var endMessage: String?
    @Published private(set) var samples: [String: LiveTVGlassStreamQuality] = [:]

    /// Android STREAM_PROBE_CEILING_MS 8000.
    static let ceilingNanoseconds: UInt64 = 8_000_000_000

    /// 2.6 T9: the guide's probe, so an open from Sports can stop it.
    private(set) static weak var current: LiveTVGlassProbe?

    private let profileID: String
    private let store: LiveTVGlassStreamQualityStore?
    private var task: Task<Void, Never>?
    private var engine: AetherEngine?
    private var gate: LiveTVGlassProbeGate?
    private var generation: UInt64 = 0
    /// Whether the engine has begun to open a stream that was not refused and is not stopped yet.
    private var holdsStream = false

    init(profileID: String) {
        self.profileID = profileID
        store = LiveTVGlassStreamQualityStore(profileID: profileID)
        samples = store?.load() ?? [:]
        Self.current = self
    }

    static func key(for channel: IPTVBaseChannel) -> String {
        "\(channel.sourceID.uuidString)/\(channel.id)"
    }

    func sample(for channel: IPTVBaseChannel) -> LiveTVGlassStreamQuality? {
        samples[Self.key(for: channel)]
    }

    /// Probes `channels` (distinct, in list order). The caller has released the preview.
    func start(channels: [IPTVBaseChannel], label: String, model: LiveTVGlassModel) {
        guard !running else { return }
        var seen = Set<String>()
        let list = channels.filter { seen.insert($0.id).inserted }
        guard !list.isEmpty else { return }
        generation &+= 1
        let gen = generation
        running = true
        self.label = label
        done = 0
        total = list.count
        endMessage = nil
        task = Task { @MainActor [weak self] in
            await self?.run(list, model: model, generation: gen)
        }
    }

    /// Stops a running probe; `paused` = the app left the foreground (Android's paused message).
    func stop(paused: Bool = false) {
        guard running else { return }
        generation &+= 1
        task?.cancel()
        task = nil
        gate?.finish(.cancelled)
        gate = nil
        let message: String? = paused
            ? L10n.format(
                "livetv_probe_stopped_pause",
                fallback: "Probe stopped when the app was paused (%1$d/%2$d done)",
                done, total
            )
            : nil
        finish(message: message)
    }

    /// A PLAYBACK sample from the full-screen hand-off's probe (Session.probe, ReturnSession.probe).
    func recordPlayback(channel: IPTVBaseChannel, sourceProbe: SourceProbe?, engine: AetherEngine?) {
        let width = Int(sourceProbe?.videoWidth ?? 0)
        let height = Int(sourceProbe?.videoHeight ?? 0)
        let rate = sourceProbe?.videoFrameRate ?? engine?.sourceVideoFrameRate
        let incoming = LiveTVGlassStreamQuality(
            width: width > 0 ? width : nil,
            height: height > 0 ? height : nil,
            frameRate: rate.map { Float($0) },
            result: .ok,
            source: .playback
        )
        record(incoming, key: Self.key(for: channel))
    }

    // MARK: Run

    private func run(_ channels: [IPTVBaseChannel], model: LiveTVGlassModel, generation gen: UInt64) async {
        guard let engine = Self.makeEngine() else {
            if generation == gen { finish(message: nil) }
            return
        }
        self.engine = engine
        var machine = LiveTVGlassProbeMachine(total: channels.count)
        var pending: [Int: LiveTVGlassStreamQuality] = [:]
        var index = 0
        while true {
            guard generation == gen else { return }
            let (outcome, sample) = await probeOne(channels[index], engine: engine, model: model)
            guard generation == gen else { return }
            if outcome == .refused { holdsStream = false }
            // Stopped after each channel, before the next load.
            engine.stop(resetDisplayCriteria: false)
            noteStreamStop()
            if let sample { pending[index] = sample }
            for committed in machine.record(index: index, outcome: outcome) {
                if let sample = pending[committed] {
                    record(sample, key: Self.key(for: channels[committed]))
                }
            }
            done = machine.done
            switch machine.next(after: index) {
            case .probe(let nextIndex):
                index = nextIndex
            case .completed:
                finish(message: nil)
                return
            case .couldNotConnect:
                finish(message: L10n.string("livetv_probe_could_not_connect", fallback: "Could not connect - nothing marked"))
                return
            }
        }
    }

    /// Resolve (nil or a throw = SKIPPED), then one load under the ceiling.
    private func probeOne(
        _ channel: IPTVBaseChannel,
        engine: AetherEngine,
        model: LiveTVGlassModel
    ) async -> (LiveTVGlassProbeMachine.Outcome, LiveTVGlassStreamQuality?) {
        let resolved: IPTVResolvedLiveStream?
        do {
            resolved = try await model.resolvePlayableChannel(channel)
        } catch {
            resolved = nil
        }
        guard let resolved, !Task.isCancelled else { return (.skipped, nil) }
        let failed = LiveTVGlassStreamQuality(width: nil, height: nil, frameRate: nil, result: .failed, source: .probe)
        // 2.3 T9: an open the viewer did not ask for: its own sid, no X-NH-Replaces (Android backgroundOpenHeaders).
        let headers = LiveTVGlassOpenSids.merged(resolved.headers, with: LiveTVGlassOpenSids.shared.backgroundOpenHeaders())
        switch await attempt(engine: engine, url: resolved.url, headers: headers) {
        case .picture(let width, let height, let frameRate):
            let sample = LiveTVGlassStreamQuality(
                width: width > 0 ? Int(width) : nil,
                height: height > 0 ? Int(height) : nil,
                frameRate: frameRate.map { Float($0) },
                result: .ok,
                source: .probe
            )
            return (.ok, sample)
        case .refused:
            return (.refused, nil)
        case .failed, .cancelled:
            return (.failed, failed)
        }
    }

    /// OK when a picture size arrives; the ceiling, an error or `stop()` end it first otherwise.
    private func attempt(engine: AetherEngine, url: URL, headers: [String: String]) async -> LiveTVGlassProbeAttempt {
        let gate = LiveTVGlassProbeGate()
        self.gate = gate
        let options = Self.loadOptions(headers: headers)
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<LiveTVGlassProbeAttempt, Never>) in
            gate.install(continuation)
            guard !gate.isFinished else { return }
            let load = Task { @MainActor in
                // Stopped before this began: no stream was opened, and the gate has answered already.
                guard !Task.isCancelled else { return }
                self.holdsStream = true
                do {
                    let probe = try await engine.load(url: url, options: options)
                    if let picture = LiveTVGlassProbe.picture(probe: probe, engine: engine) {
                        gate.finish(picture)
                        return
                    }
                    // The probe had no size: wait for the engine's until the ceiling.
                    while !Task.isCancelled, !gate.isFinished {
                        try await Task.sleep(nanoseconds: 250_000_000)
                        if let picture = LiveTVGlassProbe.picture(probe: probe, engine: engine) {
                            gate.finish(picture)
                            return
                        }
                    }
                } catch {
                    gate.finish(LiveTVGlassProbe.attempt(for: engine.errorInfo))
                }
            }
            let ceiling = Task { @MainActor in
                try? await Task.sleep(nanoseconds: LiveTVGlassProbe.ceilingNanoseconds)
                guard !Task.isCancelled else { return }
                gate.finish(.failed)
            }
            gate.onFinish = {
                load.cancel()
                ceiling.cancel()
            }
        }
        if self.gate === gate { self.gate = nil }
        return result
    }

    /// A size from the probe, else from the engine; the probe's declared rate, else the engine's.
    private static func picture(probe: SourceProbe?, engine: AetherEngine) -> LiveTVGlassProbeAttempt? {
        let rate = probe?.videoFrameRate ?? engine.sourceVideoFrameRate
        if let probe, probe.videoWidth > 0 || probe.videoHeight > 0 {
            return .picture(width: probe.videoWidth, height: probe.videoHeight, frameRate: rate)
        }
        if engine.sourceVideoWidth > 0 || engine.sourceVideoHeight > 0 {
            return .picture(width: engine.sourceVideoWidth, height: engine.sourceVideoHeight, frameRate: rate)
        }
        return nil
    }

    /// REFUSED = HTTP 503 (connections in use) or 429 (user stream limit); any other error is FAILED.
    private static func attempt(for info: PlaybackErrorInfo?) -> LiveTVGlassProbeAttempt {
        guard let info, info.kind == .sourceRateLimited || info.kind == .sourceRefused,
              let status = info.underlyingCode else { return .failed }
        return status == 503 || status == 429 ? .refused : .failed
    }

    /// Headless: no view bound, no audio session, no Now Playing.
    private static func makeEngine() -> AetherEngine? {
        guard let engine = try? AetherEngine() else { return nil }
        engine.ownsVideoNowPlayingSession = false
        engine.nativeAudioSessionActivationEnabled = false
        engine.rendererAudioSessionActivationEnabled = false
        engine.deactivatesAudioSessionOnStop = false
        return engine
    }

    /// The preview's live options (IPTVLiveView.swift:7055-7077), one source connection, mounted paused.
    private static func loadOptions(headers: [String: String]) -> LoadOptions {
        var options = LoadOptions(
            displayCriteriaOwner: .host,
            httpHeaders: headers,
            matchContentEnabled: false,
            isLive: true,
            liveJoinProfile: .fastZap,
            liveStartupGraceSeconds: 0.5,
            liveStartupSingleSegmentMinimumSeconds: 1.5,
            liveEdgeCushionSeconds: 3.0,
            liveJoinStartsImmediately: true,
            nativeRemoteHLS: false,
            preserveASSMarkup: true,
            prepareNativeSubtitles: false,
            nativeAudioTrackMenu: true,
            generatesBackgroundScrubPreviews: false,
            confirmAtmos: false,
            maxConcurrentSourceRequests: 1,
            heldSourceConnection: true,
            retainsSessionCacheAfterStop: false,
            progressiveSegmentDelivery: false,
            autoplay: false,
            nativeVideoFrameRecovery: true
        )
        options.deinterlaceDecomb = false // 2.4.1 T3: a probe shows no picture
        options.rejoinsLiveEdgeAfterStall = false // 2.4.1 T3: the release's default is true; our own catch-up rules decide
        return options
    }

    /// The engine is stopped before `running` turns false.
    private func finish(message: String?) {
        task = nil
        gate = nil
        engine?.stop(resetDisplayCriteria: false)
        noteStreamStop()
        engine = nil
        running = false
        endMessage = message
    }

    /// Notes the end of a stream for an open from Sports (2.6 T9); a refused open held none (2.6 T25).
    private func noteStreamStop() {
        if holdsStream { SportsStreamStops.shared.note() }
        holdsStream = false
    }

    private func record(_ incoming: LiveTVGlassStreamQuality, key: String) {
        // Glass-only: nothing is written while the Live TV switch is off.
        guard LiveTVGlassSwitch.isOn(profileID: profileID),
              let merged = LiveTVGlassStreamQuality.merge(existing: samples[key], incoming: incoming) else { return }
        samples[key] = merged
        store?.save(samples)
    }
}

// MARK: - Views (Android LiveTvStreamQualityUi.kt:104-126; LiveTvGlassScreen.kt:929-952)

/// The quality pills: size then frame rate, or "FAILED"; nothing without a sample.
struct LiveTVGlassQualityLine: View {
    let sample: LiveTVGlassStreamQuality?

    private typealias T = LiveTVGlassTokens

    var body: some View {
        let badges = LiveTVGlassStreamQuality.badges(
            for: sample,
            failedText: L10n.string("livetv_quality_failed", fallback: "FAILED"),
            fpsText: { L10n.format("livetv_quality_fps_badge", fallback: "%1$dFPS", $0) }
        )
        if !badges.isEmpty {
            // Pills spaced 4 dp; padding h5 v1 dp (pt = 2 x dp, as the tokens).
            HStack(spacing: 8) {
                ForEach(badges.indices, id: \.self) { index in
                    let badge = badges[index]
                    let tone = Self.color(badge.tone)
                    Text(badge.text)
                        .font(.system(size: T.labelSmallSize, weight: .semibold))
                        .foregroundColor(tone)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(tone.opacity(0.22)))
                }
            }
        }
    }

    private static func color(_ tone: UInt32) -> Color {
        Color(
            red: Double((tone >> 16) & 0xFF) / 255.0,
            green: Double((tone >> 8) & 0xFF) / 255.0,
            blue: Double(tone & 0xFF) / 255.0
        )
    }
}

/// Under the message line: "Probing <label> n/m" while running, else the end message in the error colour.
struct LiveTVGlassProbeProgressBox: View {
    @ObservedObject var probe: LiveTVGlassProbe

    private typealias T = LiveTVGlassTokens

    var body: some View {
        if probe.running {
            box(
                L10n.format("livetv_probe_progress", fallback: "Probing %1$s %2$d/%3$d", probe.label, probe.done, probe.total),
                color: T.content
            )
        } else if let message = probe.endMessage {
            box(message, color: T.error)
        }
    }

    private func box(_ text: String, color: Color) -> some View {
        Text(text)
            .font(T.bodySmall)
            .foregroundColor(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, T.spacingMD)
            .padding(.vertical, T.spacingXS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LiveTVGlassPanelFill(shape: Capsule()))
    }
}
