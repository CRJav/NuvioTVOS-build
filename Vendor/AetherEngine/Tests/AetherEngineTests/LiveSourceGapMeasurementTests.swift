import AVFoundation
import Combine
import Darwin
import Foundation
import Testing
@testable import AetherEngine

/// 2.4.1 T8, 2.5 T1. A measurement, not a check: how long the picture stands when a live source loses a
/// stretch, whether the engine moves, and to where, as the app plays live (`rejoinsLiveEdgeAfterStall`
/// off; 2.4.1 measured it on as well, and the picture stood just the same).
///
/// The gaps are the ones recorded on the Apple TV (6.023 s and 8.025 s): the source is silent for that
/// long and then goes on with the later timestamps, and the lost stretch never comes. Every line it
/// prints starts with `SOURCE-GAP`. No result makes it red. A case that cannot be measured on the
/// machine (no session, no picture) is cancelled with the reason, so the run lists it as skipped by name.
///
/// Not the same as on the TV: FLV instead of MPEG-TS, a small 25 fps picture, macOS instead of tvOS.
@Suite("Source gap measurement", .serialized, .timeLimit(.minutes(10)))
@MainActor
struct LiveSourceGapMeasurementTests {
    /// How long a case goes on after the picture has passed the gap, so that a late jump is seen too.
    private nonisolated static let watchAfterGap = 20.0

    // One test per case and not one with arguments: a cancelled case of a test with arguments is not
    // listed as skipped, the whole test reads as passed (Swift Testing 6.4.3).
    @Test("Source gap 6 s, full screen, little ready")
    func sixSecondsLittleReady() async throws { try await measure(.littleReady(gap: 6), .fullScreen) }

    @Test("Source gap 8 s, full screen, little ready")
    func eightSecondsLittleReady() async throws { try await measure(.littleReady(gap: 8), .fullScreen) }

    @Test("Source gap 6 s, full screen, much ready")
    func sixSecondsMuchReady() async throws { try await measure(.muchReady(gap: 6), .fullScreen) }

    @Test("Source gap 8 s, full screen, much ready")
    func eightSecondsMuchReady() async throws { try await measure(.muchReady(gap: 8), .fullScreen) }

    @Test("Source gap 6 s, guide preview, little ready")
    func previewLittleReady() async throws { try await measure(.littleReady(gap: 6), .guidePreview) }

    @Test("Source gap 6 s, guide preview, much ready")
    func previewMuchReady() async throws { try await measure(.muchReady(gap: 6), .guidePreview) }

    private func measure(_ stream: LiveGapStream, _ player: LiveGapPlayer) async throws {
        let name = "gap=\(Self.text(stream.gap)) player=\(player.rawValue) ready=\(stream.name)"
        let session: LiveGapSession
        do {
            session = try await LiveGapSession.open(stream, options: player.options)
        } catch let reason as LiveGapNotPlayable {
            try Self.notMeasured(name, reason.text)
        }
        defer { session.close() }
        await session.play(secondsAfterGap: Self.watchAfterGap)
        guard session.watch.picture != nil else {
            let status = session.engine.nativeHost.map { String($0.timeControlStatus.rawValue) } ?? "no player"
            try Self.notMeasured(name, "the player handed out no picture, status=\(status)")
        }
        report(name, session)
    }

    private static func notMeasured(_ name: String, _ reason: String) throws -> Never {
        say("NOT MEASURED \(name): \(reason)")
        try Test.cancel("Source gap \(name) not measured on this machine: \(reason)")
    }

