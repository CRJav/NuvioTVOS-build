import SwiftUI

/// Streaming Home: the outlined rank numeral left of a tile in a ranked row (R14, 1.3 T7).
/// SwiftUI `Text` has no stroke, so the outline is 8 copies in the outline colour, offset by
/// `StreamingHome.rankOutlineOffset` in the 8 directions, under one copy in the fill colour.
/// Decoration only: never focusable, never hit-tested.
struct StreamingHomeRankNumeral: View {
    let rank: Int
    /// The tile's height; the numeral's baseline sits on the tile's bottom edge.
    let height: CGFloat

    private static let outlineDirections: [CGSize] = [
        CGSize(width: -1, height: -1), CGSize(width: 0, height: -1), CGSize(width: 1, height: -1),
        CGSize(width: -1, height: 0), CGSize(width: 1, height: 0),
        CGSize(width: -1, height: 1), CGSize(width: 0, height: 1), CGSize(width: 1, height: 1)
    ]

    var body: some View {
        ZStack {
            ForEach(0..<Self.outlineDirections.count, id: \.self) { index in
                numeral
                    .foregroundColor(StreamingHome.rankOutlineColor)
                    .rankNumeralLine()
                    .offset(
                        x: Self.outlineDirections[index].width * StreamingHome.rankOutlineOffset,
                        y: Self.outlineDirections[index].height * StreamingHome.rankOutlineOffset
                    )
            }
            numeral
                .foregroundColor(StreamingHome.rankFillColor)
                .rankNumeralLine()
        }
        // The digits stand on the tile's bottom edge (their baseline), not the line's descent.
        .alignmentGuide(.bottom) { $0[.lastTextBaseline] }
        .frame(width: StreamingHome.rankSlotWidth, height: height, alignment: .bottomTrailing)
        .focusable(false)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var numeral: Text {
        Text(verbatim: "\(rank)")
            .font(Font.system(size: StreamingHome.rankFontSize, weight: .heavy).width(.compressed))
    }
}

extension View {
    /// The numeral's line and scale settings, shared by its 9 copies so they stay aligned.
    fileprivate func rankNumeralLine() -> some View {
        self
            .lineLimit(1)
            .minimumScaleFactor(StreamingHome.rankMinimumScale)
            .fixedSize(horizontal: false, vertical: true)
    }
}
