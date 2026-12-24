import Foundation

// 2.4 T11: "Rejoin after a cold start" (Android build 9 item 4; R2.4-006): the rejoin watch and one reopen.
// Above `PURE END`: ports of Android's pure logic (`C/LiveTuneIn.kt:59-120,163-280`, `C/RejoinReopen.kt`), stdlib only
// (run locally, C0007). Below it: the interface address read (getifaddrs) and the timeout race. The player glue is
// `liveTVGlassRejoinWatchTick` / `startLiveTVGlassRejoinCheck` in PlayerViewModel.

/// Android `RejoinDecision`: what the rejoin check decided, with the reason when it did not. The raw value is Android's name (logs).
enum LiveTVGlassRejoinDecision: String {
    case rejoin = "REJOIN"
    case skipSettingOff = "SKIP_SETTING_OFF"
    case skipAlreadyDone = "SKIP_ALREADY_DONE"
    case skipBufferSmall = "SKIP_BUFFER_SMALL"
    case skipOneStreamProvider = "SKIP_ONE_STREAM_PROVIDER"
    /// An Xtream provider whose limit could not be read (failed or timed out): only an M3U provider's limit may be unknown.
    case skipLimitUnreadable = "SKIP_LIMIT_UNREADABLE"
    case skipClientsUnknown = "SKIP_CLIENTS_UNKNOWN"
    case skipNoOtherClient = "SKIP_NO_OTHER_CLIENT"
}

/// Android `RejoinWatchStep`: what the rejoin watch does at one tick.
enum LiveTVGlassRejoinWatchStep {
    case wait
    case poll
    case bufferLow
    case pausedByUser
}

/// Android `ReopenOutcome`: how one reopen of the stream ended.
enum LiveTVGlassReopenOutcome: String {
    /// A picture is back.
    case picture = "PICTURE"
    /// The provider or Dispatcharr refused (no URL, an error, no picture in time): the one retry applies.
    case refused = "REFUSED"
    /// Something else took the player over meanwhile (a Sources pick, a channel change, Home, the setting turned off):
    /// the rejoin ends at once, with no retry and nothing further stopped or opened.
    case abandoned = "ABANDONED"
}

/// Android `RejoinRule`: which rule told this device's own connections from others'.
enum LiveTVGlassRejoinRule: String {
    case ip = "IP"
    case time = "TIME"
}

/// Android `RejoinClientSplit`: the channel's clients split; `own` are this device's connections, `other` are not.
struct LiveTVGlassRejoinClientSplit: Equatable {
    let own: Int
    let other: Int
    var rule: LiveTVGlassRejoinRule = .time
}

/// 2.4 T93: one thing Rejoin did, for the export's `lastRejoin`. Numbers and fixed words only, so no address, channel or
/// client can get in.
enum LiveTVGlassRejoinNote {
    case idle(aheadSec: Int64, needSec: Int64)
    case paused
    /// `clients`, `own`, `other` nil = not read or not told apart; `rule` nil = no rule applied.
    case decision(
        LiveTVGlassRejoinDecision, rule: LiveTVGlassRejoinRule?, aheadSec: Int64, needSec: Int64, clients: Int?, own: Int?, other: Int?
    )
    case playbackChanged
    case reopening(retry: Bool)
    case reopened(LiveTVGlassReopenOutcome)

    /// Which of the export's three lines this replaces: the watch, the decision or the reopen.
    var line: Int {
        switch self {
        case .idle, .paused: return 0
        case .decision: return 1
        case .playbackChanged, .reopening, .reopened: return 2
        }
    }

