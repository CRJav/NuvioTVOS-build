import SportsCore
import SwiftUI

/// A pill of the row of sports or of the row of leagues.
struct SportsPill: Identifiable {
    let id: String
    let key: SportsFocusKey
    let text: String
    /// The sport's symbol.
    var icon: SportsPosterIcon?
    /// Filled with the colours of this poster.
    var posterKey: String?
    var isSelected = false
    var isStarred = false
}

/// A row of pills that scrolls sideways.
///
/// The highlight enters it on one pill, not on the one that happens to be nearest: tvOS has no way to name that pill, so while
/// the highlight is elsewhere all others are disabled. As soon as the row has the highlight all can take it. A pill the
/// highlight is claimed for (`isHeld`) is enabled too, or the claim would be lost. Not lazy: the pill of a claim must be there.
struct SportsPillRow: View {
    let pills: [SportsPill]
    let focus: FocusState<SportsFocusKey?>.Binding
    /// What `focus` says now.
    let highlighted: SportsFocusKey?
    let isHeld: (SportsFocusKey) -> Bool
    /// The pill to keep in sight while the highlight is elsewhere.
    var shownID: String?
    /// The pill to enter on, from the visible ones in the order of the row; nil enables all.
    let entryID: ([String]) -> String?
    /// Behind the row, for a highlight that comes from the row straight below.
    var isEntranceOpen = false
    /// Moves the highlight to the pill to enter on.
    var onEntrance: (SportsFocusKey) -> Void = { _ in }
    let onPress: (SportsPill) -> Void

    private typealias T = LiveTVGlassTokens

    @State private var visibleIDs: Set<String> = []

    private var hasHighlight: Bool { pills.contains { $0.key == highlighted } }

    var body: some View {
        ScrollViewReader { proxy in
            row
                .onAppear { DispatchQueue.main.async { show(shownID, in: proxy, anchor: .center) } }
                .onChange(of: shownID) { _, id in show(id, in: proxy, anchor: nil) }
                .onChange(of: hasHighlight) { _, hasHighlight in
                    if !hasHighlight { show(shownID, in: proxy, anchor: nil) }
                }
                // A starred pill takes its new place with the highlight on it; the row does not follow by itself.
                .onChange(of: pills.map(\.id)) { _, _ in
                    guard let id = pills.first(where: { isHeld($0.key) })?.id else { return }
                    DispatchQueue.main.async { show(id, in: proxy, anchor: .center) }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private var row: some View {
        let hasHighlight = hasHighlight
        let entry = entryID(pills.map(\.id).filter { visibleIDs.contains($0) })
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: T.spacingSM) {
                ForEach(pills) { pill in
                    button(pill)
                        .disabled(!(hasHighlight || entry == nil || entry == pill.id || isHeld(pill.key)))
                }
            }
            .scrollTargetLayout()
        }
        .scrollClipDisabled()
        .background {
            SportsRowEntrance(isOpen: isEntranceOpen && entry != nil) {
                if let pill = pills.first(where: { $0.id == entry }) { onEntrance(pill.key) }
            }
        }
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { ids in
            let ids = Set(ids)
            if visibleIDs != ids { visibleIDs = ids }
        }
    }

    private func button(_ pill: SportsPill) -> some View {
        Button { onPress(pill) } label: {
            HStack(spacing: T.spacingXS) {
                if let icon = pill.icon {
                    Image(systemName: icon.symbolName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 32, height: 32)
                }
                Text(pill.isStarred ? "★ " + pill.text : pill.text)
                    .font(T.titleSmall)
                    .lineLimit(1)
            }
        }
        .buttonStyle(SportsPillStyle(pill: pill))
        .focused(focus, equals: pill.key)
        .accessibilityLabel(pill.isStarred ? pill.text + ", " + SportsWords.starred : pill.text)
    }

    private func show(_ id: String?, in proxy: ScrollViewProxy, anchor: UnitPoint?) {
        guard let id else { return }
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: anchor) }
    }
}

/// An unseen place for the highlight, as wide as the page, from which the page moves it on to the pill of the row above.
///
/// In the sidebar shell Up did not find that pill: it can stand far to the side, and the sidebar took the highlight. This
/// place is straight above every pill of the row below, for a press and for a swipe. To be open only while the highlight is
/// in that row: otherwise Down would stop here, and tvOS could put a highlight here that it has to place by itself.
struct SportsRowEntrance: View {
    let isOpen: Bool
    let onEnter: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        Color.clear
            // Stays open while it has the highlight, or tvOS would move that elsewhere before the page does.
            .focusable(isOpen || isFocused)
            .focused($isFocused)
            .onChange(of: isFocused) { _, isFocused in
                if isFocused { onEnter() }
            }
    }
}

/// `LiveTVGlassPillButtonStyle` with the colours of a sport and the ring of a star. A disabled pill looks like any other.
private struct SportsPillStyle: ButtonStyle {
    let pill: SportsPill

    func makeBody(configuration: Configuration) -> some View {
        SportsPillBody(label: configuration.label, pill: pill)
    }
}

/// A view of its own: `isFocused` is not set for the style itself.
private struct SportsPillBody<Label: View>: View {
    let label: Label
    let pill: SportsPill
    @Environment(\.isFocused) private var isFocused

    private typealias T = LiveTVGlassTokens

    /// Inside the edge, where the outline of the open sport does not cover it (Android: 3 dp).
    private static var starInset: CGFloat { 6 }

    var body: some View {
        label
            .foregroundColor(isFocused ? T.focusedContent : T.content)
            .padding(.horizontal, T.spacingLG)
            .padding(.vertical, T.spacingSM + T.spacingXXS)
            .background(fill)
            .overlay(outline)
            .overlay(starRing)
            .scaleEffect(isFocused ? T.focusedScale : 1)
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }

    @ViewBuilder
    private var fill: some View {
        if isFocused {
            Capsule().fill(T.focusedFill)
        } else if let posterKey = pill.posterKey {
            ZStack {
                SportsPosterFill(posterKey: posterKey)
                T.fill
            }
            .clipShape(Capsule())
        } else if pill.isSelected {
            Capsule().fill(T.selectedFill)
        } else {
            LiveTVGlassPanelFill(shape: Capsule())
        }
    }

    /// The open sport: its fill is that of its colours, as with every other.
    @ViewBuilder
    private var outline: some View {
        if pill.posterKey != nil, pill.isSelected, !isFocused {
            Capsule().strokeBorder(Color.white, lineWidth: T.focusRingWidth)
        }
    }

    @ViewBuilder
    private var starRing: some View {
        if pill.isStarred {
            Capsule()
                .inset(by: Self.starInset)
                .strokeBorder(Color.sportsYellow, lineWidth: T.focusRingWidth)
        }
    }
}
