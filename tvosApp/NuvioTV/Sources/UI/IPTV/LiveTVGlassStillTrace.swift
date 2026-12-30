import Foundation

/// 2.4 T95 (device check 6, new fault A): the lines that show where the bytes wait while a glass live picture stands still.
/// Text and numbers only; nothing here plays, stops or reopens anything.
///
/// Each kind has a fixed number of places in the live trace. A new line over that number takes the place of the oldest
/// line of its own kind, never of an open or a stop, however often the fault comes back.
enum LiveTVGlassTraceDetail: String, CaseIterable {
    case still
    case slowRead = "eng-slow"
    case window = "eng-446"
    case consumer = "eng-65"
    case itemEnd = "eng-end"
    case timeStep = "eng-step"
    /// 2.4 T104: the engine got a standing picture going again, or changed the item for a new playlist.
    case standstill = "eng-stand"
    /// 2.4 T109: where the playhead and the live edge were as the faster speed started and ended (`LiveTVGlassEdgeReading`).
    case catchUpEdge = "catch-edge"
    /// 2.5 T3: the picture reached a stretch the source lost: jumped over it, or why not.
    case sourceGap = "eng-gap"

    /// Places in the trace, 76 together. One more line costs an oversized export 25 opens, so a new kind takes its
    /// places from the others (2.5 T3: `sourceGap` has 2 of `standstill` and 2 of `catchUpEdge`). `still` holds two whole stops.
    var maximumKept: Int {
        switch self {
        case .still: return 2 * LiveTVGlassStillWatch.maximumLinesPerStop
        case .slowRead: return 5
        case .window: return 10
        case .consumer: return 6
        case .itemEnd: return 8 // was 4; two lines for one end since 2.4 T109
        case .timeStep: return 3
        case .standstill: return 6 // was 8
        case .catchUpEdge: return 4 // two runs; was 6
        case .sourceGap: return 4 // four gaps
        }
    }

    /// 2.4 T109: these few lines leave a full trace or export last, not oldest first.
    var outlivesOthers: Bool { self == .itemEnd || self == .catchUpEdge }

    /// Healthy live channels read up to 5.3 s in one piece (check 6).
    static let SLOW_READ_MIN_MS = 7_000
    static let maximumEngineTextLength = 160

    /// The kind of a stored trace line (`HH:mm:ss.SSS p<pid> <event>`); nil for every other line.
    static func of(traceLine: String) -> LiveTVGlassTraceDetail? {
        let words = traceLine.split(separator: " ", maxSplits: 3)
        guard words.count > 2 else { return nil }
        return LiveTVGlassTraceDetail(rawValue: String(words[2]))
    }

    /// `lines` (oldest first) with each kind cut to its newest `maximumKept`; every other line stays, in order.
    static func pruned<Line>(_ lines: [Line], text: (Line) -> String) -> [Line] {
        var kept: [LiveTVGlassTraceDetail: Int] = [:]
        var result: [Line] = []
        for line in lines.reversed() {
            if let kind = of(traceLine: text(line)) {
                guard kept[kind, default: 0] < kind.maximumKept else { continue }
                kept[kind, default: 0] += 1
            }
            result.append(line)
        }
        return result.reversed()
    }

    /// `lines` (oldest first) cut to `maximum`: the oldest go first, those that outlive the others only after them.
    static func newest<Line>(_ lines: [Line], maximum: Int, text: (Line) -> String) -> [Line] {
        guard lines.count > maximum else { return lines }
        let outlives = lines.map { of(traceLine: text($0))?.outlivesOthers == true }
        var others = min(lines.count - max(0, maximum), outlives.filter { !$0 }.count)
        var kept = lines.count - max(0, maximum) - others
        var result: [Line] = []
        for (line, stays) in zip(lines, outlives) {
            if stays, kept > 0 {
                kept -= 1
            } else if !stays, others > 0 {
                others -= 1
            } else {
                result.append(line)
            }
        }
        return result
    }

    /// The line `newest` drops first (2.4 T111): looks only at the few lines before it, not at all of them.
    static func firstToDrop<Line>(_ lines: [Line], text: (Line) -> String) -> Int? {
        lines.firstIndex { of(traceLine: text($0))?.outlivesOthers != true } ?? lines.indices.first
    }

