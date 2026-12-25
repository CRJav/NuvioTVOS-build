import Foundation

// 2.3 T9: "Catch up after tune-in" and the live open sids (Android build 8 items 4 and 5, queue #162).
// Above `PURE END`: ports of Android's pure logic, stdlib only but `NSLock` (run locally, C0007, with an NSLock stub).
// The player glue is `liveTVGlassTuneInStep` in PlayerViewModel. 2.4 T11: "Rejoin after a cold start" keeps its state
// and own-open log in `LiveTVGlassTuneInRuntime` here; its rules are `LiveTVGlassRejoin.swift`. The runtime's clock
// reads (`noteOwnOpen()`, `nowUptimeMs`) sit below `PURE END`: a local run stubs them.

/// Android `C/LiveTuneIn.kt:11-18` `LiveAudioPath`: how a live audio track reaches the speakers.
enum LiveTVGlassAudioPath {
    /// Decoded to PCM: a playback-speed change works.
    case pcm
    /// A Dolby track sent as a bitstream (tvOS: AetherEngine `.streamCopy` of AC-3 or E-AC-3): it never changes speed.
    case passthrough
}

/// Android `CatchUpMethod`: what "Catch up after tune-in" does for one tune-in.
enum LiveTVGlassCatchUpMethod {
    case off
    /// PCM tracks: 1.05x until the buffer ahead is under `CATCH_UP_TARGET_SEC`, then the viewer's speed.
    case speed
    /// Passthrough tracks: never a speed change; one seek forward right after tune-in.
    case seek
}

/// Android `CatchUpSample`: what the catch-up decision does with one buffer sample.
enum LiveTVGlassCatchUpSample {
    case start
    case keepChecking
    case giveUp
    case skipPaused
}

/// Android `C/LiveTuneIn.kt` `object LiveTuneIn` (the constants catch-up uses) and its catch-up functions.
enum LiveTVGlassTuneInRules {
    /// Buffer ahead the catch-up aims for, in seconds.
    static let CATCH_UP_TARGET_SEC: Int64 = 8
    /// Speed while catching up on a PCM track.
    static let CATCH_UP_SPEED: Float = 1.05
    /// A seek is worth making only when it removes at least this much.
    static let CATCH_UP_MIN_SEEK_GAIN_SEC: Int64 = 2
    /// After the first frame the buffer is still filling; the decision waits this long, in ms.
    static let SETTLE_MS: Int64 = 4_000
    /// The catch-up decision re-reads the buffer this long after the settle point before it gives up, in ms.
    static let CATCH_UP_WINDOW_MS: Int64 = 30_000
    /// A catch-up on PCM that has not finished after this long is ended, in ms.
    static let CATCH_UP_MAX_MS: Int64 = 10 * 60_000
    /// tvOS only (2.4 T105, device check 7 fault E): what the system player itself must hold before 1.05x starts, in ms.
    /// The channel of the check has regular source gaps of 5.3 s; its failed runs started with 4 and 5 s. The player
    /// holds 4 to 6 s and was never seen over 6.7 s, so a higher limit would mean never.
    static let CATCH_UP_START_PLAYER_MS: Int64 = 6_000
    /// tvOS only: 1.05x ends under this. Channels that deliver steadily were never seen under 3.5 s, so the normal
    /// up and down between two pieces does not end it.
    static let CATCH_UP_STOP_PLAYER_MS: Int64 = 3_000
    /// tvOS only: the source counts as quiet when the live edge has not grown for the target duration plus this. On a
    /// steady channel the player sees new pieces at least once per target duration, read here once a second.
    static let CATCH_UP_QUIET_MARGIN_SEC: Double = 2
    /// Android `P/PlayerLiveTuneIn.kt` `SEEK_RESULT_LOG_DELAY_MS`: the seek's result line comes this long after it.
    static let SEEK_RESULT_LOG_DELAY_MS: Int64 = 2_000

    /// The live playlist's hold-back in target durations: AetherEngine serves its live playlist with at least this
    /// (`LiveEdgePolicy.holdBackSeconds`; the app's 3 s cushion is never deeper), so the item's live edge sits this far
    /// behind the newest downloaded segment.
    static let HOLD_BACK_TARGET_DURATIONS: Double = 3

