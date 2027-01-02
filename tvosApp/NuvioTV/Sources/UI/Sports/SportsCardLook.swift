import SportsCore
import SwiftUI

/// What the game cards and the posters share of their look. The numbers are those of docs/reviews/phase2.6.1-card-look.html.
enum SportsCardLook {
    /// The edge of a card without the highlight.
    static let edge = Color.white.opacity(0.09)
    /// No text of a card is smaller.
    static let smallestText: CGFloat = 20

    /// For `minimumScaleFactor`: how far a text of `size` may shrink.
    static func minScale(_ size: CGFloat) -> CGFloat { min(1, smallestText / size) }
}

// MARK: - Background

/// The colours of both sides, each glowing from its upper corner over the dark base. It fills the card; the card's shape cuts it.
struct SportsCardBackground: View {
    let colors: SportsCardColors

    /// Of the card's height, where the glow is strongest.
    private static let centreY: CGFloat = 0.10
    /// The radius of a glow, in widths and heights of the card, and the share of it where nothing is left.
    private static let radiusX: CGFloat = 1.05
    private static let radiusY: CGFloat = 1.5
    private static let end: CGFloat = 0.68
    /// A gradient has one radius for both directions of its frame, so the frame is higher than the card.
    private static let stretch = radiusY / radiusX

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(SportsCardColors.baseTop), Color(SportsCardColors.baseBottom)], startPoint: .top, endPoint: .bottom
            )
            GeometryReader { geo in
                ZStack {
                    glow(colors.second, x: 1)
                    glow(colors.first, x: 0)
                }
                .frame(width: geo.size.width, height: geo.size.height * Self.stretch)
            }
        }
    }

    private func glow(_ color: SportsColor, x: CGFloat) -> some View {
        EllipticalGradient(
            stops: [.init(color: Color(color), location: 0), .init(color: Color(color).opacity(0), location: 1)],
            center: UnitPoint(x: x, y: Self.centreY / Self.stretch),
            startRadiusFraction: 0,
            endRadiusFraction: Self.radiusX * Self.end
        )
    }
}

// MARK: - Logos

/// The logo of a team in a white circle, so that it stands out from every colour.
struct SportsTeamCircle: View {
    let team: SportsCompetitor
    /// Of the circle.
    let size: CGFloat

    var body: some View {
        SportsTeamLogo(
            address: team.logoURL, name: team.abbreviation ?? team.shortName, size: size, ground: .whiteCircle
        )
        .background(Circle().fill(Color.white.opacity(0.92)))
    }
}

/// The logo of a poster's league on a tile, its symbol until it is there. Nothing for the fight sports.
struct SportsLeagueBadge: View {
    let poster: SportsPoster
    /// Of the game that is shown: Fútbol has the logo of its league, and a ball without one.
    let leagueKey: String?
    let size: CGFloat

    /// That of the posters, as the cache keeps one picture per address.
    private static let maxPixelSize: CGFloat = 260
    private static let tiles: [String: String] = [
        "nfl": "013369", "cfb": "1F2F4A", "nba": "1D428A", "mlb": "EDEDED", "nhl": "111111", "f1": "EDEDED",
    ]

    var body: some View {
        if poster.page == .soccer {
            if let tile = SportsColor(hex: "EDEDED"), let url = leagueKey.flatMap(SportsLeague.soccerLogoURL(forKey:)) {
                logo(url, on: tile)
            } else {
                // ESPN's picture for the whole sport is that of the World Cup.
                SportsPosterSymbol(icon: poster.icon, size: size)
            }
        } else if let tile = SportsColor(hex: Self.tiles[poster.key]), let picture = SportsPosterPicture(posterKey: poster.key) {
            logo(picture.url, on: tile)
        }
    }

    private func logo(_ url: URL, on tile: SportsColor) -> some View {
        IPTVChannelLogoImage(url: url, maxPixelSize: Self.maxPixelSize) {
            SportsPosterSymbol(icon: poster.icon, size: size * 0.75)
                .foregroundColor(tile.luminance > 0.5 ? .black : .white)
        }
        // It keeps its picture when the address changes.
        .id(url)
        .frame(width: size * 0.75, height: size * 0.75)
        .frame(width: size, height: size)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(tile)))
    }
}

struct SportsPosterSymbol: View {
    let icon: SportsPosterIcon
    let size: CGFloat

    var body: some View {
        Image(systemName: icon.symbolName)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
    }
}

/// The star of what is followed or starred.
struct SportsCardStar: View {
    var body: some View {
        Image(systemName: "star.fill")
            .resizable()
            .scaledToFit()
            .frame(width: 28, height: 28)
            .foregroundColor(Color.sportsYellow)
    }
}

// MARK: - Pill

/// "LIVE" on red with a dot, any other state on a dark ground. Its text never shrinks or wraps: what stands beside it gives way.
struct SportsCardPill: View {
    let text: String
    let isLive: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isLive {
                Circle()
                    .fill(Color.white)
                    .frame(width: 10, height: 10)
            }
            Text(text)
                .font(.system(size: 20, weight: .bold))
                .lineLimit(1)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(Capsule().fill(isLive ? SportsGameCard.liveFill : Color.black.opacity(0.5)))
        .overlay(Capsule().strokeBorder(isLive ? Color.white.opacity(0.35) : Color.clear, lineWidth: 2))
        .fixedSize()
    }
}
