import SportsCore
import SwiftUI
import UIKit

extension SportsFightPage {
    /// Those a replay can be of.
    var allCards: [FightCard] { recent + upcoming }
}

// Ids for the lazy grid. They are the keys of the highlight, which so survives a refresh.
private extension FightCard {
    var focusKey: SportsFocusKey { .fightCard(self) }
}

private extension TheSportsDBFeed.Event {
    var focusKey: SportsFocusKey { .fightEvent(self) }
}

private extension SportsFightReplay {
    var focusKey: SportsFocusKey { .fightReplay(self) }
}

/// What the page of a fight sport has under its status line: the categories, then the cards to come and the recent ones with
/// the replays. Nothing here plays a live channel.
struct SportsFightContent: View {
    let model: SportsScreenModel
    let poster: SportsPoster
    let focus: FocusState<SportsFocusKey?>.Binding
    let onPressCard: (FightCard) -> Void
    let onPressReplay: (SportsFightReplay) -> Void

    private typealias T = LiveTVGlassTokens

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: T.spacingMD), count: 3)
    private static let noReplaysKey = SportsFocusKey.item("fight-no-replays")

    var body: some View {
        VStack(alignment: .leading, spacing: T.spacingSM) {
            categoryRow
            SportsPageScroll {
                LazyVGrid(columns: Self.columns, alignment: .leading, spacing: T.spacingMD) {
                    upcoming
                    recent
                }
            }
        }
    }

    // MARK: - Categories

    /// Always there: the highlight of the page starts on "All".
    private var categoryRow: some View {
        let categories = FightCategory.categories(forPosterKey: poster.key)
        return HStack(spacing: T.spacingSM) {
            pill(SportsWords.allFights, category: nil)
            if categories.count > 1 {
                ForEach(categories, id: \.self) { category in
                    pill(SportsWords.name(of: category), category: category)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .focusSection()
    }

    private func pill(_ text: String, category: FightCategory?) -> some View {
        Button { model.choose(fightCategory: category) } label: {
            Text(text)
                .font(T.titleSmall)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .buttonStyle(LiveTVGlassPillButtonStyle(selected: model.choice.fightCategory == category, standalone: true))
        .focused(focus, equals: .fightCategory(category))
        .accessibilityLabel(text)
    }

    // MARK: - To come

    private var upcoming: some View {
        let cards = model.upcomingFightCards, events = model.fightEvents
        return Section {
            ForEach(cards, id: \.focusKey) { card in
                Button { onPressCard(card) } label: {
                    SportsFightCard(card, icon: poster.icon)
                }
                .buttonStyle(SportsGameCardStyle())
                .focused(focus, equals: card.focusKey)
            }
            ForEach(events, id: \.focusKey) { event in
                // Takes the highlight like the others, but there is no more to tell.
                Button {} label: {
                    SportsFightCard(event, of: poster)
                }
                .buttonStyle(SportsGameCardStyle())
                .focused(focus, equals: event.focusKey)
            }
        } header: {
            VStack(alignment: .leading, spacing: T.spacingSM) {
                heading(SportsWords.upcomingFights)
                noUpcoming(hasContent: !cards.isEmpty || !events.isEmpty)
            }
        }
    }

    /// A failure is told by the status line alone.
    @ViewBuilder
    private func noUpcoming(hasContent: Bool) -> some View {
        switch SportsEmptyList(hasContent: hasContent, isLoading: model.data.isLoading, status: model.data.status) {
        case .nothing: EmptyView()
        case .loading: emptyText(SportsWords.loadingGames)
        case .noneHere: emptyText(SportsWords.noUpcomingFights)
        }
    }

    // MARK: - Recent

    private var recent: some View {
        let waiting = model.fightCardsWithoutReplay, replays = model.fightReplays
        let cards = model.data.fights.allCards
        let showsAllScores = model.data.visibility.showsAllScores
        return Section {
            ForEach(waiting, id: \.focusKey) { card in
                // Does nothing, but without the highlight the list could not be scrolled to it.
                Button {} label: {
                    SportsRecentFightCell(content: .card(card))
                }
                .buttonStyle(SportsGameCardStyle())
                .focused(focus, equals: card.focusKey)
            }
            ForEach(replays, id: \.focusKey) { replay in
                Button { onPressReplay(replay) } label: {
                    SportsRecentFightCell(
                        content: .replay(replay, showsAllScores: showsAllScores, cards: cards),
                        isOpening: model.opener.findingGameID == replay.id.replay.placeKey
                    )
                }
                .buttonStyle(SportsGameCardStyle())
                .focused(focus, equals: replay.focusKey)
            }
        } header: {
            VStack(alignment: .leading, spacing: T.spacingSM) {
                heading(SportsWords.recentFights)
                if waiting.isEmpty, replays.isEmpty, !model.data.isLoading { noReplays }
            }
        }
    }

    /// Can be below the edge, and tvOS only scrolls to what can take the highlight.
    private var noReplays: some View {
        Button {} label: { Text(SportsWords.noFightReplays) }
            .buttonStyle(SportsQuietTextStyle())
            .focused(focus, equals: Self.noReplaysKey)
    }

    // MARK: - Texts

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(T.labelLarge)
            .foregroundColor(T.mutedContent)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .font(T.bodyMedium)
            .foregroundColor(T.mutedContent)
    }
}

/// A text that only gets brighter with the highlight.
private struct SportsQuietTextStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SportsQuietText(label: configuration.label)
    }
}

