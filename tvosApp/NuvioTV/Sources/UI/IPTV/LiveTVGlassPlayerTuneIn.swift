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
    /// Passthrough tracks: never a speed change; one seek forward right after tune-in (2.4 T110: `jumpPlaceSec`).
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
    /// tvOS only (2.4 T109): 1.05x ends this far from the item's own live edge (`edgeDistanceSec`). Chosen, not
    /// measured: of the four runs that ended in a reconnect (device checks 7 and 8) three stood 0 to 1 s past the edge at
    /// the end and one at most 2 s before it.
    static let CATCH_UP_END_EDGE_SEC: Double = 2
    /// tvOS only (2.4 T111): 1.05x starts at the end limit plus one step of the edge plus this, never under the minimum
    /// (`catchUpStartEdgeSec`). The edge stands still between two pieces, so the distance falls by a whole step before each
    /// one; 1.05x gains only 0.05 s per second, so a start without this room ended just before the next piece (2.75 s with
    /// steps of 3 s, 5 s with 5.3 s). 20 s of 1.05x need 1 s; the look ahead and the step played at 1.05x take the rest.
    static let CATCH_UP_START_ROOM_SEC: Double = 1.5
    static let CATCH_UP_START_MIN_EDGE_SEC: Double = 4 // was the whole start limit (2.4 T109)
    /// tvOS only (2.4 T111): the edge is watched this long after an open before its step counts as known. Gaps of 5.3 s were
    /// seen beside a target duration of 3 s, and a start right after the settle time would have seen no whole gap.
    static let CATCH_UP_EDGE_WATCH_MS: Int64 = 12_000
    /// tvOS only (2.4 T111): looks without a readable edge that a running 1.05x survives (an item change); the third in a
    /// row, 0.5 s after the first, ends it.
    static let CATCH_UP_UNKNOWN_LOOKS = 2
    /// tvOS only (2.4 T109): how often the distance is read while 1.05x runs, in ms.
    static let CATCH_UP_LOOK_MS: Int64 = 250
    /// tvOS only (2.4 T105, device check 7 fault E): what the system player itself must hold before 1.05x starts, in ms.
    /// 2.4 T109: the distance to the live edge decides now; this only keeps a run from starting close to its own end limit.
    /// 2.4 T113: stays; the seven starts of device check 9 had 4 to 6 s, none was refused by it, and it is 1.5 s over the end.
    static let CATCH_UP_START_PLAYER_MS: Int64 = 3_000 // was 6_000: the player mostly holds 4 to 6 s, so it hardly ever ran
    /// tvOS only: 1.05x ends under this, looked at once a second. The player holds 4 to 6 s at either speed (the engine asks
    /// for 4 s, one piece is 2 s). In device check 9 (2.4 T112) a late piece took it to 2.0 to 2.99 s for a moment, and with
    /// 3 s that ended five of seven runs. 3 s protected little: 1.05x plays them out only 0.14 s sooner than 1.0x, 1.5 s
    /// only 0.07 s sooner. 1.5 s is chosen, not measured.
    static let CATCH_UP_STOP_PLAYER_MS: Int64 = 1_500 // was 3_000
    /// tvOS only: the source counts as quiet when the live edge has not grown for one step of it plus this (2.4 T111: was
    /// the target duration plus this; with gaps of 5.3 s at 3 s that ended a healthy run). Read here once a second.
    static let CATCH_UP_QUIET_MARGIN_SEC: Double = 2
    /// tvOS only (2.4 T110): the Dolby jump lands at least this far before the item's own live edge (`jumpOffsetSec`).
    /// Cautious and chosen, not measured; device check 9 settles it.
    static let JUMP_MIN_EDGE_OFFSET_SEC: Double = 5
    /// tvOS only (2.4 T110): how often and how many times the landing is looked for, for the export's line.
    static let JUMP_LOOK_MS: Int64 = 250
    static let JUMP_LOOKS = 40

    /// The live playlist's hold-back in target durations: AetherEngine serves its live playlist with at least this
    /// (`LiveEdgePolicy.holdBackSeconds`; the app's 3 s cushion is never deeper), so the item's live edge sits this far
    /// behind the newest downloaded segment. 2.4.1 T3: since engine 7.86 a source that delivers in bursts is served about
    /// 16 s instead; then this counts too little as downloaded. The rules measure from the live edge, so they decide the same.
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

    /// tvOS only (2.4 T111): one step of the live edge: the larger of the target duration and the growth seen in this open
    /// (`LiveTVGlassEdgeWatch.stepSec`). nil while either is not known: then nothing starts and nothing jumps.
    static func edgeStepSec(targetDurationSec: Double?, seenSec: Double?) -> Double? {
        guard let targetDurationSec, targetDurationSec.isFinite, targetDurationSec > 0, let seenSec else { return nil }
        return max(targetDurationSec, seenSec)
    }

    /// tvOS only (2.4 T111): the distance to the live edge from which 1.05x may start.
    static func catchUpStartEdgeSec(stepSec: Double) -> Double {
        max(CATCH_UP_START_MIN_EDGE_SEC, CATCH_UP_END_EDGE_SEC + stepSec + CATCH_UP_START_ROOM_SEC)
    }

    /// tvOS only (2.4 T111; was 5 s for every channel): how far before the live edge the Dolby jump lands. The distance can
    /// shrink by a whole step right after the landing, and then `CATCH_UP_END_EDGE_SEC` is still left.
    static func jumpOffsetSec(stepSec: Double) -> Double {
        max(JUMP_MIN_EDGE_OFFSET_SEC, CATCH_UP_END_EDGE_SEC + stepSec)
    }

    /// tvOS only: false without an edge or a target duration (the other routes); the player's reserve decides there.
    /// `seenStepSec` nil = not watched long enough, the target duration alone counts.
    static func catchUpSourceIsQuiet(quietMs: Int64?, targetDurationSec: Double?, seenStepSec: Double?) -> Bool {
        guard let quietMs, let stepSec = edgeStepSec(targetDurationSec: targetDurationSec, seenSec: seenStepSec ?? 0) else {
            return false
        }
        return Double(quietMs) >= (stepSec + CATCH_UP_QUIET_MARGIN_SEC) * 1_000
    }

    /// tvOS only (2.4 T109): seconds from the playhead to the item's own live edge, both on the engine's session clock;
    /// negative past the edge, nil when either is not known.
    static func edgeDistanceSec(positionSec: Double, liveEdgeSec: Double?) -> Double? {
        guard positionSec.isFinite, let liveEdgeSec, liveEdgeSec.isFinite else { return nil }
        return liveEdgeSec - positionSec
    }

    /// tvOS only (2.4 T109): why the distance ends a running 1.05x; nil = it may go on. It ends one look early, so the
    /// playhead cannot pass `CATCH_UP_END_EDGE_SEC` between two looks. `unknownLooks`: how many looks in a row saw no edge.
    static func catchUpEdgeStop(edgeDistanceSec: Double?, unknownLooks: Int) -> String? {
        guard let edgeDistanceSec else { return unknownLooks > CATCH_UP_UNKNOWN_LOOKS ? "live edge unknown" : nil }
        let playedUntilNextLook = Double(CATCH_UP_SPEED) * Double(CATCH_UP_LOOK_MS) / 1_000
        return edgeDistanceSec - playedUntilNextLook < CATCH_UP_END_EDGE_SEC ? "near live edge" : nil
    }

    /// Why a PCM catch-up may not start now; nil = it may. Android's rule first, then those of tvOS.
    static func catchUpSpeedStartBlock(
        bufferAheadSec: Int64, edgeDistanceSec: Double?, stepSec: Double?, playerAheadMs: Int64, sourceQuiet: Bool
    ) -> String? {
        if !catchUpSpeedShouldStart(bufferAheadSec: bufferAheadSec) { return "under target" }
        guard let edgeDistanceSec else { return "live edge unknown" }
        guard let stepSec else { return "edge step unknown" }
        if edgeDistanceSec < catchUpStartEdgeSec(stepSec: stepSec) { return "near live edge" }
        if sourceQuiet { return "source quiet" }
        return playerAheadMs < CATCH_UP_START_PLAYER_MS ? "player reserve low" : nil
    }

    /// tvOS only: why a running PCM catch-up must end before its target; nil = it may go on. The downloaded total cannot
    /// say it: it adds the hold-back, so it still read 8 s when the player had played everything.
    static func catchUpSpeedStopReason(
        edgeDistanceSec: Double?, unknownLooks: Int, playerAheadMs: Int64, sourceQuiet: Bool
    ) -> String? {
        if let stop = catchUpEdgeStop(edgeDistanceSec: edgeDistanceSec, unknownLooks: unknownLooks) { return stop }
        if playerAheadMs < CATCH_UP_STOP_PLAYER_MS { return "player reserve low" }
        return sourceQuiet ? "source quiet" : nil
    }

    /// Android `catchUpSpeedFor`: 1.05 while running, exactly 1.0 when not.
    static func catchUpSpeedFor(running: Bool) -> Float {
        running ? CATCH_UP_SPEED : 1.0
    }

    /// tvOS only (2.4 T110; Android's `catchUpSeekTargetMs` counts from the buffered end): where the Dolby jump lands, on
    /// the engine's session clock. nil without a readable edge or step and when it gains under
    /// `CATCH_UP_MIN_SEEK_GAIN_SEC`, so it never goes backward.
    static func jumpPlaceSec(positionSec: Double, liveEdgeSec: Double?, stepSec: Double?) -> Double? {
        guard let left = edgeDistanceSec(positionSec: positionSec, liveEdgeSec: liveEdgeSec), let stepSec else { return nil }
        let gain = left - jumpOffsetSec(stepSec: stepSec)
        return gain >= Double(CATCH_UP_MIN_SEEK_GAIN_SEC) ? positionSec + gain : nil
    }

    /// tvOS only (2.4 T110): why the Dolby jump may not go now; nil = it may.
    static func jumpBlock(
        positionSec: Double, liveEdgeSec: Double?, stepSec: Double?, seekable: Bool, viewerSpeed: Float, sourceQuiet: Bool
    ) -> String? {
        if !seekable { return "not seekable" }
        if viewerSpeed != 1 { return "viewer speed" }
        if edgeDistanceSec(positionSec: positionSec, liveEdgeSec: liveEdgeSec) == nil { return "live edge unknown" }
        if stepSec == nil { return "edge step unknown" }
        if sourceQuiet { return "source quiet" }
        return jumpPlaceSec(positionSec: positionSec, liveEdgeSec: liveEdgeSec, stepSec: stepSec) == nil ? "under gain" : nil
    }

    /// tvOS only (2.4 T110): what can have changed between the decision and the seek; asked right before the seek.
    static func jumpChangedBlock(
        sameItem: Bool, wanted: Bool, passthrough: Bool, paused: Bool, playing: Bool, changing: Bool
    ) -> String? {
        if !sameItem { return "item changed" }
        if !wanted { return "setting turned off" }
        if !passthrough { return "audio changed" }
        if paused { return "paused" }
        if changing { return "channel changing" }
        return playing ? nil : "not playing"
    }

    /// 2.4 T110: the path the catch-up decision uses. `asDolby` is Test Mode's override; it changes this decision only,
    /// never the sound.
    static func decisionPath(_ path: LiveTVGlassAudioPath, asDolby: Bool) -> LiveTVGlassAudioPath {
        asDolby ? .passthrough : path
    }

    /// The export's word for it: `test-mode` is never real Dolby.
    static func dolbyWord(_ path: LiveTVGlassAudioPath, asDolby: Bool) -> String {
        if path == .passthrough { return "yes" }
        return asDolby ? "test-mode" : "no"
    }

    /// 2.4 T110: the one line of a jump. `landed` nil = not seen, with `why`.
    static func jumpLine(
        positionSec: Double, liveEdgeSec: Double?, targetDurationSec: Double?, stepSec: Double?, askedSec: Double,
        landed: (atSec: Double, edgeSec: Double?, tookMs: Int64)?, why: String
    ) -> String {
        func sec(_ value: Double?) -> String { value.map { String(format: "%.2fs", $0) } ?? "-" }
        let head = "at=\(sec(positionSec)) edge=\(sec(liveEdgeSec)) td=\(sec(targetDurationSec)) step=\(sec(stepSec)) "
            + "asked=\(sec(askedSec))"
        guard let landed else { return "\(head) landed=- why=\(why)" }
        let left = edgeDistanceSec(positionSec: landed.atSec, liveEdgeSec: landed.edgeSec)
        return "\(head) landed=\(sec(landed.atSec)) edgeThen=\(sec(landed.edgeSec)) leftThen=\(sec(left)) "
            + "took=\(sec(Double(landed.tookMs) / 1_000))"
    }
}

