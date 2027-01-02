import SportsCore
import SwiftUI

/// What the live card of the start page shows beside the game.
struct SportsCardHeadline {
    let league: String
    /// Shown in place of the start; nil while it is not known.
    let channel: String?
    /// A followed team plays, or its sport or league is starred.
    let isStarred: Bool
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
            // White text is readable on all of it, focused too: focus adds a ring and no other fill.
            .background(SportsCardBackground(colors: SportsCardColors(game: game)))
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
        ZStack(alignment: .top) {
            if let sides = game.sides {
                // From the card's middle 250 to the middle of a circle and 320 to a name.
                HStack(spacing: 22) {
                    liveName(sides.first, isFirst: true)
                    SportsTeamCircle(team: sides.first, size: 96)
                    scoreOrAt(size: 64, atSize: 34, atWeight: .semibold)
                        .frame(width: 360, height: 76)
                    SportsTeamCircle(team: sides.second, size: 96)
                    liveName(sides.second, isFirst: false)
                }
                .padding(.top, 26)
            } else {
                HStack(spacing: T.spacingMD) {
                    raceSymbol(spins: true)
                    titleAndSession(size: 32, lines: 1)
                }
                .padding(.top, 54)
            }
            liveHead(headline)
                .padding(.top, 14)
            if let line = headline.channel ?? SportsWords.startBesideBadge(of: game, visibility: visibility, now: now) {
                Text(line)
                    .font(.system(size: 22, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(SportsCardLook.minScale(22))
                    .frame(maxWidth: 860)
                    .frame(height: 28)
                    .padding(.top, 130)
            }
        }
        .padding(.horizontal, T.spacingMD)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// The middle stays free: there the circles reach up beside it.
    private func liveHead(_ headline: SportsCardHeadline) -> some View {
        HStack(spacing: 0) {
            title(headline.league, size: 28, badgeSize: 36)
            Color.clear
                .frame(width: 620, height: 1)
            HStack(spacing: 10) {
                pill(SportsWords.badge(of: game, visibility: visibility, now: now))
                if headline.isStarred { SportsCardStar() }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: Self.headHeight)
    }

    /// On the outer side of its circle.
    private func liveName(_ team: SportsCompetitor, isFirst: Bool) -> some View {
        name(team.name, size: 32, isFirst: isFirst)
            .frame(maxWidth: 420, alignment: isFirst ? .trailing : .leading)
            .frame(maxWidth: .infinity, alignment: isFirst ? .trailing : .leading)
    }

    // MARK: - Three a row

    private var cardContent: some View {
        ZStack(alignment: .top) {
            if let sides = game.sides {
                // The gap puts the circles at 22 % and 78 % of the width.
                HStack(spacing: 110) {
                    cardSide(sides.first, isFirst: true)
                    cardSide(sides.second, isFirst: false)
                }
                .padding(.top, 50)
                scoreOrAt(size: 44, atSize: 28, atWeight: .bold)
                    .frame(width: 190, height: 56)
                    .padding(.top, 74)
            } else {
                // A race. A line more for its title, as the symbol takes some of the width.
                HStack(spacing: T.spacingSM) {
                    raceSymbol(spins: true)
                    titleAndSession(size: 30, lines: 3)
                }
                .frame(height: 140)
                .padding(.top, 50)
            }
            HStack(spacing: 10) {
                title(SportsWords.competition(of: game), size: 20, badgeSize: 32)
                pill(SportsWords.cardBadge(of: game, visibility: visibility, now: now))
            }
            .frame(height: Self.headHeight)
            .padding(.top, 12)
            Text(SportsWords.start(of: game, now: now))
                .font(T.labelSmall)
                .lineLimit(1)
                .frame(height: 24)
                .padding(.top, 193)
        }
        .padding(.horizontal, 20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func cardSide(_ team: SportsCompetitor, isFirst: Bool) -> some View {
        VStack(spacing: 3) {
            SportsTeamCircle(team: team, size: 104)
            name(team.shortName, size: 24, isFirst: isFirst)
                .frame(height: 29)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - A line

    private var rowContent: some View {
        HStack(spacing: T.spacingSM) {
            rowStatus
            if let sides = game.sides {
                SportsTeamCircle(team: sides.first, size: 56)
                name(sides.first.shortName, size: 26, isFirst: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                scoreOrAt(size: 28, atSize: 20, atWeight: .bold)
                    .frame(width: 110)
                name(sides.second.shortName, size: 26, isFirst: false)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                SportsTeamCircle(team: sides.second, size: 56)
            } else {
                Text(game.title)
                    .font(.system(size: 26, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(SportsCardLook.minScale(26))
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
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(width: 170, alignment: .leading)
        } else {
            // A longer one takes its room from the names.
            pill(status)
                .frame(minWidth: 170, alignment: .leading)
        }
    }

    // MARK: - As wide as the page

    private var listContent: some View {
        HStack(spacing: T.spacingMD) {
            listStatus
            if let sides = game.sides {
                VStack(spacing: 6) {
                    listSide(sides.first, isFirst: true)
                    listSide(sides.second, isFirst: false)
                }
            } else {
                // A line more for the title, as the symbol takes some of the width.
                raceSymbol(spins: false)
                titleAndSession(size: 30, lines: 2)
            }
            // Its place is always kept.
            ZStack { if isFinding { spinner } }
                .frame(width: 48, height: 48)
            VStack(alignment: .trailing, spacing: 6) {
                Text(SportsWords.league(of: game))
                    .font(.system(size: 24, weight: .semibold))
                    .lineLimit(1)
                if !game.broadcasts.isEmpty {
                    Text(SportsWords.networks(of: game))
                        .font(.system(size: 24, weight: .medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
            }
            .minimumScaleFactor(SportsCardLook.minScale(24))
            .frame(width: 480, alignment: .trailing)
        }
        .padding(.horizontal, T.spacingMD)
    }

    @ViewBuilder
    private var listStatus: some View {
        let status = SportsWords.badge(of: game, visibility: visibility, now: now)
        if game.state == .scheduled {
            Text(status)
                .font(.system(size: 28, weight: .semibold))
                .lineLimit(2)
                .minimumScaleFactor(SportsCardLook.minScale(28))
                .multilineTextAlignment(.leading)
                .frame(width: 240, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                pill(status)
                if let start = SportsWords.startBesideBadge(of: game, visibility: visibility, now: now) {
                    Text(start)
                        .font(T.labelSmall)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(width: 240, alignment: .leading)
                }
            }
            .frame(minWidth: 240, alignment: .leading)
        }
    }

    private func listSide(_ team: SportsCompetitor, isFirst: Bool) -> some View {
        let sides = game.result(visibility)?.sides
        return HStack(spacing: 0) {
            SportsTeamCircle(team: team, size: 52)
                .padding(.trailing, T.spacingSM)
            name(team.name, size: 28, isFirst: isFirst)
                .frame(maxWidth: 620, alignment: .leading)
            if let score = (isFirst ? sides?.first : sides?.last)?.score {
                Text(score)
                    .font(.system(size: 28, weight: .bold))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 70, alignment: .trailing)
                    .padding(.leading, 20)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Parts

    private static let headHeight: CGFloat = 36

    private var poster: SportsPoster? { SportsPoster.poster(forLeagueKey: game.leagueKey) }

    /// The league with its badge, at the top left.
    private func title(_ text: String, size: CGFloat, badgeSize: CGFloat) -> some View {
        HStack(spacing: 10) {
            if let poster { SportsLeagueBadge(poster: poster, leagueKey: game.leagueKey, size: badgeSize) }
            Text(text)
                .font(.system(size: size, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(SportsCardLook.minScale(size))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func name(_ text: String, size: CGFloat, isFirst: Bool) -> some View {
        Text(text)
            .font(.system(size: size, weight: isWinner(first: isFirst) ? .heavy : .semibold))
            .lineLimit(1)
            .minimumScaleFactor(SportsCardLook.minScale(size))
    }

    private func pill(_ text: String) -> some View {
        SportsCardPill(text: text, isLive: game.state == .live)
    }

    /// - Parameter spins: whether the spinner takes its place while the channel is looked for.
    private func raceSymbol(spins: Bool) -> some View {
        ZStack {
            if spins && isFinding {
                spinner
            } else if let poster {
                SportsPosterSymbol(icon: poster.icon, size: 64)
            }
        }
        .frame(width: 64, height: 64)
    }

    private func isWinner(first isFirst: Bool) -> Bool {
        let sides = game.result(visibility)?.sides
        return (isFirst ? sides?.first : sides?.last)?.isWinner == true
    }

    private func titleAndSession(size: CGFloat, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: T.spacingXXS) {
            Text(game.title)
                .font(.system(size: size, weight: .semibold))
                .lineLimit(lines)
                .minimumScaleFactor(SportsCardLook.minScale(size))
                .multilineTextAlignment(.leading)
            if let session = SportsWords.session(of: game) {
                Text(session)
                    .font(T.bodyMedium)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scoreOrAt(size: CGFloat, atSize: CGFloat, atWeight: Font.Weight) -> some View {
        Group {
            if isFinding {
                spinner
            } else if let score = SportsWords.score(of: game, visibility: visibility) {
                Text(score)
                    .font(.system(size: size, weight: .bold))
                    .minimumScaleFactor(SportsCardLook.minScale(size))
            } else if game.sides != nil {
                Text(SportsWords.at)
                    .font(.system(size: atSize, weight: atWeight))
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
}

extension Color {
    init(_ color: SportsColor) {
        self.init(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: 1)
    }
}

/// The highlight of a game card. Beside the card 1.5 % of its width must be free, or a scroll view cuts it off.
struct SportsGameCardStyle: ButtonStyle {
    /// Of a card without the highlight.
    var edge = LiveTVGlassTokens.border

    func makeBody(configuration: Configuration) -> some View {
        SportsGameCardFocus(label: configuration.label, edge: edge)
    }
}

/// A view of its own: `isFocused` is not set for the style itself.
private struct SportsGameCardFocus<Label: View>: View {
    let label: Label
    let edge: Color
    @Environment(\.isFocused) private var isFocused

    private typealias T = LiveTVGlassTokens

    var body: some View {
        label
            .overlay(
                RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous)
                    .strokeBorder(isFocused ? Color.white : edge, lineWidth: isFocused ? T.focusRingWidth : T.borderWidth)
            )
            .scaleEffect(isFocused ? T.focusedScale : 1)
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }
}