    /// The trace event for an engine line worth keeping; nil for the rest. `place`: who plays, said for a source gap only.
    static func event(engineLine line: String, place: @autoclosure () -> String? = nil) -> String? {
        guard let kind = kind(engineLine: line) else { return nil }
        var body = Substring(line)
        if body.hasPrefix("["), let close = body.firstIndex(of: "]") { body = body[body.index(after: close)...] }
        var words = body.split(separator: " ")
        if kind == .slowRead {
            words = words.filter { word in
                guard let equals = word.firstIndex(of: "=") else { return true }
                return ["offset", "stallWaits", "reconnects", "connect", "unaccounted", "gen"].contains(word[..<equals])
            }
        }
        // None of these lines names an address today; one that ever does loses it.
        let text = words.map { $0.contains("://") ? "[url]" : String($0) }.joined(separator: " ")
            .replacingOccurrences(
                of: #"\b\d{1,3}(\.\d{1,3}){3}\b"#, with: "[address]", options: .regularExpression
            )
        let event = "\(kind.rawValue) \(text.prefix(maximumEngineTextLength))"
        guard kind == .sourceGap, let place = place() else { return event }
        return "\(event) place=\(place)"
    }

    private static func kind(engineLine line: String) -> LiveTVGlassTraceDetail? {
        if line.contains("] slow read: ") {
            let ms = LiveTVGlassCutEdge.number(after: "slow read: ", in: line) ?? 0
            return Int(ms) >= SLOW_READ_MIN_MS ? .slowRead : nil
        }
        if line.contains("] live source gap from ") { return .sourceGap }
        if line.contains("[DISCONTINUITY]") { return .timeStep }
        if line.contains("] standstill: ") || line.contains("] live playlist timing changed; ") { return .standstill }
        if line.contains(" didPlayToEndTime") { return .itemEnd }
        if line.contains("] #446 ") { return line.contains("placement audit") ? nil : .window }
        // `ledger` is one line per piece of a film or recording.
        if line.contains("] #65 ") { return line.contains("#65 ledger") ? nil : .consumer }
        return nil
    }
}

/// 2.4 T109: where a live item stands against its own live edge. Numbers and fixed words only.
struct LiveTVGlassEdgeReading: Equatable {
    /// The player's last rate change that named a reason. The stop at an item's end names none and would hide it.
    struct RateChange: Equatable {
        let reason: String
        let rate: Float
        let atMs: Int64
    }

    let positionSec: Double
    let liveEdgeSec: Double?
    let targetDurationSec: Double?
    let lastRateChange: RateChange?

    /// The reason as AVFoundation names it, without its prefix.
    static func shortReason(_ rawValue: String) -> String {
        let prefix = "AVPlayerRateDidChangeReason"
        let name = rawValue.hasPrefix(prefix) ? rawValue.dropFirst(prefix.count) : Substring(rawValue)
        return String(name.filter { $0.isLetter || $0.isNumber }.prefix(60))
    }

    func text(nowMs: Int64) -> String {
        func hundredths(_ value: Double?) -> String { value.map { String(format: "%.2fs", $0) } ?? "-" }
        let left = LiveTVGlassTuneInRules.edgeDistanceSec(positionSec: positionSec, liveEdgeSec: liveEdgeSec)
        let rate = lastRateChange.map {
            "\($0.reason) to=\(String(format: "%.2f", $0.rate)) ago=\(hundredths(Double(max(0, nowMs - $0.atMs)) / 1_000))"
        }
        return "at=\(hundredths(positionSec)) edge=\(hundredths(liveEdgeSec)) left=\(hundredths(left)) "
            + "td=\(hundredths(targetDurationSec)) lastRate=\(rate ?? "-")"
    }
}

/// How far the engine has cut, read from its own lines: the end of the newest piece, and the shift between the cutter's
/// clock and the player's (`AetherEngine.liveSessionShiftSeconds`, which has no public reader). A new
/// stream writes both anew before its first picture; full screen can take over a running preview, so an open resets
/// nothing. With two streams open the numbers are mixed (`open=` in the line). Any thread.
final class LiveTVGlassCutEdge: @unchecked Sendable {
    private let lock = NSLock()
    private var endSec: Double?
    private var shiftSec: Double?
    private var cutAtMs: Int64 = 0

    func note(engineLine line: String, nowMs: Int64) {
        if line.contains("] live seg-"), line.contains(" finalized: ") {
            guard let start = Self.number(after: " start=", in: line),
                  let duration = Self.number(after: " dur=", in: line) else { return }
            lock.lock()
            endSec = start + duration
            cutAtMs = nowMs
            lock.unlock()
        } else if line.contains("] VOD shift published: "), line.contains(" seams=1 ") {
            // The session keeps its first shift; a later one (seams=2 and up) moves only the source's clock.
            guard let shift = Self.number(after: "shift published: ", in: line) else { return }
            lock.lock()
            shiftSec = shift
            lock.unlock()
        }
    }

