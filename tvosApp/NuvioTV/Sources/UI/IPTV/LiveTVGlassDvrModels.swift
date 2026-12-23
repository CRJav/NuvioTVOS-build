import Foundation

// Server recording through Dispatcharr's DVR REST API (2.4 T6): the Swift copy of Android
// `livetv-core/.../DispatcharrDvrModels.kt` at f017f4c63, recording model and pure rules only (no VOD or replay;
// auto-delete selection since 2.4 T7). Source facts are Android's file doc: a recording row is `channel`, `start_time`,
// `end_time`, `task_id`, `custom_properties`; `custom_properties.status` moves `scheduled` -> `recording` ->
// `completed`, or ends `stopped`/`interrupted`; `custom_properties.file_url` is `/api/channels/recordings/<id>/
// hls/index.m3u8` while recording and `.../<id>/file/` after. Nothing here touches the network or a store.

/// Android `DvrError` (`C/DispatcharrDvrModels.kt:27-53`). Never carries a URL, token, username or password.
/// `switchOff` is tvOS only: the "Nuvio Home Live TV" switch is off for the client's profile, so no request was made.
enum LiveTVGlassDvrError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidServerUrl
    case authFailed
    case notAdmin(userLevel: Int?)
    case forbidden
    case rateLimited(retryAfterSeconds: Int64?)
    case unreachable
    /// HTTP 400; `reason` is Dispatcharr's own validation text (the request carried no credential to echo).
    case rejected(reason: String)
    case httpError(code: Int)
    case parseError(reason: String)
    case switchOff
    /// tvOS only: the login checked fine but the Keychain would not save it.
    case storeFailed

    /// Android's English words and keys (`A/res/values/strings.xml:3923-3931`, `dvrErrorText` in
    /// `A/ui/screens/livetv/LiveTvRecording.kt:404-416`), through the app's localisation.
    var message: String {
        switch self {
        case .invalidServerUrl:
            return L10n.string("livetv_dvr_error_server", fallback: "That provider's server address can't be used.")
        case .authFailed:
            return L10n.string("livetv_dvr_error_auth", fallback: "Dispatcharr refused the Admin login. Check it in Settings → Live TV → Recording.")
        case .notAdmin:
            return L10n.string("livetv_dvr_error_not_admin", fallback: "This Dispatcharr login is not an Admin.")
        case .forbidden:
            return L10n.string("livetv_dvr_error_forbidden", fallback: "Dispatcharr refused this request (HTTP 403).")
        case .rateLimited:
            return L10n.string("livetv_dvr_error_rate_limited", fallback: "Too many Dispatcharr logins. Wait a minute and try again.")
        case .unreachable:
            return L10n.string("livetv_dvr_error_unreachable", fallback: "Dispatcharr could not be reached.")
        case .rejected(let reason):
            return L10n.format("livetv_dvr_error_rejected", fallback: "Dispatcharr said: %1$s", reason)
        case .httpError(let code):
            return L10n.format("livetv_dvr_error_http", fallback: "Dispatcharr returned HTTP %1$d.", code)
        case .parseError:
            return L10n.string("livetv_dvr_error_parse", fallback: "Dispatcharr's answer could not be read.")
        case .switchOff:
            return L10n.string("livetv_dvr_error_switch_off", fallback: "Live TV recording is off for this profile")
        case .storeFailed:
            return L10n.string("livetv_dvr_error_store_failed", fallback: "Could not save the login on this device.")
        }
    }

    var description: String { message }
}

/// Android `DvrLoginCheck` (`:70`): what "check the login" found.
struct LiveTVGlassDvrLoginCheck: Equatable, Sendable {
    let userLevel: Int
    let recordingCount: Int
}

/// Android `DvrRecordingStatus` (`:73`), read from `custom_properties.status` (`C/DispatcharrDvrClient.kt:785-792`).
enum LiveTVGlassDvrRecordingStatus: String, Equatable, Sendable {
    case scheduled, recording, completed, stopped, interrupted, unknown

    /// Lower-cased match of the stored word; anything else (or nothing) is `unknown`.
    init(rawStatus: String?) {
        switch rawStatus?.lowercased() {
        case "scheduled": self = .scheduled
        case "recording": self = .recording
        case "completed": self = .completed
        case "stopped": self = .stopped
        case "interrupted": self = .interrupted
        default: self = .unknown
        }
    }
}

