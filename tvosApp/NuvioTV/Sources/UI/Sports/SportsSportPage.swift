import SportsCore
import SwiftUI

/// The page of a sport: the sports to go to, its name, the status line, on Fútbol the leagues, then tabs, filters and the list.
/// What a press does to a game or a league is up to `SportsScreen`.
struct SportsSportPage: View {
    let model: SportsScreenModel
    let posterKey: String
    let focus: FocusState<SportsFocusKey?>.Binding
    /// What `focus` says now.
    let highlighted: SportsFocusKey?
    /// Whether the highlight is claimed for a key, or given back to it.
    let isHeld: (SportsFocusKey) -> Bool
    /// The sidebar shell, where Up needs `SportsRowEntrance`; the top bar shell finds the rows by itself.
    let sidebarShell: Bool
    /// Moves the highlight.
    let onClaim: (SportsFocusKey) -> Void
    let onPressGame: (SportsGame) -> Void
    /// With the key of its pill.
    let onPressLeague: (String) -> Void
    let onPressFightCard: (FightCard) -> Void
    let onPressReplay: (SportsFightReplay) -> Void

    private typealias T = LiveTVGlassTokens

    private static let allSportsID = "all_sports"
    private static let refreshID = "refresh"

    private var poster: SportsPoster? { SportsPoster.poster(forKey: posterKey) }
    private var isSoccer: Bool { poster?.page == .soccer }
    private var isFight: Bool { poster?.page == .fight }

