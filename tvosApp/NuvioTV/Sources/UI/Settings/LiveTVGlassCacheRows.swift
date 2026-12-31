import SwiftUI

/// Settings > Advanced > Cache, Live TV rows (2.2.1 T8; Android DataStorageSettingsScreen.kt:225-320): the size of
/// the profile's Live TV lineup, guide and (2.5 T7) film files, then "Live TV guide and channels" with one block per provider
/// (channel count, last updates, "Update guide only" and "Update channels and guide", the page's own result line).
/// Draws nothing unless the "Nuvio Home Live TV" switch is on for an active profile, so the Cache group is
/// unchanged with it off. Runs go through `LiveTVGlassReloader` (which ignores them with the switch off).
struct LiveTVGlassCacheRows: View {
    let accentColor: Color

    @AppStorage(LiveTVGlassSwitch.storageKey) private var liveTVGlass = LiveTVGlassSwitch.defaultValue

    var body: some View {
        if liveTVGlass && !activeProfileID.isEmpty {
            LiveTVGlassCacheContent(accentColor: accentColor, profileID: activeProfileID)
                .id(activeProfileID)
        }
    }

    private var activeProfileID: String {
        ProfileSettings.activeProfileID ?? ""
    }

    /// Android formatStorageBytes (livetv-core HomePagesLogic.kt:249-260): 1 KB = 1024 B, negatives clamp to 0,
    /// "512 B", "3.4 KB", "12.0 MB", "1.25 GB"; Locale.US digits (rounded half up, as Java's %.1f / %.2f).
    static func formatStorageBytes(_ bytes: Int64) -> String {
        let safe = max(bytes, 0)
        let kb = 1024.0
        let mb = kb * 1024
        let gb = mb * 1024
        let value = Double(safe)
        if value < kb { return "\(safe) B" }
        if value < mb { return fixed(value / kb, decimals: 1) + " KB" }
        if value < gb { return fixed(value / mb, decimals: 1) + " MB" }
        return fixed(value / gb, decimals: 2) + " GB"
    }

    /// `value` (not negative) with `decimals` digits after a "." (stdlib only, no locale).
    private static func fixed(_ value: Double, decimals: Int) -> String {
        var scale: Int64 = 1
        for _ in 0..<decimals { scale *= 10 }
        let scaled = Int64((value * Double(scale)).rounded())
        var fraction = String(scaled % scale)
        while fraction.count < decimals { fraction = "0" + fraction }
        return "\(scaled / scale).\(fraction)"
    }
}

/// The rows for one profile with the switch on.
private struct LiveTVGlassCacheContent: View {
    let accentColor: Color
    let profileID: String

    private struct ProviderInfo: Equatable {
        var channels: Int
        var playlistMs: Int64?
        var guideMs: Int64?
    }

    @ObservedObject private var reloader = LiveTVGlassReloader.shared
    @State private var sources: [IPTVSource] = []
    @State private var info: [UUID: ProviderInfo] = [:]
    /// nil while measuring.
    @State private var bytes: Int64?
    /// The page's own result line per provider (Android resultLineByProviderId).
    @State private var resultLines: [UUID: String] = [:]

    /// Android DateTimeFormatter "EEE MMM d, h:mm a zzz" in the device locale and zone (copied from
    /// LiveTVGlassRefresh.swift's provider menu).
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = .current
        formatter.dateFormat = "EEE MMM d, h:mm a zzz"
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsInfoRow(
                title: L10n.string("pages_storage_livetv_db", fallback: "Live TV channels, guide and film lists"),
                value: bytes.map(LiveTVGlassCacheRows.formatStorageBytes)
                    ?? L10n.string("pages_storage_measuring", fallback: "Measuring…")
            )

            Text(L10n.string("pages_guide_label", fallback: "Live TV guide and channels"))
                .font(.appFont(size: 22, weight: .bold))
                .foregroundColor(.white)
                .padding(.top, 8)

