import SportsCore
import SwiftUI

/// My Teams: the games of the followed teams, one below the other, then the results of the last days.
struct SportsMyTeamsPage: View {
    let model: SportsScreenModel
    let focus: FocusState<SportsFocusKey?>.Binding
    let onPressGame: (SportsGame) -> Void

    private typealias T = LiveTVGlassTokens

    @Environment(\.sportsNow) private var now

    var body: some View {
        let rows = model.data.games.myTeamsRows(now: now, zone: .current)
        if model.data.settings.followedTeams.isEmpty {
            // Also while the games of the team before are still there.
            message(SportsWords.noFollowedTeams, SportsWords.howToFollow)
        } else if rows.isEmpty {
            emptyList
        } else {
            SportsPageScroll {
                LazyVStack(alignment: .leading, spacing: T.spacingSM) {
                    ForEach(rows) { row in content(of: row) }
                }
            }
        }
    }

    @ViewBuilder
    private func content(of row: SportsMyTeamsRow) -> some View {
        switch row.content {
        case .day(let day): SportsDayHeadingText(day: day)
        case .recentTitle: recentTitle
        case .game(let game): gameButton(game)
        }
    }

    private var recentTitle: some View {
        Text(SportsWords.recent)
            .font(.system(size: 40, weight: .bold))
            .foregroundColor(T.content)
            .lineLimit(1)
            .padding(.top, T.spacingMD)
    }

    /// Never disabled, as on the page of a sport.
    private func gameButton(_ game: SportsGame) -> some View {
        Button { onPressGame(game) } label: {
            SportsGameCard(
                game: game, visibility: model.data.visibility, isFinding: model.opener.findingGameID == game.id, form: .list
            )
        }
        .buttonStyle(SportsGameCardStyle(edge: SportsCardLook.edge))
        .focused(focus, equals: .item(game.id))
    }

    /// A failure is told by the status line alone.
    @ViewBuilder
    private var emptyList: some View {
        switch SportsEmptyList(hasContent: false, isLoading: model.data.isLoading, status: model.data.status) {
        case .nothing: Color.clear
        case .loading: bodyText(SportsWords.loadingGames)
        case .noneHere: message(SportsWords.noGamesOfTeams, SportsWords.noGamesOfTeamsHint)
        }
    }

    private func message(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: T.spacingXS) {
            Text(title)
                .font(.system(size: 40, weight: .bold))
                .foregroundColor(T.content)
            bodyText(text)
        }
    }

    private func bodyText(_ text: String) -> some View {
        Text(text)
            .font(T.bodyMedium)
            .foregroundColor(T.mutedContent)
    }
}
