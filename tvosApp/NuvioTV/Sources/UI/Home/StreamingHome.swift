import CoreGraphics
import Foundation
import SwiftUI
import UIKit

/// The Streaming Home switch: one gate for every Streaming Home behaviour.
/// Active only when the per-profile `SettingsKey.streamingHome` is on and the
/// Home layout is Modern. With it inactive, every helper returns the stored value.
enum StreamingHome {
    static let requiredLayout = "Modern"

    static func isActive(enabled: Bool, homeLayout: String) -> Bool {
        enabled && homeLayout == requiredLayout
    }

    /// `isActive` from the current profile's stored values, for code outside a view that observes them.
    static var isActiveInCurrentProfile: Bool {
        let settings = ProfileSettings.current
        return isActive(
            enabled: settings.bool(forKey: SettingsKey.streamingHome),
            homeLayout: settings.string(forKey: SettingsKey.homeLayout) ?? requiredLayout
        )
    }

    /// The top bar is always on while Streaming Home is active; the stored value is never written.
    static func effectiveTopNavigation(stored: Bool, active: Bool) -> Bool {
        active || stored
    }

    /// Tabs Streaming Home drops (Calendar, Surprise Me, and Watch Party except while selected) are hidden while active; the stored value is never written.
    static func effectiveTabShown(stored: Bool, active: Bool) -> Bool {
        active ? false : stored
    }

    /// Home's catalog rows show portrait posters while active (1.3 T3); the stored Landscape Posters value is never written.
    static func effectiveLandscapePosters(stored: Bool, active: Bool) -> Bool {
        active ? false : stored
    }

    /// No expand delay while active (1.3 T3); the stored delay is never written.
    static func effectiveExpandDelay(stored: Int, active: Bool) -> Int {
        active ? 0 : stored
    }

    /// Height of a Home poster tile while active (1.3 T3; R90, developer 2026-12-13: Netflix's 0.62).
    static let tileHeight: CGFloat = 507 // was 315 x Card Size (PosterCard.cardHeight; Standard 315)

    /// Width of a Home poster tile while active: 507 x 0.62 (1.3 T3; R90, developer 2026-12-13: Netflix's 0.62).
    static let posterTileWidth: CGFloat = 314 // was 210 x Card Size (Standard 210); tileScale alone gives 338

    /// Card size multiplier of a Home poster tile while active, so its height is `tileHeight` (1.3 T3).
    static let tileScale: CGFloat = tileHeight / 315 // was CardSizeOption.scale (Standard 1.00); 560 x tileScale = 901, the widened tile

    /// Whether a Home row draws Streaming Home tiles: only catalog rows of poster shape while active (1.3 T3).
    static func usesTiles(active: Bool, isCatalogRow: Bool, tileShape: CollectionTileShape) -> Bool {
        active && isCatalogRow && tileShape == .poster
    }

    /// `appearance` with the tile scale and poster width set when `usesTiles`; otherwise `appearance` unchanged (1.3 T3).
    static func tileAppearance(_ appearance: CardAppearance, usesTiles: Bool) -> CardAppearance {
        guard usesTiles else { return appearance }
        var copy = appearance
        copy.streamingTileScale = tileScale
        copy.streamingPosterWidth = posterTileWidth
        return copy
    }

    /// Ranked rows (R14, 1.3 T7): how many titles a ranked row shows, each with its numeral.
    static let rankedCount = 10

    /// Width of each of the two pieces after a ranked row's last card (1.4 T2): the focus guide, then the
    /// stopper (`StreamingHomeRowEndFence`, `TVCatalogRow.rankedRowEnd`); drawn in a 0-wide frame, no layout width.
    static let rowEndFenceWidth: CGFloat = 120

    /// Width of the numeral's slot left of each tile in a ranked row; "1"-"9" draw at `rankFontSize`,
    /// "10" scales down to fit (`rankMinimumScale`). Counted wherever the row sums card widths.
    static let rankSlotWidth: CGFloat = 260

    /// Font size of a rank numeral, heavy, compressed width: digits are about 0.71 em, so about 455 pt,
    /// about the tile's height (`tileHeight` 507).
    static let rankFontSize: CGFloat = 640

    /// Smallest scale a numeral may shrink to so "10" fits `rankSlotWidth`.
    static let rankMinimumScale: CGFloat = 0.4

    /// Offset of each of the 8 outline copies under a numeral's fill (SwiftUI `Text` has no stroke, R14).
    static let rankOutlineOffset: CGFloat = 2

    /// Outline (light) and fill (dark) colours of a rank numeral (design doc §1.5: thin white outline, dark fill).
    static let rankOutlineColor = Color.white.opacity(0.9)
    static let rankFillColor = Color(red: 0.08, green: 0.08, blue: 0.08)

