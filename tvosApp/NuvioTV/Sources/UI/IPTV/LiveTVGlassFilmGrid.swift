import SwiftUI

// 2.5 T11: Library > a provider's films > "See all" or "Browse all". A layer over the Library (`LibraryView.swift`), which stays
// alive under it.

struct LiveTVGlassFilmGrid: View {
    let profileID: String
    let providerID: UUID
    let title: String
    /// The Library tab is chosen and nothing covers it.
    let isInFront: Bool
    /// The Library's own highlight and its way back.
    let itemFocus: FocusState<String?>.Binding
    let retainedKey: String?
    let restoreKey: String?
    /// The film and the card it was started from.
    let onPlay: (LiveTVGlassFilmPlayRequest, String) -> Void
    /// The film's page ("tmdb:<n>") and the card.
    let onDetails: (String, String) -> Void
    let onClose: () -> Void

    @StateObject private var model: LiveTVGlassFilmGridModel
    @StateObject private var filmStart = LiveTVGlassFilmStart()
    @State private var landing = LiveTVGlassFilmLanding()
    @Environment(\.cardAppearance) private var cardAppearance
    @Environment(\.isEnabled) private var isEnabled

    private typealias Key = LiveTVGlassFilmFocusKey

    /// `filter` nil: every film.
    init(
        profileID: String,
        providerID: UUID,
        filter: IPTVFilmRowFilter?,
        title: String,
        isInFront: Bool,
        itemFocus: FocusState<String?>.Binding,
        retainedKey: String?,
        restoreKey: String?,
        onPlay: @escaping (LiveTVGlassFilmPlayRequest, String) -> Void,
        onDetails: @escaping (String, String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.profileID = profileID
        self.providerID = providerID
        self.title = title
        self.isInFront = isInFront
        self.itemFocus = itemFocus
        self.retainedKey = retainedKey
        self.restoreKey = restoreKey
        self.onPlay = onPlay
        self.onDetails = onDetails
        self.onClose = onClose
        _model = StateObject(wrappedValue: LiveTVGlassFilmGridModel(profileID: profileID, sourceID: providerID, filter: filter))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LiveTVGlassTokens.spacingMD) {
            header
            switch model.state {
            case .loading, .empty: noFilms
            case .films(let count): grid(count)
            }
        }
        .onExitCommand {
            stop()
            onClose()
        }
        .onAppear { model.start() }
        .onChange(of: model.state, initial: true) { _, state in
            switch state {
            case .loading: claimFocus(Key.gridState(providerID))
            // The highlight is there already, or on its way.
            case .empty: break
            case .films: claimFocus(Key.gridFilm(providerID, position: 0))
            }
        }
        .onChange(of: isInFront && isEnabled) { _, inFront in
            if !inFront { stop() }
        }
        .onDisappear(perform: stop)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: LiveTVGlassTokens.spacingMD) {
            Text(title)
                .font(.system(size: 34, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
            Spacer(minLength: 0)
            LiveTVGlassFilmStartFailure(filmStart: filmStart)
            if case .films = model.state, model.canSort { sortButton }
        }
        .frame(minHeight: 60)
        .focusSection()
    }

    /// Named after the order it changes to.
    private var sortButton: some View {
        LiveTVGlassFilmButton(
            focusKey: Key.gridSort(providerID), itemFocus: itemFocus, retainedKey: retainedKey, scale: 1.05,
            action: { model.toggleSort() }
        ) { isFocused in
            Text(
                model.sort == .titleAZ
                    ? L10n.string("library_strand_vod_sort_year_desc", fallback: "Newest year")
                    : L10n.string("library_strand_vod_sort_title_az", fallback: "Title A-Z")
            )
                .font(.system(size: 24, weight: .semibold))
                .foregroundColor(isFocused ? .black : .white.opacity(0.9))
                .padding(.horizontal, 32)
                .frame(height: 60)
                .modifier(GlassChipBackground(filled: isFocused))
        }
    }

    /// Holds the highlight, or Back would have nobody to answer it and leave the app. One view for both, so that the highlight
    /// stays when the list turns out to be empty.
    private var noFilms: some View {
        VStack(spacing: 16) {
            if model.state == .loading {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.6)
            } else {
                Text(L10n.string("library_strand_vod_empty_title", fallback: "No movies yet"))
                    .font(.system(size: 32, weight: .bold))
                    .foregroundColor(.white)
                Text(L10n.string(
                    "library_strand_vod_empty_subtitle", fallback: "This provider has no stored movie list yet."
                ))
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .focused(itemFocus, equals: Key.gridState(providerID))
        .focusEffectDisabledIfAvailable()
    }

    private func grid(_ count: Int) -> some View {
        ScrollView(.vertical) {
            LazyVGrid(columns: columns, alignment: .center, spacing: LibraryGridMetrics.posterGap) {
                ForEach(0..<count, id: \.self) { position in
                    Group {
                        if let film = model.film(at: position) {
                            card(film, position: position)
                        } else {
                            LiveTVGlassFilmCardLayout(width: width, height: height) {
                                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.white.opacity(0.07))
                            }
                        }
                    }
                    .onAppear { model.show(position) }
                }
            }
            .padding(.top, 16)
            .padding(.horizontal, 12)
            .padding(.bottom, 90)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(TVTopBarScrollAnchor())
        }
        // Another order starts at the top.
        .id(model.sort)
        .focusSection()
        .defaultFocusIfAvailable(itemFocus, restoreKey)
    }

    private func card(_ film: IPTVFilmSummary, position: Int) -> some View {
        let key = Key.gridFilm(providerID, position: position)
        return LiveTVGlassFilmCard(
            film: film, width: width, height: height, radius: radius,
            focusKey: key, itemFocus: itemFocus, retainedKey: retainedKey,
            onPlay: { poster, fromStart in
                filmStart.start(film, poster: poster, fromStart: fromStart, profileID: profileID, sourceID: providerID) {
                    onPlay($0, key)
                }
            },
            onDetails: { onDetails($0, key) }
        )
    }

    /// As `LibraryView.gridColumns`.
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: width, maximum: width), spacing: LibraryGridMetrics.posterGap, alignment: .top)]
    }

    private var width: CGFloat { LibraryGridMetrics.scaledWidth(cardAppearance.sizeScale) }
    private var height: CGFloat { LibraryGridMetrics.scaledHeight(cardAppearance.sizeScale) }
    private var radius: CGFloat { AppCardStyle.cornerRadius(for: cardAppearance.cardCornerRadius, fallback: 16) }

    private func stop() {
        filmStart.stop()
        landing.stop()
    }

    /// Until the highlight has reached the grid once, from wherever the pressed tile lost it to; after that only from the place
    /// that held it while the list loaded, or from nowhere.
    private func claimFocus(_ target: String) {
        guard isInFront, isEnabled else { return }
        landing.claim(target, in: itemFocus) {
            !landing.hasLanded || itemFocus.wrappedValue == Key.gridState(providerID) || LiveTVGlassFilmLanding.isFocusNowhere
        }
    }
}
