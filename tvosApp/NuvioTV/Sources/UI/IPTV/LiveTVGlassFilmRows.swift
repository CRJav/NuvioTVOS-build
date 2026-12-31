import SwiftUI
import UIKit

// 2.5 T10: Library > the films of one Live TV provider, in Android's rows. Drawn inline under Library's chips (`LibraryView.swift`,
// `LibrarySourceMode.films`), which offers it only with the Live TV switch on and a provider with films.

/// Mounted by `LibraryView` only with the switch on: which providers the Library offers.
struct LiveTVGlassFilmChoicesGate: View {
    let profileID: String
    let isActive: Bool
    @Binding var choices: [LiveTVGlassFilmChoice]
    @State private var changes = 0

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: "\(profileID)|\(changes)") {
                let profileID = profileID
                let found = await Task.detached(priority: .userInitiated) { LiveTVGlassFilmChoice.all(profileID: profileID) }.value
                guard !Task.isCancelled, choices != found else { return }
                choices = found
            }
            .onChange(of: isActive) { _, active in
                if active { changes &+= 1 }
            }
            .onReceive(
                // Posted on any thread.
                NotificationCenter.default.publisher(for: LiveTVGlassFilmRefresher.didUpdate).receive(on: DispatchQueue.main)
            ) { note in
                if note.object as? String == profileID { changes &+= 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for: .iptvSourcesDidChange)) { _ in changes &+= 1 }
    }
}

/// A provider's chip: `SourceModeChip`'s look with the number of films.
struct LiveTVGlassFilmChip: View {
    let choice: LiveTVGlassFilmChoice
    let isSelected: Bool
    let focus: FocusState<UUID?>.Binding
    let action: () -> Void

    private var isFocused: Bool { focus.wrappedValue == choice.id }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(choice.name)
                    .font(.system(size: 24, weight: .semibold))
                Text(L10n.format(
                    "library_strand_tile_provider_subtitle",
                    fallback: "%1$s films",
                    LiveTVGlassRefreshFormat.grouped(choice.count)
                ))
                    .font(.system(size: 18, weight: .medium))
                    .opacity(0.7)
            }
            .lineLimit(1)
            .foregroundColor(isSelected || isFocused ? .black : .white.opacity(0.9))
            .padding(.horizontal, 32)
            .frame(height: 60)
            .modifier(GlassChipBackground(filled: isSelected || isFocused))
            .overlay(
                Capsule()
                    .strokeBorder(isFocused ? AppFocusOutline.color : .clear, lineWidth: isFocused ? AppFocusOutline.width : 0)
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused(focus, equals: choice.id)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.05 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isFocused)
    }
}

/// The rows page of one provider; `LibraryView` gives each provider a page of its own (`.id`).
struct LiveTVGlassFilmRowsPage: View {
    let profileID: String
    let provider: LiveTVGlassFilmChoice
    /// The Library tab is chosen and nothing covers it.
    let isInFront: Bool
    let isActive: Bool
    /// The Library's own highlight and its way back.
    let itemFocus: FocusState<String?>.Binding
    let chipFocus: FocusState<UUID?>.Binding
    let retainedKey: String?
    let restoreKey: String?
    /// The film and the card it was started from.
    let onPlay: (LiveTVGlassFilmPlayRequest, String) -> Void
    /// The film's page ("tmdb:<n>") and the card.
    let onDetails: (String, String) -> Void
    /// Without a filter: every film. `key` is the pressed tile.
    let onOpenGrid: (_ filter: IPTVFilmRowFilter?, _ title: String, _ key: String) -> Void

    @StateObject private var model: LiveTVGlassFilmRowsModel
    @State private var wantsFirstFocus = true
    @State private var landing = LiveTVGlassFilmLanding()
    @StateObject private var filmStart = LiveTVGlassFilmStart()
    @Environment(\.cardAppearance) private var cardAppearance
    @Environment(\.isEnabled) private var isEnabled

    private typealias T = LiveTVGlassTokens
    private typealias Key = LiveTVGlassFilmFocusKey

