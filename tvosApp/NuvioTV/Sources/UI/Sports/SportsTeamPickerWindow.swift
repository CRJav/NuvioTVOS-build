import SportsCore
import SwiftUI

/// The window to choose the teams of My Teams: the search above, the leagues at the left, the teams of the chosen one at the right.
struct SportsTeamPickerWindow: View {
    @Bindable var picker: SportsTeamPicker
    let onClose: () -> Void

    private typealias T = LiveTVGlassTokens

    private static let leaguesWidth: CGFloat = 440
    private static let logoSize: CGFloat = 48

    @FocusState private var isSearchFocused: Bool

    var body: some View {
        SportsWindowFrame(width: 1440, height: 920, onClose: onClose) {
            VStack(alignment: .leading, spacing: T.spacingMD) {
                VStack(alignment: .leading, spacing: T.spacingXXS) {
                    Text(SportsWords.pickerTitle)
                        .font(.system(size: 40, weight: .bold))
                        .foregroundColor(T.content)
                    Text(SportsWords.pickerSubtitle)
                        .font(T.bodyMedium)
                        .foregroundColor(T.mutedContent)
                        .lineLimit(1)
                }
                TextField(SportsWords.searchTeams, text: $picker.query)
                    .font(T.bodyMedium)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($isSearchFocused)
                HStack(alignment: .top, spacing: T.spacingMD) {
                    leagues
                        .frame(width: Self.leaguesWidth)
                        .frame(maxHeight: .infinity)
                        .focusSection()
                    teams
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .focusSection()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { DispatchQueue.main.async { isSearchFocused = true } }
    }

    // MARK: - Leagues

    private var leagues: some View {
        ScrollView {
            LazyVStack(spacing: T.spacingXS) {
                ForEach(picker.leagues, id: \.key) { league in leagueRow(league) }
            }
        }
    }

    private func leagueRow(_ league: SportsLeague) -> some View {
        let count = picker.followedCount(in: league)
        return Button { picker.choose(league) } label: {
            HStack(spacing: T.spacingSM) {
                name(league.displayName)
                if count > 0 {
                    Text(String(count))
                        .font(T.labelSmall)
                        .foregroundColor(T.mutedContent)
                }
            }
            .padding(.horizontal, T.spacingMD)
            .padding(.vertical, T.spacingSM)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: league == picker.league))
        .accessibilityLabel(count > 0 ? "\(league.displayName), \(count)" : league.displayName)
    }

    // MARK: - Teams

    @ViewBuilder
    private var teams: some View {
        switch picker.state {
        case .loading: text(SportsWords.loadingTeams)
        case .failed: text(SportsWords.teamsFailed)
        case .teams(let all):
            let found = picker.teams
            if all.isEmpty {
                text(SportsWords.noTeams)
            } else if found.isEmpty {
                text(SportsWords.noTeamFound)
            } else {
                ScrollView {
                    LazyVStack(spacing: T.spacingXS) {
                        ForEach(found, id: \.id) { team in teamRow(team) }
                    }
                }
                // Another league starts at its top.
                .id(picker.league.key)
            }
        }
    }

    private func teamRow(_ team: SportsTeam) -> some View {
        let isFollowed = picker.isFollowing(team)
        return Button { picker.toggle(team) } label: {
            HStack(spacing: T.spacingSM) {
                SportsTeamLogo(address: team.logoURL, name: team.abbreviation ?? team.shortName, size: Self.logoSize)
                name(team.name)
                if isFollowed {
                    Text(SportsWords.following)
                        .font(T.labelSmall)
                        .foregroundColor(Color.sportsYellow)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, T.spacingMD)
            .padding(.vertical, T.spacingSM)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: isFollowed))
        .accessibilityLabel(isFollowed ? team.name + ", " + SportsWords.following : team.name)
    }

    private func name(_ text: String) -> some View {
        Text(text)
            .font(T.titleSmall)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func text(_ text: String) -> some View {
        Text(text)
            .font(T.bodyMedium)
            .foregroundColor(T.mutedContent)
    }
}
