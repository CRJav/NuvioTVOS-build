import Foundation
import OSLog
import AetherEngine

enum PlaybackDiagnosticSystemLogLevel: Sendable {
    case notice
    case warning
    case error
    case fault
}

struct PlaybackDiagnosticLogEntry: Identifiable, Equatable, Sendable {
    let id: UInt64
    let timestamp: Date
    let source: String
    let message: String
}

/// Recent playback diagnostics kept in memory; selected entries are also retained by unified logging.
final class PlaybackDiagnosticLogStore: @unchecked Sendable {
    static let shared = PlaybackDiagnosticLogStore()
    private static let systemLogger = Logger(subsystem: "com.pyksel.nuviotvos", category: "playback-diagnostics")

    private let lock = NSLock()
    private let maxEntries: Int
    private let maxStoredBytes: Int
    private let maxMessageBytes: Int
    private var entries: [PlaybackDiagnosticLogEntry] = []
    private var storedBytes = 0
    private var nextID: UInt64 = 1

    private static let aetherHandlerInstallation: Void = {
        EngineLog.handler = { line in
            PlaybackDiagnosticLogStore.shared.append(source: "AetherEngine", message: line)
            // 2.4 T48 (M1): the engine's memprobe line also reaches the glass trace (gated there by `log()`).
            if line.contains("] memprobe ") {
                LiveTVGlassLiveTrace.noteEngineMemprobe(line)
            }
            // 2.4 T95: what the engine says about a picture that stands still (gated there: an open glass stream only).
            LiveTVGlassLiveTrace.noteEngineLine(line)
        }
    }()
    private static let sensitiveHeaderExpression = try! NSRegularExpression(
        pattern: #"(?i)[\"']?\b(authorization|proxy-authorization|cookie|set-cookie|x-api-key|x-auth-token|x-access-token|referer|referrer|user-agent|http[-_ ]?header[-_ ]?fields?)\b[\"']?\s*[:=]\s*[^\r\n]*"#
    )
    private static let sensitiveParameterExpression = try! NSRegularExpression(
        pattern: #"(?i)\b(username|user|password|pass|passwd|token|play_token|access_token|auth|api[_-]?key|sig|signature|secret|mac)\b\s*[:=]\s*[^\s&;,\"'\)\]\}]+"#
    )
    private static let xtreamPathExpression = try! NSRegularExpression(
        pattern: #"(?i)/(live|movie|series)/[^/\s\"']+/[^/\s\"']+/([0-9]+\.(?:ts|m3u8|mp4|mkv))"#
    )
    private static let macAddressExpression = try! NSRegularExpression(
        pattern: #"(?i)\b(?:[0-9a-f]{2}:){5}[0-9a-f]{2}\b"#
    )
    private static let urlExpression = try! NSRegularExpression(
        pattern: #"(?i)\b[a-z][a-z0-9+.-]*://[^\s\"']+"#
    )

    init(maxEntries: Int = 500, maxStoredBytes: Int = 256 * 1024, maxMessageBytes: Int = 4 * 1024) {
        self.maxEntries = max(1, maxEntries)
        self.maxStoredBytes = max(1, maxStoredBytes)
        self.maxMessageBytes = max(1, min(maxMessageBytes, maxStoredBytes))
    }

    /// Installs the engine's single host handler once, before its first load.
    static func installAetherEngineHandlerIfNeeded() {
        _ = aetherHandlerInstallation
    }

