import SportsCore
import SwiftUI

/// The bouts of a fight card, the main event first. Nothing here says how a bout ended, nor that it is over.
struct SportsFightCardWindow: View {
    let card: FightCard
    /// The Done button. Back is `onClose`.
    let onDone: () -> Void
    let onClose: () -> Void

    private typealias T = LiveTVGlassTokens

    private enum Row: Hashable {
        /// By the id of the bout.
        case bout(String)
        case done
    }

    private static let rowHeight: CGFloat = 80
    private static let pictureSize: CGFloat = 64

    @FocusState private var focus: Row?

    /// The feed has the main event last.
    private var bouts: [FightBout] { card.bouts.reversed() }

    private var firstRow: Row { card.mainEvent.map { .bout($0.id) } ?? .done }

    /// As high as its bouts need, up to the height of the screen.
    private var height: CGFloat { min(920, 260 + CGFloat(card.bouts.count) * (Self.rowHeight + T.spacingXS)) }

    var body: some View {
        SportsWindowFrame(width: 1300, height: height, onClose: onClose) {
            VStack(alignment: .leading, spacing: T.spacingMD) {
                heading
                rows
                Button(action: onDone) {
                    Text(SportsWords.done)
                        .font(T.titleSmall)
                }
                .buttonStyle(LiveTVGlassPillButtonStyle(selected: false, standalone: true))
                .focused($focus, equals: .done)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .defaultFocusIfAvailable($focus, firstRow)
        .onAppear { DispatchQueue.main.async { focus = firstRow } }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: T.spacingXXS) {
            Text(card.name)
                .font(.system(size: 40, weight: .bold))
                .foregroundColor(T.content)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(SportsWords.fightCard)
                .font(T.bodyMedium)
                .foregroundColor(T.mutedContent)
                .lineLimit(1)
        }
    }

    private var rows: some View {
        ScrollView {
            LazyVStack(spacing: T.spacingXS) {
                ForEach(bouts, id: \.id) { bout in
                    // Only for the highlight, which scrolls the list.
                    Button {} label: { label(of: bout) }
                        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
                        .focused($focus, equals: .bout(bout.id))
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func label(of bout: FightBout) -> some View {
        HStack(spacing: T.spacingMD) {
            Text(bout.weightClass ?? "")
                .font(T.labelSmall)
                .foregroundColor(T.mutedContent)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 170, alignment: .leading)
            SportsFighterPicture(fighter: bout.red, size: Self.pictureSize)
            name(of: bout.red, alignment: .leading)
            Text(SportsWords.versus)
                .font(T.labelSmall)
                .foregroundColor(T.mutedContent)
            name(of: bout.blue, alignment: .trailing)
            SportsFighterPicture(fighter: bout.blue, size: Self.pictureSize)
        }
        .padding(.horizontal, T.spacingMD)
        .frame(height: Self.rowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SportsWords.spoken(bout))
    }

    private func name(of fighter: Fighter, alignment: Alignment) -> some View {
        Text(fighter.name)
            .font(T.titleSmall)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: alignment)
    }
}
