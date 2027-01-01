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

    /// One container and no rows of their own: a starred poster that changes its row stays the same view and keeps the
    /// highlight. Not lazy: a poster must be there when the highlight is claimed for it.
    var body: some View {
        let starred = model.data.settings.starredSports
        SportsPosterLayout(perRow: 5, spacing: T.spacingMD) {
            ForEach(model.posters, id: \.key) { poster in
                Button { onOpen(poster) } label: {
                    SportsPosterTile(
                        poster: poster, line: SportsPosterLine(model.data.posters[poster.key]),
                        isStarred: starred.contains(poster.key)
                    )
                }
                .buttonStyle(SportsGameCardStyle())
                .focused(focus, equals: .poster(poster.key))
            }
        }
        .focusSection()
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

/// One poster, as Android's compact tile (SportsBrowseScreens.kt:888-958; points = dp x 2): the label of a button.
private struct SportsPosterTile: View {
    let poster: SportsPoster
    let line: SportsPosterLine
    let isStarred: Bool

    private typealias T = LiveTVGlassTokens

    private static let inset: CGFloat = 20
    private static let topRowHeight: CGFloat = 32

    @Environment(\.sportsNow) private var now

    var body: some View {
        VStack(spacing: 0) {
            topRow
                .frame(height: Self.topRowHeight)
                .padding(.top, T.spacingSM)
            // It gives way when the tile is low, the texts never do.
            SportsPosterLogoArea(poster: poster)
                .padding(.top, T.spacingXS)
                .padding(.bottom, T.spacingXXS)
            texts
                .padding(.bottom, T.spacingSM)
        }
        .padding(.horizontal, Self.inset)
        .foregroundColor(T.content)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SportsPosterBackdrop(posterKey: poster.key))
        .clipShape(RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SportsWords.spoken(poster, line: line, isStarred: isStarred, now: now))
    }

    private var topRow: some View {
        HStack(spacing: 12) {
            Text(SportsWords.group(of: poster))
                .font(.system(size: T.labelSmallSize, weight: .semibold))
                .opacity(0.75)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
            if line.isLive { liveMark }
            if isStarred {
                Image(systemName: "star.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 32, height: 32)
                    .foregroundColor(Color.sportsYellow)
            }
        }
    }

    private var liveMark: some View {
        HStack(spacing: T.spacingXS) {
            Circle()
                .fill(Color.white)
                .frame(width: 10, height: 10)
            Text(SportsWords.liveMark)
                .font(.system(size: T.labelSmallSize, weight: .bold))
                .lineLimit(1)
        }
        .padding(.horizontal, T.spacingSM)
        .frame(height: Self.topRowHeight)
        .background(Capsule().fill(SportsGameCard.liveFill))
        .fixedSize()
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(SportsWords.title(of: poster))
                .font(.system(size: 32, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            // Two lines high in every state, so that the title and logo never move.
            Text(SportsWords.text(for: line, now: now) ?? " ")
                .font(T.labelSmall)
                .opacity(0.85)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Logo

/// The logo as large as the room allows. A symbol until it is there, when it cannot be loaded, and for the sports without one.
private struct SportsPosterLogoArea: View {
    let poster: SportsPoster

    private static let plateShare: CGFloat = 0.72
    private static let maxPixelSize: CGFloat = 260

    var body: some View {
        GeometryReader { geo in
            content(height: min(geo.size.height, geo.size.width))
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    @ViewBuilder
    private func content(height: CGFloat) -> some View {
        if let picture = SportsPosterPicture(posterKey: poster.key) {
            if picture.hasPlate {
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                    logo(picture.url)
                        .foregroundColor(.black)
                        .frame(width: height * Self.plateShare, height: height * Self.plateShare)
                }
                .frame(width: height, height: height)
            } else {
                logo(picture.url)
                    .frame(height: height)
                    .shadow(color: .black.opacity(0.4), radius: 2, y: 4)
            }
        } else {
            symbol
                .frame(height: height)
                .shadow(color: .black.opacity(0.4), radius: 2, y: 4)
        }
    }

    private func logo(_ url: URL) -> some View {
        IPTVChannelLogoImage(url: url, maxPixelSize: Self.maxPixelSize) { symbol }
    }

    private var symbol: some View {
        Image(systemName: poster.icon.symbolName)
            .resizable()
            .scaledToFit()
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

/// The colour or gradient of a poster, a soft white glow behind its logo, and the glass wash (SportsBrowseScreens.kt:166-177,
/// :737-756; SportsGlass.kt:109-113).
private struct SportsPosterBackdrop: View {
    let posterKey: String

    /// Half the diagonal of Android's box of 160 dp.
    private static let glowRadius: CGFloat = 226

    var body: some View {
        ZStack {
            SportsPosterFill(posterKey: posterKey)
            RadialGradient(
                stops: [
                    .init(color: Color.white.opacity(0.16), location: 0),
                    .init(color: Color.white.opacity(0), location: 0.68),
                ],
                center: UnitPoint(x: 0.5, y: 0.44), startRadius: 0, endRadius: Self.glowRadius
            )
            LiveTVGlassTokens.fill
        }
    }
}

/// The colour or gradient alone; also of the sport's pill.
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