    func append(
        source: String,
        message: String,
        timestamp: Date = Date(),
        systemLogLevel: PlaybackDiagnosticSystemLogLevel? = nil
    ) {
        let safeSource = Self.truncate(source, toUTF8Bytes: 64)
        let safeMessage = Self.truncate(Self.sanitize(message), toUTF8Bytes: maxMessageBytes)
        let byteCount = safeSource.utf8.count + safeMessage.utf8.count
        guard byteCount <= maxStoredBytes else { return }

        lock.lock()

        while !entries.isEmpty,
              entries.count >= maxEntries || storedBytes + byteCount > maxStoredBytes {
            let removed = entries.removeFirst()
            storedBytes -= removed.source.utf8.count + removed.message.utf8.count
        }

        entries.append(PlaybackDiagnosticLogEntry(
            id: nextID,
            timestamp: timestamp,
            source: safeSource,
            message: safeMessage
        ))
        nextID &+= 1
        storedBytes += byteCount
        lock.unlock()

        if self === Self.shared,
           let httpError = PlaybackDiagnosticHTTPError.extract(
               from: safeMessage,
               source: safeSource,
               timestamp: timestamp
           ) {
            PlaybackDiagnosticsSnapshotStore.shared.recordHTTPError(httpError)
        }

        guard let systemLogLevel else { return }
        let consoleSafeMessage = Self.truncate(Self.sanitizeURLs(safeMessage), toUTF8Bytes: maxMessageBytes)
        switch systemLogLevel {
        case .notice:
            Self.systemLogger.notice("[\(safeSource, privacy: .public)] \(consoleSafeMessage, privacy: .public)")
        case .warning:
            Self.systemLogger.warning("[\(safeSource, privacy: .public)] \(consoleSafeMessage, privacy: .public)")
        case .error:
            Self.systemLogger.error("[\(safeSource, privacy: .public)] \(consoleSafeMessage, privacy: .public)")
        case .fault:
            Self.systemLogger.fault("[\(safeSource, privacy: .public)] \(consoleSafeMessage, privacy: .public)")
        }
    }

    func snapshot() -> [PlaybackDiagnosticLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func clear() {
        lock.lock()
        entries.removeAll(keepingCapacity: true)
        storedBytes = 0
        lock.unlock()
    }

    static func sanitize(_ message: String) -> String {
        let redacted = EngineLog.redacted(message)
        let headerRange = NSRange(location: 0, length: (redacted as NSString).length)
        let headersSanitized = sensitiveHeaderExpression.stringByReplacingMatches(
            in: redacted,
            range: headerRange,
            withTemplate: "$1: [redacted]"
        )

        let mutable = NSMutableString(string: headersSanitized)
        let urlRange = NSRange(location: 0, length: mutable.length)
        for match in urlExpression.matches(in: headersSanitized, range: urlRange).reversed() {
            guard let swiftRange = Range(match.range, in: headersSanitized) else { continue }
            var token = String(headersSanitized[swiftRange])
            var punctuation = ""
            while let last = token.last, ".,;:!?)]}".contains(last) {
                punctuation.insert(last, at: punctuation.startIndex)
                token.removeLast()
            }
            let replacement = safeURLLabel(token) + punctuation
            mutable.replaceCharacters(in: match.range, with: replacement)
        }

        let afterURLs = mutable as String
        let pathRange = NSRange(location: 0, length: (afterURLs as NSString).length)
        let pathsSanitized = xtreamPathExpression.stringByReplacingMatches(
            in: afterURLs,
            range: pathRange,
            withTemplate: "/$1/[redacted]/[redacted]/$2"
        )
        let paramRange = NSRange(location: 0, length: (pathsSanitized as NSString).length)
        let paramsSanitized = sensitiveParameterExpression.stringByReplacingMatches(
            in: pathsSanitized,
            range: paramRange,
            withTemplate: "$1=[redacted]"
        )
        let macRange = NSRange(location: 0, length: (paramsSanitized as NSString).length)
        return macAddressExpression.stringByReplacingMatches(
            in: paramsSanitized,
            range: macRange,
            withTemplate: "[redacted-mac]"
        )
    }

    private static func sanitizeURLs(_ message: String) -> String {
        let range = NSRange(location: 0, length: (message as NSString).length)
        return urlExpression.stringByReplacingMatches(
            in: message,
            range: range,
            withTemplate: "[URL redacted]"
        )
    }

    private static func safeURLLabel(_ token: String) -> String {
        guard let components = URLComponents(string: token),
              let scheme = components.scheme,
              let host = components.host,
              !host.isEmpty else {
            return "[URL redacted]"
        }
        let port = components.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)/…"
    }

    private static func truncate(_ value: String, toUTF8Bytes limit: Int) -> String {
        guard value.utf8.count > limit else { return value }
        var bytes = Array(value.utf8.prefix(limit))
        while !bytes.isEmpty {
            if let completeString = String(bytes: bytes, encoding: .utf8) {
                return completeString
            }
            bytes.removeLast()
        }
        return ""
    }
}

/// Sanitized HTTP or player-transport error entry extracted for exportable diagnostics.
struct PlaybackDiagnosticHTTPError: Codable, Sendable, Equatable {
    let timestamp: Date
    let statusCode: Int?
    let domain: String?
    let code: Int?
    let source: String
    let summary: String

