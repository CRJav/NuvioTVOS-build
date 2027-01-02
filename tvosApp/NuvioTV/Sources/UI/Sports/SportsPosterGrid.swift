import SportsCore
import SwiftUI

extension Color {
    /// The stars of the Sports tab, its hints and "Following".
    static let sportsYellow = Color(red: 0xFA / 255.0, green: 0xCC / 255.0, blue: 0x15 / 255.0)
}

/// The posters of the start page, five a row. The rows share the height it is given.
struct SportsPosterGrid: View {
    let model: SportsScreenModel
    let focus: FocusState<SportsFocusKey?>.Binding
    let onOpen: (SportsPoster) -> Void

    private typealias T = LiveTVGlassTokens

    @Environment(\.sportsNow) private var now

    /// One container and no rows of their own: a starred poster that changes its row stays the same view and keeps the
    /// highlight. Not lazy: a poster must be there when the highlight is claimed for it.
    var body: some View {
        let settings = model.data.settings
        SportsPosterLayout(perRow: 5, spacing: T.spacingMD) {
            ForEach(model.posters, id: \.key) { poster in
                Button { onOpen(poster) } label: {
                    SportsPosterTile(
                        poster: poster, face: face(of: poster), isStarred: settings.starredSports.contains(poster.key)
                    )
                }
                .buttonStyle(SportsGameCardStyle(edge: SportsCardLook.edge))
                .focused(focus, equals: .poster(poster.key))
            }
        }
        .focusSection()
    }

    private func face(of poster: SportsPoster) -> SportsPosterFace {
        let line = SportsPosterLine(
            model.data.posters[poster.key], without: model.liveCard.game?.id,
            starredSoccer: model.data.settings.starredSoccerLeagues
        )
        return SportsWords.face(of: line, visibility: model.data.visibility, now: now)
    }
}

/// A grid of equal cells that fills the size it is offered.
private struct SportsPosterLayout: Layout {
    let perRow: Int
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = max(1, (subviews.count + perRow - 1) / perRow)
        let width = max(0, (bounds.width - spacing * CGFloat(perRow - 1)) / CGFloat(perRow))
        let height = max(0, (bounds.height - spacing * CGFloat(rows - 1)) / CGFloat(rows))
        let cell = ProposedViewSize(width: width, height: height)
        for (index, subview) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index % perRow) * (width + spacing)
            let y = bounds.minY + CGFloat(index / perRow) * (height + spacing)
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: cell)
        }
    }
}

/// One poster: its sport and star, below them only what `face` holds. The label of a button. The numbers are those of
/// docs/reviews/phase2.6.1-card-look.html, for a tile 246 high.
private struct SportsPosterTile: View {
    let poster: SportsPoster
    let face: SportsPosterFace
    let isStarred: Bool

    private typealias T = LiveTVGlassTokens

    private static let headTop: CGFloat = 12
    private static let headHeight: CGFloat = 36
    /// What a tile of 246 has below the head.
    private static let restHeight: CGFloat = 246 - headTop - headHeight
    private static let plateShare: CGFloat = 0.72
    /// That of the badge, as the cache keeps one picture per address.
    private static let maxPixelSize: CGFloat = 260

    var body: some View {
        VStack(spacing: 0) {
            head
                .frame(height: Self.headHeight)
                .padding(.top, Self.headTop)
            GeometryReader { geo in
                let extra = geo.size.height - Self.restHeight
                // The picture gives way when the tile is low, the texts never do.
                rest(missing: max(0, -extra))
                    .padding(.top, max(0, extra / 2))
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
        }
        .padding(.horizontal, 16)
        .foregroundColor(T.content)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if let colors = face.colors ?? SportsCardColors.fixed(posterKey: poster.key) { SportsCardBackground(colors: colors) }
        }
        .clipShape(RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SportsWords.spoken(poster, face: face, isStarred: isStarred))
    }

    private var head: some View {
        HStack(spacing: 10) {
            SportsLeagueBadge(poster: poster, leagueKey: face.leagueKey, size: 36)
            text(SportsWords.title(of: poster), size: 28, weight: .bold)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isStarred { SportsCardStar() }
        }
    }

    // MARK: - Below the head

