import Foundation
import AetherEngine

// 2.3 T8: the glass live player's backup stream and open-failure words (Android build 21 item 8 and telly item 3).
// Above `PURE END`: ports of Android's pure logic, Foundation's Date/Calendar/TimeZone only (run locally, C0007).
// Below: the app part (the message picker over AetherEngine's `PlaybackErrorInfo`, the no-picture text).

/// Android `C/LiveBackupStream.kt:8-30` `LiveBackupAfter`: "Try a backup after" (Settings > Live TV > Playback).
/// `.retries` waits for the normal retries to run out; the others also start a backup when the first frame has not
/// shown that long after the open (Android: after the provider granted the connection; tvOS has no such event).
enum LiveTVGlassBackupAfter: String, CaseIterable {
    case retries = "RETRIES"
    case seconds5 = "SECONDS_5"
    case seconds10 = "SECONDS_10"

    var delayMs: Int64? {
        switch self {
        case .retries: return nil
        case .seconds5: return 5_000
        case .seconds10: return 10_000
        }
    }

    /// The next choice on OK, wrapping round.
    func next() -> LiveTVGlassBackupAfter {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        return all[(index + 1) % all.count]
    }

    /// A missing or unknown stored value reads as `.retries`.
    static func fromStored(_ name: String?) -> LiveTVGlassBackupAfter {
        guard let name, let value = LiveTVGlassBackupAfter(rawValue: name) else { return .retries }
        return value
    }

    /// Android `liveBackupTimerDeadlineMs`: `delayMs` after the start, never before; nil with no start or `.retries`.
    static func timerDeadlineMs(after: LiveTVGlassBackupAfter, startedAtMs: Int64?) -> Int64? {
        guard let delay = after.delayMs, let started = startedAtMs else { return nil }
        return started + delay
    }
}

/// A stream's identity (Android `providerId to streamId`): the source id and the source's raw channel id.
struct LiveTVGlassBackupKey: Hashable {
    let providerID: String
    let streamID: String
}

/// Android `LiveSourceCandidate` (`C/LiveSourcesMatching.kt:10-16`): one stream, as the backup switch matches it.
struct LiveTVGlassBackupCandidate: Equatable {
    let providerID: String
    let streamID: String
    let providerName: String
    let channelName: String
    /// The tvg-id (`guideID`).
    let epgID: String?

    var key: LiveTVGlassBackupKey { LiveTVGlassBackupKey(providerID: providerID, streamID: streamID) }
}

enum LiveTVGlassBackupRules {
    /// Android `liveBackupCandidates` (`C/LiveBackupStream.kt:32-49`): other streams carrying the same broadcast as
    /// `current`, **tvg-id matches only**, never `current` itself, never one in `excluded` (hidden or locked, or
    /// tried); each once, in pool order.
    static func liveBackupCandidates(
        current: LiveTVGlassBackupCandidate,
        candidates: [LiveTVGlassBackupCandidate],
        excluded: Set<LiveTVGlassBackupKey> = []
    ) -> [LiveTVGlassBackupCandidate] {
        guard let tvgID = trimmedNonEmpty(current.epgID) else { return [] }
        let currentKey = current.key
        var seen = Set<LiveTVGlassBackupKey>()
        var result: [LiveTVGlassBackupCandidate] = []
        for candidate in candidates {
            guard candidate.epgID.map(trimmed) == tvgID else { continue }
            let key = candidate.key
            guard key != currentKey, !excluded.contains(key), seen.insert(key).inserted else { continue }
            result.append(candidate)
        }
        return result
    }

    /// Kotlin `trim()`: drops leading and trailing characters <= U+0020.
    static func trimmed(_ value: String) -> String {
        let scalars = Array(value.unicodeScalars)
        guard let first = scalars.firstIndex(where: { $0.value > 0x20 }),
              let last = scalars.lastIndex(where: { $0.value > 0x20 }) else { return "" }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars[first...last])
        return String(out)
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let result = trimmed(value)
        return result.isEmpty ? nil : result
    }
}

