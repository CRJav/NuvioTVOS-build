import SwiftUI

/// One provider card on Settings > Live TV (2.2.1 T4), Android ProviderCard
/// (settings/LiveTvProviderCardsSettingsScreen.kt:262-476): badge, name, address, type tag (and the Xtream
/// username), status line, the last Reload's result, the on/off dot at the top right, then the pills in a wrapping
/// row. The page owns every action and the focus; the card only draws and reports which pill was pressed.
/// "Refresh from provider" and its result line (2.4 T7) only on cards whose server is the saved Dispatcharr login's.
/// The VOD line and the second pill row, "Use VOD", "Replays" (2.6 T13) and "Movie list address" (2.5 T7), only on
/// Xtream cards.
struct LiveTVGlassProviderCard: View {
    enum Action: Hashable {
        case toggle
        case edit
        case reload
        case refreshFromProvider
        case remove
        case moveUp
        case moveDown
        case useVod
        case replays
        case filmAddress
    }

    /// The page's focus: the "Add provider" row, or one card's pill.
    enum Focus: Hashable {
        case add
        case action(UUID, Action)
    }

    /// Channel count and last guide update (epoch ms); nil until the page has read them.
    struct Stats: Equatable, Sendable {
        let channels: Int
        let guideMs: Int64?
    }

    /// An Xtream provider's films (2.5 T7).
    struct Films: Equatable {
        /// Nil before the first try.
        let remembered: IPTVFilmRemembered?
        let usesVod: Bool
        /// "Replays" (2.6 T13), independent of "Use VOD".
        let usesReplays: Bool
        /// Whether an address of a film list is saved for its server; the address itself is never shown.
        let hasAddress: Bool
    }

    let source: IPTVSource
    let isFirst: Bool
    let isLast: Bool
    let stats: Stats?
    let isReloading: Bool
    let resultLine: String?
    /// "Refresh from provider" is shown (Android `onRefreshFromProvider != null`).
    let showsRefresh: Bool
    let isRefreshing: Bool
    /// The last "Refresh from provider" result; shown only with `showsRefresh`.
    let refreshLine: (text: String, failed: Bool)?
    /// Nil on an M3U card, which shows none of it.
    let films: Films?
    let focus: FocusState<Focus?>.Binding
    let onAction: (Action) -> Void

    private static let onGreen = Color(red: 0x3D / 255.0, green: 0xDC / 255.0, blue: 0x84 / 255.0)
    private static let tagRed = Color.red.opacity(0.85)
    private static let removeRed = Color(red: 1.0, green: 0.42, blue: 0.42)