/// tvOS only (2.4 T105): how long the live edge has not grown, and (2.4 T111) in what steps it grows; asked once a second.
struct LiveTVGlassEdgeWatch {
    private static let GROWTH_SEC = 0.5
    private static let LOOK_SEC = 1.0
    private var edgeSec: Double?
    private var grownAtMs: Int64 = 0
    private var firstSeenAtMs: Int64 = 0
    private var largestStepSec: Double = 0

    mutating func note(edgeSec new: Double?, nowMs: Int64) {
        guard let new, new.isFinite else { return }
        guard let old = edgeSec else {
            edgeSec = new
            grownAtMs = nowMs
            firstSeenAtMs = nowMs
            return
        }
        if new >= old + Self.GROWTH_SEC {
            // What a server sends at once as a channel opens is more than the time since the last piece, and no step.
            let sinceGrowthSec = Double(nowMs - grownAtMs) / 1_000 + Self.LOOK_SEC
            largestStepSec = max(largestStepSec, min(new - old, sinceGrowthSec))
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

    /// The largest step seen since the open; nil until the edge was watched for `CATCH_UP_EDGE_WATCH_MS`.
    func stepSec(nowMs: Int64) -> Double? {
        guard edgeSec != nil, nowMs - firstSeenAtMs >= LiveTVGlassTuneInRules.CATCH_UP_EDGE_WATCH_MS else { return nil }
        return largestStepSec
    }
}

/// tvOS only (2.4 T113): the least the system player held at the looks of one 1.05x run, for the export's end line.
struct LiveTVGlassReserveLow {
    private(set) var lowestMs: Int64?
    /// Looks that read 0: the engine gives 0 for an empty player and for one it cannot read, so it is counted, not written.
    private(set) var unreadLooks = 0

    mutating func note(playerAheadMs: Int64) {
        guard playerAheadMs > 0 else {
            unreadLooks += 1
            return
        }
        lowestMs = min(lowestMs ?? playerAheadMs, playerAheadMs)
    }

    /// Rounded down as `player=` is, so a reserve under the limit of 1.5 s never reads `1.5s`.
    var text: String {
        let lowest = lowestMs.map { "\($0 / 1_000).\($0 % 1_000 / 100)s" } ?? "-"
        return "lowest=\(lowest)" + (unreadLooks > 0 ? " unread=\(unreadLooks)" : "")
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
    /// 2.4 T105: 1.05x was ended by a small reserve, a quiet source, the stream's end or (2.4 T109) the live edge; it
    /// stays off for this tune-in, a reconnect included.
    var catchUpSpeedOff = false
    /// 2.4 T105: the live edge since this device's last open.
    var edgeWatch = LiveTVGlassEdgeWatch()
    /// 2.4 T111: looks in a row in which a running 1.05x saw no edge.
    var unknownEdgeLooks = 0
    var fast = false
    /// The load generation the 1.05x catch-up started on (Android `fastPlayer`); another one runs at the viewer's speed.
    var fastLoadGeneration: UInt64?
    var fastStartAheadSec: Int64 = 0
    var fastStartedAtMs: Int64 = 0
    /// 2.4 T113: the player's lowest reserve in the running (or last) 1.05x run; new with each run (`fastStarted`).
    var reserveLow = LiveTVGlassReserveLow()
    /// 2.4 T110: the Dolby jump was asked for in this tune-in; there is no second one, a reconnect included.
    var jumped = false
    /// The clock right after the engine's seek came back (nil = still under way), and how long that took.
    var jumpReturnSec: Double?
    var jumpTookMs: Int64 = 0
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

    /// 2.4 T113: a 1.05x run starts; its first look is the one that let it start.
    func fastStarted(aheadSec: Int64, playerAheadMs: Int64, loadGeneration: UInt64, nowMs: Int64) {
        fast = true
        fastLoadGeneration = loadGeneration
        fastStartAheadSec = aheadSec
        fastStartedAtMs = nowMs
        reserveLow = LiveTVGlassReserveLow()
        reserveLow.note(playerAheadMs: playerAheadMs)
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
        jumped = false
        jumpReturnSec = nil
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
