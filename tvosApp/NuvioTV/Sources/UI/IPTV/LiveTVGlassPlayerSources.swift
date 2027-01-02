import SwiftUI

// The glass live player's Sources panel (2.3 T5; Android `P/LiveSourcesPanel.kt:86-190`,
// `P/PlayerViewModelLiveOverlay.kt:395-590`; P/ = app/src/main/java/com/nuvio/tv/ui/screens/player/,
// C/ = livetv-core/src/main/kotlin/com/nuvio/tv/livetv/core/). Only reached with "Nuvio Home Live TV" on: the glass
// overlay's Sources button opens it (`PlayerViewModel.openLiveTVGlassSourcesPanel`).

// MARK: - Matching rules (Foundation-free: the stdlib only, so the rules run in the local interpreter, C0007)

/// Pure rules of the Sources panel, copied rule for rule from Android `C/LiveSourcesMatching.kt` (the whole file),
/// `C/LiveTvTimeshift.kt:56-84` (`freeConnectionsSuffix`, `providersSharingServer`).
enum LiveTVGlassSourcesMatching {
    /// Android `LiveSourceCandidate`: one channel copy stripped to what matching needs. `providerID` is the source's
    /// UUID string, `streamID` the copy's raw channel id, `epgID` its raw guide id (`rawGuideID(_:)`).
    struct Candidate: Equatable {
        let providerID: String
        let streamID: String
        let providerName: String
        let channelName: String
        let epgID: String?
    }

    // A leading lineup/region prefix like "USA:", "US |", "UK:": an exact, known list, never any 2-4 letter token
    // (a league prefix like "NBA:" is part of the channel's identity).
    static let knownLineupPrefixes = [
        "USA", "US", "UK", "GB", "CA", "MX", "ES", "BR", "AR", "FR", "DE", "IT", "NZ", "AU"
    ]
    // Android `[:|]`, written `[|:]` so Swift's regex parser never reads `[:` as a POSIX class; the same set.
    private static let countryPrefixRegex = try! Regex(
        "(?i)^(?:" + knownLineupPrefixes.joined(separator: "|") + ")\\s*[|:]\\s*"
    )
    // A trailing quality tag ("HD", "FHD", "UHD", "4K", "720p", "1080p"), optionally parenthesised, stripped
    // repeatedly; never a digit that is part of the name ("ESPN2"), the token list is exact.
    private static let qualityTagSuffixRegex = try! Regex(
        "(?i)[\\s\\-_.]*[(\\[]?(?:HD|FHD|UHD|4K|720p|1080p)[)\\]]?\\s*$"
    )

    /// Android `normalizedChannelName`: strips a known lineup prefix and any trailing quality tags, lowercases, keeps
    /// letters and digits. "ESPN HD", "USA: ESPN-HD" and "espn hd" collapse to one key; "ESPN", "ESPN2" and
    /// "ESPN News" stay distinct. A name with no letters or digits gives "", which never matches.
    static func normalizedChannelName(_ name: String) -> String {
        var stripped = trimmed(name).replacing(countryPrefixRegex, with: "")
        while true {
            let next = stripped.replacing(qualityTagSuffixRegex, with: "")
            if next == stripped { break }
            stripped = next
        }
        var key = String.UnicodeScalarView()
        for scalar in stripped.lowercased().unicodeScalars where isLetterOrDigit(scalar) {
            key.append(scalar)
        }
        return String(key)
    }

    /// Android `matchingLiveSources`: the copies carrying the same broadcast as `current`, `current` first. The union
    /// of the epg-id matches (same non-blank guide id) and the name matches (same `normalizedChannelName`, over every
    /// candidate whatever its guide id), deduplicated by (provider, stream). Just `[current]` is the "none" case.
    static func matchingLiveSources(current: Candidate, candidates: [Candidate]) -> [Candidate] {
        let pool = distinctByKey([current] + candidates)

        let currentEpgID = nonBlank(current.epgID)
        let epgMatches: [Candidate]
        if let currentEpgID {
            epgMatches = pool.filter { nonBlank($0.epgID) == currentEpgID }
        } else {
            epgMatches = []
        }

        let currentKey = normalizedChannelName(current.channelName)
        let nameMatches: [Candidate]
        if currentKey.isEmpty {
            nameMatches = []
        } else {
            nameMatches = pool.filter { normalizedChannelName($0.channelName) == currentKey }
        }

        var matched = distinctByKey(epgMatches + nameMatches)
        if matched.isEmpty { matched = [current] }

        // `current` first, regardless of where the match put it.
        return [current] + matched.filter { !($0.providerID == current.providerID && $0.streamID == current.streamID) }
    }

