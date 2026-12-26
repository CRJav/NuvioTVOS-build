import SwiftUI

/// Everything the title page's actions need, built once by `actionRowView` (DetailsScreen.swift)
/// and handed to whichever of `TvDetailsActionRow` (today's row) and `TvDetailsActionList`
/// (Streaming Home) is shown, so the two cannot drift. Fields and defaults mirror the row's inputs.
struct TvDetailsActionInputs {
    let isInWatchlist: Bool
    let isWatched: Bool
    var playTitle: String = L10n.string("action_play", fallback: "Play")
    var playHint: String = L10n.string("details_play_hint", fallback: "Starts playback or opens stream sources")
    let onPlayClick: () -> Void
    var onPlayLongPress: (() -> Void)? = nil
    var onShuffleClick: (() -> Void)? = nil
    var isShuffleOn = false
    var onHostWatchParty: (() -> Void)? = nil
    let onWatchlistClick: () -> Void
    let onWatchedClick: () -> Void
    var rateTitle: String = L10n.string("details_rate", fallback: "Rate")
    var rateAccessibilityLabel: String = L10n.string("details_rate", fallback: "Rate")
    var hasUserRating: Bool = false
    var onRateClick: (() -> Void)? = nil
    var aniListTitle: String? = nil
    var onAniListClick: (() -> Void)? = nil
    var malTitle: String? = nil
    var onMALClick: (() -> Void)? = nil
    var kitsuTitle: String? = nil
    var onKitsuClick: (() -> Void)? = nil
    let onTrailerClick: () -> Void
    var onBack: (() -> Void)? = nil
    let entryLocked: Bool
    let onFocus: () -> Void
}

/// One line of the Streaming Home action list.
struct TvDetailsActionItem: Identifiable {
    let tag: DetailsActionFocus
    let title: String
    let systemName: String
    var iconURL: URL? = nil
    var iconAsset: String? = nil
    let accessibilityLabel: String
    var accessibilityHint: String? = nil
    /// Disabled while focus is elsewhere on the page, as in today's row (every button but Play),
    /// so focus coming up from below lands on Play.
    var locksOnEntry = true
    let action: () -> Void
    var longPressAction: (() -> Void)? = nil

    var id: DetailsActionFocus { tag }
}

/// Streaming Home's title-page actions: one action per line in a column, the focused one a
/// white pill across the column. Up to five lines show; the column scrolls with focus to the rest.
/// The same buttons, conditions, actions and focus tags as `TvDetailsActionRow`.
struct TvDetailsActionList: View {
    let inputs: TvDetailsActionInputs
    var focus: FocusState<DetailsActionFocus?>.Binding

    static let width: CGFloat = 560
    static let rowHeight: CGFloat = 66
    static let rowSpacing: CGFloat = 10
    static let maxVisibleRows = 5

