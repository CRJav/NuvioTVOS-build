import SportsCore
import SwiftUI

/// The place of the live card above the posters. It is as high without a card, so that the posters never move; empty it draws
/// nothing and cannot take the highlight.
struct SportsLiveCardSlot: View {
    let model: SportsScreenModel
    let focus: FocusState<SportsFocusKey?>.Binding
    let onPress: () -> Void

    var body: some View {
        ZStack {
            // The button is the same for every game: the highlight stays when the game changes.
            if let game = model.liveCard.game {
                Button(action: onPress) { card(game) }
                    .buttonStyle(SportsGameCardStyle(edge: SportsCardLook.edge))
                    .focused(focus, equals: .liveCard)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: SportsGameCard.liveHeight)
    }

    private func card(_ game: SportsGame) -> some View {
        let settings = model.data.settings
        let isStarred = SportsLiveCardRule.hasStar(
            game, followed: settings.followedTeams, starredSports: settings.starredSports, starredSoccer: settings.starredSoccerLeagues
        )
        return SportsGameCard(
            game: game, visibility: model.data.visibility, isFinding: model.opener.findingGameID == game.id,
            form: .live(SportsCardHeadline(
                league: SportsWords.league(of: game), channel: channelName(for: game), isStarred: isStarred
            ))
        )
    }

    private func channelName(for game: SportsGame) -> String? {
        guard let channel = model.liveCard.channel?.channel else { return nil }
        return SportsChannelNames(game: game, visibility: model.data.visibility) {
            model.channels.model?.displayName($0) ?? $0.name
        }.name(of: channel)
    }
}
