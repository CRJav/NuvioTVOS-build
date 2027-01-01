import SportsCore
import SwiftUI

/// A game as every page of the Sports tab shows it: the label of a button with `SportsGameCardStyle`. Scores, clock and winner
/// come only from `SportsGame.result` and `status`, which ask `visibility`.
struct SportsGameCard: View {
    let game: SportsGame
    let visibility: SportsScoreVisibility
    /// Its channel is being looked for.
    let isFinding: Bool

    private typealias T = LiveTVGlassTokens

    /// The same in every state, so that the list never moves.
    private static let height: CGFloat = 160
    private static let middleWidth: CGFloat = 340
    private static let middleHeight: CGFloat = 56
    private static let logoSize: CGFloat = 88
    private static let liveFill = Color(red: 0.76, green: 0.10, blue: 0.12)

    @Environment(\.sportsNow) private var now

    var body: some View {
        HStack(spacing: T.spacingMD) {
            if let sides = game.sides {
                let result = game.result(visibility)
                side(sides.first, isFirst: true, isWinner: result?.sides.first?.isWinner == true)
                middle
                side(sides.second, isFirst: false, isWinner: result?.sides.last?.isWinner == true)
            } else {
                titleAndSession
                middle
            }
        }
        .foregroundColor(T.content)
        .padding(.horizontal, T.spacingLG)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background(colors)
        .clipShape(RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SportsWords.spoken(game, visibility: visibility, isFinding: isFinding, now: now))
    }

    // MARK: - Sides

    private func side(_ team: SportsCompetitor, isFirst: Bool, isWinner: Bool) -> some View {
        HStack(spacing: T.spacingMD) {
            if isFirst { logo(of: team) }
            Text(team.name)
                .font(.system(size: 32, weight: isWinner ? .heavy : .medium))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(isFirst ? .leading : .trailing)
            if !isFirst { logo(of: team) }
        }
        .frame(maxWidth: .infinity, alignment: isFirst ? .leading : .trailing)
    }

    private func logo(of team: SportsCompetitor) -> some View {
        Group {
            if let url = team.logoURL.flatMap({ URL(string: $0) }) {
                IPTVChannelLogoImage(url: url, maxPixelSize: Self.logoSize * 2) { shortName(of: team) }
            } else {
                shortName(of: team)
            }
        }
        .frame(width: Self.logoSize, height: Self.logoSize)
    }

    private func shortName(of team: SportsCompetitor) -> some View {
        Text(team.shortName)
            .font(T.labelSmall)
            .lineLimit(2)
            .minimumScaleFactor(0.5)
            .multilineTextAlignment(.center)
    }

    private var titleAndSession: some View {
        VStack(alignment: .leading, spacing: T.spacingXXS) {
            Text(game.title)
                .font(.system(size: 32, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let session = SportsWords.session(of: game) {
                Text(session)
                    .font(T.bodyMedium)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Middle

    private var middle: some View {
        VStack(spacing: T.spacingXXS) {
            Text(SportsWords.badge(of: game, visibility: visibility, now: now))
                .font(T.labelSmall)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, T.spacingSM)
                .padding(.vertical, T.spacingXXS)
                .background(Capsule().fill(game.state == .live ? Self.liveFill : Color.white.opacity(0.16)))
            Group {
                if isFinding {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(0.6)
                } else if let score = SportsWords.score(of: game, visibility: visibility) {
                    Text(score)
                        .font(.system(size: 44, weight: .bold))
                        .minimumScaleFactor(0.6)
                } else if game.sides != nil {
                    Text(SportsWords.at)
                        .font(T.titleSmall)
                }
            }
            .lineLimit(1)
            .frame(height: Self.middleHeight)
            if let start = SportsWords.startBesideBadge(of: game, visibility: visibility, now: now) {
                Text(start)
                    .font(T.labelSmall)
                    .lineLimit(1)
            }
        }
        .frame(width: Self.middleWidth)
    }

    // MARK: - Colours

    /// White text is readable on all of it, focused too: focus adds a ring and no other fill.
    private var colors: some View {
        let colors = SportsCardColors(game: game)
        let end = Color(SportsCardColors.fadeEnd)
        return LinearGradient(
            colors: game.sides == nil ? [Color(colors.first), end] : [Color(colors.first), end, Color(colors.second)],
            startPoint: .leading, endPoint: .trailing
        )
    }
}

private extension Color {
    init(_ color: SportsColor) {
        self.init(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: 1)
    }
}

/// The highlight of a game card. Beside the card 1.5 % of its width must be free, or a scroll view cuts it off.
struct SportsGameCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SportsGameCardFocus(label: configuration.label)
    }
}

/// A view of its own: `isFocused` is not set for the style itself.
private struct SportsGameCardFocus<Label: View>: View {
    let label: Label
    @Environment(\.isFocused) private var isFocused

    private typealias T = LiveTVGlassTokens

    var body: some View {
        label
            .overlay(
                RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous)
                    .strokeBorder(isFocused ? Color.white : T.border, lineWidth: isFocused ? T.focusRingWidth : T.borderWidth)
            )
            .scaleEffect(isFocused ? T.focusedScale : 1)
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }
}
