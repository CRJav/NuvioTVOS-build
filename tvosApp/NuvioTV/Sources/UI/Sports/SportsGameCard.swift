import SportsCore
import SwiftUI

/// What the live card of the start page shows beside the game.
struct SportsCardHeadline {
    let league: String
    /// Shown in place of the start; nil while it is not known.
    let channel: String?
}

/// Where a card stands.
enum SportsGameCardForm {
    /// Above the posters of the start page.
    case live(SportsCardHeadline)
    /// Three a row.
    case card
    /// A line of the soccer page.
    case row
    /// As wide as the page, one below the other.
    case list
}

/// A game as every page of the Sports tab shows it: the label of a button with `SportsGameCardStyle`. Scores, clock and winner
/// come only from `SportsGame.result` and `status`, which ask `visibility`.
struct SportsGameCard: View {
    let game: SportsGame
    let visibility: SportsScoreVisibility
    /// Its channel is being looked for.
    let isFinding: Bool
    let form: SportsGameCardForm

    private typealias T = LiveTVGlassTokens

    static let liveHeight: CGFloat = 170
    private static let cardHeight: CGFloat = 230
    private static let rowHeight: CGFloat = 84
    private static let listHeight: CGFloat = 140
    static let liveFill = Color(red: 0.76, green: 0.10, blue: 0.12)

    @Environment(\.sportsNow) private var now

    var body: some View {
        content
            .foregroundColor(T.content)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(colors)
            .clipShape(RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                SportsWords.spoken(game, form: form, visibility: visibility, isFinding: isFinding, now: now)
            )
    }

    /// The same in every state, so that the list never moves.
    private var height: CGFloat {
        switch form {
        case .live: return Self.liveHeight
        case .card: return Self.cardHeight
        case .row: return Self.rowHeight
        case .list: return Self.listHeight
        }
    }

    @ViewBuilder
    private var content: some View {
        switch form {
        case .live(let headline): liveContent(headline)
        case .card: cardContent
        case .row: rowContent
        case .list: listContent
        }
    }

    // MARK: - Live card

    private func liveContent(_ headline: SportsCardHeadline) -> some View {
        HStack(spacing: T.spacingMD) {
            if let sides = game.sides {
                liveSide(sides.first, isFirst: true)
                liveMiddle(headline)
                liveSide(sides.second, isFirst: false)
            } else {
                titleAndSession(size: 32, lines: 1)
                liveMiddle(headline)
            }
        }
        .padding(.horizontal, T.spacingLG)
    }

    private func liveSide(_ team: SportsCompetitor, isFirst: Bool) -> some View {
        HStack(spacing: T.spacingMD) {
            if isFirst { logo(of: team, size: 88) }
            Text(team.name)
                .font(.system(size: 32, weight: isWinner(first: isFirst) ? .heavy : .medium))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(isFirst ? .leading : .trailing)
            if !isFirst { logo(of: team, size: 88) }
        }
        .frame(maxWidth: .infinity, alignment: isFirst ? .leading : .trailing)
    }

    private func liveMiddle(_ headline: SportsCardHeadline) -> some View {
        VStack(spacing: T.spacingXXS) {
            Text(headline.league)
                .font(T.labelSmall)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            badge(SportsWords.badge(of: game, visibility: visibility, now: now))
            scoreOrAt(size: 44, atFont: T.titleSmall)
                .frame(height: 56)
            if let line = headline.channel ?? SportsWords.startBesideBadge(of: game, visibility: visibility, now: now) {
                Text(line)
                    .font(T.labelSmall)
                    .lineLimit(1)
            }
        }
        .frame(width: 520)
    }

    // MARK: - Three a row