    init(
        profileID: String,
        provider: LiveTVGlassFilmChoice,
        isInFront: Bool,
        isActive: Bool,
        itemFocus: FocusState<String?>.Binding,
        chipFocus: FocusState<UUID?>.Binding,
        retainedKey: String?,
        restoreKey: String?,
        onPlay: @escaping (LiveTVGlassFilmPlayRequest, String) -> Void,
        onDetails: @escaping (String, String) -> Void,
        onOpenGrid: @escaping (IPTVFilmRowFilter?, String, String) -> Void
    ) {
        self.profileID = profileID
        self.provider = provider
        self.isInFront = isInFront
        self.isActive = isActive
        self.itemFocus = itemFocus
        self.chipFocus = chipFocus
        self.retainedKey = retainedKey
        self.restoreKey = restoreKey
        self.onPlay = onPlay
        self.onDetails = onDetails
        self.onOpenGrid = onOpenGrid
        _model = StateObject(wrappedValue: LiveTVGlassFilmRowsModel(profileID: profileID, sourceID: provider.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: T.spacingMD) {
            HStack(alignment: .center, spacing: T.spacingMD) {
                Text(provider.name)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
                LiveTVGlassFilmStartFailure(filmStart: filmStart)
            }
            content
        }
        .onExitCommand(perform: backToChip)
        .onAppear { model.start() }
        .onChange(of: model.state, initial: true) { _, state in
            if state != .loading { claimFirstFocus() }
        }
        .onChange(of: isActive) { _, active in
            if active { model.visit() }
        }
        .onChange(of: isInFront && isEnabled) { _, inFront in
            if !inFront { stop() }
        }
        .onDisappear(perform: stop)
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white)
                .scaleEffect(1.6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            failure(message)
        case .rows(let rows):
            page(rows)
        }
    }

    private func failure(_ message: String?) -> some View {
        VStack(spacing: 16) {
            Text(L10n.string("library_strand_vod_error_title", fallback: "Couldn't load this provider's movies"))
                .font(.system(size: 32, weight: .bold))
                .foregroundColor(.white)
            if let message {
                Text(message)
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 900)
            }
            button(Key.retry(provider.id), scale: 1.05) {
                // The button goes away while the list loads.
                chipFocus.wrappedValue = provider.id
                wantsFirstFocus = true
                model.retry()
            } label: { isFocused in
                Text(L10n.string("action_retry", fallback: "Retry"))
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(isFocused ? .black : .white.opacity(0.9))
                    .padding(.horizontal, 32)
                    .frame(height: 60)
                    .modifier(GlassChipBackground(filled: isFocused))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func page(_ rows: [IPTVFilmRow]) -> some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 20) {
                if rows.isEmpty {
                    Text(L10n.string(
                        "library_vod_rows_empty_subtitle",
                        fallback: "This provider's movie categories haven't loaded yet. Browse all still works below."
                    ))
                        .font(.system(size: 26))
                        .foregroundColor(.white.opacity(0.7))
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    filmRow(row, index: index)
                }
                browseAll
            }
            .padding(.top, 16)
            .padding(.horizontal, 12)
            .padding(.bottom, 90)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(TVTopBarScrollAnchor())
        }
        .focusSection()
        .defaultFocusIfAvailable(itemFocus, restoreKey)
    }

    private func filmRow(_ row: IPTVFilmRow, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(row.title)
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(1)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: LibraryGridMetrics.posterGap) {
                    ForEach(row.items, id: \.streamID) { film in
                        let key = Key.film(provider.id, row: index, streamID: film.streamID)
                        LiveTVGlassFilmCard(
                            film: film, width: width, height: height, radius: radius,
                            focusKey: key, itemFocus: itemFocus, retainedKey: retainedKey,
                            onPlay: { poster, fromStart in
                                filmStart.start(film, poster: poster, fromStart: fromStart, profileID: profileID, sourceID: provider.id) {
                                    onPlay($0, key)
                                }
                            },
                            onDetails: { onDetails($0, key) }
                        )
                    }
                    let seeAll = Key.seeAll(provider.id, row: index)
                    button(seeAll) {
                        onOpenGrid(row.filter, row.title, seeAll)
                    } label: { isFocused in
                        Text(L10n.string("library_vod_rows_see_all", fallback: "See all"))
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundColor(.white.opacity(isFocused ? 1 : 0.78))
                            .frame(width: width, height: height)
                            .background(tile(isFocused))
                            .overlay(LiveTVGlassFilmOutline(radius: radius, isFocused: isFocused))
                    }
                }
                .padding(.vertical, 20)
            }
            .scrollClipDisabledIfAvailable()
            .focusSection()
        }
    }

    private var browseAll: some View {
        let key = Key.browseAll(provider.id)
        return button(key, scale: 1.01) {
            onOpenGrid(nil, provider.name, key)
        } label: { isFocused in
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("library_vod_rows_browse_all_title", fallback: "Browse all"))
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundColor(.white)
                Text(L10n.string("library_vod_rows_browse_all_subtitle", fallback: "Every movie, A-Z"))
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.6))
            }
            .padding(.horizontal, T.spacingLG)
            .padding(.vertical, T.spacingMD)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tile(isFocused))
            .overlay(LiveTVGlassFilmOutline(radius: radius, isFocused: isFocused))
        }
    }

    private func button<Label: View>(
        _ key: String,
        scale: CGFloat = 1.06,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping (Bool) -> Label
    ) -> some View {
        LiveTVGlassFilmButton(
            focusKey: key, itemFocus: itemFocus, retainedKey: retainedKey, scale: scale, action: action, label: label
        )
    }

    private func tile(_ isFocused: Bool) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.white.opacity(isFocused ? 0.16 : 0.07))
    }

    private var width: CGFloat { LibraryGridMetrics.scaledWidth(cardAppearance.sizeScale) }
    private var height: CGFloat { LibraryGridMetrics.scaledHeight(cardAppearance.sizeScale) }
    private var radius: CGFloat { AppCardStyle.cornerRadius(for: cardAppearance.cardCornerRadius, fallback: 16) }

    private func stop() {
        filmStart.stop()
        landing.stop()
    }

    private func backToChip() {
        stop()
        chipFocus.wrappedValue = provider.id
    }

    // MARK: - First focus

    private var firstKey: String? {
        switch model.state {
        case .loading: return nil
        case .failed: return Key.retry(provider.id)
        case .rows(let rows):
            return rows.first?.items.first.map { Key.film(provider.id, row: 0, streamID: $0.streamID) } ?? Key.browseAll(provider.id)
        }
    }

    /// After the choice was pressed: to the first place of the page, if the highlight still stands on the choice or nowhere.
    private func claimFirstFocus() {
        guard wantsFirstFocus, let target = firstKey else { return }
        wantsFirstFocus = false
        guard isInFront, isEnabled else { return }
        landing.claim(target, in: itemFocus) { chipFocus.wrappedValue == provider.id || LiveTVGlassFilmLanding.isFocusNowhere }
    }
}

