import SportsCore
import SwiftUI

/// The window of a pressed game that is over: a hidden score to show, and what was found of it to watch. Nothing of it is live.
struct SportsEndedWindow: View {
    let ended: SportsEndedGame
    /// Read here, so that the window changes with the score.
    let data: SportsData
    /// The channel's name as the player shows it.
    let displayedName: (IPTVBaseChannel) -> String
    /// False when the press did not count.
    let onShowFinalScore: () -> Bool
    let onChoose: (SportsEndedChoice) -> Void
    /// The Done button. Back is `onClose`.
    let onDone: () -> Void
    let onClose: () -> Void

    private typealias T = LiveTVGlassTokens

    @State private var highlight = SportsEndedHighlight()
    /// The highlight has been somewhere. Before that tvOS could give it to the score, the top button.
    @State private var hasLanded = false
    @FocusState private var focus: SportsEndedRow?

    var body: some View {
        SportsWindowFrame(width: 1200, height: 760, onClose: onClose) {
            VStack(alignment: .leading, spacing: T.spacingMD) {
                heading
                rows
                if ended.isLooking {
                    note(SportsWords.lookingForReplay)
                } else if ended.choices.isEmpty {
                    note(SportsWords.nothingToWatch)
                }
                Spacer(minLength: 0)
                Button(action: onDone) {
                    Text(SportsWords.done)
                        .font(T.titleSmall)
                }
                .buttonStyle(LiveTVGlassPillButtonStyle(selected: false, standalone: true))
                .focused($focus, equals: .done)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .defaultFocusIfAvailable($focus, SportsEndedHighlight.start)
        .onAppear { move(to: SportsEndedHighlight.start) }
        .onChange(of: focus) { _, row in
            highlight.noteFocus(row)
            guard row != nil, !hasLanded else { return }
            hasLanded = true
            moveToFirst()
        }
        .onChange(of: ended.choices) { _, _ in
            if hasLanded { moveToFirst() }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: T.spacingXXS) {
            Text(SportsWords.watch)
                .font(.system(size: 40, weight: .bold))
                .foregroundColor(T.content)
            Text(SportsWords.ended(ended.game, visibility: data.visibility))
                .font(T.titleSmall)
                .foregroundColor(T.content)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            Text(SportsWords.date(of: ended.game))
                .font(T.bodyMedium)
                .foregroundColor(T.mutedContent)
                .lineLimit(1)
        }
    }

    private var rows: some View {
        let names = SportsChannelNames(game: ended.game, visibility: data.visibility, displayed: displayedName)
        return VStack(spacing: T.spacingXS) {
            if ended.offersFinalScore(data.visibility) {
                row(SportsWords.showFinalScore, .finalScore) {
                    guard onShowFinalScore() else { return }
                    // Now, while the row is still there: tvOS would pick a place itself.
                    focus = highlight.finalScoreShown(ended.choices)
                }
                .disabled(!hasLanded)
            }
            ForEach(ended.choices, id: \.row) { choice in
                row(SportsWords.text(for: choice, channelName: names.name), choice.row) { onChoose(choice) }
            }
        }
    }

    private func row(_ text: String, _ row: SportsEndedRow, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(T.titleSmall)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, T.spacingMD)
                .padding(.vertical, T.spacingSM)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused($focus, equals: row)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(T.bodyMedium)
            .foregroundColor(T.mutedContent)
    }

    private func moveToFirst() {
        if let row = highlight.found(ended.choices) { move(to: row) }
    }

    /// After this update: a row that was just found is not on screen yet.
    private func move(to row: SportsEndedRow) {
        DispatchQueue.main.async { focus = row }
    }
}
