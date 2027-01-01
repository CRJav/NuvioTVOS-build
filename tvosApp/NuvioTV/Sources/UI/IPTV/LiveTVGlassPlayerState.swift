import Foundation

/// The live player's glass context (2.3 T1; Android `P/LiveOverlayState.kt:67-75`): what the glass player knows of
/// the channel it plays, its provider and the ordered channel list it zaps through. Begun by the glass screen's
/// `play` and, with "Nuvio Home Live TV" on, by Home's live row, right before the player opens; read once by
/// `PlayerViewModel.load` (origin `.liveTV`, switch on). With the switch off nothing begins one, so every read is nil.
struct LiveTVGlassPlayerContext: Equatable {
    let token: UUID
    let channelID: String
    let channelName: String
    let logoURL: URL?
    let providerID: UUID
    let providerName: String
    /// The full channel; nil when the player opens from Home.
    let channel: IPTVBaseChannel?
    let programmes: [IPTVProgramme]
    /// The ordered list the player zaps through; empty from Home, a reminder's Watch and search.
    let channelList: [IPTVBaseChannel]
    /// `channelID`'s index in `channelList`; nil when absent. 2.3 T6: a zap passes it explicitly, so a channel
    /// listed twice keeps the index it was played at (Android `LiveOverlayUiState.channelIndex`).
    let channelIndex: Int?
    /// The channel's `IPTVFavoritesStore` key (2.3 T3, the info bar's star): the caller's, else the full channel's
    /// `IPTVFavoritesStore.key(sourceID:channelID:)` (rule `IPTVChannelGrouping.swift:501`); nil when neither.
    let favoriteKey: String?

    /// The player meta's id (`"iptv:<channelID>"`, as the glass screen and Home build it).
    var metaID: String { "iptv:\(channelID)" }

    init(
        channelID: String,
        channelName: String,
        logoURL: URL?,
        providerID: UUID,
        providerName: String,
        channel: IPTVBaseChannel?,
        programmes: [IPTVProgramme],
        channelList: [IPTVBaseChannel],
        favoriteKey: String? = nil,
        channelIndex: Int? = nil
    ) {
        self.token = UUID()
        self.channelID = channelID
        self.channelName = channelName
        self.logoURL = logoURL
        self.providerID = providerID
        self.providerName = providerName
        self.channel = channel
        self.programmes = programmes
        self.channelList = channelList
        self.channelIndex = channelIndex ?? channelList.firstIndex { $0.id == channelID }
        self.favoriteKey = favoriteKey
            ?? channel.map { IPTVFavoritesStore.key(sourceID: $0.sourceID, channelID: $0.rawChannelID) }
    }

    /// A Home row channel's programmes (switch on only): its raw guide id from the source's disk lineup, keys as
    /// `IPTVBaseChannel.guideLookupKeys` (scoped guide id, then the synthetic name id), the first key with entries
    /// in `guide` (the guide Home already loaded); [] when nothing matches.
    static func homeProgrammes(
        item: IPTVHomeLiveChannelItem,
        profileID: String,
        source: IPTVSource,
        guide: [IPTVProgramme]
    ) -> [IPTVProgramme] {
        guard !guide.isEmpty else { return [] }
        let snapshot = IPTVLineupDiskCache.shared.loadLineup(profileID: profileID, source: source)?.snapshot
        let rawGuideID = snapshot?.channels.first(where: { $0.id == item.rawChannelID })?.guideID
            ?? snapshot?.addonChannels.first(where: { $0.id == item.rawChannelID })?.guideID
        var keys: [String] = []
        if let rawGuideID, !rawGuideID.isEmpty {
            keys.append(IPTVPreparedLineup.scopedGuideID(sourceID: item.sourceID, rawGuideID: rawGuideID))
        }
        keys.append(IPTVPreparedLineup.syntheticNameGuideID(sourceID: item.sourceID, rawChannelID: item.rawChannelID))
        for key in keys {
            let entries = guide.filter { $0.channelID == key }
            if !entries.isEmpty { return entries }
        }
        return []
    }
}