    /// Android `freeConnectionsSuffix`: " · 0 of 1 free"; nil when either figure is unknown or the max is not positive.
    static func freeConnectionsSuffix(activeConnections: Int?, maxConnections: Int?) -> String? {
        guard let activeConnections, let maxConnections, maxConnections > 0 else { return nil }
        let free = Swift.max(maxConnections - activeConnections, 0)
        return " · \(free) of \(maxConnections) free"
    }

    /// Android `providersSharingServer`: the providers whose server key (`host:port`, `serverHostPort`) is shared with
    /// another configured provider; their rows show no free-connection count. A nil key counts as alone.
    static func providersSharingServer<ID: Hashable>(serverKeysByProviderID: [ID: String?]) -> Set<ID> {
        var idsByKey: [String: [ID]] = [:]
        for (id, key) in serverKeysByProviderID {
            guard let key else { continue }
            idsByKey[key, default: []].append(id)
        }
        var shared = Set<ID>()
        for ids in idsByKey.values where ids.count > 1 {
            shared.formUnion(ids)
        }
        return shared
    }

    /// The raw guide id of a scoped one (`<source uuid>|<raw>`, `IPTVPreparedLineup.scopedGuideID`); a synthetic
    /// name id (`<uuid>|name:<raw channel id>`) or a blank one is no guide id.
    static func rawGuideID(_ scoped: String?) -> String? {
        guard let scoped else { return nil }
        let raw: Substring
        if let bar = scoped.firstIndex(of: "|") {
            raw = scoped[scoped.index(after: bar)...]
        } else {
            raw = Substring(scoped)
        }
        guard !raw.hasPrefix("name:") else { return nil }
        return nonBlank(String(raw))
    }

    // Kotlin `trim()`: leading and trailing whitespace.
    private static func trimmed(_ value: String) -> String {
        guard let first = value.firstIndex(where: { !$0.isWhitespace }),
              let last = value.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(value[first...last])
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmedValue = trimmed(value)
        return trimmedValue.isEmpty ? nil : trimmedValue
    }

    // Kotlin `Char.isLetterOrDigit`: letter categories Lu, Ll, Lt, Lm, Lo and decimal digits Nd.
    private static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber:
            return true
        default:
            return false
        }
    }

    // Kotlin `distinctBy { it.providerId to it.streamId }`: the first of each key, order kept.
    private static func distinctByKey(_ candidates: [Candidate]) -> [Candidate] {
        var seen = Set<String>()
        var result: [Candidate] = []
        for candidate in candidates where seen.insert(candidate.providerID + "\u{1F}" + candidate.streamID).inserted {
            result.append(candidate)
        }
        return result
    }
}

// MARK: - Options

/// One Sources row (Android `LiveSourceOption`): a copy of the broadcast, tuned as `channel` at `backupIndex` (0 the
/// base channel, i + 1 its `backups[i]`, as `LiveTVGlassModel.resolvePlayableChannel`).
struct LiveTVGlassSourceOption: Identifiable, Equatable {
    let channel: IPTVBaseChannel
    let backupIndex: Int
    let providerID: UUID
    let streamID: String
    let name: String
    let logoURL: URL?
    let providerName: String
    let isCurrent: Bool
    /// " · N of M free" once known (Xtream only); nil otherwise.
    var freeConnectionsSuffix: String? = nil

    var id: String { "\(providerID.uuidString)|\(streamID)" }
}

/// The panel's state (Android `isLoadingSources`, `sourcesError`, `sources`).
struct LiveTVGlassSourcesState: Equatable {
    var isLoading = false
    var hasError = false
    var options: [LiveTVGlassSourceOption] = []

    /// Android `hasOtherSources`: more than the current copy.
    var hasOtherSources: Bool { options.count > 1 }
}

