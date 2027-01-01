import SportsCore
import SwiftUI

/// The window of a pressed game that is over: nothing of it is live any more. Its replays come here (T13).
struct SportsEndedWindow: View {
    let game: SportsGame
    let visibility: SportsScoreVisibility
    /// The Done button. Back is `onClose`.
    let onDone: () -> Void
    let onClose: () -> Void

    private typealias T = LiveTVGlassTokens

    @FocusState private var isDoneFocused: Bool

    var body: some View {
        SportsWindowFrame(width: 1200, height: 360, onClose: onClose) {
            VStack(alignment: .leading, spacing: T.spacingLG) {
                Text(SportsWords.ended(game, visibility: visibility))
                    .font(.system(size: 36, weight: .bold))
                    .foregroundColor(T.content)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Button(action: onDone) {
                    Text(SportsWords.done)
                        .font(T.titleSmall)
                }
                .buttonStyle(LiveTVGlassPillButtonStyle(selected: false, standalone: true))
                .focused($isDoneFocused)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { DispatchQueue.main.async { isDoneFocused = true } }
    }
}