/// Android `LiveBackupDecision` (`C/LiveBackupStream.kt:51-65`).
enum LiveTVGlassBackupDecision: Equatable {
    /// The callback belongs to an older tune: ignore it.
    case stale
    /// Follow the action owns the channel: no switch (never on tvOS, which has no Follow the action).
    case followOwns
    /// Every backup was tried (or none exists): show the error.
    case exhausted
    /// Play this one next; it is already marked as tried.
    case switchTo(LiveTVGlassBackupCandidate)
}

/// Android `LiveBackupCoordinator` (`C/LiveBackupStream.kt:67-128`): one tune's tried streams and generation. A tune
/// is what the viewer asked for (opening a channel, a zap, Sources); a backup switch keeps the tried set but gets a
/// new generation, so callbacks from the stream it replaced are ignored.
final class LiveTVGlassBackupCoordinator {
    private var tried: [LiveTVGlassBackupKey] = []
    private var lastKey: LiveTVGlassBackupKey?
    private var pendingBackupKey: LiveTVGlassBackupKey?

    /// Bumped on every tune and every backup switch.
    private(set) var generation = 0

    /// True when the last `onChannelShown` started a new tune (not a backup switch or a reconnect).
    private(set) var lastWasNewTune = false

    func triedKeys() -> Set<LiveTVGlassBackupKey> { Set(tried) }

    /// The stream now playing. The same one again (a reconnect) changes nothing; the one a backup switch was heading
    /// for keeps the tried set; anything else is a new tune.
    func onChannelShown(_ key: LiveTVGlassBackupKey) {
        lastWasNewTune = false
        if key == lastKey { return }
        generation += 1
        if key == pendingBackupKey {
            addTried(key)
        } else {
            tried.removeAll()
            addTried(key)
            lastWasNewTune = true
        }
        pendingBackupKey = nil
        lastKey = key
    }

    /// Picks the next backup for the stream playing at `generation`, or says why there is none.
    func decide(
        generation: Int,
        current: LiveTVGlassBackupCandidate,
        candidates: [LiveTVGlassBackupCandidate],
        excluded: Set<LiveTVGlassBackupKey>,
        followOwns: Bool
    ) -> LiveTVGlassBackupDecision {
        if generation != self.generation { return .stale }
        if followOwns { return .followOwns }
        addTried(current.key)
        guard let next = LiveTVGlassBackupRules.liveBackupCandidates(
            current: current,
            candidates: candidates,
            excluded: excluded.union(tried)
        ).first else { return .exhausted }
        addTried(next.key)
        pendingBackupKey = next.key
        return .switchTo(next)
    }

    /// A chosen backup could not be started (no URL): forget that it is the pending one.
    func backupFailedToStart(generation: Int) {
        if generation == self.generation { pendingBackupKey = nil }
    }

    /// Kotlin LinkedHashSet add: kept once, in first-added order.
    private func addTried(_ key: LiveTVGlassBackupKey) {
        if !tried.contains(key) { tried.append(key) }
    }
}

/// Android `BackupTimerOwnerAction` / `backupTimerOwnerAction` (`C/LiveBackupTimerOwner.kt`): what the timer's backup
/// does with the running channel change when the backup is ready to open.
enum LiveTVGlassBackupTimerOwnerAction: Equatable {
    /// Nothing newer is running: cancel it if active and open the backup.
    case switchNow
    /// The stream-end wait's own reconnect took over meanwhile: cancel it and open the backup.
    case cancelReconnectAndSwitch
    /// The viewer acted meanwhile (zap, LIVE, Sources): their action wins and no backup opens.
    case yield

    static func decide(ownerPresentAndActive: Bool, ownerIsSeenAtTimer: Bool, ownerIsEndReconnect: Bool) -> Self {
        if !ownerPresentAndActive || ownerIsSeenAtTimer { return .switchNow }
        if ownerIsEndReconnect { return .cancelReconnectAndSwitch }
        return .yield
    }
}

/// Android `DispatcharrLiveStreamError` (`C/DispatcharrLiveStreamError.kt`): why a live stream request did not play.
enum LiveTVGlassDispatcharrError: Equatable {
    case connectionsInUse
    case authFailed
    case streamNotFound
    case userStreamLimit
    case unreachable
    case noPicture
    case other(httpStatusCode: Int?)

