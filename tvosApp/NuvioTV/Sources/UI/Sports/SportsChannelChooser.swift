import SportsCore
import SwiftUI

/// The window with the channels of a game.
struct SportsChannelChooser: View {
    let chooser: SportsChooser
    /// A Live TV provider is on.
    let hasLiveTV: Bool
    /// The channel's name as the player shows it.
    let name: (IPTVBaseChannel) -> String
    let onChoose: (SportsChannelOption) -> Void
    /// The Done button. Back is `onClose`.
    let onDone: () -> Void
    let onClose: () -> Void

    private enum Field: Hashable {
        case option(String)
        case done
    }

    private typealias T = LiveTVGlassTokens

    private static let logoSize: CGFloat = 64

    @FocusState private var focus: Field?

    private var options: [SportsChannelOption] { chooser.options }

    var body: some View {
        SportsWindowFrame(width: 1440, height: options.isEmpty ? 400 : 920, onClose: onClose) {
            VStack(alignment: .leading, spacing: T.spacingMD) {
                VStack(alignment: .leading, spacing: T.spacingXXS) {
                    Text(SportsWords.chooserTitle)
                        .font(.system(size: 40, weight: .bold))
                        .foregroundColor(T.content)
                    Text(SportsWords.line(of: chooser.game))
                        .font(T.bodyMedium)
                        .foregroundColor(T.mutedContent)
                        .lineLimit(1)
                }
                // "Record this game" comes here, above the channels (T23).
                if options.isEmpty {
                    Text(hasLiveTV ? SportsWords.chooserNone : SportsWords.noLiveTV)
                        .font(T.bodyMedium)
                        .foregroundColor(T.content)
                    Spacer(minLength: 0)
                    Button(action: onDone) {
                        Text(SportsWords.done)
                            .font(T.titleSmall)
                    }
                    .buttonStyle(LiveTVGlassPillButtonStyle(selected: false, standalone: true))
                    .focused($focus, equals: .done)
                } else {
                    rows
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            let first = options.first.map { Field.option($0.id) } ?? .done
            DispatchQueue.main.async { focus = first }
        }
    }

    private var rows: some View {
        ScrollView {
            LazyVStack(spacing: T.spacingXS) {
                ForEach(options) { option in
                    Button { onChoose(option) } label: { label(of: option) }
                        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
                        .focused($focus, equals: .option(option.id))
                }
            }
        }
    }

    private func label(of option: SportsChannelOption) -> some View {
        HStack(spacing: T.spacingMD) {
            logo(of: option.channel)
            VStack(alignment: .leading, spacing: T.spacingXXS) {
                Text(name(option.channel))
                    .font(T.titleSmall)
                    .lineLimit(1)
                Text(SportsWords.text(for: SportsChannelReason(option.match), provider: option.providerName))
                    .font(T.labelSmall)
                    .foregroundColor(T.mutedContent)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, T.spacingMD)
        .padding(.vertical, T.spacingSM)
    }

    private func logo(of channel: IPTVBaseChannel) -> some View {
        Group {
            if let url = channel.logoURL {
                IPTVChannelLogoImage(url: url, maxPixelSize: Self.logoSize * 2) { initials(of: channel) }
            } else {
                initials(of: channel)
            }
        }
        .frame(width: Self.logoSize, height: Self.logoSize)
    }

    private func initials(of channel: IPTVBaseChannel) -> some View {
        Text(channel.logoText)
            .font(T.labelSmall)
            .foregroundColor(T.mutedContent)
            .lineLimit(1)
    }
}