extension LiveTVGlassSourcesMatching {
    /// Every copy of `channel`: the base channel, then each backup (its own provider, raw id, name, guide id).
    static func copies(of channel: IPTVBaseChannel) -> [LiveTVGlassSourceOption] {
        var result = [LiveTVGlassSourceOption(
            channel: channel, backupIndex: 0, providerID: channel.sourceID, streamID: channel.rawChannelID,
            name: channel.name, logoURL: channel.logoURL, providerName: channel.sourceName, isCurrent: false
        )]
        for (index, backup) in channel.backups.enumerated() {
            result.append(LiveTVGlassSourceOption(
                channel: channel, backupIndex: index + 1, providerID: backup.sourceID, streamID: backup.rawChannelID,
                name: backup.name, logoURL: backup.logoURL ?? channel.logoURL, providerName: backup.sourceName,
                isCurrent: false
            ))
        }
        return result
    }

    private static func guideID(of copy: LiveTVGlassSourceOption) -> String? {
        if copy.backupIndex == 0 { return copy.channel.guideID }
        let index = copy.backupIndex - 1
        guard copy.channel.backups.indices.contains(index) else { return nil }
        return copy.channel.backups[index].guideID
    }

    private static func candidate(_ copy: LiveTVGlassSourceOption) -> Candidate {
        Candidate(
            providerID: copy.providerID.uuidString, streamID: copy.streamID, providerName: copy.providerName,
            channelName: copy.name, epgID: rawGuideID(guideID(of: copy))
        )
    }

    /// Android `showLiveSourcesPanel` (`P/PlayerViewModelLiveOverlay.kt:448-485`): the rows for the copy playing
    /// (`current` at `backupIndex`) among every copy of `channels`, current first. Off the main actor: the lineup
    /// can hold thousands of channels.
    static func options(
        current: IPTVBaseChannel,
        backupIndex: Int,
        channels: [IPTVBaseChannel]
    ) async -> [LiveTVGlassSourceOption] {
        let currentCopies = copies(of: current)
        let playing = currentCopies.first { $0.backupIndex == backupIndex } ?? currentCopies[0]
        var copiesByKey: [String: LiveTVGlassSourceOption] = [:]
        var candidates: [Candidate] = []
        for channel in channels {
            for copy in copies(of: channel) {
                if copiesByKey[copy.id] == nil { copiesByKey[copy.id] = copy }
                candidates.append(candidate(copy))
            }
        }
        let matched = matchingLiveSources(current: candidate(playing), candidates: candidates)
        return matched.compactMap { match -> LiveTVGlassSourceOption? in
            let key = "\(match.providerID)|\(match.streamID)"
            let isCurrent = key == playing.id
            guard let copy = isCurrent ? playing : copiesByKey[key] else { return nil }
            return LiveTVGlassSourceOption(
                channel: copy.channel, backupIndex: copy.backupIndex, providerID: copy.providerID,
                streamID: copy.streamID, name: copy.name, logoURL: copy.logoURL,
                providerName: copy.providerName, isCurrent: isCurrent
            )
        }
    }

    /// Android `normalizeDvrServerUrl` then `dvrServerHostPort` (`C/DispatcharrDvrModels.kt:454-463`): `host:port`
    /// of a saved server address, tolerating a missing scheme, letter case, a trailing slash and a path; nil when
    /// unreadable or not http(s) (okhttp `toHttpUrlOrNull`). Never the scheme, never a credential.
    static func serverHostPort(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let withScheme = value.contains("://") ? value : "http://\(value)"
        guard let components = URLComponents(string: withScheme),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        let port = components.port ?? (scheme == "https" ? 443 : 80)
        return "\(host):\(port)"
    }

    /// Android `attachFreeConnectionsToSources` (`P/PlayerViewModelLiveOverlay.kt:497-523`): one account-info read per
    /// distinct provider among `options`, sequentially, skipping providers that share a server with any saved
    /// source (enabled or not); the options with their suffixes. A failed read leaves that provider's rows bare.
    static func withFreeConnections(
        _ options: [LiveTVGlassSourceOption],
        profileID: String
    ) async -> [LiveTVGlassSourceOption] {
        let sources = (try? IPTVSourceStore().load(profileID: profileID)) ?? []
        var sourcesByID: [UUID: IPTVSource] = [:]
        var serverKeys: [UUID: String?] = [:]
        for source in sources where sourcesByID[source.id] == nil {
            sourcesByID[source.id] = source
            serverKeys[source.id] = serverHostPort(source.playlistURL)
        }
        let sharedServerIDs = providersSharingServer(serverKeysByProviderID: serverKeys)
        var usageByProviderID: [UUID: LiveTVGlassConnectionUsage.Usage] = [:]
        var asked = Set<UUID>()
        for option in options where asked.insert(option.providerID).inserted && !sharedServerIDs.contains(option.providerID) {
            guard !Task.isCancelled else { break }
            guard let source = sourcesByID[option.providerID] else { continue }
            if let usage = await LiveTVGlassConnectionUsage.xtream(source) {
                usageByProviderID[option.providerID] = usage
            }
        }
        return options.map { option in
            var updated = option
            updated.freeConnectionsSuffix = usageByProviderID[option.providerID].flatMap {
                freeConnectionsSuffix(activeConnections: $0.active, maxConnections: $0.max)
            }
            return updated
        }
    }
}