    private func report(_ name: String, _ session: LiveGapSession) {
        let (watch, engine, origin) = (session.watch, session.engine, session.origin)
        let (gapStart, gapEnd) = (session.stream.gapStart, session.stream.gapEnd)
        // A stop belongs to the gap when the picture stood somewhere from just before it to its end.
        let atGap = watch.stands.filter { $0.from >= gapStart - 3 && $0.from < gapEnd - 0.1 }
        let stood = atGap.reduce(0) { $0 + $1.seconds }
        let target = engine.liveTargetDurationSeconds.map(Self.text) ?? "none"
        let holdback = engine.nativeVideoSession?.provider?.burstHoldbackSeconds.map(Self.text) ?? "none"
        Self.say("RESULT \(name) pictureStood=\(Self.text(stood)) stops=\(atGap.count) "
            + "from=\(atGap.first.map { Self.text($0.from) } ?? "none") "
            + "to=\(atGap.last?.to.map(Self.text) ?? "none") pictureWentOn=\(watch.passedGapAt != nil) "
            + "jumps=\(watch.jumps.count) releaseCatchUps=\(watch.moves.count) newItems=\(watch.newItems.count) "
            + "seeks=\(watch.seeks.filter { $0.event.outcome == .began }.count)")
        // `newest` is the end of the newest finished piece at that moment, wherever the engine joined.
        // Below 0, `readyAfterGap` says how far the finished pieces still were from the gap's end.
        if let reached = watch.reachedGap {
            Self.say("AT-GAP \(name) picture=\(Self.text(reached.picture)) "
                + "newest=\(reached.newest.map(Self.text) ?? "unknown") "
                + "readyAfterGap=\(reached.newest.map { Self.text($0 - gapEnd) } ?? "unknown")")
        } else {
            Self.say("AT-GAP \(name) picture=never")
        }
        Self.say("SETUP \(name) gap=\(Self.text(gapStart))..\(Self.text(gapEnd)) "
            + "sourceSilent=\(Self.text(origin.longestSilence)) connections=\(origin.connections) "
            + "targetDuration=\(target) burstHoldback=\(holdback) longestLook=\(Self.text(watch.longestLook))")
        for stand in watch.stands {
            Self.say("STOP \(name) from=\(Self.text(stand.from)) to=\(stand.to.map(Self.text) ?? "none") "
                + "seconds=\(Self.text(stand.seconds)) playerWaited=\(Self.text(stand.waited)) "
                + "clock=\(Self.text(stand.clockFrom))..\(Self.text(stand.clockTo))")
        }
        for jump in watch.jumps {
            Self.say("JUMP \(name) from=\(Self.text(jump.from)) to=\(Self.text(jump.to)) "
                + "behindNewest=\(jump.behindNewest.map(Self.text) ?? "unknown")")
        }
        for move in watch.moves {
            Self.say("CATCH-UP \(name) skipped=\(Self.text(move.skippedSeconds)) "
                + "behindLive=\(Self.text(move.behindLiveSeconds)) cause=\(move.cause)")
        }
        for seek in watch.seeks {
            Self.say("SEEK \(name) id=\(seek.event.id) cause=\(seek.cause) outcome=\(seek.event.outcome) "
                + "from=\(seek.picture.map(Self.text) ?? "none") to=\(Self.text(seek.event.target))")
        }
        for place in watch.newItems { Self.say("NEW-ITEM \(name) lastPicture=\(Self.text(place))") }
    }

    private nonisolated static func text(_ value: Double) -> String { String(format: "%.2f", value) }

    private nonisolated static func say(_ line: String) {
        print("SOURCE-GAP \(line)")
        fflush(nil)
    }
}

/// The made-up stream of one case: where it loses how much, and how far ahead of the picture it runs.
struct LiveGapStream: Sendable {
    let name: String
    /// Where the gap starts in the source, on a keyframe (one every 2 s), well after the start of playback.
    let gapStart: Double
    let gap: Double
    /// What the server hands a new client at once, as ours does.
    let backlog: Double
    /// How far ahead of real time the server runs once there is a picture; `backlog` = as at the start.
    let lead: Double

    var gapEnd: Double { gapStart + gap }

    /// The gap comes in while the picture is some 8 s behind the source, so hardly anything after the
    /// gap is finished when the picture gets there. Recorded once, with 7.4 s held (build 107).
    static func littleReady(gap: Double) -> LiveGapStream {
        LiveGapStream(name: "little", gapStart: 20, gap: gap, backlog: 8, lead: 8)
    }