    /// Seconds cut and not yet played at `positionSec`, and how long ago the newest piece was cut; nil = not known.
    func ahead(positionSec: Double, nowMs: Int64) -> (cutAheadSec: Double?, sinceCutSec: Int64?) {
        lock.lock()
        defer { lock.unlock() }
        guard let endSec else { return (nil, nil) }
        let since = max(0, nowMs - cutAtMs) / 1_000
        guard let shiftSec, positionSec.isFinite else { return (nil, since) }
        return (max(0, endSec + shiftSec - positionSec), since)
    }

    static func number(after key: String, in line: String) -> Double? {
        guard let range = line.range(of: key) else { return nil }
        return Double(line[range.upperBound...].prefix { $0.isNumber || $0 == "." || $0 == "-" })
    }
}

/// Once a second: does the picture stand still by itself, and what is due in the trace. The clock is asked, not the
/// engine's state: that reads `paused` only after three own restarts, seconds into the stop.
struct LiveTVGlassStillWatch {
    static let maximumLinesPerStop = 15
    /// Seconds of reading kept for the first line: the bytes stop coming while the player still plays its buffer.
    static let historySeconds = 20
    /// A stop is over once the picture moved this many seconds running; a fresh item's jump is not that.
    static let MOVING_SECONDS_TO_END = 3
    static let STILL_BELOW_SEC = 0.1

    struct Due: Equatable {
        let number: Int
        /// Bytes since the second before; nil when either reading is missing.
        let gained: Int64?
        /// Bytes of each second up to and with this one, oldest first; only in a stop's first line.
        let history: [Int64?]?
    }

    private var generation: UInt64?
    private var lastPositionSec: Double?
    private var lastBytes: Int64?
    private var history: [Int64?] = []
    private var lines = 0
    private var movingSeconds = 0

    /// `watched`: a glass live channel with a picture that nobody paused, no error and no channel change running.
    mutating func sample(loadGeneration: UInt64, positionSec: Double, bytes: Int64?, watched: Bool) -> Due? {
        if generation != loadGeneration {
            self = LiveTVGlassStillWatch()
            generation = loadGeneration
        }
        var gained: Int64?
        if let bytes, let lastBytes, bytes >= lastBytes { gained = bytes - lastBytes }
        let moved = lastPositionSec.map { abs(positionSec - $0) >= Self.STILL_BELOW_SEC } ?? true
        lastBytes = bytes
        lastPositionSec = positionSec
        history.append(gained)
        if history.count > Self.historySeconds { history.removeFirst() }

        guard watched, !moved else {
            movingSeconds += 1
            if movingSeconds >= Self.MOVING_SECONDS_TO_END { lines = 0 }
            return nil
        }
        movingSeconds = 0
        guard lines < Self.maximumLinesPerStop else { return nil }
        lines += 1
        return Due(number: lines, gained: gained, history: lines == 1 ? history : nil)
    }

    /// Numbers and fixed words only. `unread`: fetched, and not yet taken by the part that cuts. `age`: of the byte reading.
    static func event(
        _ due: Due, positionSec: Double, bytes: Int64?, unreadBytes: Int?, readingAgeMs: Int64?,
        cutAheadSec: Double?, sinceCutSec: Int64?, enginePaused: Bool
    ) -> String {
        func tenths(_ value: Double) -> String { String(format: "%.1fs", value) }
        func kilobytes(_ value: Int64?) -> String { value.map { String($0 / 1_000) } ?? "-" }
        var words = [
            LiveTVGlassTraceDetail.still.rawValue, "\(due.number)/\(maximumLinesPerStop)",
            "at=\(tenths(positionSec))", "read=\(bytes.map(String.init) ?? "-")",
            "gained=\(due.gained.map(String.init) ?? "-")", "unread=\(unreadBytes.map(String.init) ?? "-")",
            "cutAhead=\(cutAheadSec.map(tenths) ?? "-")", "lastCut=\(sinceCutSec.map { "\($0)s" } ?? "-")",
            "age=\(readingAgeMs.map { tenths(Double($0) / 1_000) } ?? "-")", "engine=\(enginePaused ? "paused" : "playing")",
        ]
        if let history = due.history { words.append("beforeKB=" + history.map(kilobytes).joined(separator: ",")) }
        return words.joined(separator: " ")
    }
}
