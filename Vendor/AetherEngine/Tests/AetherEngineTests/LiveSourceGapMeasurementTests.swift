import AVFoundation
import Combine
import Darwin
import Foundation
import Testing
@testable import AetherEngine

/// 2.4.1 T8. A measurement, not a check: how long the picture stands when a live source loses a
/// stretch, whether the engine jumps, and to where, with `rejoinsLiveEdgeAfterStall` on and off.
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
    /// Where the gap starts in the source, on a keyframe, well after the start of playback.
    private nonisolated static let gapStart = 20.0
    /// What the server hands a new client at once, as ours does. The recorded case held 7.4 s.
    private nonisolated static let backlog = 8.0
    /// How long a case goes on after the picture has passed the gap, so that a late jump is seen too.
    private nonisolated static let watchAfterGap = 20.0
    /// The longest a case takes, counted from the first connection. The made-up stream lasts longer.
    private nonisolated static let longestCase = 100.0

    // Four tests and not one with arguments: a cancelled case of a test with arguments is not listed as
    // skipped, the whole test reads as passed (Swift Testing 6.4.3).
    @Test("Source gap 6 s, rejoinsLiveEdgeAfterStall on")
    func sixSecondsRejoinOn() async throws { try await measure(gap: 6, rejoins: true) }

    @Test("Source gap 6 s, rejoinsLiveEdgeAfterStall off")
    func sixSecondsRejoinOff() async throws { try await measure(gap: 6, rejoins: false) }

    @Test("Source gap 8 s, rejoinsLiveEdgeAfterStall on")
    func eightSecondsRejoinOn() async throws { try await measure(gap: 8, rejoins: true) }

    @Test("Source gap 8 s, rejoinsLiveEdgeAfterStall off")
    func eightSecondsRejoinOff() async throws { try await measure(gap: 8, rejoins: false) }

    private func measure(gap: Double, rejoins: Bool) async throws {
        let name = "gap=\(Self.text(gap)) rejoins=\(rejoins)"
        let tags = GappedFLV.tags(from: try LiveLoopbackFLVFixture.data(), rounds: 3,
                                  gapStart: Self.gapStart, gap: gap)
        guard let origin = GappedLiveOrigin(tags: tags, backlog: Self.backlog) else {
            try Self.notMeasured(name, "no local server socket")
        }
        let engine = try AetherEngine()
        defer { origin.stop(); engine.stop() }

        // A load that never returns must not run into the time limit, which would be red.
        let watchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
            origin.stop()
            engine.stop()
        }
        do {
            _ = try await engine.load(url: origin.url, options: Self.fullScreenOptions(rejoins: rejoins))
        } catch {
            watchdog.cancel()
            try Self.notMeasured(name, "the engine did not open the stream: \(error)")
        }
        watchdog.cancel()
        guard engine.videoRoute == .loopback, let host = engine.nativeHost else {
            try Self.notMeasured(name, "not on Apple's player, route=\(engine.videoRoute.rawValue)")
        }

        let watch = PictureWatch()
        let clampReport = engine.liveResumeClamped.sink { move in
            MainActor.assumeIsolated { watch.moves.append(move) }
        }
        defer { clampReport.cancel(); watch.detach() }

        let gapEnd = Self.gapStart + gap
        var passedAt: Double?
        while true {
            watch.look(engine: engine, host: engine.nativeHost ?? host)
            let elapsed = origin.elapsed
            if passedAt == nil, let picture = watch.picture, picture >= gapEnd - 0.1 { passedAt = elapsed }
            if let passedAt, elapsed - passedAt >= Self.watchAfterGap { break }
            if elapsed >= Self.longestCase { break }
            // The gap is over and there has never been a picture: this machine shows none.
            if watch.picture == nil, elapsed >= gapEnd + 30 { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        watch.finish()
        guard watch.picture != nil else {
            try Self.notMeasured(name, "the player handed out no picture, status=\(host.timeControlStatus.rawValue)")
        }
        report(name, gapEnd: gapEnd, passed: passedAt != nil, watch: watch, engine: engine, origin: origin)
    }

    /// The options of our full-screen player for a live channel (`AetherPlaybackController.load`, the
    /// `LoadOptions(` call), with nothing stored in the settings. `suppressDisplayCriteria` is only for
    /// the test, as in `LiveLoopbackRecoveryTests`. Left out: what depends on the TV's display or on
    /// sound formats this stream does not have.
    private static func fullScreenOptions(rejoins: Bool) -> LoadOptions {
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
        options.rejoinsLiveEdgeAfterStall = rejoins
        return options
    }

    private static func notMeasured(_ name: String, _ reason: String) throws -> Never {
        say("NOT MEASURED \(name): \(reason)")
        try Test.cancel("Source gap \(name) not measured on this machine: \(reason)")
    }

    private func report(_ name: String, gapEnd: Double, passed: Bool, watch: PictureWatch,
                        engine: AetherEngine, origin: GappedLiveOrigin) {
        // A stop belongs to the gap when the picture stood somewhere from just before it to its end.
        let atGap = watch.stands.filter { $0.from >= Self.gapStart - 3 && $0.from < gapEnd - 0.1 }
        let stood = atGap.reduce(0) { $0 + $1.seconds }
        let target = engine.liveTargetDurationSeconds.map(Self.text) ?? "none"
        let holdback = engine.nativeVideoSession?.provider?.burstHoldbackSeconds.map(Self.text) ?? "none"
        Self.say("RESULT \(name) pictureStood=\(Self.text(stood)) stops=\(atGap.count) "
            + "from=\(atGap.first.map { Self.text($0.from) } ?? "none") "
            + "to=\(atGap.last?.to.map(Self.text) ?? "none") pictureWentOn=\(passed) "
            + "jumps=\(watch.jumps.count) releaseCatchUps=\(watch.moves.count) newItems=\(watch.newItems.count)")
        Self.say("SETUP \(name) gap=\(Self.text(Self.gapStart))..\(Self.text(gapEnd)) "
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
        for place in watch.newItems { Self.say("NEW-ITEM \(name) lastPicture=\(Self.text(place))") }
    }

    private nonisolated static func text(_ value: Double) -> String { String(format: "%.2f", value) }

    private nonisolated static func say(_ line: String) {
        print("SOURCE-GAP \(line)")
        fflush(nil)
    }
}

/// Follows the picture the player hands out, by its timestamp. The clock alone does not tell: in the
/// recorded cases it ran on while the picture stood. All places are session seconds, which are the
/// source's own seconds here because the made-up stream starts at zero.
@MainActor
private final class PictureWatch {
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

    private(set) var stands: [Stand] = []
    private(set) var jumps: [Jump] = []
    private(set) var newItems: [Double] = []
    var moves: [LiveResumeClamp] = []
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
private enum GappedFLV {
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
private final class GappedLiveOrigin: @unchecked Sendable {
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
            let due = Self.now() - start + backlog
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