    /// The picture is some 18 s behind, the gap counted in; recorded were 14 to 22 s. Not a backlog of
    /// 18 s: the engine picks its place in a backlog itself, 3 s or 16 s behind the newest, differently
    /// from one opening to the next. The rest comes once it plays, so the place it picked stays.
    static func muchReady(gap: Double) -> LiveGapStream {
        LiveGapStream(name: "much", gapStart: 44, gap: gap, backlog: 8, lead: 18)
    }
}

/// Which of the app's two live players the options are taken from.
@MainActor
enum LiveGapPlayer: String {
    case fullScreen
    case guidePreview

    var options: LoadOptions {
        switch self {
        case .fullScreen: return Self.fullScreenOptions()
        case .guidePreview: return Self.guidePreviewOptions()
        }
    }

    /// The options of our full-screen player for a live channel (`AetherPlaybackController.load`, the
    /// `LoadOptions(` call), with nothing stored in the settings. `suppressDisplayCriteria` is only for
    /// the test, as in `LiveLoopbackRecoveryTests`. Left out: what depends on the TV's display or on
    /// sound formats this stream does not have.
    private static func fullScreenOptions() -> LoadOptions {
        var options = LoadOptions(isLive: true)
        options.suppressDisplayCriteria = true
        options.audioBridgeMode = .surroundCompat
        options.liveJoinProfile = .fastZap
        options.liveStartupGraceSeconds = 0.5
        options.liveStartupSingleSegmentMinimumSeconds = 1.5
        options.liveEdgeCushionSeconds = 3.0
        options.liveJoinStartsImmediately = true
        options.liveRebufferResumeSeconds = 2.5
        options.nativeRemoteHLS = false
        options.preserveASSMarkup = true
        options.prepareNativeSubtitles = false
        options.nativeAudioTrackMenu = true
        options.generatesBackgroundScrubPreviews = true
        options.confirmAtmos = false
        options.maxConcurrentSourceRequests = 1
        options.heldSourceConnection = true
        options.skipsContainerAttachments = true
        options.forwardBufferSegments = 10
        options.sessionCacheFreeReserveBytes = 512 * 1024 * 1024
        options.retainsSessionCacheAfterStop = false
        options.progressiveSegmentDelivery = false
        options.autoplay = true
        options.nativeVideoFrameRecovery = true
        options.upscaleYieldsToAtmos = true
        options.rejoinsLiveEdgeAfterStall = false
        return options
    }

    /// The options of the preview in the guide (`IPTVInlineAetherPreviewController.load`, the
    /// `LoadOptions(` call), with nothing stored in the settings. What it does not set stays at the
    /// engine's default, as there: no `liveRebufferResumeSeconds` and no `forwardBufferSegments`.
    private static func guidePreviewOptions() -> LoadOptions {
        var options = LoadOptions(isLive: true)
        options.suppressDisplayCriteria = true
        options.displayCriteriaOwner = .host
        options.matchContentEnabled = false
        options.liveJoinProfile = .fastZap
        options.liveStartupGraceSeconds = 0.5
        options.liveStartupSingleSegmentMinimumSeconds = 1.5
        options.liveEdgeCushionSeconds = 3.0
        options.liveJoinStartsImmediately = true
        options.nativeRemoteHLS = false
        options.preserveASSMarkup = true
        options.prepareNativeSubtitles = false
        options.nativeAudioTrackMenu = true
        options.generatesBackgroundScrubPreviews = false
        options.confirmAtmos = false
        options.maxConcurrentSourceRequests = 1
        options.heldSourceConnection = true
        options.retainsSessionCacheAfterStop = false
        options.progressiveSegmentDelivery = false
        options.autoplay = true
        options.nativeVideoFrameRecovery = true
        options.rejoinsLiveEdgeAfterStall = false
        return options
    }
}

/// Why this machine cannot play the made-up stream: a reason to skip by name, never to be red.
struct LiveGapNotPlayable: Error {
    let text: String
}