    /// Every line keeps its place while it is empty. `missing`: what the tile is lower than 246.
    private func rest(missing: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let teams = face.teams {
                HStack(spacing: 12) {
                    side(teams.first, circle: max(0, 94 - missing))
                    side(teams.second, circle: max(0, 94 - missing))
                }
                .padding(.top, 4)
                text(face.competition ?? "", size: 20, weight: .medium)
                    .frame(height: 24)
                    .padding(.top, 1)
                line
                    .padding(.top, 2)
            } else if let event = face.event {
                SportsPosterSymbol(icon: poster.icon, size: max(0, 64 - missing))
                    .padding(.top, 4)
                text(event, size: 22, weight: .semibold, lines: 2)
                    .frame(height: 54, alignment: .top)
                    .padding(.top, 10)
                line
                    .padding(.top, 25)
            } else {
                // From the head down to the line.
                sportAlone(missing: missing)
                    .frame(height: max(0, 157 - missing), alignment: .top)
                line
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func side(_ team: SportsCompetitor, circle: CGFloat) -> some View {
        VStack(spacing: 3) {
            SportsTeamCircle(team: team, size: circle)
            text(team.shortName, size: 25, weight: .semibold)
                .frame(height: 29)
        }
        .frame(maxWidth: .infinity)
    }

    private var line: some View {
        HStack(spacing: 14) {
            if face.isLive {
                SportsCardPill(text: SportsWords.liveMark, isLive: true)
                if let score = face.score { text(score, size: 26, weight: .bold) }
            } else if let when = face.when {
                text(when, size: 22, weight: .semibold)
            }
        }
        .frame(height: 30)
    }

    private func text(_ text: String, size: CGFloat, weight: Font.Weight, lines: Int = 1) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight))
            .lineLimit(lines)
            .minimumScaleFactor(SportsCardLook.minScale(size))
            .multilineTextAlignment(.center)
    }

    // MARK: - The sport alone

    /// The logo of its league, a symbol until it is there and for the sports without one.
    @ViewBuilder
    private func sportAlone(missing: CGFloat) -> some View {
        if let picture = SportsPosterPicture(posterKey: poster.key) {
            let size = max(0, 100 - missing)
            logo(picture, size: picture.hasPlate ? size * Self.plateShare : size)
                .frame(width: size, height: size)
                .background(Circle().fill(picture.hasPlate ? Color.white : Color.clear))
                .padding(.top, 20)
        } else {
            SportsPosterSymbol(icon: poster.icon, size: max(0, 80 - missing))
                .padding(.top, 28)
        }
    }

    private func logo(_ picture: SportsPosterPicture, size: CGFloat) -> some View {
        IPTVChannelLogoImage(url: picture.url, maxPixelSize: Self.maxPixelSize) {
            SportsPosterSymbol(icon: poster.icon, size: size)
                .foregroundColor(picture.hasPlate ? .black : .white)
        }
        // It keeps its picture when the address changes.
        .id(picture.url)
        .frame(width: size, height: size)
    }
}

extension SportsPosterIcon {
    var symbolName: String {
        switch self {
        case .soccer: return "soccerball"
        case .football: return "football.fill"
        case .basketball: return "basketball.fill"
        case .baseball: return "baseball.fill"
        case .hockey: return "hockey.puck.fill"
        case .racing: return "flag.checkered"
        case .boxing: return "figure.boxing"
        case .mma: return "figure.martial.arts"
        case .wrestling: return "figure.wrestling"
        }
    }
}

// MARK: - Background

/// The colour or gradient of a sport, behind its pill.
struct SportsPosterFill: View {
    let posterKey: String

    @ViewBuilder
    var body: some View {
        switch posterKey {
        case "nba":
            let blue = Self.color(0x1D428A)
            SportsAngledGradient(degrees: 135, stops: [
                .init(color: blue, location: 0), .init(color: blue, location: 0.45),
                .init(color: Self.color(0xC8102E), location: 1),
            ])
        case "cfb":
            SportsAngledGradient(degrees: 160, stops: [
                .init(color: Self.color(0x4338CA), location: 0), .init(color: Self.color(0x1E1B4B), location: 1),
            ])
        default:
            Self.color(flatColor)
        }
    }

    private var flatColor: UInt32 {
        switch posterKey {
        case "futbol": return 0x14532D
        case "nfl": return 0x1E3A8A
        case "mlb": return 0x1F2937
        case "nhl": return 0x0F766E
        case "f1": return 0x991B1B
        case "boxing": return 0x3F3F46
        case "mma": return 0x581C87
        default: return 0x292524
        }
    }

    private static func color(_ value: UInt32) -> Color {
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        return Color(red: red, green: green, blue: blue)
    }
}

/// A gradient at a CSS angle: 0 degrees goes up, 90 to the right, and its ends reach the corners.
private struct SportsAngledGradient: View {
    let degrees: Double
    let stops: [Gradient.Stop]

    var body: some View {
        GeometryReader { geo in
            let ends = Self.ends(degrees: degrees, size: geo.size)
            LinearGradient(stops: stops, startPoint: ends.start, endPoint: ends.end)
        }
    }

    private static func ends(degrees: Double, size: CGSize) -> (start: UnitPoint, end: UnitPoint) {
        guard size.width > 0, size.height > 0 else { return (.top, .bottom) }
        let radians = degrees * Double.pi / 180
        let dx = CGFloat(sin(radians)), dy = CGFloat(-cos(radians))
        let half = (abs(size.width * dx) + abs(size.height * dy)) / 2
        let x = dx * half / size.width, y = dy * half / size.height
        return (UnitPoint(x: 0.5 - x, y: 0.5 - y), UnitPoint(x: 0.5 + x, y: 0.5 + y))
    }
}