// MARK: - Connection usage

/// Android `LiveTvRepository.xtreamConnectionUsage` (`LiveTvRepository.kt:708-719`, timeout 3,000 ms `:68`): an
/// Xtream source's `user_info` active and max connections; nil for any other kind, an incomplete source, a failed
/// or unauthenticated answer, or no answer within the timeout. Nothing is logged: the URL carries the credentials.
enum LiveTVGlassConnectionUsage {
    typealias Usage = LiveTVGlassFreeConnection.Count // 2.6.1 T5: was a struct here

    static let timeoutNanoseconds: UInt64 = 3_000_000_000

    static func xtream(_ source: IPTVSource) async -> Usage? {
        guard source.kind == .xtream,
              let server = URL(string: source.playlistURL),
              let username = source.username, !username.isEmpty,
              let password = source.password, !password.isEmpty else { return nil }
        let credentials = IPTVXtreamCredentials(
            server: server,
            username: username,
            password: password,
            output: source.transportPreference.xtreamOutput,
            userAgent: source.customUserAgent
        )
        guard let url = IPTVXtreamClient.apiURL(credentials: credentials, action: nil) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        // As `IPTVXtreamClient.request` (`IPTVXtreamClient.swift:135-137`).
        let resolvedUA = credentials.userAgent?.trimmingCharacters(in: .whitespacesAndNewlines)
        request.setValue((resolvedUA?.isEmpty == false ? resolvedUA : nil) ?? "NuvioTV", forHTTPHeaderField: "User-Agent")
        let readRequest = request
        return await withTaskGroup(of: Usage?.self) { group in
            group.addTask {
                guard let response = try? await IPTVBoundedDataDownloader.download(
                    readRequest, in: IPTVAuthenticatedSession.shared, maximumBytes: 1024 * 1024
                ) else { return nil }
                return parse(response.data)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Android `XtreamClient.parseAccountInfo` (`C/XtreamClient.kt:220-245`): `user_info.auth` 1, then `active_cons`
    /// and `max_connections`, each a number or a numeric string.
    private static func parse(_ data: Data) -> Usage? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let userInfo = root["user_info"] as? [String: Any],
              intField(userInfo["auth"]) == 1 else { return nil }
        return Usage(active: intField(userInfo["active_cons"]), max: intField(userInfo["max_connections"]))
    }

    private static func intField(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}

// MARK: - One more stream (2.6.1 T5)

extension LiveTVGlassFreeConnection {
    /// The provider's count; nil when it is unknown (`LiveTVGlassConnectionUsage.xtream`). To be read beside the
    /// channel's address.
    static func count(sourceID: UUID, profileID: String?) async -> Count? {
        guard let profileID else { return nil }
        // Off the main actor: the store reads the Keychain.
        let source = await Task.detached(priority: .userInitiated) { () -> IPTVSource? in
            let sources = (try? IPTVSourceStore().load(profileID: profileID)) ?? []
            return sources.first(where: { $0.id == sourceID })
        }.value
        guard let source else { return nil }
        return await LiveTVGlassConnectionUsage.xtream(source)
    }

    /// May provider `sourceID` open one more stream? Everything that adds or replaces a tile asks this before it stops
    /// or opens anything, and acts on the answer without another await; a cancelled caller checks that itself.
    /// `own`: our streams on that provider (`LiveTVGlassMultiviewController.ownStreams`).
    @MainActor
    static func mayOpenOneMore(
        sourceID: UUID,
        profileID: String?,
        first: Count?,
        own: @MainActor () -> OwnStreams
    ) async -> Bool {
        await mayOpen(
            first: first,
            own: own,
            readAgain: {
                await LiveTVGlassStreamSettle.waitRemainder(
                    since: LiveTVGlassStreamSettle.nowUptime,
                    minimumSeconds: LiveTVGlassStreamSettle.serverCloseSeconds
                )
                guard !Task.isCancelled else { return nil }
                return await count(sourceID: sourceID, profileID: profileID)
            },
            log: { line in
                LiveTVGlassLiveTrace.start()
                LiveTVGlassLiveTrace.log(line)
            }
        )
    }

    /// The words of a refusal, as for a stream the provider itself refuses.
    static func refusal(providerName: String) -> String {
        LiveTVGlassLiveErrorWords.httpErrorMessage(
            status: 503, providerName: providerName.isEmpty ? "Live TV" : providerName
        )
    }
}

// MARK: - Panel

/// Android `LiveSourcesPanel` (`P/LiveSourcesPanel.kt:51-190`): right-anchored, 480dp wide, title and Close, then a
/// loading indicator, the error, the "none" message, or the rows. Focus: Close when there is nothing to pick, else
/// the first row (`:60-69`). Points = Android dp x 2 (sp x 2). Android's header message (connections in use) is not
/// built here.
struct LiveTVGlassSourcesPanel: View {
    @ObservedObject var viewModel: PlayerViewModel

    @FocusState private var focus: Focus?

    private enum Focus: Hashable {
        case close
        case row(String)
    }

    private var state: LiveTVGlassSourcesState { viewModel.liveTVGlassSources }

    /// Android LaunchedEffect keys (`:60`), on the row ids: a suffix arriving later does not move focus.
    private var focusKey: String {
        "\(state.isLoading)|\(state.hasError)|" + state.options.map(\.id).joined(separator: ",")
    }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                header
                Spacer()
                    .frame(height: LiveTVGlassTokens.spacingLG)
                content
                Spacer(minLength: 0)
            }
            .padding(LiveTVGlassTokens.spacingXL)
            .frame(width: Metrics.panelWidth, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: LiveTVGlassTokens.spacingLG,
                    bottomLeadingRadius: LiveTVGlassTokens.spacingLG,
                    style: .continuous
                )
                .fill(Metrics.backgroundElevated)
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .transition(.move(edge: .trailing).combined(with: .opacity))
        .onExitCommand { viewModel.closeSidePanel() }
        .task(id: focusKey) {
            guard !state.isLoading else { return }
            try? await Task.sleep(nanoseconds: 32_000_000)
            guard !Task.isCancelled else { return }
            if state.hasError || !state.hasOtherSources {
                focus = .close
            } else if let first = state.options.first {
                focus = .row(first.id)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text(L10n.string("live_overlay_sources_title", fallback: "Sources"))
                .font(Metrics.headlineSmall)
                .foregroundStyle(Metrics.textPrimary)
            Spacer(minLength: LiveTVGlassTokens.spacingSM)
            let focused = focus == .close
            Button {
                viewModel.closeSidePanel()
            } label: {
                Text(L10n.string("episodes_panel_close", fallback: "Close"))
                    .font(LiveTVGlassTokens.labelLarge)
                    .foregroundStyle(focused ? LiveTVGlassTokens.focusedContent : Metrics.textPrimary)
                    .padding(.horizontal, LiveTVGlassTokens.spacingMD)
                    .padding(.vertical, LiveTVGlassTokens.spacingSM)
                    .background(
                        RoundedRectangle(cornerRadius: Metrics.radiusXL, style: .continuous)
                            .fill(focused ? LiveTVGlassTokens.focusedFill : Metrics.backgroundCard)
                    )
                    .scaleEffect(focused ? LiveTVGlassTokens.focusedScale : 1)
            }
            .buttonStyle(PlainLabelButtonStyle())
            .focused($focus, equals: .close)
        }
    }

    @ViewBuilder
    private var content: some View {
        if state.isLoading {
            ProgressView()
                .tint(Metrics.textPrimary)
                .frame(maxWidth: .infinity)
        } else if state.hasError {
            Text(L10n.string("live_overlay_sources_error", fallback: "Couldn't load other sources for this channel"))
                .font(LiveTVGlassTokens.bodyMedium)
                .foregroundStyle(LiveTVGlassTokens.error)
        } else if !state.hasOtherSources {
            Text(L10n.string("live_overlay_sources_none", fallback: "No other sources carry this channel"))
                .font(LiveTVGlassTokens.bodyMedium)
                .foregroundStyle(Metrics.textSecondary)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: LiveTVGlassTokens.spacingSM) {
                    ForEach(state.options) { option in
                        row(option)
                    }
                }
                .padding(.vertical, LiveTVGlassTokens.spacingXS)
            }
            .focusSection()
        }
    }

