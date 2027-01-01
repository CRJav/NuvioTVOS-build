import SportsCore
import SwiftUI

/// The Teams tab: OK follows a team or stops that.
struct SportsTeamGrid: View {
    let data: SportsData
    let focus: FocusState<SportsFocusKey?>.Binding

    private typealias T = LiveTVGlassTokens

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: T.spacingMD), count: 3)

    var body: some View {
        SportsPageScroll {
            LazyVGrid(columns: Self.columns, spacing: T.spacingMD) {
                ForEach(data.teams, id: \.id) { team in
                    button(team)
                }
            }
        }
    }

    private func button(_ team: SportsTeam) -> some View {
        Button { data.toggleFollow(team) } label: {
            SportsTeamCell(team: team, isFollowed: data.isFollowing(team))
        }
        .buttonStyle(SportsGameCardStyle())
        .focused(focus, equals: .team(team.id))
    }
}

private struct SportsTeamCell: View {
    let team: SportsTeam
    let isFollowed: Bool

    private typealias T = LiveTVGlassTokens

    private static let height: CGFloat = 104
    private static let logoSize: CGFloat = 72

    var body: some View {
        HStack(spacing: T.spacingMD) {
            SportsTeamLogo(address: team.logoURL, name: team.abbreviation ?? team.shortName, size: Self.logoSize)
            Text(team.name)
                .font(T.titleSmall)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isFollowed {
                Text(SportsWords.following)
                    .font(T.labelSmall)
                    .foregroundColor(Color.sportsYellow)
                    .lineLimit(1)
                    .fixedSize()
            }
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
        .accessibilityLabel(isFollowed ? team.name + ", " + SportsWords.following : team.name)
    }
}