    /// 2.4 T80 (device check 5 new fault 7): Android's `bufferedPosition - currentPosition` counts everything downloaded.
    /// On AetherEngine's live route `bufferedPosition` is only what AVPlayer holds (about 4 s), under the 8 s target for
    /// good; the rest waits in the engine's segment cache. Its end is the item's live edge plus the hold-back. With no
    /// edge or target duration (the other routes, or before the first playlist) the player's own reading stands.
    static func downloadedAheadMs(
        playerAheadMs: Int64,
        positionSec: Double,
        liveEdgeSec: Double?,
        targetDurationSec: Double?
    ) -> Int64 {
        guard positionSec.isFinite, let liveEdgeSec, liveEdgeSec.isFinite,
              let targetDurationSec, targetDurationSec.isFinite, targetDurationSec > 0 else { return playerAheadMs }
        let ahead = liveEdgeSec + HOLD_BACK_TARGET_DURATIONS * targetDurationSec - positionSec
        return max(playerAheadMs, Int64((ahead * 1_000).rounded()))
    }

    /// Device check 6, 106-6 (a): AetherEngine also copies AAC, FLAC and ALAC unchanged into its stream (`.streamCopy`),
    /// but the system decodes those to PCM, so a speed change works. Only Dolby is passed through; DTS and TrueHD are
    /// never copied. A copied track whose codec is not known counts as Dolby, so its speed is left alone.
    static func audioPath(copiedUnchanged: Bool, codec: String?) -> LiveTVGlassAudioPath {
        guard copiedUnchanged else { return .pcm }
        switch codec?.lowercased() {
        case nil, "", "ac3", "eac3": return .passthrough
        default: return .pcm
        }
    }

    /// Android `catchUpMethodFor`: `enabled` is the setting, `path` the selected audio track's path.
    static func catchUpMethodFor(enabled: Bool, path: LiveTVGlassAudioPath) -> LiveTVGlassCatchUpMethod {
        if !enabled { return .off }
        if path == .passthrough { return .seek }
        return .speed
    }

    /// Android `catchUpSpeedShouldStart`: only with at least the target buffered.
    static func catchUpSpeedShouldStart(bufferAheadSec: Int64) -> Bool {
        bufferAheadSec >= CATCH_UP_TARGET_SEC
    }

    /// Android `catchUpSampleStep`: a qualifying sample starts at once; otherwise keep checking until the window
    /// has passed. A viewer who paused since this device's last open chose to be behind: nothing starts.
    static func catchUpSampleStep(
        startsNow: Bool,
        sinceWindowStartMs: Int64,
        pausedSinceOpen: Bool = false
    ) -> LiveTVGlassCatchUpSample {
        if pausedSinceOpen { return .skipPaused }
        if startsNow { return .start }
        if sinceWindowStartMs < CATCH_UP_WINDOW_MS { return .keepChecking }
        return .giveUp
    }

    /// Android `catchUpSpeedIsDone`: a running PCM catch-up is finished under the target.
    static func catchUpSpeedIsDone(bufferAheadSec: Int64) -> Bool {
        bufferAheadSec < CATCH_UP_TARGET_SEC
    }

    /// tvOS only: false without an edge or a target duration (the other routes); the player's reserve decides there.
    static func catchUpSourceIsQuiet(quietMs: Int64?, targetDurationSec: Double?) -> Bool {
        guard let quietMs, let targetDurationSec, targetDurationSec.isFinite, targetDurationSec > 0 else { return false }
        return Double(quietMs) >= (targetDurationSec + CATCH_UP_QUIET_MARGIN_SEC) * 1_000
    }

    /// Why a PCM catch-up may not start now; nil = it may. Android's rule first, then the two of tvOS.
    static func catchUpSpeedStartBlock(bufferAheadSec: Int64, playerAheadMs: Int64, sourceQuiet: Bool) -> String? {
        if !catchUpSpeedShouldStart(bufferAheadSec: bufferAheadSec) { return "under target" }
        if sourceQuiet { return "source quiet" }
        return playerAheadMs < CATCH_UP_START_PLAYER_MS ? "player reserve low" : nil
    }