    /// Dispatcharr 503 bodies that are not the connection limit (`C/DispatcharrLiveStreamError.kt:61-80`).
    static let knownNonConnectionLimit503Reasons = [
        "Failed to register client",
        "Channel resources unavailable",
        "Channel is stopping, retry shortly",
        "No available streams for this channel",
        "No compatible active profile found for any assigned stream",
        "No active profiles found for any assigned stream"
    ]

    /// Android `classifyDispatcharrLiveStreamError` (`:82-105`). A 503 with no usable body is `connectionsInUse`.
    static func classify(httpStatusCode: Int?, responseBody: String?, answered: Bool = false) -> LiveTVGlassDispatcharrError {
        guard let httpStatusCode else { return answered ? .noPicture : .unreachable }
        switch httpStatusCode {
        case 401, 403: return .authFailed
        case 404: return .streamNotFound
        case 429: return .userStreamLimit
        case 503:
            let body = responseBody?.lowercased()
            let isKnownOtherReason = body.map { text in
                knownNonConnectionLimit503Reasons.contains { text.contains($0.lowercased()) }
            } ?? false
            return isKnownOtherReason ? .other(httpStatusCode: 503) : .connectionsInUse
        default:
            return .other(httpStatusCode: httpStatusCode)
        }
    }
}

/// Android `LiveOpenFailureKind` (`P/LiveOpenFailure.kt:14-37`): how a live open failed, for the message wording.
enum LiveTVGlassOpenFailureKind: Equatable {
    /// The server answered with an HTTP error status.
    case httpStatus
    /// Nothing answered: the connection could not be made or timed out while connecting ("Could not reach").
    case noAnswer
    /// The server answered but sent nothing playable.
    case answeredNoPicture

    /// Android `liveOpenFailureKind(httpStatus, failedWhileConnecting)`: a status wins; then connecting; else answered.
    static func of(httpStatus: Int?, failedWhileConnecting: Bool) -> LiveTVGlassOpenFailureKind {
        if httpStatus != nil { return .httpStatus }
        if failedWhileConnecting { return .noAnswer }
        return .answeredNoPicture
    }

    /// URL errors that mean nothing answered: timed out, cannot find host, cannot connect, lost connection
    /// (-1005 is not here: the connection was made), not connected to the internet.
    static let noAnswerURLErrorCodes: Set<Int> = [-1001, -1003, -1004, -1006, -1009]

    /// AetherEngine kinds that are the player's own failure, not the source's (Android ExoPlaybackException
    /// TYPE_RENDERER): these never get the no-picture cut.
    static let rendererErrorKinds: Set<PlaybackErrorKind> = [
        .softwarePipelineFailed, .dolbyVisionRequiresHardware, .audioSessionFailed, .audioBridgeProducedNoOutput,
        .audioTrackSwitchFailed, .encryptedWithoutKey, .decryptionFailed
    ]

    /// The HTTP status the engine carried: `sourceRefused`/`sourceRateLimited` with `underlyingCode` in 100...599.
    static func httpStatus(kind: PlaybackErrorKind, underlyingCode: Int?) -> Int? {
        guard kind == .sourceRefused || kind == .sourceRateLimited,
              let code = underlyingCode, (100...599).contains(code) else { return nil }
        return code
    }

    /// The kind from AetherEngine's error fields (Android reads them off the ExoPlayer error chain).
    static func of(kind: PlaybackErrorKind, underlyingDomain: String?, underlyingCode: Int?) -> LiveTVGlassOpenFailureKind {
        let failedWhileConnecting = underlyingDomain == NSURLErrorDomain
            && underlyingCode.map { noAnswerURLErrorCodes.contains($0) } == true
        return of(
            httpStatus: httpStatus(kind: kind, underlyingCode: underlyingCode),
            failedWhileConnecting: failedWhileConnecting
        )
    }