/// One live session of the real engine over a stream with a gap, and what its picture did.
@MainActor
final class LiveGapSession {
    let stream: LiveGapStream
    let engine: AetherEngine
    let origin: GappedLiveOrigin
    let watch: PictureWatch
    private var reports: [AnyCancellable] = []

    /// The longest a session is watched, counted from the first connection. The stream lasts longer.
    private static let longestCase = 100.0

    private init(_ stream: LiveGapStream, engine: AetherEngine, origin: GappedLiveOrigin) {
        self.stream = stream
        self.engine = engine
        self.origin = origin
        watch = PictureWatch(gapStart: stream.gapStart, gapEnd: stream.gapEnd)
    }

    /// `prepare` runs before the load, for a property of the engine that a test wants set.
    static func open(_ stream: LiveGapStream, options: LoadOptions,
                     prepare: (AetherEngine) -> Void = { _ in }) async throws -> LiveGapSession {
        let tags = GappedFLV.tags(from: try LiveLoopbackFLVFixture.data(), rounds: 3,
                                  gapStart: stream.gapStart, gap: stream.gap)
        guard let origin = GappedLiveOrigin(tags: tags, backlog: stream.backlog) else {
            throw LiveGapNotPlayable(text: "no local server socket")
        }
        let engine: AetherEngine
        do { engine = try AetherEngine() } catch { origin.stop(); throw error }
        let session = LiveGapSession(stream, engine: engine, origin: origin)
        session.listen()
        prepare(engine)

        // A load that never returns must not run into the time limit, which would be red.
        let watchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
            origin.stop()
            engine.stop()
        }
        defer { watchdog.cancel() }
        do {
            _ = try await engine.load(url: origin.url, options: options)
        } catch {
            session.close()
            throw LiveGapNotPlayable(text: "the engine did not open the stream: \(error)")
        }
        guard engine.videoRoute == .loopback, engine.nativeHost != nil else {
            let route = engine.videoRoute.rawValue
            session.close()
            throw LiveGapNotPlayable(text: "not on Apple's player, route=\(route)")
        }
        return session
    }

    /// Plays until the picture has been past the gap for `secondsAfterGap`, or the case took too long.
    func play(secondsAfterGap: Double) async {
        while !Task.isCancelled {
            if let host = engine.nativeHost { watch.look(engine: engine, host: host) }
            if watch.picture != nil { origin.raiseLead(to: stream.lead) }
            if let passed = watch.passedGapAt, CACurrentMediaTime() - passed >= secondsAfterGap { break }
            if origin.elapsed >= Self.longestCase { break }
            // The gap is over and there has never been a picture: this machine shows none.
            if watch.picture == nil, origin.elapsed >= stream.gapEnd + 30 { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        watch.finish()
    }

    func close() {
        reports.forEach { $0.cancel() }
        reports = []
        watch.detach()
        origin.stop()
        engine.stop()
    }

    private func listen() {
        let watch = watch
        reports = [
            engine.liveResumeClamped.sink { move in
                MainActor.assumeIsolated { watch.moves.append(move) }
            },
            engine.seekEvents.sink { event in
                MainActor.assumeIsolated { watch.note(event) }
            },
        ]
    }
}

/// Follows the picture the player hands out, by its timestamp. The clock alone does not tell: in the
/// recorded cases it ran on while the picture stood. All places are session seconds, which are the
/// source's own seconds here because the made-up stream starts at zero.
@MainActor
final class PictureWatch {
    struct Stand {
        var from: Double
        var to: Double?
        var seconds: Double
        /// How much of it the player itself reported as waiting.
        var waited: Double
        var clockFrom: Double
        var clockTo: Double
    }
    struct Jump {
        var from: Double
        var to: Double
        var behindNewest: Double?
    }
    /// One event of the engine's `seekEvents`. Its "nudge" of a stalled player (a seek to the place it
    /// stands at) goes to Apple's player directly and is not among them.
    struct Seek {
        var event: SeekEvent
        /// `CACurrentMediaTime()` when it came.
        var at: Double
        /// The picture that stood there then.
        var picture: Double?
        /// The event says "programmatic" for a seek of the app and of the engine alike. Only the
        /// engine's own carries no place of departure.
        var cause: String {
            if case .rejected(let reason) = event.outcome { return "\(event.origin.rawValue) (\(reason.rawValue))" }
            return event.origin == .programmatic && event.departure == nil ? "engine" : event.origin.rawValue
        }
    }

    private(set) var stands: [Stand] = []
    private(set) var jumps: [Jump] = []
    private(set) var newItems: [Double] = []
    private(set) var seeks: [Seek] = []
    var moves: [LiveResumeClamp] = []
    /// The first picture at the gap (the last one before it, or a later one if that never showed), and
    /// the end of the newest finished piece at that moment.
    private(set) var reachedGap: (picture: Double, newest: Double?)?
    /// `CACurrentMediaTime()` of the first picture from the end of the gap on.
    private(set) var passedGapAt: Double?
    private(set) var picture: Double?
    private(set) var longestLook = 0.0

    private var item: AVPlayerItem?
    private var output: AVPlayerItemVideoOutput?
    private var itemHasPicture = false
    private var pictureStamp: Double?
    private var pictureAt = 0.0
    private var clockAtPicture = 0.0
    private var waited = 0.0
    private var lastLookAt: Double?
    private var lastItemClock: Double?
    private var lastSessionClock = 0.0

    /// A picture that has not changed for this long counts as standing.
    private static let standSeconds = 0.5

    private let gapStart: Double
    private let gapEnd: Double

    init(gapStart: Double, gapEnd: Double) {
        self.gapStart = gapStart
        self.gapEnd = gapEnd
    }

    func note(_ event: SeekEvent) {
        seeks.append(Seek(event: event, at: CACurrentMediaTime(), picture: picture))
    }

    func look(engine: AetherEngine, host: NativeAVPlayerHost) {
        let now = CACurrentMediaTime()
        let step = lastLookAt.map { now - $0 } ?? 0
        lastLookAt = now
        if picture != nil { longestLook = max(longestLook, step) }
        guard let current = host.avPlayer.currentItem else { return }
        if current !== item { attach(to: current) }

        let shift = engine.liveSessionShiftSeconds + engine.liveItemAxisOffsetSeconds
        let itemClock = host.avPlayer.currentTime().seconds
        guard itemClock.isFinite else { return }
        if itemHasPicture, let before = lastItemClock {
            // Played on in real time, the clock moves at most as far as the time that passed.
            let moved = itemClock - before
            if moved - step > 0.5 || moved < -0.25 {
                let newest = engine.residentLiveRangeSessionSeconds()?.upperBound
                jumps.append(Jump(from: before + shift, to: itemClock + shift,
                                  behindNewest: newest.map { $0 - itemClock - shift }))
            }
        }
        lastItemClock = itemClock
        lastSessionClock = itemClock + shift
        if host.timeControlStatus != .playing { waited += step }

        guard let output else { return }
        let time = output.itemTime(forHostTime: now)
        var shown = CMTime.invalid
        guard time.isNumeric, output.hasNewPixelBuffer(forItemTime: time),
              output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) != nil,
              shown.isNumeric else { return }
        // The same picture handed out again, for example after a seek to where it stands, is no move.
        if itemHasPicture, let pictureStamp, abs(shown.seconds - pictureStamp) < 0.001 { return }
        let place = shown.seconds + shift
        if let picture, now - pictureAt >= Self.standSeconds {
            stands.append(Stand(from: picture, to: place, seconds: now - pictureAt, waited: waited,
                                clockFrom: clockAtPicture, clockTo: lastSessionClock))
        }
        itemHasPicture = true
        pictureStamp = shown.seconds
        picture = place
        pictureAt = now
        clockAtPicture = lastSessionClock
        waited = 0
        if reachedGap == nil, place >= gapStart - 0.1 {
            reachedGap = (place, engine.residentLiveRangeSessionSeconds()?.upperBound)
        }
        if passedGapAt == nil, place >= gapEnd - 0.1 { passedGapAt = now }
    }

    /// Closes a stop that is still going on at the end, with no place where the picture went on.
    func finish() {
        let now = CACurrentMediaTime()
        guard let picture, now - pictureAt >= Self.standSeconds else { return }
        stands.append(Stand(from: picture, to: nil, seconds: now - pictureAt, waited: waited,
                            clockFrom: clockAtPicture, clockTo: lastSessionClock))
    }

    func detach() {
        if let item, let output { item.remove(output) }
        item = nil
        output = nil
    }

    private func attach(to current: AVPlayerItem) {
        detach()
        if let picture { newItems.append(picture) }
        let fresh = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        fresh.suppressesPlayerRendering = false
        current.add(fresh)
        item = current
        output = fresh
        itemHasPicture = false
        lastItemClock = nil
    }
}