/// Android `DvrRecording` (`:76-102`): one row of `GET /api/channels/recordings/`.
struct LiveTVGlassDvrRecording: Equatable, Sendable, Identifiable {
    let id: Int64
    /// Dispatcharr's `Channel` primary key: the same number as the Xtream `stream_id`.
    let channelId: Int64
    let startEpochMs: Int64
    let endEpochMs: Int64
    let status: LiveTVGlassDvrRecordingStatus
    let title: String?
    let subTitle: String?
    let description: String?
    /// `custom_properties.file_url`, a server-relative path; nil before the recording starts.
    let fileUrl: String?
    /// `custom_properties.file_path` on the Dispatcharr server; nil until Dispatcharr has named the file.
    var filePath: String? = nil
    /// `custom_properties.program.end_time`; nil for a manual recording (no `program` object).
    var programmeEndEpochMs: Int64? = nil

    /// Android `canAddExtraHour` (`:157-160`): only while recording, never twice on the same recording.
    /// `locallyExtended` is the device's extra-hour set (`LiveTVGlassDvrExtendedRecordings`).
    func canAddExtraHour(locallyExtended: Set<Int64>) -> Bool {
        guard status == .recording, !locallyExtended.contains(id) else { return false }
        guard let programmeEndEpochMs else { return true }
        return endEpochMs - programmeEndEpochMs < LiveTVGlassDvr.programmeExtraMs
    }

    /// Android `isPlayable` (`:163-168`): true when the recording has (or is writing) something to play.
    var isPlayable: Bool {
        switch status {
        case .recording, .completed, .stopped, .interrupted: return true
        case .scheduled, .unknown: return false
        }
    }

    /// Android `playbackPath` (`:176-180`): its own `file_url` when it is under this recording's own route and has
    /// no `..`, else HLS while recording and the finished file after. A stored value can never aim the token elsewhere.
    var playbackPath: String {
        let prefix = "/api/channels/recordings/\(id)/"
        if let fileUrl, fileUrl.hasPrefix(prefix), !LiveTVGlassDvr.containsDotDot(fileUrl) {
            return fileUrl
        }
        return status == .recording ? "\(prefix)hls/index.m3u8" : "\(prefix)file/"
    }
}

/// Android `DvrRecordingGroups` (`:105-110`): the Recordings screen's two groups.
struct LiveTVGlassDvrRecordingGroups: Equatable, Sendable {
    /// Not started yet, soonest first. Delete = cancel.
    let scheduled: [LiveTVGlassDvrRecording]
    /// Recording now, finished, stopped or interrupted: newest first. Playable.
    let recorded: [LiveTVGlassDvrRecording]
}

/// Android `DvrProgrammeInfo` (`:193-200`): a guide programme as sent in `custom_properties.program`.
struct LiveTVGlassDvrProgrammeInfo: Equatable, Sendable {
    let title: String?
    let subTitle: String?
    let description: String?
    let startEpochMs: Int64
    let stopEpochMs: Int64
    let tvgId: String?
}

/// Android `DvrScheduleRequest` (`:221-226`): one `POST /api/channels/recordings/` body. `programme` non-nil makes
/// Dispatcharr treat it as a guide recording (pre/post-roll); a start already past is moved to now by the server.
struct LiveTVGlassDvrScheduleRequest: Equatable, Sendable {
    let channelId: Int64
    let startEpochMs: Int64
    let endEpochMs: Int64
    let programme: LiveTVGlassDvrProgrammeInfo?
}

/// Android `DvrSeriesRuleRequest` (`:444`): every airing of `title` in guide `tvgId`, recorded on `channelId`.
/// `tvgId` must not be blank (Dispatcharr would match the title across every channel's guide).
struct LiveTVGlassDvrSeriesRuleRequest: Equatable, Sendable {
    let channelId: Int64
    let tvgId: String
    let title: String
}

/// Android `DvrChannelClients` (`C/RejoinReopen.kt:4-9`): Dispatcharr's view of a channel's clients.
struct LiveTVGlassDvrChannelClients: Equatable, Sendable {
    let count: Int
    /// Each client's `connected_at` epoch seconds; nil when absent.
    let connectedAtEpochSec: [Double?]
    /// Each client's `ip_address` (nil when missing, blank or "unknown"), parallel to `connectedAtEpochSec`.
    let ipAddresses: [String?]
}

/// Android `DvrAutoDeleteRule` (`:305-339`) and its stored form; selection is `LiveTVGlassDvr.recordingsToAutoDelete`.
enum LiveTVGlassDvrAutoDeleteRule: Equatable, Sendable {
    case keepForever
    /// Delete a finished recording once it ended more than `days` days ago.
    case keepDays(Int)
    /// Keep the newest `count` finished recordings of each show; delete older ones.
    case keepNewestPerShow(Int)

    static let dayChoices = [7, 14, 30, 60, 90]
    static let countChoices = [1, 3, 5, 10]