    /// tvOS only: why a running PCM catch-up must end before its target; nil = it may go on. The downloaded total cannot
    /// say it: it adds the hold-back, so it still read 8 s when the player had played everything.
    static func catchUpSpeedStopReason(playerAheadMs: Int64, sourceQuiet: Bool) -> String? {
        if playerAheadMs < CATCH_UP_STOP_PLAYER_MS { return "player reserve low" }
        return sourceQuiet ? "source quiet" : nil
    }

    /// Android `catchUpSpeedFor`: 1.05 while running, exactly 1.0 when not.
    static func catchUpSpeedFor(running: Bool) -> Float {
        running ? CATCH_UP_SPEED : 1.0
    }

    /// Android `catchUpSeekTargetMs`: the buffered end minus the target, or nil when that gains under
    /// `CATCH_UP_MIN_SEEK_GAIN_SEC` (or the buffer is not ahead of the position at all).
    static func catchUpSeekTargetMs(positionMs: Int64, bufferedPositionMs: Int64) -> Int64? {
        if positionMs < 0 || bufferedPositionMs <= positionMs { return nil }
        let target = bufferedPositionMs - CATCH_UP_TARGET_SEC * 1_000
        let gainMs = target - positionMs
        return gainMs >= CATCH_UP_MIN_SEEK_GAIN_SEC * 1_000 ? target : nil
    }
}

/// tvOS only (2.4 T105): how long the live edge has not grown, asked once a second.
struct LiveTVGlassEdgeWatch {
    private static let GROWTH_SEC = 0.5
    private var edgeSec: Double?
    private var grownAtMs: Int64 = 0

    mutating func note(edgeSec new: Double?, nowMs: Int64) {
        guard let new, new.isFinite else { return }
        guard let old = edgeSec else {
            edgeSec = new
            grownAtMs = nowMs
            return
        }
        if new >= old + Self.GROWTH_SEC {
            edgeSec = new
            grownAtMs = nowMs
        } else if new <= old - Self.GROWTH_SEC {
            // A fresh item can report an earlier edge: count on from there, but nothing new was delivered.
            edgeSec = new
        }
    }

    /// nil = no edge seen since the open.
    func quietMs(nowMs: Int64) -> Int64? {
        edgeSec == nil ? nil : max(0, nowMs - grownAtMs)
    }
}

/// Android `P/PlayerLiveTuneIn.kt:75-170` `LiveTuneInRuntime`: the catch-up fields, and (2.4 T11) the rejoin state and
/// the own-open log. Per tune-in; touched on the main actor only, except the own opens, which are lock-guarded. A
/// "player" is one load generation of the session coordinator (Android: one ExoPlayer instance).
final class LiveTVGlassTuneInRuntime {
    /// The backup coordinator's generation this state is for (a channel asked for, or a backup switch).
    var generation = -1
    var readySinceMs: Int64 = 0
    var catchUpDone = false
    /// 2.4 T105: 1.05x was ended by a small reserve, a quiet source or the stream's end; it stays off for this tune-in,
    /// a reconnect included.
    var catchUpSpeedOff = false
    /// 2.4 T105: the live edge since this device's last open.
    var edgeWatch = LiveTVGlassEdgeWatch()
    var fast = false
    /// The load generation the 1.05x catch-up started on (Android `fastPlayer`); another one runs at the viewer's speed.
    var fastLoadGeneration: UInt64?
    var fastStartAheadSec: Int64 = 0
    var fastStartedAtMs: Int64 = 0
    var seekResultLogAtMs: Int64 = 0
    var seekStartSec: Int64 = 0
    var seekTargetSec: Int64 = 0
    var seekable = false
    /// The viewer paused since this device's last open; a catch-up start stays off until the next open.
    var pausedSinceOpen = false
    /// The load generation at the last tick (Android `lastPlayer`), to see an open.
    var lastLoadGeneration: UInt64?
    /// When the catch-up window opened (0 = not yet); it re-opens after a rebuilt player.
    var catchUpWindowStartMs: Int64 = 0