    var body: some View {
        VStack(alignment: .leading, spacing: T.spacingSM) {
            sportsRow
            VStack(alignment: .leading, spacing: T.spacingSM) {
                titleLine
                SportsStatusText(model: model)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                SportsRowEntrance(isOpen: isEntranceOpen(to: .sports)) { onClaim(.sport(posterKey)) }
            }
            if isSoccer { leaguesRow }
            if !isFight { SportsTabsAndFilters(model: model, isSoccer: isSoccer, focus: focus) }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Rows of pills

    private func isEntranceOpen(to row: SportsEntryRow) -> Bool {
        sidebarShell && highlighted?.entryRowAbove(isSoccer: isSoccer) == row
    }

    private var sportsRow: some View {
        SportsPillRow(
            pills: sportPills, focus: focus, highlighted: highlighted, isHeld: isHeld, shownID: posterKey,
            entryID: { _ in posterKey },
            onPress: { pill in
                switch pill.key {
                case .allSports: model.goToStart()
                case .sport(let key): model.open(.sport(posterKey: key))
                case .header(.refresh): model.data.refresh()
                default: break
                }
            }
        )
    }

    private var sportPills: [SportsPill] {
        let starred = model.data.settings.starredSports
        let sports = model.posters.map { poster in
            SportsPill(
                id: poster.key, key: .sport(poster.key), text: SportsWords.title(of: poster), icon: poster.icon,
                posterKey: poster.key, isSelected: poster.key == posterKey, isStarred: starred.contains(poster.key)
            )
        }
        return [SportsPill(id: Self.allSportsID, key: .allSports, text: SportsWords.allSports)] + sports
            + [SportsPill(id: Self.refreshID, key: .header(.refresh), text: SportsWords.refresh)]
    }

    private var leaguesRow: some View {
        let choice = model.choice
        return SportsPillRow(
            pills: leaguePills, focus: focus, highlighted: highlighted, isHeld: isHeld,
            entryID: { visible in
                SoccerLeagueRow.returnKey(
                    lastFocused: choice.highlightedSoccerLeague, selected: choice.soccerLeague, visibleKeys: visible
                )
            },
            isEntranceOpen: isEntranceOpen(to: .leagues),
            onEntrance: onClaim,
            onPress: { onPressLeague($0.id) }
        )
    }

    private var leaguePills: [SportsPill] {
        let starred = model.data.settings.starredSoccerLeagues
        let selected = model.choice.soccerLeague
        let all = SportsPill(
            id: SoccerLeagueRow.allLeaguesKey, key: .soccerLeague(SoccerLeagueRow.allLeaguesKey),
            text: SportsWords.allLeagues, isSelected: selected == nil
        )
        let leagues = SportsLeague.soccerLeagues(starred: starred).map { league in
            SportsPill(
                id: league.key, key: .soccerLeague(league.key), text: league.displayName,
                isSelected: league.key == selected, isStarred: starred.contains(league.key)
            )
        }
        return [all] + leagues
    }

    // MARK: - Title

    private var titleLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: T.spacingMD) {
            Text(poster.map { SportsWords.title(of: $0) } ?? SportsWords.sports)
                .font(.system(size: 44, weight: .bold))
                .foregroundColor(T.content)
                .lineLimit(1)
                .fixedSize()
            if isSoccer {
                Text(SportsWords.futbolHint)
                    .font(T.bodyMedium)
                    .foregroundColor(Color.sportsYellow)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            } else if let poster {
                Text(SportsWords.group(of: poster))
                    .font(T.labelLarge)
                    .foregroundColor(T.mutedContent)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if isFight, let poster {
            SportsFightContent(
                model: model, poster: poster, focus: focus, onPressCard: onPressFightCard, onPressReplay: onPressReplay
            )
        } else if model.choice.tab == .teams {
            teams
        } else if isSoccer {
            soccerFixtures
        } else {
            fixtures
        }
    }

    @ViewBuilder
    private var teams: some View {
        if model.needsLeagueForTeams {
            emptyText(SportsWords.chooseLeagueForTeams)
        } else if model.data.teams.isEmpty {
            emptyList(loading: SportsWords.loadingTeams, noneHere: SportsWords.noTeams)
        } else {
            SportsTeamGrid(data: model.data, focus: focus)
        }
    }

    @ViewBuilder
    private var fixtures: some View {
        if model.data.games.isEmpty {
            emptyList(loading: SportsWords.loadingGames, noneHere: SportsWords.noFixtures)
        } else {
            SportsDayGrid(
                days: model.data.games.groupedByDay(in: .current, newestFirst: model.choice.filter == .recent)
            ) { game in
                gameButton(game, form: .card)
            }
        }
    }

    @ViewBuilder
    private var soccerFixtures: some View {
        let groups = model.soccerGroups
        if groups.isEmpty {
            emptyList(loading: SportsWords.loadingGames, noneHere: SportsWords.noFixtures)
        } else {
            SportsSoccerGrid(cells: groups.sideBySide()) { game in
                gameButton(game, form: .row)
            }
        }
    }

    /// Never disabled, also while its channel is looked for: that would take the highlight away.
    private func gameButton(_ game: SportsGame, form: SportsGameCardForm) -> some View {
        Button { onPressGame(game) } label: {
            SportsGameCard(
                game: game, visibility: model.data.visibility, isFinding: model.opener.findingGameID == game.id, form: form
            )
        }
        .buttonStyle(SportsGameCardStyle(edge: SportsCardLook.edge))
        .focused(focus, equals: .item(game.id))
    }

    /// A failure is told by the status line alone.
    @ViewBuilder
    private func emptyList(loading: String, noneHere: String) -> some View {
        switch SportsEmptyList(hasContent: false, isLoading: model.data.isLoading, status: model.data.status) {
        case .nothing: Color.clear
        case .loading: emptyText(loading)
        case .noneHere: emptyText(noneHere)
        }
    }

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .font(T.bodyMedium)
            .foregroundColor(T.mutedContent)
    }
}

/// The tabs at the left and, on Fixtures, the filters at the right.
private struct SportsTabsAndFilters: View {
    let model: SportsScreenModel
    let isSoccer: Bool
    let focus: FocusState<SportsFocusKey?>.Binding

    private typealias T = LiveTVGlassTokens

    private static let liveDot = Color(red: 0xEF / 255.0, green: 0x44 / 255.0, blue: 0x44 / 255.0)