    private static let statusPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?i)\b(?:http(?:\s+status)?|status(?:code)?|answered|playlistUnreachable\(status:\s*|httpStatus\()\s*[:=]?\s*([45][0-9]{2})\b"#),
        try! NSRegularExpression(pattern: #"(?i)\b([45][0-9]{2})\s+(?:bandwidth limit|too many requests|service unavailable|forbidden|not found|unauthorized|gone|bad gateway|gateway timeout)\b"#)
    ]
    private static let errorLogPattern = try! NSRegularExpression(
        pattern: #"(?i)errorLog(?:\[\d+\])?\s+code=(-?\d+)\s+domain=([^\s]+)"#
    )

    /// Every pattern above needs either a 4xx/5xx number
    /// (`[45][0-9]{2}`) or the word "errorLog", so a line with neither can't match. Most log lines
    /// (the `AetherState` line every 5 s) have neither and skip the three regex passes. One pass
    /// over the UTF-8 bytes plus one case-insensitive search; a superset of what the regexes match.
    static func mayContainHTTPError(_ message: String) -> Bool {
        var twoBack: UInt8 = 0
        var oneBack: UInt8 = 0
        for byte in message.utf8 {
            if (twoBack == 0x34 || twoBack == 0x35),
               oneBack >= 0x30 && oneBack <= 0x39,
               byte >= 0x30 && byte <= 0x39 {
                return true
            }
            twoBack = oneBack
            oneBack = byte
        }
        return message.range(of: "errorlog", options: .caseInsensitive) != nil
    }

    /// `sanitizedMessage` has been through `PlaybackDiagnosticLogStore.sanitize` already (both
    /// callers pass stored entries), so the summary is not sanitized a second time.
    static func extract(from sanitizedMessage: String, source: String, timestamp: Date) -> PlaybackDiagnosticHTTPError? {
        guard mayContainHTTPError(sanitizedMessage) else { return nil }
        let ns = sanitizedMessage as NSString
        let range = NSRange(location: 0, length: ns.length)

        var matchedStatus: Int?
        for regex in statusPatterns {
            if let match = regex.firstMatch(in: sanitizedMessage, range: range),
               match.numberOfRanges > 1,
               let swiftRange = Range(match.range(at: 1), in: sanitizedMessage),
               let value = Int(sanitizedMessage[swiftRange]) {
                matchedStatus = value
                break
            }
        }

        var matchedCode: Int?
        var matchedDomain: String?
        if let match = errorLogPattern.firstMatch(in: sanitizedMessage, range: range),
           match.numberOfRanges > 2,
           let codeRange = Range(match.range(at: 1), in: sanitizedMessage),
           let domainRange = Range(match.range(at: 2), in: sanitizedMessage) {
            matchedCode = Int(sanitizedMessage[codeRange])
            matchedDomain = String(sanitizedMessage[domainRange])
        }

        guard matchedStatus != nil || matchedCode != nil else { return nil }
        let safeSummary = String(sanitizedMessage.prefix(240))
        return PlaybackDiagnosticHTTPError(
            timestamp: timestamp,
            statusCode: matchedStatus,
            domain: matchedDomain,
            code: matchedCode,
            source: String(source.prefix(64)),
            summary: safeSummary
        )
    }
}

/// Sanitized snapshot of the active or most recent playback session's engine, codec, and buffer state.
struct PlaybackDiagnosticSessionSnapshot: Codable, Sendable, Equatable {
    let updatedAt: Date
    let engine: String
    let route: String?
    let isLive: Bool
    let transportPreference: String?
    let playbackPhase: String?
    let videoCodec: String?
    let audioCodec: String?
    let resolution: String?
    let frameRate: Double?
    let hdrFormat: String?
    let decoder: String?
    let positionSeconds: Double?
    let durationSeconds: Double?
    let bufferedAheadSeconds: Double?
    let isBuffering: Bool
    let stallCount: Int?
    let droppedFrames: Int?
    let lastErrorSummary: String?
}

/// Exportable redacted playback diagnostics bundle (served locally via PlaybackDiagnosticExportServer).
struct PlaybackDiagnosticsExportReport: Codable, Sendable, Equatable {
    struct LogLine: Codable, Sendable, Equatable {
        let timestamp: Date
        let source: String
        let message: String
    }

    var schemaVersion: Int = 2
    let exportedAt: Date
    let appVersion: String
    let build: String
    let osVersion: String
    let playback: PlaybackDiagnosticSessionSnapshot?
    var httpErrors: [PlaybackDiagnosticHTTPError]
    var recentLogs: [LogLine]
    let timeline: PlaybackDiagnosticTimeline?
    /// 2.4 T29 (F2): the glass live trace (`LiveTVGlassLiveTrace`); nil (omitted from the JSON) when it is empty.
    var liveTrace: [LogLine]? = nil
    /// 2.4 T90: one line per profile number (`ProfileRowIdCheck`); nil (omitted from the JSON) before the first reading.
    var profileRowIds: [LogLine]? = nil
    /// 2.4 T93: the last Rejoin decision (`LiveTVGlassRejoinLast`, at most three lines); nil when Rejoin never ran.
    var lastRejoin: [LogLine]? = nil

    /// 2.4 T95: lines dropped at a time while the live trace is over its share; a third cost up to 133 lines for one too many.
    static let traceTrimStep = 25

    func encoded(maxBytes: Int = PlaybackDiagnosticTimeline.maximumBytes) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]

        var candidate = self
        if let data = try? encoder.encode(candidate), data.count <= maxBytes {
            return data
        }
        // 2.4 T32 (R6-6): the glass live trace is trimmed first (was last), oldest first; nil with the switch off.
        // 2.4 T35 (R7-4): first only down to half of `maxBytes` (its share), then recentLogs, then the rest of it.
        let traceShare = maxBytes / 2
        while var trace = candidate.liveTrace, !trace.isEmpty,
              let traceData = try? encoder.encode(trace), traceData.count > traceShare {
            // 2.4 T95: was a third (600, 400, 267 lines). 2.4 T109: the item ends and catch-up readings go last.
            trace = LiveTVGlassTraceDetail.newest(trace, maximum: max(0, trace.count - Self.traceTrimStep)) { $0.message }
            candidate.liveTrace = trace
            if let data = try? encoder.encode(candidate), data.count <= maxBytes {
                return data
            }
        }
        while !candidate.recentLogs.isEmpty {
            let dropCount = max(1, candidate.recentLogs.count / 3)
            candidate.recentLogs.removeFirst(min(dropCount, candidate.recentLogs.count))
            if let data = try? encoder.encode(candidate), data.count <= maxBytes {
                return data
            }
        }
        while var trace = candidate.liveTrace, !trace.isEmpty {
            trace = LiveTVGlassTraceDetail.newest(trace, maximum: trace.count - max(1, trace.count / 3)) { $0.message }
            candidate.liveTrace = trace
            if let data = try? encoder.encode(candidate), data.count <= maxBytes {
                return data
            }
        }
        while !candidate.httpErrors.isEmpty {
            candidate.httpErrors.removeFirst()
            if let data = try? encoder.encode(candidate), data.count <= maxBytes {
                return data
            }
        }
        // 2.4 T29: the glass live trace is trimmed last, oldest first. 2.4 T32 (R6-6): moved before recentLogs (above).
        // 2.4 T90: these few lines never cost an export that fits without them.
        if candidate.profileRowIds != nil {
            candidate.profileRowIds = nil
            if let data = try? encoder.encode(candidate), data.count <= maxBytes {
                return data
            }
        }
        // 2.4 T93: the same for the last Rejoin decision.
        if candidate.lastRejoin != nil {
            candidate.lastRejoin = nil
            if let data = try? encoder.encode(candidate), data.count <= maxBytes {
                return data
            }
        }
        return nil
    }
}

