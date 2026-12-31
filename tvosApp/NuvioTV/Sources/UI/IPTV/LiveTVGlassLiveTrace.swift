import CryptoKit
import Foundation
import UIKit
import AetherEngine

/// 2.4 T29 (F2): the glass live trace. One line per glass open, stop, settle, source response and close, and app
/// lifecycle step (`HH:mm:ss.SSS p<pid> <event>`), in a ring (memory and a file, each line written promptly on a serial
/// queue, so a memory kill keeps it) exported by Export Diagnostics (`PlaybackDiagnosticsExportReport.liveTrace`).
/// Nothing runs until a glass site calls `start()` (switch-off identity). URLs appear only as `urlLabel` (a 6-hex
/// keyed hash; 2.4 T35 (R7-5): HMAC<SHA256>, was FNV-1a): never a host, path, uuid, token or address. Not DEBUG-only.
enum LiveTVGlassLiveTrace {
    static let maximumLines = 600
    static let maximumBytes = 128 * 1024
    static let source = "LiveTVGlassTrace"
    /// Registered glass URLs kept for request matching (oldest without a request in flight dropped first).
    private static let maximumRegisteredURLs = 64

    private struct Line {
        let timestamp: Date
        let text: String
    }

    private struct LastResponse {
        let status: Int
        let retryAfter: String?
        let uptime: TimeInterval
    }

    /// 2.4 T32 (R6-1): what a stop waits for. 2.4 T35 (R7-2, R7-3): a source request seen in flight from its
    /// `.started` (right before the engine sends it); the R6-1 `open(String)` placeholder is gone.
    private enum PendingKey: Hashable {
        case request(UUID)
    }