/// A view of its own: `isFocused` is not set for the style itself.
private struct SportsQuietText<Label: View>: View {
    let label: Label
    @Environment(\.isFocused) private var isFocused

    private typealias T = LiveTVGlassTokens

    var body: some View {
        label
            .font(T.bodyMedium)
            .foregroundColor(isFocused ? T.content : T.mutedContent)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - A card to come

/// A fight card of ESPN or an event of TheSportsDB, which has no fighters: the label of a button with `SportsGameCardStyle`.
private struct SportsFightCard: View {
    let organisation: String
    let title: String
    let start: Date?
    let prelims: Date?
    let isTimeKnown: Bool
    let mainEvent: FightBout?
    let icon: SportsPosterIcon
    let color: Color

    private typealias T = LiveTVGlassTokens

    /// Two rows and the next heading fit on the screen.
    private static let height: CGFloat = 240
    private static let pictureSize: CGFloat = 80

    @Environment(\.sportsNow) private var now

    init(_ card: FightCard, icon: SportsPosterIcon) {
        organisation = SportsWords.organisation(of: card)
        title = card.name
        start = card.start
        prelims = card.prelimsStart
        isTimeKnown = true
        mainEvent = card.mainEvent
        self.icon = icon
        color = Self.color(leagueKey: card.leagueKey)
    }

    init(_ event: TheSportsDBFeed.Event, of poster: SportsPoster) {
        organisation = SportsWords.title(of: poster)
        title = event.title
        start = event.start
        prelims = nil
        isTimeKnown = event.isTimeKnown
        mainEvent = nil
        icon = poster.icon
        color = Self.color(leagueKey: nil)
    }

    /// Android's (SportsBrowseScreens.kt:2093-2097). White text is readable on each.
    private static func color(leagueKey: String?) -> Color {
        switch leagueKey {
        case "mma/ufc": return Color(red: 0x7F / 255.0, green: 0x1D / 255.0, blue: 0x1D / 255.0)
        case "mma/pfl": return Color(red: 0x1E / 255.0, green: 0x3A / 255.0, blue: 0x8A / 255.0)
        default: return Color(red: 0x3F / 255.0, green: 0x3F / 255.0, blue: 0x46 / 255.0)
        }
    }

    var body: some View {
        let badge = SportsWords.badge(ofFight: start, isTimeKnown: isTimeKnown, now: now)
        let when = SportsWords.start(ofFight: start, prelims: prelims, isTimeKnown: isTimeKnown, now: now)
        return VStack(spacing: T.spacingXXS) {
            topLine(badge)
            pictures
                .frame(maxHeight: .infinity)
            texts(when)
        }
        .foregroundColor(T.content)
        .padding(.horizontal, T.spacingMD)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background(
            LinearGradient(colors: [color, Color(SportsCardColors.fadeEnd)], startPoint: .leading, endPoint: .trailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            SportsWords.spoken(fight: title, organisation: organisation, mainEvent: mainEvent, badge: badge, start: when)
        )
    }

    private func topLine(_ badge: String?) -> some View {
        HStack(spacing: T.spacingSM) {
            Text(SportsWords.uppercased(organisation))
                .font(.system(size: T.labelSmallSize, weight: .bold))
                .opacity(0.8)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let badge {
                Text(badge)
                    .font(T.labelSmall)
                    .lineLimit(1)
                    .padding(.horizontal, T.spacingSM)
                    .padding(.vertical, T.spacingXXS)
                    .background(Capsule().fill(Color.black.opacity(0.5)))
                    .layoutPriority(1)
            }
        }
        // With and without a badge, so that the cards of a row line up.
        .frame(height: 32)
    }

    @ViewBuilder
    private var pictures: some View {
        if let mainEvent {
            HStack(spacing: T.spacingMD) {
                SportsFighterPicture(fighter: mainEvent.red, size: Self.pictureSize)
                Text(SportsWords.versus)
                    .font(T.titleSmall)
                SportsFighterPicture(fighter: mainEvent.blue, size: Self.pictureSize)
            }
        } else {
            Image(systemName: icon.symbolName)
                .resizable()
                .scaledToFit()
                .frame(width: Self.pictureSize, height: Self.pictureSize)
                .opacity(0.9)
        }
    }

    private func texts(_ when: String?) -> some View {
        VStack(alignment: .leading, spacing: T.spacingXXS) {
            Text(title)
                .font(.system(size: 26, weight: .bold))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.leading)
            if let when {
                Text(when)
                    .font(T.labelSmall)
                    .opacity(0.85)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - A recent one

/// A replay to watch, or a card nobody has one of yet.
private struct SportsRecentFightCell: View {
    enum Content {
        case card(FightCard)
        /// `cards`: those it can be of.
        case replay(SportsFightReplay, showsAllScores: Bool, cards: [FightCard])
    }

    let content: Content
    /// The replay was pressed and is on its way to the player.
    var isOpening = false

    private typealias T = LiveTVGlassTokens

    private static let height: CGFloat = 124
    /// Android's slate on dark.
    private static let noReplayText = Color(red: 0xCB / 255.0, green: 0xD5 / 255.0, blue: 0xE1 / 255.0)

    private var isReplay: Bool {
        if case .replay = content { return true }
        return false
    }

    private var title: String {
        switch content {
        case .card(let card): return card.name
        case .replay(let replay, let showsAllScores, let cards):
            return SportsWords.title(of: replay, showsAllScores: showsAllScores, cards: cards)
        }
    }

    private var source: String {
        switch content {
        case .card(let card): return SportsWords.source(of: card)
        case .replay(let replay, _, _): return SportsWords.source(of: replay)
        }
    }

    var body: some View {
        // Once per drawing: reading a title takes a while.
        let title = title, source = source
        let status = isReplay ? SportsWords.watchReplay : SportsWords.noReplayYet
        return HStack(spacing: T.spacingSM) {
            VStack(alignment: .leading, spacing: T.spacingXXS) {
                Text(SportsWords.uppercased(source))
                    .font(.system(size: T.labelSmallSize, weight: .bold))
                    .opacity(0.7)
                    .lineLimit(1)
                Text(title)
                    .font(.system(size: 26, weight: .bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            capsule(status)
        }
        .foregroundColor(T.content)
        .padding(.horizontal, T.spacingMD)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background(
            LiveTVGlassPanelFill(
                shape: RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous), showEdge: false
            )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            SportsWords.spoken(recentFight: title, source: source, status: isOpening ? SportsWords.openingReplay : status)
        )
    }

    /// It keeps its place under the spinner, so that the title does not wrap anew.
    private func capsule(_ status: String) -> some View {
        ZStack {
            Text(status)
                .font(.system(size: T.labelSmallSize, weight: .semibold))
                .foregroundColor(isReplay ? T.focusedContent : Self.noReplayText)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, T.spacingSM)
                .padding(.vertical, T.spacingXS)
                .background(Capsule().fill(isReplay ? T.focusedFill : Color.black.opacity(0.5)))
                .opacity(isOpening ? 0 : 1)
            if isOpening {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(0.6)
            }
        }
    }
}

// MARK: - A fighter

/// The round picture of a fighter: the photo, else the flag, and a glove while there is neither.
struct SportsFighterPicture: View {
    let fighter: Fighter
    let size: CGFloat

    private struct Loaded {
        let fighter: Fighter
        let kind: FighterImage
        let image: UIImage
    }

    @State private var loaded: Loaded?

    /// The same for every size, as the cache keeps one picture per address. A photo is wider than high and fills the circle.
    private static let maxPixelSize: CGFloat = 300

    var body: some View {
        content
            .frame(width: size, height: size)
            .background(Circle().fill(Color.white.opacity(0.2)))
            .clipShape(Circle())
            .task(id: fighter) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if let shown {
            Image(uiImage: shown.image)
                .resizable()
                .aspectRatio(contentMode: shown.kind == .headshot ? .fill : .fit)
        } else {
            Image(systemName: SportsPosterIcon.boxing.symbolName)
                .resizable()
                .scaledToFit()
                .frame(width: size * 0.6, height: size * 0.6)
        }
    }

    /// Never that of the fighter before: a cell can get another one. Of the cache only the photo: a flag from it would flash
    /// up before the photo of a new fighter.
    private var shown: Loaded? {
        if let loaded, loaded.fighter == fighter { return loaded }
        guard let url = url(of: .headshot), let cached = IPTVLogoImageCache.shared.cachedImage(for: url) else { return nil }
        return Loaded(fighter: fighter, kind: .headshot, image: cached)
    }

    private func load() async {
        for kind in fighter.images {
            guard let url = url(of: kind) else { continue }
            let image = await IPTVLogoImageCache.shared.loadImage(for: url, maxPixelSize: Self.maxPixelSize)
            guard !Task.isCancelled else { return }
            if let image {
                loaded = Loaded(fighter: fighter, kind: kind, image: image)
                return
            }
        }
    }

    private func url(of kind: FighterImage) -> URL? {
        switch kind {
        case .headshot: return URL(string: fighter.headshotURL)
        case .flag: return fighter.flagURL.flatMap { URL(string: $0) }
        case .glove: return nil
        }
    }
}