    private var cardContent: some View {
        VStack(spacing: T.spacingXS) {
            HStack(spacing: T.spacingSM) {
                Text(SportsWords.uppercased(SportsWords.competition(of: game)))
                    .font(.system(size: T.labelSmallSize, weight: .bold))
                    .opacity(0.8)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                badge(SportsWords.cardBadge(of: game, visibility: visibility, now: now))
                    .layoutPriority(1)
            }
            Group {
                if let sides = game.sides {
                    HStack(spacing: T.spacingXS) {
                        cardSide(sides.first, isFirst: true)
                        cardMiddle
                        cardSide(sides.second, isFirst: false)
                    }
                } else {
                    cardTitle
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, T.spacingMD)
        .padding(.top, T.spacingSM)
        .padding(.bottom, T.spacingXS)
    }

    private func cardSide(_ team: SportsCompetitor, isFirst: Bool) -> some View {
        VStack(spacing: T.spacingXXS) {
            logo(of: team, size: 104)
            Text(team.shortName)
                .font(.system(size: 24, weight: isWinner(first: isFirst) ? .heavy : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private var cardMiddle: some View {
        VStack(spacing: T.spacingXXS) {
            scoreOrAt(size: 44, atFont: T.titleSmall)
                .frame(height: 56)
            Text(SportsWords.start(of: game, now: now))
                .font(T.labelSmall)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.center)
        }
        .frame(width: 190)
    }

    /// A race.
    private var cardTitle: some View {
        HStack(alignment: .bottom, spacing: T.spacingMD) {
            VStack(alignment: .leading, spacing: T.spacingXS) {
                titleAndSession(size: 30, lines: 2)
                Text(SportsWords.start(of: game, now: now))
                    .font(T.labelSmall)
                    .lineLimit(1)
            }
            if isFinding { spinner }
        }
    }

    // MARK: - A line

    private var rowContent: some View {
        HStack(spacing: T.spacingSM) {
            rowStatus
                .frame(width: 170, alignment: .leading)
            if let sides = game.sides {
                logo(of: sides.first, size: 52)
                rowName(sides.first, isFirst: true)
                scoreOrAt(size: 28, atFont: T.labelSmall)
                    .frame(width: 110)
                rowName(sides.second, isFirst: false)
                logo(of: sides.second, size: 52)
            } else {
                Text(game.title)
                    .font(.system(size: 26, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isFinding { spinner }
            }
        }
        .padding(.horizontal, T.spacingMD)
    }

    @ViewBuilder
    private var rowStatus: some View {
        let status = SportsWords.rowStatus(of: game, visibility: visibility, now: now)
        if game.state == .scheduled {
            Text(status)
                .font(T.labelSmall)
                .opacity(0.8)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.leading)
        } else {
            badge(status)
        }
    }

    private func rowName(_ team: SportsCompetitor, isFirst: Bool) -> some View {
        Text(team.shortName)
            .font(.system(size: 26, weight: isWinner(first: isFirst) ? .heavy : .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: isFirst ? .leading : .trailing)
    }

    // MARK: - As wide as the page

    private var listContent: some View {
        HStack(spacing: T.spacingMD) {
            listStatus
                .frame(width: 240, alignment: .leading)
            if let sides = game.sides {
                VStack(spacing: T.spacingXXS) {
                    listSide(sides.first, isFirst: true)
                    listSide(sides.second, isFirst: false)
                }
            } else {
                titleAndSession(size: 30, lines: 1)
            }
            // Its place is always kept.
            ZStack { if isFinding { spinner } }
                .frame(width: 48, height: 48)
            VStack(alignment: .trailing, spacing: T.spacingXXS) {
                Text(SportsWords.league(of: game))
                    .lineLimit(1)
                if !game.broadcasts.isEmpty {
                    Text(SportsWords.networks(of: game))
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
            }
            .font(.system(size: 24, weight: .medium))
            .minimumScaleFactor(0.8)
            .frame(width: 480, alignment: .trailing)
        }
        .padding(.horizontal, T.spacingMD)
    }

    @ViewBuilder
    private var listStatus: some View {
        let status = SportsWords.badge(of: game, visibility: visibility, now: now)
        if game.state == .scheduled {
            Text(status)
                .font(.system(size: 30, weight: .medium))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.leading)
        } else {
            VStack(alignment: .leading, spacing: T.spacingXXS) {
                badge(status)
                if let start = SportsWords.startBesideBadge(of: game, visibility: visibility, now: now) {
                    Text(start)
                        .font(T.labelSmall)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
        }
    }

    private func listSide(_ team: SportsCompetitor, isFirst: Bool) -> some View {
        let sides = game.result(visibility)?.sides
        return HStack(spacing: T.spacingSM) {
            logo(of: team, size: 48)
            Text(team.name)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let score = (isFirst ? sides?.first : sides?.last)?.score {
                Text(score)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(.system(size: 28, weight: isWinner(first: isFirst) ? .heavy : .medium))
    }

    // MARK: - Parts

    private func isWinner(first isFirst: Bool) -> Bool {
        let sides = game.result(visibility)?.sides
        return (isFirst ? sides?.first : sides?.last)?.isWinner == true
    }

    private func logo(of team: SportsCompetitor, size: CGFloat) -> some View {
        SportsTeamLogo(address: team.logoURL, name: team.abbreviation ?? team.shortName, size: size)
    }

    private func titleAndSession(size: CGFloat, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: T.spacingXXS) {
            Text(game.title)
                .font(.system(size: size, weight: .medium))
                .lineLimit(lines)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.leading)
            if let session = SportsWords.session(of: game) {
                Text(session)
                    .font(T.bodyMedium)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Dark, so that it is readable on the colours of every team.
    private func badge(_ text: String) -> some View {
        Text(text)
            .font(T.labelSmall)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, T.spacingSM)
            .padding(.vertical, T.spacingXXS)
            .background(Capsule().fill(game.state == .live ? Self.liveFill : Color.black.opacity(0.5)))
    }

    private func scoreOrAt(size: CGFloat, atFont: Font) -> some View {
        Group {
            if isFinding {
                spinner
            } else if let score = SportsWords.score(of: game, visibility: visibility) {
                Text(score)
                    .font(.system(size: size, weight: .bold))
                    .minimumScaleFactor(0.6)
            } else if game.sides != nil {
                Text(SportsWords.at)
                    .font(atFont)
            }
        }
        .lineLimit(1)
    }

    private var spinner: some View {
        ProgressView()
            .progressViewStyle(.circular)
            .tint(.white)
            .scaleEffect(0.6)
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

extension Color {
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