    // 2.4 T11: the rejoin watch (Android `:79-120`).
    var rejoinDone = false
    var rejoinResolved = false
    /// 2.4 T93: names this tune-in in `LiveTVGlassRejoinLast`.
    var rejoinTuneIn = UUID()
    /// Uptime (ms) this tune-in was first seen: the watch's fast 10 s polling lasts 3 minutes from here.
    var generationSeenAtMs: Int64 = 0
    /// Every address this device had during the tune-in (sampled at each open and each poll); the IP rule's own set.
    var ownAddressUnion: Set<String> = []
    /// The watch idled for a low buffer at the last tick (hysteresis); a reopen is running; the guard line was logged.
    var rejoinWasLow = false
    var reopenRunning = false
    var rejoinGuardLogged = false
    /// The Dispatcharr channel uuid for this tune-in, and when a failed provider limit read may be tried again (uptime ms).
    var rejoinUuid: String?
    var rejoinLimitRetryAtMs: Int64 = 0
    /// Uptime (ms) of the last client read (nil = none yet), the last logged state, the cached limit.
    var rejoinLastPollMs: Int64?
    var rejoinLastLogged: String?
    var rejoinLimit: Int?

    /// Every time this device opened the channel's stream, epoch seconds, and each one's uptime (ms), same order: the
    /// uptime ages an open, the epoch value only compares with `connected_at`. Guarded by `ownOpensLock`.
    private var ownOpensEpochSec: [Double] = []
    private var ownOpensUptimeMs: [Int64] = []
    private let ownOpensLock = NSLock()

    /// Android `noteOwnOpen`: an open of this device's stream at `epochSec` / `uptimeMs`. Dropped when within
    /// `MIN_OWN_OPEN_GAP_SEC` of a noted one (the same open noted from two places); the oldest go past `MAX_OWN_OPENS`.
    /// tvOS: compared with every noted open, not only the last, so an adopted preview's earlier open is kept.
    func noteOwnOpen(epochSec: Double, uptimeMs: Int64) {
        ownOpensLock.lock()
        defer { ownOpensLock.unlock() }
        if ownOpensEpochSec.contains(where: { abs(epochSec - $0) < LiveTVGlassRejoin.MIN_OWN_OPEN_GAP_SEC }) { return }
        ownOpensEpochSec.append(epochSec)
        ownOpensUptimeMs.append(uptimeMs)
        if ownOpensEpochSec.count > LiveTVGlassRejoin.MAX_OWN_OPENS {
            ownOpensEpochSec.removeFirst()
            ownOpensUptimeMs.removeFirst()
        }
    }

    /// Android `ownOpensWithAges`: the own opens (epoch seconds) with each one's age in seconds at `nowUptimeMs`; an
    /// open noted after that sample has a negative age.
    func ownOpensWithAges(nowUptimeMs: Int64) -> (opens: [Double], ages: [Double]) {
        ownOpensLock.lock()
        defer { ownOpensLock.unlock() }
        return (ownOpensEpochSec, ownOpensUptimeMs.map { Double(nowUptimeMs - $0) / 1_000 })
    }

    /// Android `openedNow`: a new open of this device's stream is noted, and ends a pause's effect.
    func openedNow() {
        noteOwnOpen()
        pausedSinceOpen = false
        edgeWatch = LiveTVGlassEdgeWatch()
    }

    func resetFor(_ newGeneration: Int) {
        generation = newGeneration
        generationSeenAtMs = LiveTVGlassTuneInRuntime.nowUptimeMs
        readySinceMs = 0
        rejoinDone = false
        rejoinResolved = false
        rejoinTuneIn = UUID()
        catchUpDone = false
        catchUpSpeedOff = false
        edgeWatch = LiveTVGlassEdgeWatch()
        fast = false
        seekResultLogAtMs = 0
        ownOpensLock.lock()
        ownOpensEpochSec.removeAll()
        ownOpensUptimeMs.removeAll()
        ownOpensLock.unlock()
        noteOwnOpen() // the tune-in is an open
        lastLoadGeneration = nil
        catchUpWindowStartMs = 0
        rejoinLastPollMs = nil
        rejoinLastLogged = nil
        rejoinLimit = nil
        rejoinUuid = nil
        rejoinLimitRetryAtMs = 0
        rejoinWasLow = false
        rejoinGuardLogged = false
        pausedSinceOpen = false
        ownAddressUnion.removeAll()
    }
}