/// The release's 42 s FLV fixture, repeated with running timestamps and with one stretch taken out.
enum GappedFLV {
    struct Tag: Sendable {
        var seconds: Double
        var bytes: Data
        /// Codec setup, sent first to every client.
        var isSetup: Bool
        var isKeyframe: Bool
    }

    static let roundSeconds = 42.0

    static func tags(from file: Data, rounds: Int, gapStart: Double, gap: Double) -> [Tag] {
        let once = parse(file)
        var result: [Tag] = []
        for round in 0..<rounds {
            let offset = Double(round) * roundSeconds
            for tag in once {
                if tag.isSetup {
                    if round == 0 { result.append(tag) }
                    continue
                }
                let seconds = tag.seconds + offset
                if seconds >= gapStart, seconds < gapStart + gap { continue }
                var moved = tag
                moved.seconds = seconds
                let milliseconds = UInt32((seconds * 1000).rounded())
                moved.bytes[4] = UInt8((milliseconds >> 16) & 0xFF)
                moved.bytes[5] = UInt8((milliseconds >> 8) & 0xFF)
                moved.bytes[6] = UInt8(milliseconds & 0xFF)
                moved.bytes[7] = UInt8((milliseconds >> 24) & 0xFF)
                result.append(moved)
            }
        }
        return result
    }