    /// All mutable state; `lock` guards every field but `fileLineCount` and `fileWriteFailed`, which only `queue` touches.
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var started = false
        var loaded = false
        var lines: [Line] = []
        var bytes = 0
        /// absoluteString -> label, and the registration order.
        var registered: [String: String] = [:]
        var registeredOrder: [String] = []
        /// In-flight source request id -> its URL's absoluteString.
        var inFlight: [UUID: String] = [:]
        /// 2.4 T32 (R6-1, R6-2): pending close -> the `systemUptime` of the stop that marked it (latest wins).
        var pendingClose: [PendingKey: TimeInterval] = [:] // was Set<UUID>
        var lastResponses: [String: LastResponse] = [:]
        /// 2.4 T35 (R7-1): absoluteString -> the `systemUptime` of its latest open (`register`).
        var lastOpenUptime: [String: TimeInterval] = [:]
        /// 2.4 T35 (R7-2): absoluteString -> the `systemUptime` of its latest stop (`markPendingClose`).
        var lastStopUptime: [String: TimeInterval] = [:]
        /// 2.4 T36 (R8-4): the `systemUptime` of the latest glass open of any URL (`register`).
        var lastAnyOpenUptime: TimeInterval = -.infinity
        var observers: [NSObjectProtocol] = []
        var fileLineCount = 0
        /// 2.4 T41 (A1): the first file write error of the process was noted in the memory ring.
        var fileWriteFailed = false
        /// 2.4 T41 (A2): the 30 s memory sample, created by `start()` (main queue).
        var memoryTimer: DispatchSourceTimer?
        /// 2.4 T48 (M2a): the memory pressure source, created by `start()` (main queue).
        var memoryPressureSource: DispatchSourceMemoryPressure?
    }

    private static let state = State()
    private static let queue = DispatchQueue(label: "nuvio.livetv-glass-trace", qos: .utility)
    private static let pid = ProcessInfo.processInfo.processIdentifier
    // 2.4 T41 (A1): Caches (was .applicationSupportDirectory, same subpath).
    private static let fileURL: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
        .first?
        .appendingPathComponent("NuvioTV/DiagnosticTimeline", isDirectory: true)
        .appendingPathComponent("livetv-glass-trace.log")
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    // MARK: - API

    /// Idempotent: loads the previous file ring, installs the source handler and the lifecycle observers, logs the start.
    @MainActor
    static func start() {
        state.lock.lock()
        let first = !state.started
        state.started = true
        state.lock.unlock()
        guard first else { return }
        loadIfNeeded()
        SourceNetworkDiagnostics.handler = { event in
            LiveTVGlassLiveTrace.handle(event)
        }
        installLifecycleObservers()
        log("trace start pid=\(pid)")
        startMemoryTimer()
        startMemoryPressureSource()
    }

    /// 2.4 T48 (M2a): a line on each system memory pressure warning or critical event.
    @MainActor
    private static func startMemoryPressureSource() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak source] in
            guard let source else { return }
            let level = source.data.contains(.critical) ? "critical" : "warning"
            let memory = PlaybackSystemMonitor.memoryUsage()
            LiveTVGlassLiveTrace.log(
                "app memoryPressure level=\(level) footprint=\(Int(memory.virtualMB)) avail=\(Int(memory.availableMB))"
            )
        }
        state.lock.lock()
        state.memoryPressureSource = source
        state.lock.unlock()
        source.resume()
    }

    /// 2.4 T48 (M1): an engine memprobe line, cut to the memory keys; called on engine threads, gated by `log()`.
    /// Review 11 C11-6: only while a glass stream is open (a film's engine adds nothing), with that `open=` count.
    static func noteEngineMemprobe(_ line: String) {
        let open = openStreamCount()
        guard open > 0 else { return }
        let keys: Set<Substring> = [
            "t", "physFP", "vmInt", "vmCmp", "mallocMB", "avioFetchedMB", "pumpWinMB", "avBufAhead", "avBufBehind",
        ]
        let kept = line.split(separator: " ").filter { token in
            guard let equals = token.firstIndex(of: "=") else { return false }
            return keys.contains(token[..<equals])
        }
        TestModeAvio.note(kept) // 2.4 T99: nothing with Test Mode off
        log("memprobe " + kept.joined(separator: " ") + " open=\(open)")
    }

    /// 2.4 T95: how far the engine has cut the open glass stream.
    static let cutEdge = LiveTVGlassCutEdge()

    /// 2.4 T95: every engine line, on engine threads. Only while a glass stream is open with the switch on; a film, a
    /// recording or the switch off stops at the first two checks.
    static func noteEngineLine(_ line: String) {
        guard openStreamCount() > 0, LiveTVGlassSwitch.isOn(in: ProfileSettings.current) else { return }
        cutEdge.note(engineLine: line, nowMs: Int64(ProcessInfo.processInfo.systemUptime * 1_000))
        if let event = LiveTVGlassTraceDetail.event(engineLine: line, place: LiveTVGlassGapJump.tracePlace) { log(event) }
    }

    /// 2.4 T95: one second of a still picture (`LiveTVGlassStillWatch.event`), with the `open=` count as `memprobe`.
    static func noteStill(_ event: String) {
        log("\(event) open=\(openStreamCount())")
    }

    /// 2.4 T41 (A2): every 30 s, a memory line while a glass stream is open; the handler captures nothing.
    @MainActor
    private static func startMemoryTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 30, repeating: 30)
        timer.setEventHandler {
            LiveTVGlassLiveTrace.sampleMemory()
        }
        state.lock.lock()
        state.memoryTimer = timer
        state.lock.unlock()
        timer.resume()
    }

    /// 2.4 T41 (A2): open = registered URLs opened after their last stop (or 1 when only a request is in flight).
    private static func sampleMemory() {
        let open = openStreamCount()
        guard open > 0 else { return }
        let memory = PlaybackSystemMonitor.memoryUsage()
        let host = hostMemoryMB()
        log(
            "mem footprint=\(Int(memory.virtualMB)) avail=\(Int(memory.availableMB)) open=\(open)"
                + " hostFreeMB=\(host.freeMB) hostCmpMB=\(host.compressorMB)"
        )
    }

    /// 2.4 T48 (M3): factored out of `sampleMemory`; open glass streams (see there).
    private static func openStreamCount() -> Int {
        state.lock.lock()
        defer { state.lock.unlock() }
        var openCount = 0
        for key in state.registered.keys {
            if let opened = state.lastOpenUptime[key], opened > (state.lastStopUptime[key] ?? -.infinity) {
                openCount += 1
            }
        }
        return max(openCount, state.inFlight.isEmpty ? 0 : 1)
    }

    /// 2.4 T48 (M2b): the host port, taken once (each `mach_host_self()` adds a send right).
    private static let hostPort = mach_host_self()

    /// 2.4 T48 (M2b): host free and compressor memory in MB (HOST_VM_INFO64); -1 each on failure.
    private static func hostMemoryMB() -> (freeMB: Int, compressorMB: Int) {
        var info = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, host_flavor_t(HOST_VM_INFO64), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return (-1, -1) }
        let pageSize = UInt64(vm_kernel_page_size)
        let free = UInt64(info.free_count) * pageSize / (1024 * 1024)
        let compressor = UInt64(info.compressor_page_count) * pageSize / (1024 * 1024)
        return (Int(free), Int(compressor))
    }

    /// One line, local wall time with ms; nothing before `start()`.
    static func log(_ event: String) {
        // 2.4 T39 (G3): silent with the switch off (read only, never written).
        guard LiveTVGlassSwitch.isOn(in: ProfileSettings.current) else { return }
        let now = Date()
        let clean = event.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
        state.lock.lock()
        defer { state.lock.unlock() }
        guard state.started else { return }
        let line = Line(timestamp: now, text: "\(formatter.string(from: now)) p\(pid) \(clean)")
        appendLocked(line)
        // Queued under the lock, so the file keeps the memory ring's order.
        persist(line)
    }

    /// Registers `url` as a glass stream (its source requests are traced) and logs the open.
    @MainActor
    static func noteOpen(url: URL, site: String, channel: String?) {
        start()
        let label = register(url)
        log("open site=\(site) ch=\(channel ?? "-") \(label)")
    }

    /// 2.4 T32 (R6-7): a random per-process salt, so a label cannot be checked offline against guessed URLs
    /// (labels match within one process only). 2.4 T35 (R7-5): a 128-bit HMAC key (was a 32-bit FNV-1a salt).
    private static let labelKey = SymmetricKey(size: .bits128)

    /// `u=` and 6 hex of `absoluteString`'s keyed hash, keyed per process (2.4 T32 (R6-7)).
    /// 2.4 T35 (R7-5): HMAC<SHA256>, first 3 bytes (was salted FNV-1a, 24 bits).
    static func urlLabel(_ url: URL) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(url.absoluteString.utf8), using: labelKey)
        return "u=" + mac.prefix(3).map { String(format: "%02x", $0) }.joined()
    }

    /// The last source response seen for a registered `url` (`uptime` is `systemUptime`); for T29.c2's F4.
    static func lastResponse(for url: URL) -> (status: Int, retryAfter: String?, uptime: TimeInterval)? {
        state.lock.lock()
        defer { state.lock.unlock() }
        guard let last = state.lastResponses[url.absoluteString] else { return nil }
        return (last.status, last.retryAfter, last.uptime)
    }

    /// 2.4 T35 (R7-1): `url` got a source response at or after its latest open (`noteOpen`); false when unregistered.
    static func respondedSinceOpen(_ url: URL) -> Bool {
        let key = url.absoluteString
        state.lock.lock()
        defer { state.lock.unlock() }
        guard let response = state.lastResponses[key], let opened = state.lastOpenUptime[key] else { return false }
        return response.uptime >= opened
    }

    /// 2.5 T4 (D191): the last answer to `url` since its latest open was "connections in use" or the stream limit.
    static func refusedSinceOpen(_ url: URL) -> Bool {
        respondedSinceOpen(url) && LiveTVGlassRefusalRetry.isRefusal(lastResponse(for: url)?.status)
    }

    /// The ring (the previous file's lines first) for Export Diagnostics; empty when no trace was ever written.
    /// 2.4 T32 (R6-6): empty unless `start()` ran this process or the active profile's Live TV switch is on (no file
    /// read with the switch off; a cold return before any glass open still exports the previous process's lines, 8-8).
    static func exportLines() -> [PlaybackDiagnosticsExportReport.LogLine] {
        state.lock.lock()
        let started = state.started
        state.lock.unlock()
        guard started || LiveTVGlassSwitch.isOn(in: ProfileSettings.current) else { return [] }
        loadIfNeeded()
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.lines.map {
            PlaybackDiagnosticsExportReport.LogLine(timestamp: $0.timestamp, source: source, message: $0.text)
        }
    }

    // MARK: - Settle bookkeeping (LiveTVGlassStreamSettle)

    /// Adds `url`'s in-flight request ids (nil: every registered in-flight request) to the pending-close set; returns
    /// how many this stop marked and the set's size. 2.4 T35 (R7-3): only requests started (`.started`) and not
    /// ended; a stop before any request marks 0. (R6-2) each entry keeps `stopUptime` (a later stop moves it).
    /// 2.4 T35 (R7-2): the stop time is kept per URL, so a request started after it is marked at its `.started`
    /// (2.4 T36 (R8-4): only until the next glass open of any URL).
    static func markPendingClose(url: URL?, stopUptime: TimeInterval) -> (marked: Int, total: Int) {
        state.lock.lock()
        defer { state.lock.unlock() }
        let key = url?.absoluteString
        var marked = 0
        for (id, requestURL) in state.inFlight where key == nil || requestURL == key {
            state.pendingClose[.request(id)] = stopUptime
            marked += 1
        }
        if let key {
            if state.registered[key] != nil { state.lastStopUptime[key] = stopUptime }
        } else {
            for registeredURL in state.registeredOrder { state.lastStopUptime[registeredURL] = stopUptime }
        }
        return (marked, state.pendingClose.count)
    }

    static var pendingCloseCount: Int {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.pendingClose.count
    }

    /// The settle cap passed: the waited-for requests no longer hold later opens (each still logs its close).
    /// 2.4 T32 (R6-2): only entries stopped at or before `stoppedAtOrBefore` (the cap's own stop), never the whole set.
    static func clearPendingClose(stoppedAtOrBefore cutoff: TimeInterval) {
        state.lock.lock()
        for (key, stopUptime) in state.pendingClose where stopUptime <= cutoff {
            state.pendingClose.removeValue(forKey: key)
        }
        state.lock.unlock()
    }

    // MARK: - Source handler

    /// Lock-guarded bookkeeping for registered URLs only; `.metrics` and unregistered requests return at once.
    /// 2.4 T36 (R8-4): a `.started` joins a stop's pending set only if no glass open (of that URL or any) came after it.
    private static func handle(_ event: SourceNetworkDiagnostics.Event) {
        guard event.phase != .metrics, let key = (event.originalURL ?? event.url)?.absoluteString else { return }
        var message: String?
        state.lock.lock()
        // 2.4 T39 (G3): the switch gates output only, in `log()`. 2.4 T46 (C10-2): the bookkeeping below runs with
        // the switch off too, so a stop seen after a switch-off leaves no stale `inFlight`/`pendingClose` entry.
        if let label = state.registered[key] {
            let role = event.role.rawValue
            // 2.4 T32 (R6-3): `.bodyLimitExceeded` is terminal too (emitted as a completion).
            if event.phase == .completed || event.phase == .abandoned || event.phase == .bodyLimitExceeded {
                state.inFlight.removeValue(forKey: event.requestID)
                state.pendingClose.removeValue(forKey: .request(event.requestID))
                message = "closed \(role) \(label) err=\(event.urlErrorCode ?? 0) after \(event.elapsedMilliseconds)ms"
            } else if event.phase == .started {
                // 2.4 T35 (R7-2): in flight from the send; a request started after this URL's latest stop (that
                // stop came after its latest open) is pending under that stop (started between noteStop and the
                // engine stop, or an engine retry/reconnect). 2.4 T36 (R8-4): and no glass open of any URL since
                // (a request from an engine that never noted an open, e.g. the quality probe, does not join).
                state.inFlight[event.requestID] = key
                if let stop = state.lastStopUptime[key], stop >= (state.lastOpenUptime[key] ?? -.infinity),
                   stop >= state.lastAnyOpenUptime {
                    state.pendingClose[.request(event.requestID)] = stop
                }
                message = "start \(role) \(label)"
            } else {
                if state.inFlight[event.requestID] == nil { state.inFlight[event.requestID] = key }
                if event.phase == .response, let status = event.status {
                    state.lastResponses[key] = LastResponse(
                        status: status,
                        retryAfter: event.retryAfter,
                        uptime: ProcessInfo.processInfo.systemUptime
                    )
                    var line = "resp \(status) \(role) \(label)"
                    // 2.4 T61: te= only when the head named one (absent = unknown).
                    if let te = event.transferEncoding {
                        line += " te=\(te.lowercased().replacingOccurrences(of: " ", with: ""))"
                    }
                    message = line
                }
            }
        }
        state.lock.unlock()
        if let message { log(message) }
    }

    private static func register(_ url: URL) -> String {
        let key = url.absoluteString
        let label = urlLabel(url)
        state.lock.lock()
        defer { state.lock.unlock() }
        if state.registered[key] == nil {
            state.registered[key] = label
            state.registeredOrder.append(key)
        }
        let now = ProcessInfo.processInfo.systemUptime
        state.lastOpenUptime[key] = now // 2.4 T35 (R7-1)
        state.lastAnyOpenUptime = now // 2.4 T36 (R8-4)
        while state.registeredOrder.count > maximumRegisteredURLs {
            let busy = Set(state.inFlight.values) // 2.4 T35 (R7-3): in-flight URLs (was: and opened URLs, R6-1)
            guard let index = state.registeredOrder.firstIndex(where: { $0 != key && !busy.contains($0) }) else { break }
            let dropped = state.registeredOrder.remove(at: index)
            state.registered.removeValue(forKey: dropped)
            state.lastResponses.removeValue(forKey: dropped)
            state.lastOpenUptime.removeValue(forKey: dropped) // 2.4 T35 (R7-1)
            state.lastStopUptime.removeValue(forKey: dropped) // 2.4 T35 (R7-2)
        }
        return label
    }

    // MARK: - Lifecycle

    @MainActor
    private static func installLifecycleObservers() {
        let center = NotificationCenter.default
        let names: [(Notification.Name, String)] = [
            (UIApplication.didEnterBackgroundNotification, "app didEnterBackground"),
            (UIApplication.willEnterForegroundNotification, "app willEnterForeground"),
            (UIApplication.didBecomeActiveNotification, "app didBecomeActive"),
            (UIApplication.willResignActiveNotification, "app willResignActive"),
            (UIApplication.willTerminateNotification, "app willTerminate"),
        ]
        var observers: [NSObjectProtocol] = []
        for (name, event) in names {
            let terminates = name == UIApplication.willTerminateNotification
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { _ in
                LiveTVGlassLiveTrace.log(event)
                // The process ends after this notification: the queued lines reach the file first.
                if terminates { LiveTVGlassLiveTrace.queue.sync {} }
            })
        }
        // 2.4 T41 (A2): a memory warning, with the footprint and the memory left.
        observers.append(center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { _ in
            let memory = PlaybackSystemMonitor.memoryUsage()
            LiveTVGlassLiveTrace.log("app memoryWarning footprint=\(Int(memory.virtualMB)) avail=\(Int(memory.availableMB))")
            // 2.4 T48 (M3): with the switch on and a glass stream open, release the logo and URL memory caches.
            if LiveTVGlassSwitch.isOn(in: ProfileSettings.current), LiveTVGlassLiveTrace.openStreamCount() > 0 {
                IPTVLogoImageCache.shared.releaseMemory()
                // Review 11 C11-6: the footprint read again after the release.
                let after = PlaybackSystemMonitor.memoryUsage()
                LiveTVGlassLiveTrace.log("app memoryRelease logos urlcache footprint=\(Int(after.virtualMB))")
            }
        })
        state.lock.lock()
        state.observers = observers
        state.lock.unlock()
    }

    // MARK: - Ring and file

    /// Caller holds the lock.
    private static func appendLocked(_ line: Line) {
        state.lines.append(line)
        state.bytes += line.text.utf8.count + 1
        // 2.4 T95: a line of a kind with its own places pushes out the oldest of that kind, not an open or a stop.
        if LiveTVGlassTraceDetail.of(traceLine: line.text) != nil {
            state.lines = LiveTVGlassTraceDetail.pruned(state.lines) { $0.text }
            state.bytes = state.lines.reduce(0) { $0 + $1.text.utf8.count + 1 }
        }
        trimLocked()
    }

    /// Caller holds the lock: oldest lines go first, those that outlive the others (2.4 T109) after them.
    private static func trimLocked() {
        while state.lines.count > maximumLines || state.bytes > maximumBytes,
              let index = LiveTVGlassTraceDetail.firstToDrop(state.lines, text: { $0.text }) {
            let dropped = state.lines.remove(at: index)
            state.bytes -= dropped.text.utf8.count + 1
        }
    }

    /// The previous run's ring, read once (before any new line in memory), with no handler or observer installed.
    private static func loadIfNeeded() {
        state.lock.lock()
        let needs = !state.loaded
        state.loaded = true
        state.lock.unlock()
        guard needs, let fileURL else { return }
        let previous: [Line] = queue.sync { readFile(fileURL) }
        guard !previous.isEmpty else { return }
        state.lock.lock()
        state.lines = previous + state.lines
        state.bytes = state.lines.reduce(0) { $0 + $1.text.utf8.count + 1 }
        trimLocked()
        state.lock.unlock()
    }

    /// On `queue`: one `<epoch ms>\t<text>` per line.
    private static func readFile(_ fileURL: URL) -> [Line] {
        guard let data = try? Data(contentsOf: fileURL), let text = String(data: data, encoding: .utf8) else { return [] }
        var lines: [Line] = []
        for row in text.split(separator: "\n") {
            guard let tab = row.firstIndex(of: "\t"), let ms = Int64(row[row.startIndex..<tab]) else { continue }
            let body = String(row[row.index(after: tab)...])
            lines.append(Line(timestamp: Date(timeIntervalSince1970: TimeInterval(ms) / 1_000), text: body))
        }
        state.fileLineCount = lines.count
        // 2.4 T95: the file keeps every line until its next rewrite, so the places are counted here too.
        let pruned = LiveTVGlassTraceDetail.pruned(lines) { $0.text }
        return LiveTVGlassTraceDetail.newest(pruned, maximum: maximumLines) { $0.text } // 2.4 T109: was `suffix`
    }

    private static func encode(_ line: Line) -> String {
        "\(Int64((line.timestamp.timeIntervalSince1970 * 1_000).rounded()))\t\(line.text)\n"
    }

    /// Appends the line on `queue`; past twice the ring, the file is rewritten from the memory ring.
    private static func persist(_ line: Line) {
        guard let fileURL else { return }
        queue.async {
            if state.fileLineCount >= maximumLines * 2 {
                state.lock.lock()
                let snapshot = state.lines
                state.lock.unlock()
                let data = Data(snapshot.map(encode).joined().utf8)
                do {
                    try FileManager.default.createDirectory(
                        at: fileURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try data.write(to: fileURL, options: .atomic)
                    state.fileLineCount = snapshot.count
                } catch {
                    noteWriteFailure(error)
                    return
                }
                return
            }
            let data = Data(encode(line).utf8)
            do {
                if !FileManager.default.fileExists(atPath: fileURL.path) {
                    try FileManager.default.createDirectory(
                        at: fileURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try data.write(to: fileURL, options: .atomic)
                } else {
                    let handle = try FileHandle(forWritingTo: fileURL)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                }
                state.fileLineCount += 1
            } catch {
                noteWriteFailure(error)
                return
            }
        }
    }

    /// 2.4 T41 (A1): on `queue`: the process's first file write error becomes one memory-ring line (never `persist`,
    /// which would fail again; domain and code only, no path).
    private static func noteWriteFailure(_ error: Error) {
        guard !state.fileWriteFailed else { return }
        state.fileWriteFailed = true
        let nsError = error as NSError
        let now = Date()
        state.lock.lock()
        defer { state.lock.unlock() }
        let text = "\(formatter.string(from: now)) p\(pid) trace file write failed: \(nsError.domain) \(nsError.code)"
        appendLocked(Line(timestamp: now, text: text))
    }
}

/// 2.4 T29 (F4): a glass open refused with HTTP 503 or 429 whose refusal chain began within `windowSeconds` after our
/// own last glass stop is most likely our old client still held by the provider: it is retried after Retry-After, up
/// to `maxTries`, before any refusal words. Android has no such retry.
enum LiveTVGlassRefusalRetry {
    static let maxTries = 5
    static let windowSeconds = 5.0
    static let defaultDelay = 1.0
    /// 2.5 T4 (D191): the provider counts a stream we stopped for about this long (measured on Android: about 17 s).
    static let lateSeconds = 17.0

    static func isRefusal(_ status: Int?) -> Bool { status == 503 || status == 429 }

    /// 2.5 T4 (D191), asked when `decide` gives no retry: the wait until one last try `lateSeconds` after our own stop,
    /// once per open; nil shows the refusal's words. Android `guidePreviewRefusalReopenDelayMs`.
    static func lateDelay(
        status: Int?,
        alreadyAsked: Bool,
        lastHeldStopUptime: TimeInterval?,
        nowUptime: TimeInterval
    ) -> TimeInterval? {
        guard isRefusal(status), !alreadyAsked, let lastHeldStopUptime else { return nil }
        let since = nowUptime - lastHeldStopUptime
        guard since >= 0, since < lateSeconds else { return nil }
        return lateSeconds - since
    }

    /// Integer seconds clamped to 0.5...5; anything else (missing, HTTP-date form) is `defaultDelay`.
    static func retryAfterSeconds(_ header: String?) -> TimeInterval {
        guard let header, let seconds = Int(header.filter { $0 != " " }) else { return defaultDelay }
        return min(5.0, max(0.5, Double(seconds)))
    }

    /// Why a refusal is not retried; nil when it is.
    static func noRetryReason(
        status: Int?,
        triesSoFar: Int,
        chainOpenUptime: TimeInterval?,
        lastStopUptime: TimeInterval?
    ) -> String? {
        guard isRefusal(status) else { return "not 503/429" }
        guard triesSoFar < maxTries else { return "tries \(maxTries)/\(maxTries)" }
        guard let chainOpenUptime else { return "no open" }
        guard let lastStopUptime else { return "no stop before" }
        let gap = chainOpenUptime - lastStopUptime
        guard gap >= 0, gap <= windowSeconds else { return "open \(Int(gap * 1_000))ms after stop" }
        return nil
    }

    /// The wait before the next try, or nil (no retry).
    static func delay(
        status: Int?,
        triesSoFar: Int,
        chainOpenUptime: TimeInterval,
        lastStopUptime: TimeInterval?,
        retryAfter: String?
    ) -> TimeInterval? {
        guard noRetryReason(
            status: status,
            triesSoFar: triesSoFar,
            chainOpenUptime: chainOpenUptime,
            lastStopUptime: lastStopUptime
        ) == nil else { return nil }
        return retryAfterSeconds(retryAfter)
    }

    /// `delay` for a site, with Retry-After from the trace's last response for `url` (one older than the chain's
    /// open is stale: default), and one trace line either way; no line when `status` is nil (not an HTTP refusal).
    static func decide(
        status: Int?,
        triesSoFar: Int,
        chainOpenUptime: TimeInterval?,
        lastStopUptime: TimeInterval?,
        url: URL?,
        site: String
    ) -> TimeInterval? {
        guard let status else { return nil }
        let label = url.map(LiveTVGlassLiveTrace.urlLabel) ?? "u=-"
        if let reason = noRetryReason(
            status: status,
            triesSoFar: triesSoFar,
            chainOpenUptime: chainOpenUptime,
            lastStopUptime: lastStopUptime
        ) {
            LiveTVGlassLiveTrace.log("refused \(status) no retry (\(reason)) site=\(site) \(label)")
            return nil
        }
        guard let chainOpenUptime else { return nil }
        let last = url.flatMap(LiveTVGlassLiveTrace.lastResponse(for:))
        let retryAfter = last.flatMap { $0.uptime >= chainOpenUptime ? $0.retryAfter : nil }
        guard let wait = delay(
            status: status,
            triesSoFar: triesSoFar,
            chainOpenUptime: chainOpenUptime,
            lastStopUptime: lastStopUptime,
            retryAfter: retryAfter
        ) else { return nil }
        LiveTVGlassLiveTrace.log(
            "refused \(status) retry \(triesSoFar + 1)/\(maxTries) after \(Int(wait * 1_000))ms site=\(site) \(label)"
        )
        return wait
    }
}