    /// Width a ranked row adds before each tile: `rankSlotWidth` when ranked, 0 otherwise.
    static func rankSlot(ranked: Bool) -> CGFloat {
        ranked ? rankSlotWidth : 0
    }

    /// Height of the details slot every Home row carries under its strip while active (1.2 Vertical budget).
    /// Focused or not, a row keeps it, so a row's height never changes with focus.
    static let detailsHeight: CGFloat = 150

    /// The dock line: the screen y where a docked row's top lands while active (1.2 Vertical budget: bar 0-120;
    /// root measured the bar at about 46-115 pt on device check 2). Home's rows viewport starts there (`topBand`).
    static let topBarHeight: CGFloat = 120

    /// Smallest band above the rows viewport, so the scroll view never starts at the rows container's top edge
    /// (as with the hero header, which always sits above it with the switch off).
    static let topBandMin: CGFloat = 8

    /// Height of the band above Home's rows viewport while active. The rows container keeps the top safe area
    /// while active (its screen top is `rowsTop`, measured), and the band fills the rest down to `topBarHeight`.
    /// 1.2 device check 2: a 120 band in a container that ignored the top safe area docked rows at screen y 0.
    static func topBand(rowsTop: CGFloat) -> CGFloat {
        max(topBandMin, topBarHeight - rowsTop)
    }

    /// Extra height of every Home row: `detailsHeight` while active, 0 otherwise.
    static func detailsSlotHeight(active: Bool) -> CGFloat {
        active ? detailsHeight : 0
    }

    /// What a filtered Home (the Shows and Movies tabs) keeps of Home's loaded rows.
    enum SectionFilter: Equatable, Hashable {
        case shows, movies

        func matches(type: String) -> Bool {
            switch self {
            case .movies: return type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "movie"
            case .shows: return NuvioMeta.isSeriesType(type)
            }
        }
    }

    /// Rows whose `contentType` matches `filter`; Continue Watching keeps only its matching items
    /// (dropped when none match); every other row without a `contentType` is dropped.
    static func filteredSections(_ sections: [TVHomeSection], filter: SectionFilter) -> [TVHomeSection] {
        sections.compactMap { section in
            if section.id == TVHomeSection.continueWatchingId {
                let items = section.items.filter { filter.matches(type: $0.type) }
                guard !items.isEmpty else { return nil }
                var copy = section
                copy.setPreFilteredUniqueItems(items)
                return copy
            }
            guard let contentType = section.contentType, filter.matches(type: contentType) else { return nil }
            return section
        }
    }

    /// The line a filtered Home shows when Home's loaded rows hold nothing of its kind.
    static func emptyText(for filter: SectionFilter) -> String {
        switch filter {
        case .shows: return L10n.string("streaming_home_no_shows", fallback: "No shows in your Home rows")
        case .movies: return L10n.string("streaming_home_no_movies", fallback: "No movies in your Home rows")
        }
    }
}

/// Streaming Home (1.4 T2): the end of a ranked row. A UIKit focus guide right of the row's last shown card, on only
/// while that card has focus, redirecting a move into it to the item that has focus, so Right there keeps focus on the
/// card (R1.4-007: a guide tries its `preferredFocusEnvironments` in order; empty = disabled).
struct StreamingHomeRowEndFence: UIViewRepresentable {
    let holdsFocus: Bool

    func makeUIView(context: Context) -> StreamingHomeRowEndFenceView {
        let view = StreamingHomeRowEndFenceView()
        view.installGuide()
        return view
    }

    func updateUIView(_ uiView: StreamingHomeRowEndFenceView, context: Context) {
        uiView.setHoldsFocus(holdsFocus)
    }
}

/// The view holding `StreamingHomeRowEndFence`'s focus guide, which covers the whole view.
final class StreamingHomeRowEndFenceView: UIView {
    private let guide = UIFocusGuide()
    private var holdsFocus = false

    func installGuide() {
        addLayoutGuide(guide)
        NSLayoutConstraint.activate([
            guide.leadingAnchor.constraint(equalTo: leadingAnchor),
            guide.trailingAnchor.constraint(equalTo: trailingAnchor),
            guide.topAnchor.constraint(equalTo: topAnchor),
            guide.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        guide.isEnabled = false
    }

    /// Set now and again on the next main-queue turn, when the card's focus has landed in the focus system.
    func setHoldsFocus(_ holds: Bool) {
        holdsFocus = holds
        applyGuide()
        DispatchQueue.main.async { [weak self] in
            self?.applyGuide()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyGuide()
    }

    private func applyGuide() {
        if holdsFocus, let item = UIFocusSystem.focusSystem(for: self)?.focusedItem {
            guide.preferredFocusEnvironments = [item]
            guide.isEnabled = true
        } else {
            guide.isEnabled = false
            guide.preferredFocusEnvironments = []
        }
    }
}