/// Pure rules of the glass live info bar (2.3 T3), copied rule for rule from Android `C/LiveOverlayProgress.kt`,
/// `C/LiveTvNowPlaying.kt:10-15`, `C/LiveOverlayChips.kt:32-98` and `LiveTvRepository.kt:722-731`
/// (C/ = livetv-core/src/main/kotlin/com/nuvio/tv/livetv/core/). Standard library and Foundation only.
enum LiveTVGlassOverlayRules {
    /// Android `LiveStreamTechnicalInfo` (`C/LiveOverlayChips.kt:12-24`); a field nobody could read stays nil.
    struct TechnicalInfo: Equatable {
        var providerName: String? = nil
        var videoHeightPx: Int? = nil
        var frameRate: Double? = nil
        var videoCodecRaw: String? = nil
        var audioCodecRaw: String? = nil
        var bitrateBps: Int64? = nil
    }

    static func epochMs(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }

    /// Whole minutes left, rounded up, never negative (`C/LiveOverlayProgress.kt` minutesLeftInProgramme).
    static func minutesLeft(nowMs: Int64, stopMs: Int64) -> Int {
        let remainingMs = stopMs - nowMs
        if remainingMs <= 0 { return 0 }
        return Int((remainingMs + 59_999) / 60_000)
    }

    /// Elapsed share of the programme in 0...1; 0 for a zero or negative duration (programmeProgressFraction).
    static func progressFraction(nowMs: Int64, startMs: Int64, stopMs: Int64) -> Double {
        let duration = stopMs - startMs
        if duration <= 0 { return 0 }
        let elapsed = nowMs - startMs
        return min(max(Double(elapsed) / Double(duration), 0), 1)
    }

    /// On now (start <= now < end) and the first programme starting at or after its end (or now), by start, ties
    /// in list order (`LiveTvRepository.kt:722-731`).
    static func nowAndNext(_ programmes: [IPTVProgramme], at now: Date) -> (current: IPTVProgramme?, next: IPTVProgramme?) {
        let sorted = programmes.enumerated().sorted { lhs, rhs in
            if lhs.element.start != rhs.element.start { return lhs.element.start < rhs.element.start }
            return lhs.offset < rhs.offset
        }.map { $0.element }
        let current = sorted.first { now >= $0.start && now < $0.end }
        let after = current?.end ?? now
        let next = sorted.first { $0.start >= after }
        return (current, next)
    }

    /// `C/LiveOverlayChips.kt:32-46` normalizeVideoCodecLabel.
    static func videoCodecLabel(_ raw: String?) -> String? {
        let value = trimmed(raw?.lowercased() ?? "")
        if value.isEmpty { return nil }
        if value.contains("avc") || value.contains("h264") || value.contains("h.264") { return "H.264" }
        if value.contains("hvc") || value.contains("hev") || value.contains("h265") || value.contains("h.265") { return "HEVC" }
        if value.contains("av01") || value.contains("av1") { return "AV1" }
        if value.contains("vp9") { return "VP9" }
        if value.contains("vp8") { return "VP8" }
        if value.contains("mpeg2") || value.contains("mp2v") { return "MPEG-2" }
        return nil
    }

    /// `C/LiveOverlayChips.kt:49-68` normalizeAudioCodecLabel; every E-AC-3 spelling is tested before AC3.
    static func audioCodecLabel(_ raw: String?) -> String? {
        let value = trimmed(raw?.lowercased() ?? "")
        if value.isEmpty { return nil }
        if value.contains("eac3") || value.contains("eac-3") || value.contains("e-ac-3")
            || value.contains("ec-3") || value.contains("ec3") { return "EAC3" }
        if value.contains("ac3") || value.contains("ac-3") { return "AC3" }
        if value.contains("aac") || value.contains("mp4a") { return "AAC" }
        if value.contains("opus") { return "Opus" }
        if value.contains("flac") { return "FLAC" }
        if value.contains("mp3") || value.contains("mpga") { return "MP3" }
        if value.contains("dts") { return "DTS" }
        return nil
    }