    private var isXtream: Bool { source.kind == .xtream }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 24) {
                badge
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.name)
                        .font(.appFont(size: 26, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(addressLine)
                        .font(.appFont(size: 18, weight: .medium))
                        .foregroundColor(.white.opacity(0.62))
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        tag
                        if isXtream, let username = source.username, !username.isEmpty {
                            Text(username)
                                .font(.appFont(size: 18, weight: .medium))
                                .foregroundColor(.white.opacity(0.62))
                                .lineLimit(1)
                        }
                    }
                    if let films {
                        Text(LiveTVGlassFilmText.cardLine(films.remembered))
                            .font(.appFont(size: 18, weight: .medium))
                            .foregroundColor(.white.opacity(0.5))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let stats {
                        Text(statusLine(stats))
                            .font(.appFont(size: 18, weight: .medium))
                            .foregroundColor(.white.opacity(0.5))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let resultLine {
                        Text(resultLine)
                            .font(.appFont(size: 18, weight: .medium))
                            .foregroundColor(.white.opacity(0.62))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if showsRefresh, let refreshLine {
                        Text((refreshLine.failed ? LiveTVGlassRefreshFormat.failurePrefix : LiveTVGlassRefreshFormat.successPrefix)
                            + refreshLine.text)
                            .font(.appFont(size: 18, weight: .medium))
                            .foregroundColor(refreshLine.failed ? LiveTVGlassTokens.error : LiveTVGlassTokens.success)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 16)
                statusIndicator
            }

            LiveTVGlassPillFlow(spacing: 8) {
                pill(
                    .toggle,
                    icon: "power",
                    text: source.isEnabled
                        ? L10n.string("livetv_cards_turn_off", fallback: "Turn Off")
                        : L10n.string("livetv_cards_turn_on", fallback: "Turn On")
                )
                pill(.edit, icon: "pencil", text: L10n.string("livetv_cards_edit", fallback: "Edit"))
                pill(
                    .reload,
                    icon: "arrow.clockwise",
                    text: isReloading
                        ? L10n.string("livetv_reloading", fallback: "Reloading…")
                        : L10n.string("livetv_reload_playlist", fallback: "Reload playlist"),
                    dimmed: isReloading
                )
                if showsRefresh {
                    pill(
                        .refreshFromProvider,
                        icon: "icloud.and.arrow.down",
                        text: isRefreshing
                            ? L10n.string("livetv_refresh_from_provider_running", fallback: "Asking Dispatcharr…")
                            : L10n.string("livetv_refresh_from_provider", fallback: "Refresh from provider"),
                        dimmed: isRefreshing
                    )
                }
                pill(.remove, icon: "trash", text: L10n.string("livetv_cards_remove", fallback: "Remove"), destructive: true)
                if !isFirst {
                    pill(.moveUp, icon: "arrow.up", text: L10n.string("livetv_cards_move_up", fallback: "Move Up"))
                }
                if !isLast {
                    pill(.moveDown, icon: "arrow.down", text: L10n.string("livetv_cards_move_down", fallback: "Move Down"))
                }
            }
            // Android's second pill row.
            if let films {
                LiveTVGlassPillFlow(spacing: 8) {
                    pill(
                        .useVod,
                        icon: "film",
                        text: films.usesVod
                            ? L10n.string("livetv_cards_use_vod_on", fallback: "Use VOD: On")
                            : L10n.string("livetv_cards_use_vod_off", fallback: "Use VOD: Off")
                    )
                    pill(
                        .replays,
                        icon: "sportscourt",
                        text: films.usesReplays
                            ? L10n.string("livetv_cards_sports_replays_on", fallback: "Replays: On")
                            : L10n.string("livetv_cards_sports_replays_off", fallback: "Replays: Off")
                    )
                    pill(
                        .filmAddress,
                        icon: "link",
                        text: films.hasAddress
                            ? L10n.string("livetv_cards_film_address_set", fallback: "Movie list address: Set")
                            : L10n.string("livetv_cards_film_address_not_set", fallback: "Movie list address: Not set")
                    )
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    // MARK: - Parts

    private var badge: some View {
        let colors: [Color] = isXtream
            ? [Color(red: 0x3A / 255.0, green: 0x8D / 255.0, blue: 0xFF / 255.0),
               Color(red: 0x1D / 255.0, green: 0x5F / 255.0, blue: 0xD1 / 255.0)]
            : [Color(red: 0xFF / 255.0, green: 0x8A / 255.0, blue: 0x50 / 255.0),
               Color(red: 0xE2 / 255.0, green: 0x3A / 255.0, blue: 0x2E / 255.0)]
        return Image(systemName: "tv")
            .font(.system(size: 22, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 48, height: 48)
            .background(
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
    }

    private var tag: some View {
        Text(
            isXtream
                ? L10n.string("livetv_cards_tag_xtream", fallback: "Xtream Codes")
                : L10n.string("livetv_cards_tag_m3u", fallback: "M3U URL")
        )
        .font(.appFont(size: 16, weight: .semibold))
        .foregroundColor(.white)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .background(Self.tagRed, in: Capsule())
    }

    /// Android ProviderStatusIndicator: green dot and "Live TV · VOD" / "Live TV" when on, grey dot and "Off".
    private var statusIndicator: some View {
        let label: String
        if !source.isEnabled {
            label = L10n.string("livetv_cards_status_off", fallback: "Off")
        } else if isXtream {
            label = L10n.string("livetv_cards_status_on", fallback: "Live TV · VOD")
        } else {
            label = L10n.string("livetv_cards_status_on_m3u", fallback: "Live TV")
        }
        return HStack(spacing: 8) {
            Circle()
                .fill(source.isEnabled ? Self.onGreen : Color.white.opacity(0.35))
                .frame(width: 12, height: 12)
            Text(label)
                .font(.appFont(size: 18, weight: .semibold))
                .foregroundColor(source.isEnabled ? .white : .white.opacity(0.62))
                .lineLimit(1)
        }
        .fixedSize()
    }

    /// A capsule pill: icon and label, outlined when focused (as `SettingsMiniButton`). A dimmed pill stays
    /// focusable; the page ignores its presses.
    private func pill(_ action: Action, icon: String, text: String, destructive: Bool = false, dimmed: Bool = false) -> some View {
        let isFocused = focus.wrappedValue == Focus.action(source.id, action)
        let textColor: Color = destructive ? Self.removeRed : .white
        return Button {
            onAction(action)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .bold))
                Text(text)
                    .font(.appFont(size: 19, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(textColor)
            .opacity(dimmed ? 0.45 : 1)
            .padding(.horizontal, 18)
            .frame(height: 48)
            .background(Color.white.opacity(isFocused ? 0.18 : 0.07), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        isFocused ? AppFocusOutline.color : Color.white.opacity(0.12),
                        lineWidth: isFocused ? AppFocusOutline.width : 1
                    )
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused(focus, equals: .action(source.id, action))
        .focusEffectDisabledIfAvailable()
    }

    // MARK: - Text

    /// Android providerAddressLine (:480-488): an Xtream server's host, else "M3U playlist".
    private var addressLine: String {
        guard isXtream else { return L10n.string("livetv_cards_m3u_server_label", fallback: "M3U playlist") }
        let server = source.playlistURL
        let withScheme = server.contains("://") ? server : "http://" + server
        return URL(string: withScheme)?.host ?? server
    }

    /// Android providerStatusLine (:538-548).
    private func statusLine(_ stats: Stats) -> String {
        let channelsPart = L10n.format("livetv_cards_channel_count", fallback: "%1$d channels", stats.channels)
        guard let guideMs = stats.guideMs else {
            return L10n.format(
                "livetv_cards_status_not_loaded",
                fallback: "%1$s · not loaded yet — press Reload playlist",
                channelsPart
            )
        }
        let formatter = DateFormatter()
        formatter.locale = AppLocaleManager.shared.locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let time = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(guideMs) / 1000))
        return L10n.format("livetv_cards_status_loaded", fallback: "%1$s · guide updated %2$s", channelsPart, time)
    }
}

/// Android's FlowRow for the card's pills: left to right, wrapping to a new line at the card's width.
private struct LiveTVGlassPillFlow: Layout {
    var spacing: CGFloat

    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = lines(for: subviews, maxWidth: proposal.width ?? .infinity)
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(for: subviews, maxWidth: bounds.width) {
            var x = bounds.minX
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }

    private func lines(for subviews: Subviews, maxWidth: CGFloat) -> [Line] {
        var lines: [Line] = []
        var current = Line()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if !current.indices.isEmpty && needed > maxWidth {
                lines.append(current)
                current = Line()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { lines.append(current) }
        return lines
    }
}