/// Thread-safe store capturing redacted engine, codec, buffer state, and HTTP errors for local export.
final class PlaybackDiagnosticsSnapshotStore: @unchecked Sendable {
    static let shared = PlaybackDiagnosticsSnapshotStore()
    static let maximumHTTPErrors = 40
    static let maximumExportedLogs = 120

    private let lock = NSLock()
    private var latestSession: PlaybackDiagnosticSessionSnapshot?
    private var activeTransportPreference: String?
    private var recordedHTTPErrors: [PlaybackDiagnosticHTTPError] = []

    func setActiveTransportPreference(_ preference: String?) {
        lock.withLock {
            activeTransportPreference = preference
        }
    }

    func currentTransportPreference() -> String? {
        lock.withLock { activeTransportPreference }
    }

    func updateSession(_ snapshot: PlaybackDiagnosticSessionSnapshot) {
        let sanitizedError = snapshot.lastErrorSummary.map {
            String(PlaybackDiagnosticLogStore.sanitize($0).prefix(240))
        }
        let cleaned = PlaybackDiagnosticSessionSnapshot(
            updatedAt: snapshot.updatedAt,
            engine: snapshot.engine,
            route: snapshot.route,
            isLive: snapshot.isLive,
            transportPreference: snapshot.transportPreference ?? currentTransportPreference(),
            playbackPhase: snapshot.playbackPhase,
            videoCodec: snapshot.videoCodec,
            audioCodec: snapshot.audioCodec,
            resolution: snapshot.resolution,
            frameRate: snapshot.frameRate.flatMap { $0.isFinite ? $0 : nil },
            hdrFormat: snapshot.hdrFormat,
            decoder: snapshot.decoder,
            positionSeconds: snapshot.positionSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
            durationSeconds: snapshot.durationSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
            bufferedAheadSeconds: snapshot.bufferedAheadSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
            isBuffering: snapshot.isBuffering,
            stallCount: snapshot.stallCount,
            droppedFrames: snapshot.droppedFrames,
            lastErrorSummary: sanitizedError
        )
        lock.withLock {
            latestSession = cleaned
        }
    }