    var body: some View {
        let items = self.items
        let visibleRows = min(items.count, Self.maxVisibleRows)
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Self.rowSpacing) {
                    ForEach(items) { item in
                        TvDetailsActionListButton(
                            item: item,
                            focus: focus,
                            onFocus: inputs.onFocus,
                            onBack: inputs.onBack
                        )
                        .id(item.tag)
                        .disabled(item.locksOnEntry && inputs.entryLocked)
                    }
                }
            }
            .frame(
                width: Self.width,
                height: CGFloat(visibleRows) * Self.rowHeight + CGFloat(max(visibleRows - 1, 0)) * Self.rowSpacing,
                alignment: .topLeading
            )
            // Play is first: whenever focus is sent to Play (opening, back from an episode),
            // the column scrolls back to the top so Play is in view.
            .onChange(of: focus.wrappedValue) { _, newValue in
                guard newValue == .play else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(DetailsActionFocus.play, anchor: .top)
                }
            }
            // When focus leaves the column (entry locks), scroll back so Play, the only
            // unlocked action, is in view when focus returns by geometry (root review 1, SHOULD 1).
            .onChange(of: inputs.entryLocked) { _, locked in
                if locked {
                    proxy.scrollTo(DetailsActionFocus.play, anchor: .top)
                }
            }
            .onAppear {
                proxy.scrollTo(DetailsActionFocus.play, anchor: .top)
            }
        }
        .focusSection()
        .onExitCommand {
            inputs.onBack?()
        }
    }

    /// Order (developer decision 1): Play, Trailer, Watchlist, Watched, then Shuffle, Watch Party,
    /// Rate (connected trackers), AniList, MyAnimeList, Kitsu when present.
    private var items: [TvDetailsActionItem] {
        var items: [TvDetailsActionItem] = []

        items.append(TvDetailsActionItem(
            tag: .play,
            title: inputs.playTitle,
            systemName: "play.fill",
            accessibilityLabel: inputs.playTitle,
            accessibilityHint: inputs.playHint,
            locksOnEntry: false,
            action: inputs.onPlayClick,
            longPressAction: inputs.onPlayLongPress
        ))

        items.append(TvDetailsActionItem(
            tag: .trailer,
            title: L10n.string("details_trailer", fallback: "Trailer"),
            systemName: "play.rectangle.fill",
            accessibilityLabel: L10n.string("details_trailer", fallback: "Trailer"),
            accessibilityHint: L10n.string("details_trailer_hint", fallback: "Plays the trailer when available"),
            action: inputs.onTrailerClick
        ))

        let watchlistTitle = inputs.isInWatchlist
            ? L10n.string("details_in_library", fallback: "In library")
            : L10n.string("details_add_to_library", fallback: "Add to library")
        items.append(TvDetailsActionItem(
            tag: .watchlist,
            title: watchlistTitle,
            systemName: inputs.isInWatchlist ? "checkmark" : "plus",
            accessibilityLabel: watchlistTitle,
            accessibilityHint: inputs.isInWatchlist
                ? L10n.string("details_remove_from_library_hint", fallback: "Removes this title from your library")
                : L10n.string("details_add_to_library_hint", fallback: "Adds this title to your library"),
            action: inputs.onWatchlistClick
        ))

        items.append(TvDetailsActionItem(
            tag: .watched,
            title: inputs.isWatched
                ? L10n.string("details_mark_as_unwatched", fallback: "Mark as unwatched")
                : L10n.string("details_mark_as_watched", fallback: "Mark as watched"),
            systemName: inputs.isWatched ? "eye.fill" : "eye.slash.fill",
            accessibilityLabel: inputs.isWatched
                ? L10n.string("details_watched", fallback: "Watched")
                : L10n.string("details_not_watched", fallback: "Not watched"),
            accessibilityHint: inputs.isWatched
                ? L10n.string("details_mark_unwatched_hint", fallback: "Marks this title as unwatched")
                : L10n.string("details_mark_watched_hint", fallback: "Marks this title as watched"),
            action: inputs.onWatchedClick
        ))

        if let onShuffleClick = inputs.onShuffleClick {
            let shuffleTitle = inputs.isShuffleOn
                ? L10n.string("details_shuffle_on", fallback: "Shuffle On")
                : L10n.string("details_shuffle", fallback: "Shuffle")
            items.append(TvDetailsActionItem(
                tag: .shuffle,
                title: shuffleTitle,
                systemName: inputs.isShuffleOn ? "shuffle.circle.fill" : "shuffle",
                accessibilityLabel: shuffleTitle,
                accessibilityHint: inputs.isShuffleOn
                    ? L10n.string("details_shuffle_on_hint", fallback: "Turns shuffle off for this series")
                    : L10n.string("details_shuffle_hint", fallback: "Plays a random episode, then keeps Up Next random"),
                action: onShuffleClick
            ))
        }

        if let onHostWatchParty = inputs.onHostWatchParty {
            items.append(TvDetailsActionItem(
                tag: .party,
                title: L10n.string("nav_watch_party", fallback: "Watch Party"),
                systemName: "person.2.fill",
                accessibilityLabel: "Create Watch Party",
                accessibilityHint: "Host a private room for this title",
                action: onHostWatchParty
            ))
        }

        if let onRateClick = inputs.onRateClick {
            items.append(TvDetailsActionItem(
                tag: .rate,
                title: inputs.rateTitle,
                systemName: inputs.hasUserRating ? "star.fill" : "star",
                accessibilityLabel: inputs.rateAccessibilityLabel,
                accessibilityHint: L10n.string("details_rate_hint", fallback: "Rate this title on your connected trackers"),
                action: onRateClick
            ))
        }

        if let onAniListClick = inputs.onAniListClick {
            items.append(TvDetailsActionItem(
                tag: .anilist,
                title: inputs.aniListTitle ?? "AniList",
                systemName: "a.circle.fill",
                iconURL: URL(string: AniListMetaBuilder.ratingIcon),
                accessibilityLabel: inputs.aniListTitle.map { "AniList: \($0)" } ?? "AniList",
                accessibilityHint: "Changes this title on your AniList list",
                action: onAniListClick
            ))
        }

        if let onMALClick = inputs.onMALClick {
            items.append(TvDetailsActionItem(
                tag: .mal,
                title: inputs.malTitle ?? "MyAnimeList",
                systemName: "m.circle.fill",
                iconAsset: MALEpisodeRatings.assetName,
                accessibilityLabel: inputs.malTitle.map { "MyAnimeList: \($0)" } ?? "MyAnimeList",
                accessibilityHint: "Changes this title on your MyAnimeList list",
                action: onMALClick
            ))
        }

        if let onKitsuClick = inputs.onKitsuClick {
            items.append(TvDetailsActionItem(
                tag: .kitsu,
                title: inputs.kitsuTitle ?? "Kitsu",
                systemName: "k.circle.fill",
                iconAsset: "rating_kitsu",
                accessibilityLabel: inputs.kitsuTitle.map { "Kitsu: \($0)" } ?? "Kitsu",
                accessibilityHint: "Changes this title in your Kitsu library",
                action: onKitsuClick
            ))
        }

        return items
    }
}