    /// Android `liveNoPictureCutApplies` (`P/PlayerRuntimeControllerErrorRecovery.kt:856-861`): before the first
    /// frame, not a renderer error, answered with nothing playable.
    static func noPictureCutApplies(
        kind: PlaybackErrorKind,
        underlyingDomain: String?,
        underlyingCode: Int?,
        hasRenderedFirstFrame: Bool
    ) -> Bool {
        guard !hasRenderedFirstFrame, !rendererErrorKinds.contains(kind) else { return false }
        return of(kind: kind, underlyingDomain: underlyingDomain, underlyingCode: underlyingCode) == .answeredNoPicture
    }
}

/// Android `LiveNoPictureMessage` (`C/LiveNoPictureMessage.kt:17-69`): which text a live channel that answered but
/// sent no picture gets.
enum LiveTVGlassNoPictureMessage: Equatable {
    /// An event channel: "Nothing is airing", with its start (a time still ahead) when the name has one.
    case nothingAiring(startsAt: Date?)
    /// Any other channel.
    case notSending

    /// The zone of the `M.D h:mm AM/PM` stamp in provider event channel names (INFERRED US Eastern, as Android).
    static let eventChannelNameZone = TimeZone(identifier: "America/New_York")!

    /// `channelName`'s message; `now` places the name's start time, if any.
    static func message(channelName: String, now: Date) -> LiveTVGlassNoPictureMessage {
        guard channelNameIsEventListing(channelName) else { return .notSending }
        guard let start = eventChannelNameStart(channelName, now: now, nameZone: eventChannelNameZone),
              start > now else { return .nothingAiring(startsAt: nil) }
        return .nothingAiring(startsAt: start)
    }