    func recordHTTPError(_ error: PlaybackDiagnosticHTTPError) {
        let sanitized = PlaybackDiagnosticHTTPError(
            timestamp: error.timestamp,
            statusCode: error.statusCode,
            domain: error.domain,
            code: error.code,
            source: String(error.source.prefix(64)),
            summary: String(PlaybackDiagnosticLogStore.sanitize(error.summary).prefix(240))
        )
        lock.withLock {
            recordedHTTPErrors.append(sanitized)
            if recordedHTTPErrors.count > Self.maximumHTTPErrors {
                recordedHTTPErrors.removeFirst(recordedHTTPErrors.count - Self.maximumHTTPErrors)
            }
        }
    }

    func latestPlayback() -> PlaybackDiagnosticSessionSnapshot? {
        lock.withLock { latestSession }
    }

    func httpErrors() -> [PlaybackDiagnosticHTTPError] {
        lock.withLock { recordedHTTPErrors }
    }

    func clear() {
        lock.withLock {
            latestSession = nil
            activeTransportPreference = nil
            recordedHTTPErrors.removeAll()
        }
    }

    func makeExportReport(
        timeline: PlaybackDiagnosticTimeline? = nil,
        logStore: PlaybackDiagnosticLogStore = .shared,
        profileRowIdDefaults: UserDefaults = .standard,
        rejoinLast: LiveTVGlassRejoinLast = .shared,
        exportedAt: Date = Date()
    ) -> PlaybackDiagnosticsExportReport {
        let (session, storedErrors) = lock.withLock { (latestSession, recordedHTTPErrors) }
        let entries = logStore.snapshot()
        let logLines = entries.suffix(Self.maximumExportedLogs).map {
            PlaybackDiagnosticsExportReport.LogLine(
                timestamp: $0.timestamp,
                source: $0.source,
                message: PlaybackDiagnosticLogStore.sanitize($0.message)
            )
        }
        let errors: [PlaybackDiagnosticHTTPError]
        if !storedErrors.isEmpty {
            errors = storedErrors
        } else {
            errors = Array(entries.compactMap {
                PlaybackDiagnosticHTTPError.extract(from: $0.message, source: $0.source, timestamp: $0.timestamp)
            }.suffix(Self.maximumHTTPErrors))
        }
        let bundle = Bundle.main
        let appVersion = String((bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown").prefix(32))
        let build = String((bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown").prefix(32))
        let osVersion = String(ProcessInfo.processInfo.operatingSystemVersionString.prefix(128))
        let liveTrace = LiveTVGlassLiveTrace.exportLines() // 2.4 T29
        let profileRowIds = ProfileRowIdCheck.exportLines(from: profileRowIdDefaults) // 2.4 T90
        let lastRejoin = rejoinLast.exportLines().map { // 2.4 T93
            PlaybackDiagnosticsExportReport.LogLine(timestamp: $0.at, source: "LiveTVGlassRejoin", message: $0.text)
        }
        return PlaybackDiagnosticsExportReport(
            exportedAt: exportedAt,
            appVersion: appVersion,
            build: build,
            osVersion: osVersion,
            playback: session,
            httpErrors: errors,
            recentLogs: logLines,
            timeline: timeline,
            liveTrace: liveTrace.isEmpty ? nil : liveTrace,
            profileRowIds: profileRowIds.isEmpty ? nil : profileRowIds,
            lastRejoin: lastRejoin.isEmpty ? nil : lastRejoin
        )
    }
}