    var text: String {
        switch self {
        case .idle(let ahead, let need):
            return "watch=idle ahead=\(ahead)s need=over \(need)s"
        case .paused:
            return "watch=suspended reason=viewer paused"
        case .decision(let decision, let rule, let ahead, let need, let clients, let own, let other):
            let count = { (value: Int?) in value.map(String.init) ?? "unreadable" }
            return "decision=\(decision.rawValue) rule=\(rule?.rawValue.lowercased() ?? "unknown") ahead=\(ahead)s need=over \(need)s"
                + " clients=\(count(clients)) ownClients=\(count(own)) otherClients=\(count(other))"
        case .playbackChanged:
            return "reopen=not started reason=playback changed"
        case .reopening(let retry):
            return "reopen=\(retry ? "retry" : "attempt")"
        case .reopened(let outcome):
            return "reopen=done outcome=\(outcome.rawValue)"
        }
    }
}

/// 2.4 T93: the last tune-in's Rejoin lines, apart from the 120-line log (device check 6: a preview pushed them out). At
/// most three, each the newest of its kind; the first note of another tune-in drops the old ones. Memory only.
final class LiveTVGlassRejoinLast: @unchecked Sendable {
    static let shared = LiveTVGlassRejoinLast()

    private let lock = NSLock()
    private var tuneIn: UUID?
    private var lines: [Int: (at: Date, text: String)] = [:]

    func note(_ note: LiveTVGlassRejoinNote, tuneIn: UUID, at: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        if self.tuneIn != tuneIn {
            self.tuneIn = tuneIn
            lines.removeAll()
        }
        lines[note.line] = (at, note.text)
    }

    func exportLines() -> [(at: Date, text: String)] {
        lock.lock()
        defer { lock.unlock() }
        return lines.sorted { $0.key < $1.key }.map { $0.value }
    }
}

/// Android `RejoinReopenSteps`: the player-side steps of the reopen loop, so the loop's rules can be run without a player.
@MainActor
protocol LiveTVGlassRejoinReopenSteps: AnyObject {
    /// True when the rejoin must not touch the player any more (generation moved on, task cancelled, background, paused, setting off).
    func abandoned() -> Bool
    /// Marks the coming stop and open as app-initiated; `retry` on the second pass.
    func markAppInitiated(retry: Bool)
    /// Stops the stream (closes the connection).
    func stopStream()
    /// The break between closing and reopening.
    func breakDelay() async
    /// Resolves the URL and opens the channel, then waits for a picture. Must itself check `abandoned()` right before the
    /// open and while waiting, and answer `.abandoned` without opening when it is true.
    func openAndWait() async -> LiveTVGlassReopenOutcome
}

/// Android `object LiveTuneIn` (the rejoin constants), `P/PlayerLiveTuneIn.kt:65-70` (the player's), and the rejoin functions.
enum LiveTVGlassRejoin {
    /// Rejoin only when the player started with more than this much buffered, in seconds.
    static let REJOIN_MIN_BUFFER_SEC: Int64 = 15
    /// 2.4 T93 (tvOS only): the least a reopen must be able to gain, in seconds. A source that delivers in lumps moves the
    /// reading by up to this much with nothing gained (device check 6: 13.9 to 19.6 s within one 6 s lump), and the reopen
    /// costs a break of 2 s and more.
    static let REJOIN_MIN_GAIN_SEC: Int64 = 6
    /// The pause between closing the stream and reopening it, in ms.
    static let REJOIN_BREAK_MS: Int64 = 2_000
    /// Dispatcharr clients on the channel (this one included) needed before a rejoin helps: someone else holds it.
    static let REJOIN_MIN_CLIENTS = 2
    /// The watch reads the clients every `REJOIN_POLL_MS` for this long after a tune-in, then every `REJOIN_SLOW_POLL_MS`, in ms.
    static let REJOIN_FAST_POLL_WINDOW_MS: Int64 = 180_000
    static let REJOIN_POLL_MS: Int64 = 10_000
    static let REJOIN_SLOW_POLL_MS: Int64 = 30_000
    /// A client connecting up to this many seconds before one of this device's own opens counts as own.
    static let OWN_OPEN_BEFORE_SEC = 10.0
    /// A client connecting up to this many seconds after one of this device's own opens counts as own.
    static let OWN_OPEN_AFTER_SEC = 20.0
    /// IP rule: the tight band around an own open, seconds before and after (only while the open is younger than the maximum).
    static let OWN_OPEN_TIGHT_BEFORE_SEC = 2.0
    static let OWN_OPEN_TIGHT_AFTER_SEC = 3.0
    /// IP rule: an own open's tight band hides other clients only while that open is younger than this many seconds
    /// (Android basis: MEASURED 2026-11-24 on a Shield 2, a reconnect listed two clients of one device for ~2 s).
    static let OWN_OPEN_TIGHT_MAX_AGE_SEC = 20.0
    /// Once the watch idles for a low buffer, it resumes only above the minimum plus this.
    static let REJOIN_RESUME_HYSTERESIS_SEC: Int64 = 2
    /// `P/PlayerLiveTuneIn.kt:65-70`: the reopen's picture wait, a client read's cap, the own-open log's size and
    /// dedup gap, and when a failed provider limit read may be tried again.
    static let REOPEN_FIRST_FRAME_WAIT_MS: Int64 = 20_000
    static let CLIENT_READ_TIMEOUT_MS: Int64 = 5_000
    static let MAX_OWN_OPENS = 100
    static let MIN_OWN_OPEN_GAP_SEC = 2.0
    static let LIMIT_READ_RETRY_MS: Int64 = 60_000