            if sources.isEmpty {
                Text(L10n.string(
                    "pages_guide_none",
                    fallback: "No Live TV provider yet. Add one in Settings → Integrations → Live TV."
                ))
                .font(.appFont(size: 18, weight: .medium))
                .foregroundColor(.white.opacity(0.56))
                .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(sources, id: \.id) { source in
                    providerBlock(source)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            reloadProviders()
            measure()
        }
        .onReceive(NotificationCenter.default.publisher(for: .iptvSourcesDidChange)) { _ in
            reloadProviders()
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveTVGlassFilmRefresher.didUpdate)) { note in
            if note.object as? String == profileID { measure() }
        }
    }

    // MARK: - Provider block

    private func providerBlock(_ source: IPTVSource) -> some View {
        let providerInfo = info[source.id] ?? ProviderInfo(channels: 0)
        let updating = reloader.isRunning(profileID: profileID, sourceID: source.id)
        let busy = reloader.isRunning(profileID: profileID)
        let now = Date()
        return VStack(alignment: .leading, spacing: 8) {
            Text(source.name + " · " + L10n.format(
                "pages_guide_channels_line", fallback: "%1$d channels", providerInfo.channels
            ))
            .font(.system(size: 21, weight: .semibold))
            .foregroundColor(.white)

            secondaryText(L10n.string("pages_guide_last_channels", fallback: "Channels last updated:")
                + " " + lastUpdated(providerInfo.playlistMs, now: now))
            secondaryText(L10n.string("pages_guide_last_guide", fallback: "Guide last updated:")
                + " " + lastUpdated(providerInfo.guideMs, now: now))

            SettingsActionRow(
                title: updating
                    ? L10n.string("pages_guide_updating", fallback: "Updating…")
                    : L10n.string("pages_guide_reload_guide", fallback: "Update guide only"),
                subtitle: "",
                value: "",
                accentColor: accentColor
            ) {
                update(source, mode: .guideOnly)
            }
            .disabled(busy)
            .opacity(busy ? 0.5 : 1)

            SettingsActionRow(
                title: L10n.string("pages_guide_reload_all", fallback: "Update channels and guide"),
                subtitle: "",
                value: "",
                accentColor: accentColor
            ) {
                update(source, mode: .channelsAndGuide)
            }
            .disabled(busy)
            .opacity(busy ? 0.5 : 1)

            if let line = resultLines[source.id] {
                secondaryText(line)
            }
        }
        .padding(.top, 8)
    }

    private func secondaryText(_ text: String) -> some View {
        Text(text)
            .font(.appFont(size: 18, weight: .medium))
            .foregroundColor(.white.opacity(0.56))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func lastUpdated(_ ms: Int64?, now: Date) -> String {
        let date = ms.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        return LiveTVGlassRefreshFormat.lastRefreshedValue(
            absolute: date.map { Self.dateFormatter.string(from: $0) },
            elapsedSeconds: date.map { now.timeIntervalSince($0) } ?? 0,
            never: L10n.string("pages_guide_never", fallback: "never")
        )
    }

    // MARK: - Runs

    private func update(_ source: IPTVSource, mode: LiveTVGlassReloader.Mode) {
        guard !reloader.isRunning(profileID: profileID) else { return }
        Task { @MainActor in
            guard let outcome = await reloader.run(profileID: profileID, source: source, mode: mode) else { return }
            resultLines[source.id] = Self.resultLine(outcome)
            reloadInfo()
            measure()
        }
    }

    /// Android DataStorageSettingsViewModel.updateGuide / updateAll lines.
    private static func resultLine(_ outcome: LiveTVGlassReloader.Outcome) -> String {
        if outcome.mode == .guideOnly { return outcome.guideOnlyLine }
        guard !outcome.failed, let channels = outcome.channels, let folders = outcome.folders else {
            return partFailed("Channels")
        }
        let line = LiveTVGlassRefreshFormat.resultLine(
            channels: channels,
            folders: folders,
            guideChannels: outcome.guideChannels,
            programmes: outcome.programmes,
            elapsedSeconds: outcome.elapsedSeconds
        )
        return outcome.guideChannels == nil ? line + " · " + partFailed("Guide") : line
    }

    private static func partFailed(_ part: String) -> String {
        L10n.format(
            "pages_update_part_failed",
            fallback: "%1$s update failed. Check the provider in Settings → Integrations → Live TV.",
            part
        )
    }

    // MARK: - Loading

    private func reloadProviders() {
        sources = (try? LiveTVGlassProviders(profileID: profileID)?.providers()) ?? []
        reloadInfo()
    }

    /// Last-update times on main; channel counts from the disk lineups off main.
    private func reloadInfo() {
        let profileID = profileID
        let sources = sources
        let times = LiveTVGlassRefreshStore(profileID: profileID)?.load() ?? [:]
        Task { @MainActor in
            let counts = await Task.detached(priority: .userInitiated) {
                var counts: [UUID: Int] = [:]
                for source in sources {
                    counts[source.id] = IPTVLineupDiskCache.shared
                        .loadLineup(profileID: profileID, source: source)?.snapshot.channels.count ?? 0
                }
                return counts
            }.value
            var read: [UUID: ProviderInfo] = [:]
            for source in sources {
                let time = times[source.id.uuidString]
                read[source.id] = ProviderInfo(
                    channels: counts[source.id] ?? 0,
                    playlistMs: time?.playlistMs,
                    guideMs: time?.guideMs
                )
            }
            info = read
        }
    }

    /// Android measureStorage: "Measuring…" until the count is back.
    private func measure() {
        let profileID = profileID
        bytes = nil
        Task { @MainActor in
            let measured = await Task.detached(priority: .utility) {
                IPTVLineupDiskCache.shared.byteCount(profileID: profileID)
                    + IPTVFilmStore.shared.byteCount(profileID: profileID)
            }.value
            bytes = measured
        }
    }
}
