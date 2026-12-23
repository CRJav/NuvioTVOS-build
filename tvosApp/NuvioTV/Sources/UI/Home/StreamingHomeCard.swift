import SwiftUI

/// Streaming Home: the inset card at the top of Home (1.2 design §1.1, R12).
/// Shows Home's hero title (`TVHomeView.visibleHero`, never the focused tile) with Play and
/// More Info. Its two buttons bind Home's own `focusedCardID`; their ids carry no `\u{1}`,
/// so no row key prefix (`row\u{1}…`) can match them. Drawn only while the switch is on.
struct StreamingHomeCard: View {
    static let playFocusID = "\u{2}streaming-home-card.play"
    static let infoFocusID = "\u{2}streaming-home-card.info"
    static let scrollID = "\u{2}streaming-home-card"
    /// 75% of a 1080 pt screen.
    static let height: CGFloat = 810
    static let widthFraction: CGFloat = 0.93
    /// Play takes focus once per launch or profile load. Static, so a Home the TabView
    /// recreates does not grab focus again.
    @MainActor static var startFocusPending = true
    /// The app's update notice (an in-view banner; Home is disabled under it) is up. Set by
    /// `ContentView` with `appNoticeChangedNotification`; read only on the switch path, where
    /// Play's start focus waits for the notice to leave (1.4 T4).
    @MainActor static var isAppNoticeUp = false
    static let appNoticeChangedNotification = Notification.Name("nuvio.tv.streamingHomeCard.appNoticeChanged")
    /// 2.1 T12 (walk item 13): a profile change arms Play's start focus again from the app
    /// (`ContentView.beginProfileGate`), because Change Profile rebuilds Home and the new Home never
    /// sees the change. Unlike the launch claim it is not spent when asked for: it stays armed until
    /// Play or More Info takes focus, a person moves into a row, or an overlay opens. Read only on the
    /// switch path.
    @MainActor static var profileClaimPending = false
    /// The first profile gate (launch) has lifted; a later gate is a profile change.
    @MainActor static var profileGateLiftedOnce = false
    /// Row cards that may hold focus without ending the profile claim, because the app put focus
    /// there: the card focused when the gate lifted and the gate's start target.
    @MainActor static var profileClaimExemptRowKeys: Set<String> = []

    @MainActor static func armProfileClaimIfProfileChange() {
        guard profileGateLiftedOnce else { return }
        startFocusPending = true
        profileClaimPending = true
        profileClaimExemptRowKeys = []
    }

    @MainActor static func clearProfileClaim() {
        guard profileClaimPending else { return }
        profileClaimPending = false
        startFocusPending = false
        profileClaimExemptRowKeys = []
    }

    static func isFocusID(_ id: String?) -> Bool {
        id == playFocusID || id == infoFocusID
    }

    let meta: NuvioMeta
    let focus: FocusState<String?>.Binding
    let width: CGFloat
    let onFocus: (String) -> Void
    let onPlay: () -> Void
    let onMoreInfo: () -> Void

    @State private var playTarget: TvDetailsPlayTarget?

    private static let cornerRadius: CGFloat = 28
    private static let contentPadding: CGFloat = 64

    private var pictureURL: URL? {
        Self.pictureURL(for: meta)
    }

    /// The card's picture; also the source of Home's page tint (Streaming Home page tint (2.3 T19)).
    static func pictureURL(for meta: NuvioMeta) -> URL? {
        guard let raw = meta.backgroundUrl ?? meta.landscapePosterUrl, !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    private var isPlayFocused: Bool { focus.wrappedValue == Self.playFocusID }
    private var isInfoFocused: Bool { focus.wrappedValue == Self.infoFocusID }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            picture
            LinearGradient(
                colors: [Color.black.opacity(0.85), Color.black.opacity(0.35), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            LinearGradient(
                colors: [.clear, Color.black.opacity(0.7)],
                startPoint: .center,
                endPoint: .bottom
            )
            content
                .padding(Self.contentPadding)
        }
        .frame(width: width, height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 2)
        )
        .onChange(of: focus.wrappedValue) { _, newValue in
            if let newValue, Self.isFocusID(newValue) {
                onFocus(newValue)
            }
        }
        .task(id: "\(meta.type)|\(meta.id)") {
            playTarget = TvDetailsPlayTargetBuilder.makePlayTarget(
                episodes: [],
                continueItem: currentContinueWatchingItem(for: meta),
                watchedKeys: []
            )
        }
    }