    var body: some View {
        HStack(spacing: T.spacingSM) {
            pill(SportsWords.fixtures, key: .tab(.fixtures), isSelected: model.choice.tab == .fixtures) {
                model.choose(tab: .fixtures)
            }
            if model.page.hasTeams { teamsPill }
            Spacer(minLength: T.spacingLG)
            if model.choice.tab == .fixtures {
                ForEach(SportsFixtureFilter.allCases, id: \.self) { filter in
                    filterPill(filter)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .focusSection()
    }

    /// Pale while it has no league to open. It can be pressed all the same: the tab then asks for one.
    private var teamsPill: some View {
        pill(SportsWords.teams, key: .tab(.teams), isSelected: model.choice.tab == .teams) {
            model.pressTeams()
        }
        .opacity(isSoccer && model.leagueForTeams == nil ? 0.4 : 1)
    }

    private func filterPill(_ filter: SportsFixtureFilter) -> some View {
        pill(
            SportsWords.name(of: filter), key: .filter(filter), isSelected: model.choice.filter == filter,
            dot: filter == .live ? Self.liveDot : nil
        ) {
            model.choose(filter: filter)
        }
    }

    private func pill(
        _ text: String, key: SportsFocusKey, isSelected: Bool, dot: Color? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: T.spacingXS) {
                if let dot {
                    Circle()
                        .fill(dot)
                        .frame(width: 14, height: 14)
                }
                Text(text)
                    .font(T.titleSmall)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .buttonStyle(LiveTVGlassPillButtonStyle(selected: isSelected, standalone: true))
        .focused(focus, equals: key)
        .accessibilityLabel(text)
    }
}

// MARK: - Lists

/// A list of cards that scrolls, with room for the highlighted one, which is larger.
struct SportsPageScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    private typealias T = LiveTVGlassTokens

    var body: some View {
        ScrollView {
            content()
                .padding(.horizontal, T.spacingLG)
                .padding(.top, T.spacingXS)
                .padding(.bottom, T.spacingXL)
        }
        .padding(.horizontal, -T.spacingLG)
        .focusSection()
    }
}

/// Games by day, three a row. Lazy, and a game is the same cell wherever it stands: it keeps the highlight when it moves.
private struct SportsDayGrid<Card: View>: View {
    let days: [SportsDayGroup]
    @ViewBuilder let card: (SportsGame) -> Card

    private typealias T = LiveTVGlassTokens

    private static var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: T.spacingMD), count: 3)
    }

    var body: some View {
        SportsPageScroll {
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: T.spacingMD) {
                ForEach(days, id: \.day) { (group: SportsDayGroup) in
                    Section {
                        ForEach(group.games, id: \.id) { game in card(game) }
                    } header: {
                        SportsDayHeadingText(day: group.day)
                    }
                }
            }
        }
    }
}

/// The heading above the games of a day.
struct SportsDayHeadingText: View {
    let day: SportsDay

    private typealias T = LiveTVGlassTokens

    @Environment(\.sportsNow) private var now

    var body: some View {
        Text(SportsWords.text(for: SportsDayHeading(day: day, now: now, zone: .current)))
            .font(T.labelLarge)
            .foregroundColor(T.mutedContent)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The soccer games, a league in each of the two columns. Lazy, and the cells keep their ids, as above.
private struct SportsSoccerGrid<Card: View>: View {
    let cells: [SoccerFixtureCell]
    @ViewBuilder let card: (SportsGame) -> Card

    private typealias T = LiveTVGlassTokens

    private static var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 40), count: 2)
    }

    var body: some View {
        SportsPageScroll {
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: T.spacingSM) {
                ForEach(cells) { cell in content(of: cell) }
            }
        }
    }

    @ViewBuilder
    private func content(of cell: SoccerFixtureCell) -> some View {
        switch cell.content {
        case .heading(let league, let isStarred): heading(league, isStarred: isStarred)
        case .game(let game): card(game)
        case .blank: Color.clear.frame(height: 1)
        }
    }

    private func heading(_ league: SportsLeague, isStarred: Bool) -> some View {
        HStack(spacing: T.spacingXS) {
            if isStarred {
                Image(systemName: "star.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                    .foregroundColor(Color.sportsYellow)
                    .accessibilityLabel(SportsWords.starred)
            }
            Text(SportsWords.uppercased(league.displayName))
                .font(.system(size: T.labelLargeSize, weight: .bold))
                .foregroundColor(T.content)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, T.spacingXS)
    }
}