    /// Android `LiveSourceRow` (`:136-190`): name (titleMedium), provider plus suffix (bodySmall, tertiary), "Now
    /// Playing" on the current row (labelMedium, primary) over a SurfaceVariant fill.
    private func row(_ option: LiveTVGlassSourceOption) -> some View {
        let focused = focus == .row(option.id)
        return Button {
            viewModel.selectLiveTVGlassSource(option)
        } label: {
            HStack(alignment: .center, spacing: LiveTVGlassTokens.spacingSM) {
                VStack(alignment: .leading, spacing: LiveTVGlassTokens.spacingXXS) {
                    Text(option.name)
                        .font(Metrics.titleMedium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(focused ? LiveTVGlassTokens.focusedContent : Metrics.textPrimary)
                    Text(option.providerName + (option.freeConnectionsSuffix ?? ""))
                        .font(LiveTVGlassTokens.bodySmall)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(focused ? LiveTVGlassTokens.focusedContent.opacity(0.6) : Metrics.textTertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if option.isCurrent {
                    Text(L10n.string("live_overlay_sources_current", fallback: "Now Playing"))
                        .font(Metrics.labelMedium)
                        .foregroundStyle(focused ? LiveTVGlassTokens.focusedContent : Metrics.primary)
                }
            }
            .padding(.horizontal, Metrics.rowPaddingH)
            .padding(.vertical, Metrics.rowPaddingV)
            .background(
                RoundedRectangle(cornerRadius: Metrics.radiusXL, style: .continuous)
                    .fill(focused
                          ? LiveTVGlassTokens.focusedFill
                          : (option.isCurrent ? Metrics.surfaceVariant : Metrics.backgroundCard))
            )
            .scaleEffect(focused ? LiveTVGlassTokens.focusedScale : 1)
        }
        .buttonStyle(PlainLabelButtonStyle())
        .focused($focus, equals: .row(option.id))
    }
}

/// The label as drawn: focus is shown by the label itself (as the overlay's buttons).
private struct PlainLabelButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// Android theme values not in `LiveTVGlassTokens` (WHITE theme, Android's default).
private enum Metrics {
    static let panelWidth: CGFloat = 960         // Android LiveSourcesPanel.kt:75 480dp
    static let radiusXL: CGFloat = 32            // Android ShapeTokens.kt:52 xl 16dp
    static let rowPaddingH: CGFloat = 28         // Android LiveSourcesPanel.kt:161 14dp
    static let rowPaddingV: CGFloat = 24         // Android LiveSourcesPanel.kt:161 12dp
    static let titleMedium = Font.system(size: 32, weight: .medium)   // Android Type.kt titleMedium 16sp
    /// Type.kt defines no headlineSmall: tv-material3's default, 24sp normal.
    static let headlineSmall = Font.system(size: 48, weight: .regular)
    static let labelMedium = Font.system(size: 24, weight: .medium)   // Android Type.kt labelMedium 12sp
    static let textPrimary = Color.white                                // Android Color.kt:131 white
    static let textSecondary = Color(red: 0xB3 / 255.0, green: 0xB3 / 255.0, blue: 0xB3 / 255.0) // neutral400
    static let textTertiary = Color(red: 0x80 / 255.0, green: 0x80 / 255.0, blue: 0x80 / 255.0)  // neutral600
    static let primary = Color(red: 0x9E / 255.0, green: 0x9E / 255.0, blue: 0x9E / 255.0)       // neutral500
    static let backgroundElevated = Color(red: 0x1A / 255.0, green: 0x1A / 255.0, blue: 0x1A / 255.0) // neutral900
    static let backgroundCard = Color(red: 0x22 / 255.0, green: 0x22 / 255.0, blue: 0x22 / 255.0) // White neutral850
    static let surfaceVariant = Color(red: 0x2D / 255.0, green: 0x2D / 255.0, blue: 0x2D / 255.0) // neutral800
}