    /// "6.9 Mbps" (`C/LiveOverlayChips.kt:71-76`, `%.1f` in Locale.US, half up); nil for unknown or <= 0.
    static func bitrateLabel(_ bitrateBps: Int64?) -> String? {
        guard let bps = bitrateBps, bps > 0 else { return nil }
        let tenths = (bps + 50_000) / 100_000
        return "\(tenths / 10).\(tenths % 10) Mbps"
    }

    /// "720p" (`C/LiveOverlayChips.kt:79-82`); nil for unknown or <= 0.
    static func resolutionLabel(_ videoHeightPx: Int?) -> String? {
        guard let height = videoHeightPx, height > 0 else { return nil }
        return "\(height)p"
    }

    /// "60fps", Math.round (half up) of the rate (`C/LiveOverlayChips.kt:85-88`); nil for unknown or <= 0.
    static func frameRateLabel(_ frameRate: Double?) -> String? {
        guard let fps = frameRate, fps > 0 else { return nil }
        return "\(Int((fps + 0.5).rounded(.down)))fps"
    }

    /// Provider, resolution, frame rate, video codec, audio codec, bitrate; unknown ones left out (`:91-98`).
    static func chipLabels(_ info: TechnicalInfo) -> [String] {
        let provider = info.providerName.map(trimmed).flatMap { $0.isEmpty ? nil : $0 }
        return [
            provider,
            resolutionLabel(info.videoHeightPx),
            frameRateLabel(info.frameRate),
            videoCodecLabel(info.videoCodecRaw),
            audioCodecLabel(info.audioCodecRaw),
            bitrateLabel(info.bitrateBps)
        ].compactMap { $0 }
    }

    /// Kotlin `trim()`: leading and trailing whitespace off.
    private static func trimmed(_ value: String) -> String {
        guard let first = value.firstIndex(where: { !$0.isWhitespace }),
              let last = value.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(value[first...last])
    }
}

/// Hands the glass context to the player (2.3 T1). One context at a time; `end(token:)` clears only its own.
@MainActor
final class LiveTVGlassPlayerSession {
    static let shared = LiveTVGlassPlayerSession()

    private(set) var current: LiveTVGlassPlayerContext?
    /// 2.3 T5: the Sources panel's candidates (the glass model's listable channels), registered by the glass
    /// screen's bridge setup; nil from Home. `begin` keeps it; `clear()` and the matching `end(token:)` drop it.
    private(set) var sourceCandidates: (@MainActor () -> [IPTVBaseChannel])?
    /// 2.3 T6: the zap's lock check (the glass model's `isChannelLockedOut`, Android isChannelLockedFor), registered
    /// with the candidates; nil from Home = nothing locked. Kept and dropped as `sourceCandidates`.
    private(set) var channelLockCheck: (@MainActor (IPTVBaseChannel) -> Bool)?
    /// 2.3 T10: set by the player around a backup's `markChannelTuned` (synchronous); the glass screen's
    /// `onChannelTuned` then skips Recently Watched, written on the backup's first frame (Android
    /// `P/PlayerLiveBackup.kt:224-232`).
    var defersRecentRecord = false
    /// 2.6 T9: the game Sports opened this channel for; asked when the player would show an error. Nil for every other open.
    private(set) var game: (any SportsPlayerQuestion)?
    /// 2.6 T9: Sports opened this player: Back returns there, and no preview takes the stream back. Stays over a channel
    /// change inside the player.
    private(set) var isFromSports = false

    /// A player that is about to open (the guide, a Home row, Multiview's full screen, Sports).
    /// - Parameter isFromSports: 2.6 T24: Multiview's full screen, when a player from Sports opened that Multiview: Back
    ///   still returns to Sports. The game is over with the player that had it.
    func begin(_ context: LiveTVGlassPlayerContext, isFromSports: Bool = false) {
        current = context
        dropSports()
        self.isFromSports = isFromSports
    }