/// Moves the highlight to a place that has just appeared.
@MainActor final class LiveTVGlassFilmLanding {
    private var task: Task<Void, Never>?
    /// The highlight has been seen on a place it was sent to.
    private(set) var hasLanded = false

    /// tvOS drops a claim whose view is not drawn yet without a word (C0058), so it is looked at and made again a few times,
    /// while `isWaiting` says that the viewer has not moved the highlight to another place.
    func claim(_ target: String, in focus: FocusState<String?>.Binding, while isWaiting: @escaping () -> Bool) {
        task?.cancel()
        // Asked at once: when the place that held the highlight has just gone, tvOS moves it on by itself in a moment.
        guard isWaiting() else { return }
        task = Task {
            for attempt in 0..<6 {
                guard !Task.isCancelled, attempt == 0 || isWaiting() else { return }
                // The same value again would do nothing.
                if focus.wrappedValue == target { focus.wrappedValue = nil }
                try? await Task.sleep(nanoseconds: 30_000_000)
                guard !Task.isCancelled else { return }
                focus.wrappedValue = target
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
                if focus.wrappedValue == target, !Self.isFocusNowhere, !TVTopBarAlongBarHold.isFocusInBar {
                    hasLanded = true
                    return
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    static var isFocusNowhere: Bool {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) else { return true }
        return UIFocusSystem.focusSystem(for: window)?.focusedItem == nil
    }
}

extension LiveTVGlassFilmStart {
    func start(
        _ film: IPTVFilmSummary, poster: String?, fromStart: Bool, profileID: String, sourceID: UUID,
        play: @escaping (LiveTVGlassFilmPlayRequest) -> Void
    ) {
        start(make: {
            var request = await LiveTVGlassFilmPlayRequest.make(
                streamID: film.streamID, poster: poster, profileID: profileID, sourceID: sourceID
            )
            request?.fromStart = fromStart
            return request
        }, play: play)
    }
}

/// Says for five seconds that a film could not be started.
struct LiveTVGlassFilmStartFailure: View {
    @ObservedObject var filmStart: LiveTVGlassFilmStart

    var body: some View {
        if filmStart.hasFailed {
            Text(L10n.string("library_vod_play_failed", fallback: "Couldn't start this movie from the provider."))
                .font(.system(size: 26))
                .foregroundColor(LiveTVGlassTokens.error)
                .task {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if !Task.isCancelled { filmStart.hasFailed = false }
                }
        }
    }
}

/// A film's card. Its poster is asked for only while the card is on screen. Select plays it; holding it opens its menu.
struct LiveTVGlassFilmCard: View {
    let film: IPTVFilmSummary
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat
    let focusKey: String
    let itemFocus: FocusState<String?>.Binding
    let retainedKey: String?
    /// With the poster's address, when it is known.
    let onPlay: (_ poster: String?, _ fromStart: Bool) -> Void
    /// "tmdb:<n>".
    let onDetails: (String) -> Void

    @State private var poster: String?
    @Environment(\.cardAppearance) private var cardAppearance

    var body: some View {
        LiveTVGlassFilmButton(
            focusKey: focusKey, itemFocus: itemFocus, retainedKey: retainedKey, action: { onPlay(poster, false) },
            label: { card(isFocused: $0) }
        )
        .contextMenu {
            Button(L10n.string("library_vod_menu_play_from_start", fallback: "Play from start")) { onPlay(poster, true) }
            if let pageID = IPTVFilmProgress.pageID(tmdbID: film.tmdbID) {
                Button(L10n.string("library_vod_menu_movie_details", fallback: "Movie details")) { onDetails(pageID) }
            }
        }
        .task(id: film.tmdbID) {
            let found = await LiveTVGlassFilmPosters.shared.poster(tmdbID: film.tmdbID)
            if !Task.isCancelled { poster = found }
        }
    }

    private var title: String { IPTVFilmTitle.cleanedForDisplay(film.title) }

    private func card(isFocused: Bool) -> some View {
        LiveTVGlassFilmCardLayout(
            width: width, height: height, title: title, year: film.year, isFocused: isFocused
        ) {
            CachedPosterArtwork(urlString: poster, width: width, height: height, maximumWidth: width) {
                ZStack {
                    Rectangle().fill(Color.white.opacity(0.07))
                    Text(title)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .lineLimit(6)
                        .padding(12)
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .modifier(LiquidGlassCardModifier(
                cornerRadius: radius, isFocused: isFocused, isEnabled: cardAppearance.liquidGlassCards, coveredByArtwork: true
            ))
            .overlay(LiveTVGlassFilmOutline(radius: radius, isFocused: isFocused))
            .shadow(color: .black.opacity(isFocused ? 0.5 : 0), radius: isFocused ? 16 : 0)
        }
    }
}

/// The picture with the lines under it: one size for a card and for a place in the grid whose film isn't read yet.
struct LiveTVGlassFilmCardLayout<Picture: View>: View {
    let width: CGFloat
    let height: CGFloat
    var title = " "
    var year = 0
    var isFocused = false
    @ViewBuilder let picture: () -> Picture

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            picture()
                .frame(width: width, height: height)
            VStack(alignment: .leading, spacing: 3) {
                MarqueeText(title, size: 20, weight: .semibold, color: isFocused ? .white : .white.opacity(0.78), isActive: isFocused)
                // A blank line without a year: the row takes its height from its first cards.
                Text(year > 0 ? String(year) : " ")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white.opacity(0.45))
                    .lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
        }
    }
}

struct LiveTVGlassFilmOutline: View {
    let radius: CGFloat
    let isFocused: Bool
    @Environment(\.cardAppearance) private var cardAppearance

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(
            isFocused ? AppFocusOutline.color : .clear,
            lineWidth: cardAppearance.focusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width
        )
    }
}

/// Everything on the page the highlight can stand on; `PosterGridCard`'s focus behaviour.
struct LiveTVGlassFilmButton<Label: View>: View {
    let focusKey: String
    let itemFocus: FocusState<String?>.Binding
    /// The button that keeps the focused look while another screen covers the page; the others can't take the highlight then.
    let retainedKey: String?
    var scale: CGFloat = 1.06
    let action: () -> Void
    @ViewBuilder let label: (Bool) -> Label

    @FocusState private var focused: Bool
    @Environment(\.cardAppearance) private var cardAppearance

    private var looksFocused: Bool { focused || retainedKey == focusKey }

    var body: some View {
        Button(action: action) {
            label(looksFocused)
                .scaleEffect(looksFocused ? scale : 1)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focused)
        .modifier(ExternalFocusBinding(binding: itemFocus, id: focusKey))
        .focusEffectDisabledIfAvailable()
        .animation(
            cardAppearance.smoothFocus
                ? (AppleTVCapability.current.supportsLiquidGlass
                    ? .spring(response: 0.28, dampingFraction: 0.75)
                    : .easeOut(duration: 0.14))
                : nil,
            value: looksFocused
        )
        .disabled(retainedKey != nil && retainedKey != focusKey)
        .zIndex(looksFocused ? 1 : 0)
    }
}