    /// Stored form: `forever`, `days:<n>`, `newest:<n>`.
    var encoded: String {
        switch self {
        case .keepForever: return "forever"
        case .keepDays(let days): return "days:\(days)"
        case .keepNewestPerShow(let count): return "newest:\(count)"
        }
    }

    /// Anything unreadable, missing or non-positive reads back as `keepForever`, never as a deleting rule.
    static func decode(_ stored: String?) -> LiveTVGlassDvrAutoDeleteRule {
        let text = LiveTVGlassDvr.trimmed(stored ?? "")
        var number: Int?
        if let colon = text.firstIndex(of: ":"), let value = Int(text[text.index(after: colon)...]), value > 0 {
            number = value
        }
        if text.hasPrefix("days:"), let number { return .keepDays(number) }
        if text.hasPrefix("newest:"), let number { return .keepNewestPerShow(number) }
        return .keepForever
    }
}

/// Android `DvrAutoDeletePreview` (`C/DispatcharrDvrModels.kt:382-384`): what the auto-delete confirmation names,
/// the first `shown` recordings and how many more there are.
struct LiveTVGlassDvrAutoDeletePreview: Equatable, Sendable {
    let shown: [LiveTVGlassDvrRecording]
    let moreCount: Int
    var total: Int { shown.count + moreCount }
}

/// Android's top-level DVR rules (`C/DispatcharrDvrModels.kt`), as pure functions.
enum LiveTVGlassDvr {
    /// Android `DVR_PROGRAMME_EXTRA_MS` (`:190`): "This program + 1 h" and "+1 h" add one hour.
    static let programmeExtraMs: Int64 = 60 * 60_000
    /// One day in milliseconds (Android `DAY_MS`, `:505`).
    static let dayMs: Int64 = 24 * 60 * 60_000

    /// Android `dvrRecordingsToAutoDelete` (`:350-379`): the recordings `rule` deletes now. Only finished rows
    /// (completed, stopped, interrupted) are candidates. Keep-newest groups by channel and trimmed lower-cased title;
    /// an untitled recording belongs to no show and is never deleted by that rule. Result sorted by id.
    static func recordingsToAutoDelete(
        _ recordings: [LiveTVGlassDvrRecording],
        rule: LiveTVGlassDvrAutoDeleteRule,
        nowEpochMs: Int64
    ) -> [LiveTVGlassDvrRecording] {
        let finished = recordings.filter { $0.status == .completed || $0.status == .stopped || $0.status == .interrupted }
        switch rule {
        case .keepForever:
            return []
        case .keepDays(let days):
            guard days > 0 else { return [] }
            let cutoff = nowEpochMs - Int64(days) * dayMs
            return finished.filter { $0.endEpochMs < cutoff }.sorted { $0.id < $1.id }
        case .keepNewestPerShow(let count):
            guard count > 0 else { return [] }
            var shows: [String: [LiveTVGlassDvrRecording]] = [:]
            for recording in finished {
                guard let title = recording.title else { continue }
                let key = trimmed(title).lowercased()
                guard !key.isEmpty else { continue }
                shows["\(recording.channelId)\u{1}\(key)", default: []].append(recording)
            }
            var toDelete: [LiveTVGlassDvrRecording] = []
            for show in shows.values {
                let newestFirst = show.sorted { ($0.startEpochMs, $0.id) > ($1.startEpochMs, $1.id) }
                toDelete.append(contentsOf: newestFirst.dropFirst(count))
            }
            return toDelete.sorted { $0.id < $1.id }
        }
    }

    /// Android `dvrAutoDeletePreview` (`:387-391`): oldest first (start, then id), up to `max` named, then "and N more".
    static func autoDeletePreview(_ toDelete: [LiveTVGlassDvrRecording], max: Int = 5) -> LiveTVGlassDvrAutoDeletePreview {
        let ordered = toDelete.sorted { ($0.startEpochMs, $0.id) < ($1.startEpochMs, $1.id) }
        let shown = Array(ordered.prefix(Swift.max(max, 0)))
        return LiveTVGlassDvrAutoDeletePreview(shown: shown, moreCount: ordered.count - shown.count)
    }