    /// 2.4 T93 (review 14, 1): a rejoin needs more than this ahead. AetherEngine starts a reopened stream at least its
    /// hold-back (3 target durations) behind the newest segment, so only what lies beyond that can be gained. Never under
    /// Android's 15 s: with a 3 s target duration it is 15, with 5 s it is 21. No target duration: 15.
    static func rejoinMinAheadSec(targetDurationSec: Double?) -> Int64 {
        guard let targetDurationSec, targetDurationSec.isFinite, targetDurationSec > 0 else { return REJOIN_MIN_BUFFER_SEC }
        let holdBack = Int64((LiveTVGlassTuneInRules.HOLD_BACK_TARGET_DURATIONS * targetDurationSec).rounded(.up))
        return max(REJOIN_MIN_BUFFER_SEC, holdBack + REJOIN_MIN_GAIN_SEC)
    }

    /// Android `rejoinDecision`: reopen the stream once so it starts about 5 s behind. `clientCount` nil = unreadable;
    /// `providerMaxConnections` nil = unknown. `minAheadSec`: `rejoinMinAheadSec` (2.4 T93).
    static func rejoinDecision(
        enabled: Bool,
        alreadyRejoinedThisTune: Bool,
        bufferAheadSec: Int64,
        clientCount: Int?,
        providerMaxConnections: Int?,
        limitMustBeKnown: Bool = false,
        minAheadSec: Int64 = REJOIN_MIN_BUFFER_SEC
    ) -> LiveTVGlassRejoinDecision {
        if !enabled { return .skipSettingOff }
        if alreadyRejoinedThisTune { return .skipAlreadyDone }
        if bufferAheadSec <= minAheadSec { return .skipBufferSmall }
        if let max = providerMaxConnections, max <= 1 { return .skipOneStreamProvider }
        if providerMaxConnections == nil && limitMustBeKnown { return .skipLimitUnreadable }
        guard let clientCount else { return .skipClientsUnknown }
        if clientCount < REJOIN_MIN_CLIENTS { return .skipNoOtherClient }
        return .rejoin
    }