    /// Android `channelNameIsEventListing` (`C/SportsChannelMatching.kt:413-451`): a numbered "NAME nnn:" prefix, an
    /// `M.D h:mm` stamp, a league tag ("NFL 02:") or a matchup separator ("@", "vs", "v", "at"). Java regex
    /// semantics: ASCII digits and whitespace.
    static func channelNameIsEventListing(_ channelName: String) -> Bool {
        let patterns: [(String, Bool)] = [
            (#"^\s*[A-Za-z0-9][A-Za-z0-9+.\- ]{0,24}?[\s\-]\d{2,4}\s*:"#, false), // EVENT_LISTING_PREFIX
            (#"\d{1,2}\.\d{1,2}\s+\d{1,2}:\d{2}"#, false), // EVENT_LISTING_STAMP
            (#"^\s*(NCAAB|NCAAF|NFL|NBA|NHL|MLB|WNBA|MLS|EPL|UFC)\s+\d{2,}\s*:"#, true), // LEAGUE_TAG_PREFIX
            (#"(?:^|\s)(@|vs\.?|v|at)(?:\s|$)"#, true) // MATCHUP_SEPARATOR
        ]
        for (pattern, ignoresCase) in patterns {
            guard let base = try? Regex(pattern) else { continue }
            let regex = base.asciiOnlyDigits().asciiOnlyWhitespace().ignoresCase(ignoresCase)
            if (try? regex.firstMatch(in: channelName)) != nil { return true }
        }
        return false
    }

    /// Android `eventChannelNameStart`: the start in the name's `M.D h:mm AM/PM` stamp, read in `nameZone`, in the
    /// year that puts it nearest to `now`. Nil with no stamp or no real date and time.
    static func eventChannelNameStart(_ channelName: String, now: Date, nameZone: TimeZone) -> Date? {
        guard let stamp = eventStamp(in: channelName) else { return nil }
        let (month, day, hour12, minute, pm) = stamp
        guard (1...12).contains(month), (1...31).contains(day), (1...12).contains(hour12), (0...59).contains(minute) else {
            return nil
        }
        let hour = (hour12 % 12) + (pm ? 12 : 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = nameZone
        let nowYear = calendar.dateComponents([.year], from: now).year ?? 0
        var best: Date?
        for year in (nowYear - 1)...(nowYear + 1) {
            var components = DateComponents()
            components.year = year
            components.month = month
            components.day = day
            components.hour = hour
            components.minute = minute
            guard let date = calendar.date(from: components) else { continue }
            // Java LocalDate.of throws on 2.30; Calendar rolls it over, so a date that moved is not real.
            let back = calendar.dateComponents([.year, .month, .day], from: date)
            guard back.year == year, back.month == month, back.day == day else { continue }
            // Kotlin minByOrNull: the first of equals wins.
            if let current = best {
                let currentGap = abs(current.timeIntervalSince1970.rounded(.down) - now.timeIntervalSince1970.rounded(.down))
                let gap = abs(date.timeIntervalSince1970.rounded(.down) - now.timeIntervalSince1970.rounded(.down))
                if gap < currentGap { best = date }
            } else {
                best = date
            }
        }
        return best
    }

    /// Android `liveNoPictureStartsToday`: `startsAt` falls on `now`'s day in `tvZone`.
    static func startsToday(_ startsAt: Date, now: Date, tvZone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tvZone
        let a = calendar.dateComponents([.year, .month, .day], from: startsAt)
        let b = calendar.dateComponents([.year, .month, .day], from: now)
        return a.year == b.year && a.month == b.month && a.day == b.day
    }

    /// Android's `h:mm a` (today) or `EEE h:mm a` (another day), in `tvZone`, with the calendar's own AM/PM and
    /// short weekday symbols (`Locale.getDefault()` there, the device locale here).
    static func startsText(_ startsAt: Date, now: Date, tvZone: TimeZone, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tvZone
        calendar.locale = locale
        let parts = calendar.dateComponents([.hour, .minute, .weekday], from: startsAt)
        let hour24 = parts.hour ?? 0
        let minute = parts.minute ?? 0
        let hour12 = hour24 % 12 == 0 ? 12 : hour24 % 12
        let marker = hour24 < 12 ? calendar.amSymbol : calendar.pmSymbol
        let time = "\(hour12):" + (minute < 10 ? "0\(minute)" : "\(minute)") + " \(marker)"
        guard !startsToday(startsAt, now: now, tvZone: tvZone) else { return time }
        let symbols = calendar.shortWeekdaySymbols
        let weekday = parts.weekday ?? 1
        guard symbols.indices.contains(weekday - 1) else { return time }
        return symbols[weekday - 1] + " " + time
    }

    /// The first `(\d{1,2})\.(\d{1,2})\s+(\d{1,2}):(\d{2})\s*(AM|PM)` (case-insensitive, ASCII digits) in `name`.
    static func eventStamp(in name: String) -> (month: Int, day: Int, hour12: Int, minute: Int, pm: Bool)? {
        let chars = Array(name.unicodeScalars)
        func isDigit(_ i: Int) -> Bool { i < chars.count && chars[i].value >= 48 && chars[i].value <= 57 }
        func isSpace(_ i: Int) -> Bool {
            guard i < chars.count else { return false }
            switch chars[i].value {
            case 0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D: return true
            default: return false
            }
        }
        func number(_ from: Int, _ length: Int) -> Int {
            var value = 0
            for i in from..<(from + length) { value = value * 10 + Int(chars[i].value - 48) }
            return value
        }
        func lower(_ i: Int) -> UInt32 {
            guard i < chars.count else { return 0 }
            let v = chars[i].value
            return (v >= 65 && v <= 90) ? v + 32 : v
        }
        // Regex backtracking over the two {1,2} digit groups: greedy first, then one digit.
        func digitRuns(_ at: Int) -> [Int] {
            guard isDigit(at) else { return [] }
            return isDigit(at + 1) ? [2, 1] : [1]
        }
        for start in 0..<chars.count {
            for monthLength in digitRuns(start) {
                let dot = start + monthLength
                guard dot < chars.count, chars[dot] == "." else { continue }
                for dayLength in digitRuns(dot + 1) {
                    var i = dot + 1 + dayLength
                    guard isSpace(i) else { continue }
                    while isSpace(i) { i += 1 }
                    for hourLength in digitRuns(i) {
                        let colon = i + hourLength
                        guard colon < chars.count, chars[colon] == ":",
                              isDigit(colon + 1), isDigit(colon + 2) else { continue }
                        var j = colon + 3
                        while isSpace(j) { j += 1 }
                        let first = lower(j)
                        guard (first == 97 || first == 112), lower(j + 1) == 109 else { continue }
                        return (
                            number(start, monthLength),
                            number(dot + 1, dayLength),
                            number(i, hourLength),
                            number(colon + 1, 2),
                            first == 112
                        )
                    }
                }
            }
        }
        return nil
    }
}

// MARK: - PURE END

/// Android `LiveBackupTrigger` (`P/PlayerLiveBackup.kt:27-38`): where a backup attempt came from (logged).
enum LiveTVGlassBackupTrigger: String {
    /// The open error's no-picture cut (Android FATAL_EXO).
    case fatal = "FATAL"
    /// The open error's retries ran out.
    case retriesExhausted = "RETRIES_EXHAUSTED"
    /// The stall watch or the stream-end handler gave up.
    case stall = "STALL"
    /// "Try a backup after" 5 s / 10 s.
    case timer = "TIMER"
}

/// What the automatic switch can pick from (Android `LiveBackupPool`): the showing channel, its backups, then the
/// bridge's other channels and their backups, in that order; hidden or locked base channels (and their backups) are
/// excluded. Each stream's base channel and backup index, to resolve it.
struct LiveTVGlassBackupPool {
    let candidates: [LiveTVGlassBackupCandidate]
    let entries: [LiveTVGlassBackupKey: (channel: IPTVBaseChannel, backupIndex: Int)]
    let excluded: Set<LiveTVGlassBackupKey>

    init(current: IPTVBaseChannel, channels: [IPTVBaseChannel], isBlocked: (IPTVBaseChannel) -> Bool) {
        var candidates: [LiveTVGlassBackupCandidate] = []
        var entries: [LiveTVGlassBackupKey: (channel: IPTVBaseChannel, backupIndex: Int)] = [:]
        var excluded = Set<LiveTVGlassBackupKey>()
        let others = channels.filter { $0.id != current.id }
        for channel in [current] + others {
            let blocked = channel.id != current.id && isBlocked(channel)
            for backupIndex in 0...channel.backups.count {
                let candidate = Self.candidate(channel: channel, backupIndex: backupIndex)
                candidates.append(candidate)
                if entries[candidate.key] == nil { entries[candidate.key] = (channel, backupIndex) }
                if blocked { excluded.insert(candidate.key) }
            }
        }
        self.candidates = candidates
        self.entries = entries
        self.excluded = excluded
    }

    /// 2.6 T9: also every stream of a provider that had no free stream for this game.
    func excludedKeys(closedProviderIDs: Set<String>) -> Set<LiveTVGlassBackupKey> {
        guard !closedProviderIDs.isEmpty else { return excluded }
        return excluded.union(candidates.filter { closedProviderIDs.contains($0.providerID) }.map(\.key))
    }

    /// The stream at `backupIndex` of `channel` (0 = the channel itself, i = `backups[i - 1]`).
    static func candidate(channel: IPTVBaseChannel, backupIndex: Int) -> LiveTVGlassBackupCandidate {
        if backupIndex > 0, channel.backups.indices.contains(backupIndex - 1) {
            let backup = channel.backups[backupIndex - 1]
            return LiveTVGlassBackupCandidate(
                providerID: backup.sourceID.uuidString,
                streamID: backup.rawChannelID,
                providerName: backup.sourceName,
                channelName: backup.name,
                epgID: tvgID(backup.guideID)
            )
        }
        return LiveTVGlassBackupCandidate(
            providerID: channel.sourceID.uuidString,
            streamID: channel.rawChannelID,
            providerName: channel.sourceName,
            channelName: channel.name,
            epgID: tvgID(channel.guideID)
        )
    }

    /// The tvg-id inside a lineup guide id: `IPTVChannelGrouping.scopedGuideID` prefixes "<source uuid>|" (a base
    /// channel's may be a member source's); a synthetic "name:" id is no tvg-id.
    static func tvgID(_ guideID: String?) -> String? {
        guard var value = guideID else { return nil }
        if let bar = value.firstIndex(of: "|"), UUID(uuidString: String(value[..<bar])) != nil {
            value = String(value[value.index(after: bar)...])
        }
        return value.hasPrefix("name:") ? nil : value
    }
}

/// Android `liveChannelHttpErrorMessage` (`P/PlayerRuntimeControllerErrorRecovery.kt:271-292`) and the live branch
/// of `toDisplayMessage` (`:408-429`): the words for a glass live error, nil when Android has none (today's
/// diagnostic text then stays). `noPictureChannelName` is set only when the no-picture cut applies.
enum LiveTVGlassLiveErrorWords {
    static func message(info: PlaybackErrorInfo?, providerName: String, noPictureChannelName: String?) -> String? {
        guard let info else { return nil }
        if let status = LiveTVGlassOpenFailureKind.httpStatus(kind: info.kind, underlyingCode: info.underlyingCode) {
            // The engine does not expose the response body: every 503 reads as connections in use (D168 on).
            return httpErrorMessage(status: status, providerName: providerName)
        }
        let kind = LiveTVGlassOpenFailureKind.of(
            kind: info.kind,
            underlyingDomain: info.underlyingDomain,
            underlyingCode: info.underlyingCode
        )
        if let noPictureChannelName, kind == .answeredNoPicture {
            return noPictureText(channelName: noPictureChannelName)
        }
        if kind == .noAnswer {
            return unreachable(providerName)
        }
        return nil
    }

    /// Android `isLiveConnectionOrUserStreamLimitError` (`:357-365`): retrying won't free a connection.
    static func isConnectionOrUserStreamLimit(_ info: PlaybackErrorInfo?) -> Bool {
        guard let info,
              let status = LiveTVGlassOpenFailureKind.httpStatus(kind: info.kind, underlyingCode: info.underlyingCode)
        else { return false }
        switch LiveTVGlassDispatcharrError.classify(httpStatusCode: status, responseBody: nil) {
        case .connectionsInUse, .userStreamLimit: return true
        default: return false
        }
    }

    static func httpErrorMessage(status: Int, providerName: String) -> String {
        switch LiveTVGlassDispatcharrError.classify(httpStatusCode: status, responseBody: nil) {
        case .connectionsInUse:
            return L10n.format(
                "live_tv_error_connections_in_use",
                fallback: "All connections for %1$s are in use. Stop another stream and try again.",
                providerName
            )
        case .authFailed:
            return L10n.format(
                "live_tv_error_auth_failed",
                fallback: "%1$s rejected this login. Check the username and password in Settings.",
                providerName
            )
        case .streamNotFound:
            return L10n.format(
                "live_tv_error_stream_not_found",
                fallback: "%1$s has no channel at this id. Try reloading the playlist.",
                providerName
            )
        case .unreachable, .noPicture:
            // Android: NoPicture only for a null status with answered = true, never here.
            return unreachable(providerName)
        case .userStreamLimit:
            return L10n.string(
                "live_tv_error_user_stream_limit",
                fallback: "You are already watching the maximum number of streams for this login."
            )
        case .other(let code):
            return L10n.format(
                "live_tv_error_other",
                fallback: "%1$s returned an error (HTTP %2$d). Try again in a moment.",
                providerName, code ?? status
            )
        }
    }

    private static func unreachable(_ providerName: String) -> String {
        L10n.format(
            "live_tv_error_unreachable",
            fallback: "Could not reach %1$s. Check the network connection and try again.",
            providerName
        )
    }

    /// Android `liveNoPictureText` (`P/LiveOpenFailure.kt:64-83`): the headline, plus "Starts <time>" on a second
    /// line when the event name's start is still ahead (the time alone today, day and time otherwise, TV zone).
    static func noPictureText(channelName: String, now: Date = Date(), tvZone: TimeZone = .current) -> String {
        switch LiveTVGlassNoPictureMessage.message(channelName: channelName, now: now) {
        case .notSending:
            return L10n.string(
                "live_no_picture_not_sending",
                fallback: "This channel is not sending a picture right now."
            )
        case .nothingAiring(let startsAt):
            let headline = L10n.string(
                "live_no_picture_nothing_airing",
                fallback: "Nothing is airing on this channel right now"
            )
            guard let startsAt else { return headline }
            let formatted = LiveTVGlassNoPictureMessage.startsText(
                startsAt, now: now, tvZone: tvZone, locale: Locale.current
            )
            return headline + "\n" + L10n.format("live_no_picture_starts", fallback: "Starts %1$s", formatted)
        }
    }
}