    /// Android `dvrRecordingFolder` (`:421-435`): the deepest folder every named recording file shares, from
    /// absolute `filePath`s without `..`; nil when no recording has one. Files at the root share `/`.
    static func recordingFolder(_ recordings: [LiveTVGlassDvrRecording]) -> String? {
        var folders: [[String]] = []
        for recording in recordings {
            guard let raw = recording.filePath else { continue }
            let path = trimmed(raw)
            guard path.hasPrefix("/"), !containsDotDot(path) else { continue }
            // Kotlin `substringBeforeLast('/', "")` then `split('/')` without empty parts.
            let folder = path.split(separator: "/", omittingEmptySubsequences: false).dropLast()
            folders.append(folder.filter { !$0.isEmpty }.map(String.init))
        }
        guard var common = folders.first else { return nil }
        for folder in folders.dropFirst() {
            var shared: [String] = []
            for (left, right) in zip(common, folder) {
                guard left == right else { break }
                shared.append(left)
            }
            common = shared
        }
        return "/" + common.joined(separator: "/")
    }

    /// Android `formatDvrTime` (`A/ui/screens/livetv/LiveTvRecording.kt:419-429`): time only (short) when `epochMs`
    /// falls on the same local day as `nowEpochMs`, else short date and short time.
    static func formatTime(epochMs: Int64, nowEpochMs: Int64) -> String {
        let at = Date(timeIntervalSince1970: TimeInterval(epochMs) / 1000)
        let now = Date(timeIntervalSince1970: TimeInterval(nowEpochMs) / 1000)
        let formatter = DateFormatter()
        formatter.locale = AppLocaleManager.shared.locale
        formatter.timeStyle = .short
        formatter.dateStyle = Calendar.current.isDate(at, inSameDayAs: now) ? .none : .short
        return formatter.string(from: at)
    }

    /// Android `groupDvrRecordings` (`:130-142`). A known status decides; an unknown one falls back to the clock.
    /// Scheduled: start then id ascending. Recorded: start then id descending.
    static func groupRecordings(_ recordings: [LiveTVGlassDvrRecording], nowEpochMs: Int64) -> LiveTVGlassDvrRecordingGroups {
        var scheduled: [LiveTVGlassDvrRecording] = []
        var recorded: [LiveTVGlassDvrRecording] = []
        for recording in recordings {
            let isScheduled: Bool
            switch recording.status {
            case .scheduled: isScheduled = recording.endEpochMs > nowEpochMs
            case .unknown: isScheduled = recording.startEpochMs > nowEpochMs
            default: isScheduled = false
            }
            if isScheduled { scheduled.append(recording) } else { recorded.append(recording) }
        }
        return LiveTVGlassDvrRecordingGroups(
            scheduled: scheduled.sorted { ($0.startEpochMs, $0.id) < ($1.startEpochMs, $1.id) },
            recorded: recorded.sorted { ($0.startEpochMs, $0.id) > ($1.startEpochMs, $1.id) }
        )
    }

    /// Android `findOverlappingDvrRecording` (`:280-298`): a scheduled, recording or unknown row on the same channel,
    /// still ending after now, overlapping the request half-open (a start already past counts from now). The soonest
    /// (start, then id) clash wins; nil when none.
    static func findOverlapping(
        _ recordings: [LiveTVGlassDvrRecording],
        request: LiveTVGlassDvrScheduleRequest,
        nowEpochMs: Int64
    ) -> LiveTVGlassDvrRecording? {
        let requestStart = max(request.startEpochMs, nowEpochMs)
        return recordings
            .filter { $0.channelId == request.channelId }
            .filter { $0.status == .scheduled || $0.status == .recording || $0.status == .unknown }
            .filter { $0.endEpochMs > nowEpochMs }
            .filter { $0.startEpochMs < request.endEpochMs && requestStart < $0.endEpochMs }
            .min { ($0.startEpochMs, $0.id) < ($1.startEpochMs, $1.id) }
    }

    /// Android `DispatcharrDvrClient.playbackUrl` (`C/DispatcharrDvrClient.kt:424-427`) before URL parsing:
    /// the base without surrounding spaces or trailing slashes, then the recording's `playbackPath`.
    static func playbackURLString(baseUrl: String, recording: LiveTVGlassDvrRecording) -> String {
        trimmedBaseUrl(baseUrl) + recording.playbackPath
    }