    /// Android `rejoinWatchDecision`: the decision with the clients as Dispatcharr lists them (see `rejoinSplitClients`).
    static func rejoinWatchDecision(
        enabled: Bool,
        alreadyRejoinedThisTune: Bool,
        bufferAheadSec: Int64,
        connectedAtEpochSec: [Double?]?,
        ownOpensEpochSec: [Double],
        ownOpenAgesSec: [Double],
        providerMaxConnections: Int?,
        limitMustBeKnown: Bool = false,
        ipAddresses: [String?] = [],
        ownAddresses: Set<String> = [],
        minAheadSec: Int64 = REJOIN_MIN_BUFFER_SEC
    ) -> LiveTVGlassRejoinDecision {
        let others = connectedAtEpochSec.flatMap {
            rejoinOtherClients(
                connectedAtEpochSec: $0,
                ownOpensEpochSec: ownOpensEpochSec,
                ipAddresses: ipAddresses,
                ownAddresses: ownAddresses,
                ownOpenAgesSec: ownOpenAgesSec
            )
        }
        return rejoinDecision(
            enabled: enabled,
            alreadyRejoinedThisTune: alreadyRejoinedThisTune,
            bufferAheadSec: bufferAheadSec,
            clientCount: others.map { $0 + 1 },
            providerMaxConnections: providerMaxConnections,
            limitMustBeKnown: limitMustBeKnown,
            minAheadSec: minAheadSec
        )
    }

    /// Android `rejoinWatchStep`: while the buffer ahead stays above the minimum, read the clients every 10 s for the
    /// first 3 minutes, then every 30 s (`sinceLastPollMs` nil before the first read). At or under the minimum nothing is
    /// read; it resumes above the minimum plus the hysteresis (`wasLow`). A viewer who paused suspends the watch.
    static func rejoinWatchStep(
        sinceTuneInMs: Int64,
        bufferAheadSec: Int64,
        sinceLastPollMs: Int64?,
        pausedSinceOpen: Bool = false,
        wasLow: Bool = false,
        minAheadSec: Int64 = REJOIN_MIN_BUFFER_SEC
    ) -> LiveTVGlassRejoinWatchStep {
        if pausedSinceOpen { return .pausedByUser }
        let minAhead = minAheadSec + (wasLow ? REJOIN_RESUME_HYSTERESIS_SEC : 0)
        if bufferAheadSec <= minAhead { return .bufferLow }
        let interval = sinceTuneInMs < REJOIN_FAST_POLL_WINDOW_MS ? REJOIN_POLL_MS : REJOIN_SLOW_POLL_MS
        if let sinceLastPollMs, sinceLastPollMs < interval { return .wait }
        return .poll
    }

    /// Android `rejoinWorthReadingClientCount`: whether the cheap checks leave a rejoin possible (the client read is a network call).
    static func rejoinWorthReadingClientCount(
        enabled: Bool,
        alreadyRejoinedThisTune: Bool,
        bufferAheadSec: Int64,
        providerMaxConnections: Int?,
        limitMustBeKnown: Bool = false,
        minAheadSec: Int64 = REJOIN_MIN_BUFFER_SEC
    ) -> Bool {
        rejoinDecision(
            enabled: enabled,
            alreadyRejoinedThisTune: alreadyRejoinedThisTune,
            bufferAheadSec: bufferAheadSec,
            clientCount: REJOIN_MIN_CLIENTS,
            providerMaxConnections: providerMaxConnections,
            limitMustBeKnown: limitMustBeKnown,
            minAheadSec: minAheadSec
        ) == .rejoin
    }

    /// Android `rejoinShouldRetry`: the reopen is retried once when refused (`attemptsMade` reopens so far).
    static func rejoinShouldRetry(attemptsMade: Int, refused: Bool) -> Bool {
        refused && attemptsMade == 1
    }

    /// Android `runRejoinReopen`: stop, wait, reopen; once more when the reopen is refused. `.abandoned` at any point
    /// returns at once: never a retry, and after the check at the top of a pass no stop is issued.
    @MainActor
    static func runRejoinReopen(_ steps: LiveTVGlassRejoinReopenSteps) async -> LiveTVGlassReopenOutcome {
        var attempts = 0
        while true {
            if steps.abandoned() { return .abandoned }
            attempts += 1
            steps.markAppInitiated(retry: attempts > 1)
            steps.stopStream()
            await steps.breakDelay()
            if steps.abandoned() { return .abandoned }
            switch await steps.openAndWait() {
            case .picture:
                return .picture
            case .abandoned:
                return .abandoned
            case .refused:
                if !rejoinShouldRetry(attemptsMade: attempts, refused: true) { return .refused }
            }
        }
    }