    /// Sports, right after `begin`.
    func setGame(_ game: any SportsPlayerQuestion) {
        self.game = game
        isFromSports = true
    }

    /// A channel change inside the player. The viewer's own choice ends the game's search for a channel; `keepsGame`: a copy
    /// or a channel the player itself went to.
    func moveOn(to context: LiveTVGlassPlayerContext, keepsGame: Bool = false) {
        current = context
        if !keepsGame { game = nil }
    }

    func setSourceCandidates(_ provider: @escaping @MainActor () -> [IPTVBaseChannel]) {
        sourceCandidates = provider
    }

    func setChannelLockCheck(_ check: @escaping @MainActor (IPTVBaseChannel) -> Bool) {
        channelLockCheck = check
    }

    /// The current context when it is for this player meta id, else nil.
    func context(forMetaID metaID: String) -> LiveTVGlassPlayerContext? {
        guard let current, current.metaID == metaID else { return nil }
        return current
    }

    func end(token: UUID) {
        if current?.token == token {
            current = nil
            sourceCandidates = nil
            channelLockCheck = nil
            dropSports()
        }
    }

    func clear() {
        current = nil
        sourceCandidates = nil
        channelLockCheck = nil
        dropSports()
    }

    private func dropSports() {
        game = nil
        isFromSports = false
    }
}

/// Which URL the glass player's live-edge reconnect opens (2.3 T4), copied from Android `P/LiveRestorePolicy.kt:10-42`.
/// Pure. LIVE passes appInitiated true, mustRestore false: no URL is then `.silent`.
enum LiveTVGlassRestorePolicy {
    /// Android RETRY_DELAY_MS.
    static let retryDelayNanoseconds: UInt64 = 1_500_000_000

    enum Outcome: Equatable {
        /// Open `url`; `fresh` false = the provider gave none, this is the URL the channel last played from.
        case open(url: String, fresh: Bool)
        /// No URL at all: show the stream-ended error.
        case showError
        /// No URL and nothing to tell the viewer.
        case silent
    }

    /// True when the provider gave no URL on the first ask and the channel must come back: ask once more.
    static func asksAgain(freshURL: String?, mustRestore: Bool) -> Bool {
        mustRestore && isBlank(freshURL)
    }

    static func outcome(freshURL: String?, lastURL: String?, mustRestore: Bool, appInitiated: Bool) -> Outcome {
        if let freshURL, !isBlank(freshURL) { return .open(url: freshURL, fresh: true) }
        if mustRestore, let lastURL, !isBlank(lastURL) { return .open(url: lastURL, fresh: false) }
        if mustRestore || !appInitiated { return .showError }
        return .silent
    }

    private static func isBlank(_ value: String?) -> Bool {
        value?.allSatisfy(\.isWhitespace) ?? true
    }
}

/// The CC button's short press (2.3 T4), copied from Android `toggleLiveCaptions`
/// (`P/PlayerViewModelLiveOverlay.kt:186-218`). Pure; `tracks` exclude the player's "off" row.
enum LiveTVGlassCaptionsRule {
    struct Track: Equatable {
        let id: String
        let name: String
        let codec: String
        let isSelected: Bool
    }

    enum Action: Equatable {
        case unavailable
        case turnOff
        case turnOn(id: String)
    }

    /// No tracks: unavailable; one selected: off; else the CEA-608 track (both engines report the codec in
    /// `SubtitleTrack.codec`, FFmpeg's `eia_608`; Android matches its own injected name) or the first.
    static func action(tracks: [Track]) -> Action {
        guard let first = tracks.first else { return .unavailable }
        if tracks.contains(where: \.isSelected) { return .turnOff }
        let cea608 = tracks.first { $0.codec.lowercased().contains("608") || $0.name.lowercased().contains("608") }
        return .turnOn(id: (cea608 ?? first).id)
    }

    /// Android `showLiveCaptionsNote` (`:262-270`): the note hides after 1.8 s.
    static let noteNanoseconds: UInt64 = 1_800_000_000
}