    /// Android `baseUrl.trim().trimEnd('/')` (`C/DispatcharrDvrClient.kt:83`).
    static func trimmedBaseUrl(_ raw: String) -> String {
        var value = trimmed(raw)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    /// Android `dvrChannelIdFromStreamId` (`:447-448`): an Xtream `stream_id` as a Dispatcharr channel id, or nil.
    static func channelId(fromStreamId streamId: String) -> Int64? {
        guard let value = Int64(trimmed(streamId)), value > 0 else { return nil }
        return value
    }

    /// Android `normalizeDvrServerUrl` (`:454-459`): `scheme://host:port` for comparing a provider's server with the
    /// recording login's. Built on `LiveTVGlassSourcesMatching.serverHostPort` (host and port; http/https only) plus
    /// the lower-cased scheme (`http` when missing). Nil when unreadable.
    static func normalizeServerUrl(_ raw: String?) -> String? {
        guard let raw, let hostPort = LiveTVGlassSourcesMatching.serverHostPort(raw) else { return nil }
        return "\(scheme(of: raw))://\(hostPort)"
    }

    /// Same server = equal scheme AND equal `serverHostPort`; false when either side is unreadable.
    static func isSameServer(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let left = normalizeServerUrl(lhs), let right = normalizeServerUrl(rhs) else { return false }
        return left == right
    }

    /// Android `dvrServerHostPort` (`:462-463`): `host:port` for display, never the scheme or a credential.
    static func displayHostPort(_ serverUrl: String) -> String {
        LiveTVGlassSourcesMatching.serverHostPort(serverUrl) ?? serverUrl
    }

    /// Android `dispatcharrChannelUuidFromStreamUrl` + `DISPATCHARR_STREAM_UUID_PATH` (`:475-480`): the channel uuid
    /// in `.../proxy/ts/stream/<uuid>` with an optional trailing slash and query, at the end of the URL; nil when
    /// the URL is not shaped like Dispatcharr's own M3U output. Same match as the regex `find` (first occurrence
    /// whose remainder fits), written without a regex.
    static func channelUuid(fromStreamURL url: String) -> String? {
        let chars = Array(url)
        let marker = Array("/proxy/ts/stream/")
        guard chars.count >= marker.count + 36 else { return nil }
        var start = 0
        while start + marker.count + 36 <= chars.count {
            if Array(chars[start..<(start + marker.count)]) == marker {
                let uuidStart = start + marker.count
                let candidate = String(chars[uuidStart..<(uuidStart + 36)])
                var rest = chars[(uuidStart + 36)...]
                if rest.first == "/" { rest = rest.dropFirst() }
                let tailFits = rest.isEmpty || (rest.first == "?" && !rest.contains { $0 == "\n" || $0 == "\r" })
                if isChannelUuid(candidate), tailFits { return candidate }
            }
            start += 1
        }
        return nil
    }

    /// Android `CHANNEL_UUID_SHAPE` (`C/DispatcharrDvrClient.kt:863`): 8-4-4-4-12 hex digits, either case.
    static func isChannelUuid(_ text: String) -> Bool {
        let chars = Array(text)
        guard chars.count == 36 else { return false }
        for (index, char) in chars.enumerated() {
            if [8, 13, 18, 23].contains(index) {
                guard char == "-" else { return false }
            } else {
                guard char.isHexDigit else { return false }
            }
        }
        return true
    }

    /// Android `isM3uProviderRecordable` (`:499-502`): the playlist URL is on the login's server, or (Dispatcharr
    /// rewrites URLs to the host it was reached by) a sample stream URL is shaped like Dispatcharr's own output.
    static func isM3uProviderRecordable(loginServerUrl: String, playlistUrl: String?, sampleStreamUrl: String?) -> Bool {
        if let playlistUrl, isSameServer(playlistUrl, loginServerUrl) { return true }
        guard let sampleStreamUrl else { return false }
        return channelUuid(fromStreamURL: sampleStreamUrl) != nil
    }

    /// Android `parseClientIp` (`C/RejoinReopen.kt:115-116`): nil when missing, blank or "unknown".
    static func clientIp(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = trimmed(raw)
        guard !value.isEmpty, value.lowercased() != "unknown" else { return nil }
        return value
    }

    /// The lower-cased scheme of a raw address, `http` when it has none (Android adds `http://` when `://` is missing).
    static func scheme(of raw: String) -> String {
        let value = trimmed(raw)
        let chars = Array(value)
        var index = 0
        while index + 2 < chars.count {
            if chars[index] == ":" && chars[index + 1] == "/" && chars[index + 2] == "/" {
                return String(chars[0..<index]).lowercased()
            }
            index += 1
        }
        return "http"
    }

    /// True when `path` contains `..` anywhere (Android `contains("..")`, `:178`).
    static func containsDotDot(_ path: String) -> Bool {
        let chars = Array(path)
        guard chars.count >= 2 else { return false }
        for index in 0..<(chars.count - 1) where chars[index] == "." && chars[index + 1] == "." {
            return true
        }
        return false
    }

    /// Whitespace trim without Foundation (Kotlin `trim()`).
    static func trimmed(_ text: String) -> String {
        var value = Substring(text)
        while let first = value.first, first.isWhitespace { value.removeFirst() }
        while let last = value.last, last.isWhitespace { value.removeLast() }
        return String(value)
    }
}