    /// Android `normalizeClientIp`: lower case, no `[ ]`, no `%scope`; IPv6 expanded to 8 groups of 4 hex digits, an
    /// IPv4-mapped one becomes the dotted IPv4. Text that does not parse is returned lower-cased and trimmed.
    static func normalizeClientIp(_ ip: String) -> String {
        var s = trimmed(ip).lowercased()
        if s.hasPrefix("[") { s.removeFirst() }
        if s.hasSuffix("]") { s.removeLast() }
        if let scope = s.firstIndex(of: "%") { s = String(s[..<scope]) }
        guard let lastColon = s.lastIndex(of: ":") else { return s }
        if s.contains(".") {
            let quadStart = s.index(after: lastColon)
            let quad = s[quadStart...].split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard quad.count == 4, quad.allSatisfy({ $0.map { (0...255).contains($0) } ?? false }) else { return s }
            let b = quad.map { $0 ?? 0 }
            s = String(s[..<quadStart]) + String(b[0] * 256 + b[1], radix: 16) + ":" + String(b[2] * 256 + b[3], radix: 16)
        }
        let halves = split(s, by: "::")
        if halves.count > 2 { return s }
        let head = halves[0].isEmpty ? [] : halves[0].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let tail = halves.count == 2 && !halves[1].isEmpty
            ? halves[1].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            : []
        var groups = head
        if halves.count == 2 {
            let fill = 8 - head.count - tail.count
            if fill < 1 { return s }
            groups = head + Array(repeating: "0", count: fill) + tail
        }
        if groups.count != 8 { return s }
        var n: [Int] = []
        for g in groups {
            guard !g.isEmpty, g.count <= 4,
                  g.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }),
                  let value = Int(g, radix: 16) else { return s }
            n.append(value)
        }
        if n.prefix(5).allSatisfy({ $0 == 0 }) && n[5] == 0xffff {
            return "\(n[6] >> 8).\(n[6] & 255).\(n[7] >> 8).\(n[7] & 255)"
        }
        return n.map { value -> String in
            let hex = String(value, radix: 16)
            return String(repeating: "0", count: max(0, 4 - hex.count)) + hex
        }.joined(separator: ":")
    }

    /// Android `isLoopbackClientIp`: 127.0.0.0/8 or ::1, in any written form.
    static func isLoopbackClientIp(_ ip: String) -> Bool {
        let n = normalizeClientIp(ip)
        return n.hasPrefix("127.") || n == "0000:0000:0000:0000:0000:0000:0000:0001"
    }

    /// Android `ownOpenTightBandHides`: whether a client connected at `connectedAt` is hidden by the tight band around the
    /// own open at `open` (epoch seconds); only while the open's `ageSec` is under the maximum (nil = no age limit).
    static func ownOpenTightBandHides(connectedAt: Double, open: Double, ageSec: Double?) -> Bool {
        if let ageSec, ageSec >= OWN_OPEN_TIGHT_MAX_AGE_SEC { return false }
        return connectedAt >= open - OWN_OPEN_TIGHT_BEFORE_SEC && connectedAt <= open + OWN_OPEN_TIGHT_AFTER_SEC
    }

    /// Android `tightBandHitIndex`: the first own open whose still-live tight band hides a client not marked own, or nil.
    private static func tightBandHitIndex(
        connectedAtEpochSec: [Double?],
        ownOpensEpochSec: [Double],
        isOwn: [Bool],
        ownOpenAgesSec: [Double]
    ) -> Int? {
        for i in connectedAtEpochSec.indices {
            if isOwn[i] { continue }
            guard let at = connectedAtEpochSec[i] else { continue }
            let hit = ownOpensEpochSec.indices.first { k in
                ownOpenTightBandHides(
                    connectedAt: at,
                    open: ownOpensEpochSec[k],
                    ageSec: ownOpenAgesSec.indices.contains(k) ? ownOpenAgesSec[k] : nil
                )
            }
            if let hit { return hit }
        }
        return nil
    }

    /// Android `rejoinTightBandHitIndex`, for the log: when the IP rule applies and an own open's tight band is what
    /// hides a client with another IP, that open's index; otherwise nil.
    static func rejoinTightBandHitIndex(
        connectedAtEpochSec: [Double?],
        ownOpensEpochSec: [Double],
        ipAddresses: [String?],
        ownAddresses: Set<String>,
        ownOpenAgesSec: [Double]
    ) -> Int? {
        if ownAddresses.isEmpty || ipAddresses.count != connectedAtEpochSec.count { return nil }
        let mine = Set(ownAddresses.map(normalizeClientIp))
        let ips = ipAddresses.map { ip in ip.flatMap { isLoopbackClientIp($0) ? nil : $0 } }
        if ips.contains(where: { $0 == nil }) { return nil }
        let isOwn = ips.map { ip in mine.contains(normalizeClientIp(ip ?? "")) }
        if !isOwn.contains(true) { return nil }
        return tightBandHitIndex(
            connectedAtEpochSec: connectedAtEpochSec,
            ownOpensEpochSec: ownOpensEpochSec,
            isOwn: isOwn,
            ownOpenAgesSec: ownOpenAgesSec
        )
    }

    /// Android `rejoinSplitClients`. IP rule (a client carries one of `ownAddresses`): our addresses are own, every other
    /// IP is another device, unless one sits in a still-young own open's tight band (nil: in doubt). A client with no IP
    /// (or a loopback one), or an other-IP client with no connect time, gives nil. Time rule (no client carries our
    /// address): a client within -10/+20 s of an own open is own; nil when a client has no connect time or is loopback.
    static func rejoinSplitClients(
        connectedAtEpochSec: [Double?],
        ownOpensEpochSec: [Double],
        ipAddresses: [String?] = [],
        ownAddresses: Set<String> = [],
        ownOpenAgesSec: [Double] = []
    ) -> LiveTVGlassRejoinClientSplit? {
        if !ownAddresses.isEmpty && ipAddresses.count == connectedAtEpochSec.count {
            let mine = Set(ownAddresses.map(normalizeClientIp))
            let ips = ipAddresses.map { ip in ip.flatMap { isLoopbackClientIp($0) ? nil : $0 } }
            let isOwn = ips.map { ip in ip.map { mine.contains(normalizeClientIp($0)) } ?? false }
            if isOwn.contains(true) {
                if ips.contains(where: { $0 == nil }) { return nil }
                // A client with another IP right at one of our own opens may still be one of our connections over another
                // route (IPv4 and IPv6, proxy and direct, an address that changed): in doubt, nothing is done.
                if ips.indices.contains(where: { !isOwn[$0] && connectedAtEpochSec[$0] == nil }) { return nil }
                if tightBandHitIndex(
                    connectedAtEpochSec: connectedAtEpochSec,
                    ownOpensEpochSec: ownOpensEpochSec,
                    isOwn: isOwn,
                    ownOpenAgesSec: ownOpenAgesSec
                ) != nil { return nil }
                let own = isOwn.filter { $0 }.count
                return LiveTVGlassRejoinClientSplit(own: own, other: isOwn.count - own, rule: .ip)
            }
        }
        // A loopback client (something on the Dispatcharr host itself) cannot be told from ours by connect time.
        if ipAddresses.count == connectedAtEpochSec.count,
           ipAddresses.contains(where: { $0.map(isLoopbackClientIp) ?? false }) { return nil }
        if connectedAtEpochSec.contains(where: { $0 == nil }) { return nil }
        let own = connectedAtEpochSec.filter { at in
            guard let at else { return false }
            return ownOpensEpochSec.contains { open in at >= open - OWN_OPEN_BEFORE_SEC && at <= open + OWN_OPEN_AFTER_SEC }
        }.count
        return LiveTVGlassRejoinClientSplit(own: own, other: connectedAtEpochSec.count - own, rule: .time)
    }

    /// Android `rejoinOtherClients`: how many clients are not this device's own; nil when the split is unknown, or when
    /// there is another client but none of ours (the list cannot be tied to this device).
    static func rejoinOtherClients(
        connectedAtEpochSec: [Double?],
        ownOpensEpochSec: [Double],
        ipAddresses: [String?] = [],
        ownAddresses: Set<String> = [],
        ownOpenAgesSec: [Double] = []
    ) -> Int? {
        guard let split = rejoinSplitClients(
            connectedAtEpochSec: connectedAtEpochSec,
            ownOpensEpochSec: ownOpensEpochSec,
            ipAddresses: ipAddresses,
            ownAddresses: ownAddresses,
            ownOpenAgesSec: ownOpenAgesSec
        ) else { return nil }
        if split.other == 0 { return 0 }
        return split.own >= 1 ? split.other : nil
    }

    /// Android `rejoinAbandonedNow`: a user pause abandons only before the stop; a released player only before the open.
    static func rejoinAbandonedNow(
        jobActive: Bool,
        generationMoved: Bool,
        inBackground: Bool,
        userPaused: Bool,
        settingOff: Bool,
        playerReleased: Bool,
        stopIssued: Bool,
        openIssued: Bool = false
    ) -> Bool {
        !jobActive || generationMoved || inBackground || settingOff || (playerReleased && !openIssued) || (userPaused && !stopIssued)
    }

    /// Kotlin `String.trim()`: whitespace off both ends.
    private static func trimmed(_ text: String) -> String {
        guard let first = text.firstIndex(where: { !$0.isWhitespace }),
              let last = text.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(text[first...last])
    }

    /// Kotlin `String.split("::")`: every piece, empty ones kept, scanned left to right.
    private static func split(_ text: String, by separator: String) -> [String] {
        let chars = Array(text)
        let sep = Array(separator)
        var parts: [String] = []
        var current: [Character] = []
        var i = 0
        while i < chars.count {
            if i + sep.count <= chars.count, Array(chars[i..<(i + sep.count)]) == sep {
                parts.append(String(current))
                current = []
                i += sep.count
            } else {
                current.append(chars[i])
                i += 1
            }
        }
        parts.append(String(current))
        return parts
    }
}

// PURE END

extension LiveTVGlassRejoin {
    /// Android `ownInterfaceAddresses` (`P/PlayerLiveTuneIn.kt:530-538`): this device's up, non-loopback interface
    /// addresses (IPv4 and IPv6, numeric, `%scope` dropped); empty when they cannot be read. Call off main.
    static func ownInterfaceAddresses() -> Set<String> {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var addresses = Set<String>()
        var cursor = head
        while let entry = cursor {
            cursor = entry.pointee.ifa_next
            let flags = Int32(bitPattern: entry.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0, let address = entry.pointee.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else {
                continue
            }
            let text = String(cString: host)
            let bare = String(text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            guard !bare.isEmpty, !isLoopbackClientIp(bare) else { continue }
            addresses.insert(bare)
        }
        return addresses
    }

    /// Android `withTimeoutOrNull`, as `LiveTVGlassConnectionUsage.xtream`'s race: the operation's answer, or nil when
    /// `ns` passes first (the operation is then cancelled; the group still waits for it to return).
    static func withTimeout<T: Sendable>(ns: UInt64, _ operation: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: ns)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