    @ViewBuilder
    private var picture: some View {
        if let pictureURL {
            CachedRemoteImage(url: pictureURL, displayLength: width) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Color.white.opacity(0.06)
            }
            .frame(width: width, height: Self.height)
            .clipped()
        } else {
            Color.white.opacity(0.06)
        }
    }

    private var content: some View {
        let nameBelow = meta.logoUrl == nil ? nil : AniListMetaBuilder.nameUnderLogo(meta)
        return VStack(alignment: .leading, spacing: 18) {
            if let logoUrl = meta.logoUrl {
                CachedHeroLogo(url: logoUrl, title: meta.name, nameBelow: nameBelow, logoMaxHeight: nameBelow == nil ? 136 : 100)
            } else {
                Text(meta.name)
                    .font(.appFont(size: 54, weight: .bold))
                    .lineLimit(2)
                    .foregroundColor(.white)
            }

            TVHeroMetaLine(meta: meta)

            if let description = meta.description, !description.isEmpty {
                Text(description)
                    .font(.appFont(size: 24, weight: .regular))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(3)
                    .frame(maxWidth: 900, alignment: .leading)
            }

            actionButtons
                .padding(.top, 12)
        }
    }

    /// Adapted from Grid's `heroActionButtons` (NuvioTVApp.swift): Play and More Info only.
    private var actionButtons: some View {
        HStack(spacing: 26) {
            Button(action: onPlay) {
                HStack(spacing: 16) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 30, weight: .bold))
                        .accessibilityHidden(true)

                    Text(playTarget?.label ?? L10n.string("action_play", fallback: "Play"))
                        .font(.appFont(size: 32, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundColor(.black)
                .padding(.horizontal, 44)
                .frame(minWidth: 228, minHeight: 98)
                .frame(height: 98)
                .modifier(TvDetailsGlassBackground(filled: true, shape: Capsule()))
                .shadow(
                    color: .black.opacity(isPlayFocused ? 0.35 : 0.18),
                    radius: isPlayFocused ? 18 : 7,
                    y: 8
                )
            }
            .buttonStyle(StreamingHomeCardButtonStyle())
            .disabled(playTarget?.isPlayable == false)
            .focused(focus, equals: Self.playFocusID)
            .focusEffectDisabledIfAvailable()
            .scaleEffect(isPlayFocused ? 1.08 : 1)
            .animation(.easeOut(duration: 0.14), value: isPlayFocused)

            Button(action: onMoreInfo) {
                HStack(spacing: 16) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 30, weight: .bold))
                        .accessibilityHidden(true)

                    Text(L10n.string("action_more_info", fallback: "More Info"))
                        .font(.appFont(size: 32, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundColor(.white)
                .padding(.horizontal, 44)
                .frame(minWidth: 228, minHeight: 98)
                .frame(height: 98)
                .background(Color.white.opacity(0.25), in: Capsule())
                .shadow(
                    color: .black.opacity(isInfoFocused ? 0.35 : 0.18),
                    radius: isInfoFocused ? 18 : 7,
                    y: 8
                )
            }
            .buttonStyle(StreamingHomeCardButtonStyle())
            .focused(focus, equals: Self.infoFocusID)
            .focusEffectDisabledIfAvailable()
            .scaleEffect(isInfoFocused ? 1.08 : 1)
            .animation(.easeOut(duration: 0.14), value: isInfoFocused)
        }
    }

    /// As Grid's `currentContinueWatchingItem(for:)` (NuvioTVApp.swift).
    private func currentContinueWatchingItem(for meta: NuvioMeta) -> ContinueWatchingItem? {
        if RemoteTrackingState.isProgressSourceAuthenticated {
            return TraktProgressService.currentContinueWatchingItem(for: meta)
        }
        return ContinueWatchingStore.item(for: meta) ?? ContinueWatchingStore.item(for: meta.id)
    }
}

/// Press feedback only; focus scale and shadow are drawn by the card.
private struct StreamingHomeCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
