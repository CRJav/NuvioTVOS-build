import SwiftUI

/// The glass Live TV provider menu (generation 2.2 T6): Android LiveTvProviderMenuDialog
/// (LiveTvChannelMenu.kt:632-801), opened by held Select or Play/Pause on a dropdown provider row.
/// "Refresh playlist and guide" runs `LiveTVGlassModel.refreshProvider(sourceID:)`, which starts
/// `LiveTVGlassReloader` (2.2.1 T3; the run outlives the screen); the menu shows its two-step progress,
/// then the result line, until it closes (`clearRefreshResult(sourceID:)`).
/// Last, for an Xtream provider, its film list (2.5 T7, :754-797): "Movies: N", "Refresh movie list" and that run's own
/// result, apart from the refresh above. Left out: "Refresh from provider" (:743-753), on the provider's card in Settings.

/// Pure text of the refresh (Android LiveTvRefreshFormat.kt:20-36, LastRefreshedFormatter.kt:21-44).
/// Stdlib only: the date half of a last-refreshed line is formatted by the view.
enum LiveTVGlassRefreshFormat {
    /// Android LiveTvRepository.kt:1291 (no error object).
    static let reloadFailed = "Reload failed"
    /// Android LiveTvFetchError.ParseError (LiveTvFetchError.kt:21) with LiveTvRepository.kt:1380's reason.
    static let noGuideMessage = "Could not parse the playlist or guide: no guide URL for this provider"
    /// Android LiveTvMenuStyle successPrefix / failurePrefix.
    static let successPrefix = "✓ "
    static let failurePrefix = "✕ "

    /// Android LiveTvViewModel.kt:3385 ("Reload failed: ${e.javaClass.simpleName}").
    static func reloadFailedLine(typeName: String) -> String {
        "Reload failed: \(typeName)"
    }

    /// en-US grouping, as Android's NumberFormat.getIntegerInstance(Locale.US): 1506 -> "1,506".
    static func grouped(_ value: Int) -> String {
        let digits = String(value.magnitude)
        var out = ""
        for (index, digit) in digits.enumerated() {
            if index > 0 && (digits.count - index) % 3 == 0 {
                out.append(",")
            }
            out.append(digit)
        }
        return value < 0 ? "-" + out : out
    }

    /// Android formatReloadResultLine: the guide part only when both guide counts are given; no plurals.
    static func resultLine(
        channels: Int,
        folders: Int,
        guideChannels: Int?,
        programmes: Int?,
        elapsedSeconds: Int64
    ) -> String {
        var parts = ["Loaded \(grouped(channels)) channels in \(grouped(folders)) folders"]
        if let guideChannels, let programmes {
            parts.append("guide for \(grouped(guideChannels)) channels (\(grouped(programmes)) programmes)")
        }
        parts.append("\(elapsedSeconds) s")
        return parts.joined(separator: " · ")
    }

    /// A failed guide step after a loaded playlist (Android LiveTvRepository.kt:1323 keeps failed = false).
    static func guideFailureLine(_ line: String, message: String) -> String {
        line + " — guide: " + message
    }

    /// Android formatRelativeDuration: negative clamps to 0, whole seconds floored, hardcoded English.
    static func timeAgo(elapsedSeconds: Double) -> String {
        let seconds = Int64(max(0, elapsedSeconds))
        if seconds < 60 { return "just now" }
        if seconds < 3_600 { return "\(seconds / 60) min ago" }
        if seconds < 86_400 { return "\(seconds / 3_600) h ago" }
        return "\(seconds / 86_400) d ago"
    }

    /// Android formatLastRefreshed: `never` when nothing was recorded, else "<absolute> (<time ago>)".
    static func lastRefreshedValue(absolute: String?, elapsedSeconds: Double, never: String) -> String {
        guard let absolute else { return never }
        return "\(absolute) (\(timeAgo(elapsedSeconds: elapsedSeconds)))"
    }
}

/// Android LiveTvProviderMenuDialog, in the channel menu's glass shell and rows. Rows: the two
/// last-refreshed lines, "Refresh playlist and guide" ("Reloading…" while it runs, press ignored),
/// "Show locked" (asks the PIN through `onLockAction`) / "Hide locked" (at once, the menu stays), then
/// the progress block while running, else the result line; then the film list's block.
struct LiveTVGlassProviderMenu: View {
    @ObservedObject var model: LiveTVGlassModel
    let sourceID: UUID
    /// The provider's name when the menu opened; the heading if it is no longer listed.
    let title: String
    /// False while the Select press that opened the menu is still down (as the channel menu).
    let acceptsSelect: Bool
    let onLockAction: (LiveTVGlassLockAction) -> Void
    let onClose: () -> Void

    private enum Row: Hashable {
        case refresh, locked, films
    }

    private typealias T = LiveTVGlassTokens

    @FocusState private var focusedRow: Row?