/// One line of `TvDetailsActionList`: icon and title always shown; focused, a white pill across
/// the column with dark text, otherwise no fill and light text. No focus scale: the column clips.
struct TvDetailsActionListButton: View {
    let item: TvDetailsActionItem
    var focus: FocusState<DetailsActionFocus?>.Binding
    let onFocus: () -> Void
    var onBack: (() -> Void)? = nil

    @State private var didTriggerHold = false
    private var isFocused: Bool { focus.wrappedValue == item.tag }

    var body: some View {
        Button(action: {
            if didTriggerHold {
                didTriggerHold = false
                return
            }
            item.action()
        }) {
            HStack(spacing: 20) {
                Group {
                    if item.iconURL != nil || item.iconAsset != nil {
                        TvDetailsServiceIcon(url: item.iconURL, assetName: item.iconAsset, systemName: item.systemName, size: 34)
                    } else {
                        Image(systemName: item.systemName)
                            .font(.system(size: 28, weight: .bold))
                    }
                }
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)

                Text(item.title)
                    .font(.appFont(size: 29, weight: .semibold))
                    .lineLimit(1)
                    .accessibilityHidden(true)

                Spacer(minLength: 0)
            }
            .foregroundColor(isFocused ? .black : Color.white.opacity(0.85))
            .padding(.horizontal, 28)
            .frame(width: TvDetailsActionList.width, height: TvDetailsActionList.rowHeight, alignment: .leading)
            .background(Color.white.opacity(isFocused ? 1 : 0), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(TvPlayActionButtonStyle(onHold: item.longPressAction, didTriggerHold: $didTriggerHold))
        .focused(focus, equals: item.tag)
        .focusEffectDisabledIfAvailable()
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .onChange(of: isFocused) { _, focused in
            if focused { onFocus() }
            didTriggerHold = false
        }
        .onExitCommand {
            onBack?()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .modifier(OptionalAccessibilityHint(hint: item.accessibilityHint))
    }
}