/// Android `P/LiveOpenSids.kt` (queue #162): the two request headers a live channel stream sends so Dispatcharr can
/// tell which earlier stream of this app to let go of when a channel open is refused.
///
/// - `X-NH-Sid`: 32 lowercase hex characters, new for every stream open (a channel open or change), the same for
///   every retry or reconnect of that open.
/// - `X-NH-Replaces`: up to `MAX_REPLACES` earlier sids of this app, newest first; left out when there are none.
///
/// Memory only. One list for the whole app (`shared`): the full-screen player and the guide preview both use it.
final class LiveTVGlassOpenSids {
    static let HEADER_SID = "X-NH-Sid"
    static let HEADER_REPLACES = "X-NH-Replaces"
    static let MAX_REPLACES = 4

    /// The one list the whole app uses.
    static let shared = LiveTVGlassOpenSids()

    private let newSid: () -> String
    private let lock = NSLock()
    private var current: String?
    private var earlier: [String] = []
    private var background: String?

    init(newSid: @escaping () -> String = LiveTVGlassOpenSids.randomSid) {
        self.newSid = newSid
    }

    /// Whether `name` is one of these headers (an old open's are dropped before new ones are merged in).
    static func isSidHeader(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower == HEADER_SID.lowercased() || lower == HEADER_REPLACES.lowercased()
    }

    /// `headers` with any earlier `X-NH-*` keys removed and `sidHeaders` merged in.
    static func merged(_ headers: [String: String], with sidHeaders: [String: String]) -> [String: String] {
        var out = headers.filter { !isSidHeader($0.key) }
        for (key, value) in sidHeaders { out[key] = value }
        return out
    }

    /// The headers for the current open; the sid is created on first use after `beginNewOpen`.
    func headers() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return headersLocked()
    }

    /// A new channel open or change: the current sid becomes the newest earlier one.
    func beginNewOpen() {
        lock.lock()
        defer { lock.unlock() }
        beginNewOpenLocked()
    }

    /// `beginNewOpen` then `headers`: the fixed headers of one new open, read once by the caller.
    func nextOpenHeaders() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        beginNewOpenLocked()
        return headersLocked()
    }

    /// The headers of an open the viewer did not ask for (the guide's automatic probe): a sid of its own and NO
    /// `X-NH-Replaces`, so a refused probe open stops nothing. The sid is remembered as the newest earlier one, so
    /// the viewer's next open names it; only the latest background sid is kept. The current open is not touched.
    func backgroundOpenHeaders() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        if let background { earlier.removeAll { $0 == background } }
        let sid = newSid()
        background = sid
        earlier.insert(sid, at: 0)
        while earlier.count > Self.MAX_REPLACES { earlier.removeLast() }
        return [Self.HEADER_SID: sid]
    }

    private func headersLocked() -> [String: String] {
        let sid: String
        if let current {
            sid = current
        } else {
            sid = newSid()
            current = sid
        }
        var out = [Self.HEADER_SID: sid]
        if !earlier.isEmpty { out[Self.HEADER_REPLACES] = earlier.joined(separator: ",") }
        return out
    }

    private func beginNewOpenLocked() {
        if let current { earlier.insert(current, at: 0) }
        current = nil
        while earlier.count > Self.MAX_REPLACES { earlier.removeLast() }
    }

    /// 16 random bytes as 32 lowercase hex characters.
    static func randomSid() -> String {
        var generator = SystemRandomNumberGenerator()
        var out = ""
        for _ in 0..<16 {
            let byte = UInt8.random(in: 0...255, using: &generator)
            let hex = String(byte, radix: 16)
            out += hex.count == 1 ? "0" + hex : hex
        }
        return out
    }
}

// PURE END

/// 2.4 T11: the runtime's clock reads (Android `System.currentTimeMillis`, `SystemClock.elapsedRealtime`).
extension LiveTVGlassTuneInRuntime {
    /// The uptime clock the tune-in step uses (`PlayerViewModel.liveTVGlassNowMs`).
    static var nowUptimeMs: Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1_000) }

    /// An open of this device's stream now.
    func noteOwnOpen() {
        noteOwnOpen(epochSec: Date().timeIntervalSince1970, uptimeMs: Self.nowUptimeMs)
    }

    /// An open that happened at `startedAt` (an adopted preview session's): its uptime is set back by the same amount.
    func noteOwnOpen(startedAt: Date) {
        let now = Date()
        let backMs = Int64((now.timeIntervalSince(startedAt) * 1_000).rounded())
        noteOwnOpen(epochSec: startedAt.timeIntervalSince1970, uptimeMs: Self.nowUptimeMs - backMs)
    }
}