    private static func parse(_ file: Data) -> [Tag] {
        let bytes = [UInt8](file)
        var tags: [Tag] = []
        var at = 13 // 9-byte FLV header + 4-byte PreviousTagSize0
        while at + 11 <= bytes.count {
            let size = Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            let end = at + 11 + size + 4
            guard size >= 2, end <= bytes.count else { break }
            let milliseconds = UInt32(bytes[at + 7]) << 24 | UInt32(bytes[at + 4]) << 16
                | UInt32(bytes[at + 5]) << 8 | UInt32(bytes[at + 6])
            let kind = bytes[at] & 0x1F
            // 18 = metadata. Video (9) and AAC (8) carry a packet type in the second byte, 0 = setup.
            let isMedia = kind == 8 || kind == 9
            tags.append(Tag(seconds: Double(milliseconds) / 1000, bytes: Data(bytes[at..<end]),
                            isSetup: !isMedia || bytes[at + 12] == 0,
                            isKeyframe: kind == 9 && bytes[at + 11] >> 4 == 1 && bytes[at + 12] == 1))
            at = end
        }
        return tags
    }
}

/// A live server on 127.0.0.1. The stream's time starts with the first connection and runs on whether
/// or not anyone is connected. A client gets the setup, then `backlog` seconds at once from a keyframe
/// on, then every tag when it is due. In the gap the connection stays open and nothing is sent.
/// `raiseLead(to:)` makes it run further ahead, at twice real time until it is there.
final class GappedLiveOrigin: @unchecked Sendable {
    let port: UInt16
    private let listener: LoopbackListener
    private let tags: [GappedFLV.Tag]
    private let backlog: Double
    private let lock = NSLock()
    private var startedAt: Double?
    private var stopped = false
    private var sockets: [Int32] = []
    private var connectionCount = 0
    private var silence = 0.0
    private var raised: (from: Double, to: Double)?