    /// Android DateTimeFormatter "EEE MMM d, h:mm a zzz" in the device locale and zone.
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = .current
        formatter.dateFormat = "EEE MMM d, h:mm a zzz"
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveTVGlassPanelHeading(text: heading)
            VStack(alignment: .leading, spacing: T.spacingSM) {
                lastRefreshedLines
                row(
                    refresh?.isRunning == true
                        ? L10n.string("livetv_reloading", fallback: "Reloading…")
                        : L10n.string("livetv_provider_menu_refresh", fallback: "Refresh playlist and guide"),
                    id: .refresh
                ) {
                    guard refresh?.isRunning != true else { return }
                    model.refreshProvider(sourceID: sourceID)
                }
                row(
                    model.showingLocked
                        ? L10n.string("livetv_provider_menu_hide_locked", fallback: "Hide locked")
                        : L10n.string("livetv_provider_menu_show_locked", fallback: "Show locked"),
                    id: .locked
                ) {
                    if model.showingLocked {
                        model.hideLocked()
                    } else {
                        onLockAction(.showLocked)
                    }
                }
                stateBlock
                if model.hasFilmList(sourceID: sourceID) {
                    filmsBlock
                }
            }
        }
        .padding(T.spacingMD)
        .frame(width: T.channelMenuWidth, alignment: .topLeading)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
        .focusSection()
        .onAppear {
            // The result of a run from before is not this menu's.
            model.clearFilmResult(sourceID: sourceID)
            DispatchQueue.main.async { focusedRow = .refresh }
        }
        .onExitCommand { onClose() }
    }

    private var heading: String {
        model.providerSections.first(where: { $0.id == sourceID })?.name ?? title
    }

    private var refresh: LiveTVGlassModel.ProviderRefresh? {
        model.providerRefresh[sourceID]
    }

    /// Read at every redraw, so the lines follow a refresh that lands while the menu is open (Android :646-660).
    @ViewBuilder
    private var lastRefreshedLines: some View {
        let times = model.lastRefreshed(sourceID: sourceID)
        let now = Date()
        info(L10n.string("livetv_provider_menu_last_playlist_refresh", fallback: "Playlist last refreshed:")
            + " " + lastRefreshedValue(times.playlist, now: now))
        info(L10n.string("livetv_provider_menu_last_guide_refresh", fallback: "Guide last refreshed:")
            + " " + lastRefreshedValue(times.guide, now: now))
    }

    private func lastRefreshedValue(_ date: Date?, now: Date) -> String {
        LiveTVGlassRefreshFormat.lastRefreshedValue(
            absolute: date.map { Self.dateFormatter.string(from: $0) },
            elapsedSeconds: date.map { now.timeIntervalSince($0) } ?? 0,
            never: L10n.string("livetv_provider_menu_never_refreshed", fallback: "never refreshed")
        )
    }

    /// Android :700-741: the step and its bar while running, else the ✓ / ✕ result line.
    @ViewBuilder
    private var stateBlock: some View {
        switch refresh?.step {
        case .channels(let bytesRead, let totalBytes)?:
            info(L10n.string("livetv_provider_menu_refresh_step_channels", fallback: "Step 1 of 2 · Channels"))
            LiveTVGlassRefreshBar(
                fraction: totalBytes > 0 ? min(max(Double(bytesRead) / Double(totalBytes), 0), 1) : nil
            )
        case .guide(let programmes)?:
            info(L10n.string("livetv_provider_menu_refresh_step_guide", fallback: "Step 2 of 2 · Guide"))
            LiveTVGlassRefreshBar(fraction: nil)
            // "%s" is not one of L10n.format's converted placeholders; substituted here.
            info(L10n.string("livetv_provider_menu_refresh_guide_count", fallback: "%s programmes saved")
                .replacingOccurrences(of: "%s", with: LiveTVGlassRefreshFormat.grouped(programmes)))
        case nil:
            if let refresh, let line = refresh.resultLine {
                Text((refresh.failed ? LiveTVGlassRefreshFormat.failurePrefix : LiveTVGlassRefreshFormat.successPrefix) + line)
                    .font(T.bodySmall)
                    .foregroundColor(refresh.failed ? T.error : T.success)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Android :765-797. The count is read at every redraw, as the last-refreshed lines.
    @ViewBuilder
    private var filmsBlock: some View {
        let remembered = model.rememberedFilms(sourceID: sourceID)
        let run = model.filmRuns[sourceID]
        info(LiveTVGlassFilmText.menuLine(
            remembered,
            lastRefreshed: lastRefreshedValue(
                remembered?.lastSuccessMs.map(LiveTVGlassStores.date(epochMs:)), now: Date()
            )
        ))
        row(
            run?.isRunning == true
                ? L10n.string("livetv_reloading", fallback: "Reloading…")
                : L10n.string("livetv_provider_menu_refresh_movies", fallback: "Refresh movie list"),
            id: .films
        ) {
            guard run?.isRunning != true else { return }
            model.refreshFilms(sourceID: sourceID)
        }
        if let run, !run.isRunning, let outcome = run.outcome {
            Text((outcome.failed ? LiveTVGlassRefreshFormat.failurePrefix : LiveTVGlassRefreshFormat.successPrefix)
                + outcome.message)
                .font(T.bodySmall)
                .foregroundColor(outcome.failed ? T.error : T.success)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func info(_ text: String) -> some View {
        Text(text)
            .font(T.bodySmall)
            .foregroundColor(T.mutedContent)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// As the list menu's rows (Android ChannelMenuRow :816-847).
    private func row(_ text: String, id: Row, action: @escaping () -> Void) -> some View {
        Button {
            guard acceptsSelect else { return }
            action()
        } label: {
            LiveTVGlassMenuRowLabel(text: text, color: nil, trailing: nil)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused($focusedRow, equals: id)
    }
}

/// Android LinearProgressIndicator, full width: determinate with a fraction, else a sliding segment.
private struct LiveTVGlassRefreshBar: View {
    let fraction: Double?

    private typealias T = LiveTVGlassTokens

    @State private var phase: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(T.track)
                if let fraction {
                    Capsule()
                        .fill(T.accent)
                        .frame(width: width * CGFloat(fraction))
                } else {
                    Capsule()
                        .fill(T.accent)
                        .frame(width: width * 0.3)
                        .offset(x: width * 1.3 * phase - width * 0.3)
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: T.progressLineHeight)
        .onAppear {
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                phase = 1
            }
        }
    }
}