    init?(tags: [GappedFLV.Tag], backlog: Double) {
        guard let listener = LoopbackListener(backlog: 8) else { return nil }
        self.listener = listener
        self.tags = tags
        self.backlog = backlog
        self.port = listener.port
        listener.start { [self] fd in serve(fd); return true }
    }

    var url: URL { URL(string: "http://127.0.0.1:\(port)/live.flv")! }
    /// Seconds since the first connection, 0 before it.
    var elapsed: Double { lock.withLock { startedAt.map { Self.now() - $0 } ?? 0 } }
    var connections: Int { lock.withLock { connectionCount } }
    /// The longest time between two sends on one connection.
    var longestSilence: Double { lock.withLock { silence } }

    /// Only the first call counts.
    func raiseLead(to lead: Double) {
        lock.withLock { if raised == nil { raised = (Self.now(), lead) } }
    }

    private var lead: Double {
        lock.withLock { raised.map { max(backlog, min($0.to, backlog + Self.now() - $0.from)) } ?? backlog }
    }

    /// As in `LiveLoopbackRecoveryTests`: a socket is only shut down here, and closed by its own thread.
    func stop() {
        lock.withLock {
            stopped = true
            for fd in sockets { _ = shutdown(fd, SHUT_RDWR) }
        }
        listener.stop()
    }

    private func serve(_ fd: Int32) {
        let refused = lock.withLock { () -> Bool in
            if stopped { return true }
            sockets.append(fd)
            return false
        }
        if refused { close(fd); return }
        Thread.detachNewThread { [self] in
            stream(to: fd)
            lock.withLock {
                sockets.removeAll { $0 == fd }
                close(fd)
            }
        }
    }

    private func stream(to fd: Int32) {
        guard Self.readRequest(from: fd) else { return }
        let start = lock.withLock { () -> Double in
            connectionCount += 1
            let start = startedAt ?? Self.now()
            startedAt = start
            return start
        }
        let head = Data("HTTP/1.1 200 OK\r\nContent-Type: video/x-flv\r\nConnection: close\r\n\r\n".utf8)
        // "FLV", version 1, sound and picture, header size 9, then an empty PreviousTagSize.
        let flvHeader = Data([0x46, 0x4C, 0x56, 1, 5, 0, 0, 0, 9, 0, 0, 0, 0])
        let setup = tags.filter(\.isSetup).reduce(into: Data()) { $0.append($1.bytes) }
        guard Self.send(head + flvHeader + setup, to: fd) else { return }

        let media = tags.filter { !$0.isSetup }
        let oldest = Self.now() - start
        var next = media.lastIndex { $0.isKeyframe && $0.seconds <= oldest } ?? 0
        var sentAt = Self.now()
        while next < media.count {
            if lock.withLock({ stopped }) { return }
            let due = Self.now() - start + lead
            var chunk = Data()
            while next < media.count, media[next].seconds <= due {
                chunk.append(media[next].bytes)
                next += 1
            }
            if !chunk.isEmpty {
                let now = Self.now()
                lock.withLock { silence = max(silence, now - sentAt) }
                guard Self.send(chunk, to: fd) else { return }
                sentAt = Self.now()
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
    }

    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

    private static func readRequest(from fd: Int32) -> Bool {
        var request = [UInt8](repeating: 0, count: 4096)
        var got = 0
        while got < request.count {
            let count = request.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + got, $0.count - got, 0) }
            if count <= 0 { return false }
            got += count
            if String(decoding: request[..<got], as: UTF8.self).contains("\r\n\r\n") { return true }
        }
        return false
    }

    private static func send(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let count = Darwin.send(fd, base + written, raw.count - written, 0)
                if count <= 0 { return false }
                written += count
            }
            return true
        }
    }
}
