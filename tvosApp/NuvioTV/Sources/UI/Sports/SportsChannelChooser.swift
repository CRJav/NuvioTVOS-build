import SportsCore
import SwiftUI

/// The window with the channels of a game: to play one, or to record the game.
struct SportsChannelChooser: View {
    let chooser: SportsChooser
    /// Read here, so that the names change with the setting of the scores.
    let data: SportsData
    /// A Live TV provider is on.
    let hasLiveTV: Bool
    /// The channel's name as the player shows it.
    let displayedName: (IPTVBaseChannel) -> String
    /// Asked once by every press of "Record this game". False: it does not count.
    let allowsPress: () -> Bool
    let onChoose: (SportsChannelOption) -> Void
    /// The Done button. Back is `onClose`.
    let onDone: () -> Void
    let onClose: () -> Void

    private typealias T = LiveTVGlassTokens

    private static let logoSize: CGFloat = 64

    /// What is sent cannot be taken back: the controls stay for the highlight, but do nothing. Android's alpha.
    private static let sendingOpacity = 0.4

    @FocusState private var focus: SportsChooserRow?

    private var options: [SportsChannelOption] { chooser.options }
    private var recording: SportsGameRecording { chooser.recording }

    /// Read before the rows are made, which a list does later.
    private var names: SportsChannelNames {
        SportsChannelNames(game: chooser.game, visibility: data.visibility, displayed: displayedName)
    }

    /// A provider that goes away does not take what was begun with it.
    private var showsRecording: Bool { recording.step != .idle || recording.isOffered }

    /// Not while a channel to record is picked or sent: a press there must not play.
    private var showsChannels: Bool {
        switch recording.step {
        case .idle, .searching, .noListing, .message: return true
        case .choosing, .submitting, .asking: return false
        }
    }

    /// The channels to record, if there is something to pick. They stay while the picked one is sent.
    private var candidates: [SportsChannelOption] {
        switch recording.step {
        case .choosing, .submitting: return recording.options.count > 1 ? recording.options : []
        case .idle, .searching, .noListing, .message, .asking: return []
        }
    }

    private var height: CGFloat {
        if !options.isEmpty || !candidates.isEmpty { return 920 }
        return showsRecording ? 560 : 400
    }

    var body: some View {
        // Around both, so that the highlight and the steps are followed through the question.
        ZStack {
            if case .asking(let prompt, let channel) = recording.step {
                question(prompt, channel)
            } else {
                window
            }
        }
        .onAppear { move(to: .start(isOffered: recording.isOffered, channels: options)) }
        .onChange(of: recording.step) { old, new in
            let row = SportsChooserRow.after(
                old, new, candidates: recording.options, isOffered: recording.isOffered, channels: options
            )
            if let row { move(to: row) }
        }
    }

    /// After this update: what the new step shows is not on screen yet.
    private func move(to row: SportsChooserRow) {
        DispatchQueue.main.async { focus = row }
    }

    /// On the backdrop and not in the window's panel, as it has its own. Back there cancels too, should the press miss the
    /// dialog's own Back; a second call does nothing.
    private func question(
        _ prompt: LiveTVGlassRecordingCenter.DuplicatePrompt, _ channel: IPTVBaseChannel
    ) -> some View {
        let names = names
        return SportsWindowBackdrop(onBack: { recording.cancelQuestion() }) {
            LiveTVGlassDuplicateRecordingDialog(
                prompt: names.question(prompt),
                channelName: names.name(of: channel),
                onRecordAnyway: { if allowsPress() { recording.recordAnyway() } },
                onCancel: { if allowsPress() { recording.cancelQuestion() } },
                onExtend: { if allowsPress() { recording.addHour() } }
            )
        }
    }

    /// From the channels to record back to those to play, else out of the window.
    private func back() {
        if recording.step == .choosing { recording.close() } else { onClose() }
    }

    private var window: some View {
        SportsWindowFrame(width: 1440, height: height, onClose: back) {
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
                if showsRecording { recordingPart }
                if showsChannels { channelPart }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private var recordingPart: some View {
        if recording.step == .idle {
            pill(SportsWords.recordThisGame, .record) { recording.press() }
        } else {
            // One Cancel for all steps, so that the highlight can stay on it from one to the next.
            VStack(alignment: .leading, spacing: T.spacingSM) {
                recordingText
                if !candidates.isEmpty { candidateRows }
                pill(SportsWords.cancel, .cancel) { recording.close() }
                    .opacity(recording.step == .submitting ? Self.sendingOpacity : 1)
            }
        }
    }

    @ViewBuilder
    private var recordingText: some View {
        switch recording.step {
        case .idle, .asking: EmptyView()
        case .searching: note(SportsWords.recordSearching)
        case .noListing: note(SportsWords.recordNoGuide)
        case .choosing: note(SportsWords.recordChooseChannel)
        case .submitting: note(SportsWords.recordScheduling)
        case .message(let message): LiveTVGlassDvrMessageLine(message: message)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(T.bodyMedium)
            .foregroundColor(T.mutedContent)
    }

    private func pill(_ text: String, _ row: SportsChooserRow, action: @escaping () -> Void) -> some View {
        Button { if allowsPress() { action() } } label: {
            Text(text)
                .font(T.titleSmall)
        }
        .buttonStyle(LiveTVGlassPillButtonStyle(selected: false, standalone: true))
        .focused($focus, equals: row)
    }

    private var candidateRows: some View {
        let names = names
        return ScrollView {
            LazyVStack(spacing: T.spacingXS) {
                ForEach(candidates) { option in
                    Button { if allowsPress() { recording.choose(option) } } label: {
                        label(of: option, names: names, detail: option.providerName)
                    }
                    .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
                    .focused($focus, equals: .candidate(option.id))
                }
            }
        }
        .opacity(recording.step == .submitting ? Self.sendingOpacity : 1)
    }

    @ViewBuilder
    private var channelPart: some View {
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

    private var rows: some View {
        let names = names
        return ScrollView {
            LazyVStack(spacing: T.spacingXS) {
                ForEach(options) { option in
                    Button { onChoose(option) } label: {
                        label(
                            of: option, names: names,
                            detail: SportsWords.text(for: SportsChannelReason(option.match), provider: option.providerName)
                        )
                    }
                    .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
                    .focused($focus, equals: .channel(option.id))
                }
            }
        }
    }

    private func label(of option: SportsChannelOption, names: SportsChannelNames, detail: String) -> some View {
        HStack(spacing: T.spacingMD) {
            logo(of: option.channel, names: names)
            VStack(alignment: .leading, spacing: T.spacingXXS) {
                Text(names.name(of: option.channel))
                    .font(T.titleSmall)
                    .lineLimit(1)
                Text(detail)
                    .font(T.labelSmall)
                    .foregroundColor(T.mutedContent)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, T.spacingMD)
        .padding(.vertical, T.spacingSM)
    }

    private func logo(of channel: IPTVBaseChannel, names: SportsChannelNames) -> some View {
        Group {
            if let url = channel.logoURL {
                IPTVChannelLogoImage(url: url, maxPixelSize: Self.logoSize * 2) { initials(names.initials(of: channel)) }
            } else {
                initials(names.initials(of: channel))
            }
        }
        .frame(width: Self.logoSize, height: Self.logoSize)
    }

    private func initials(_ text: String) -> some View {
        Text(text)
            .font(T.labelSmall)
            .foregroundColor(T.mutedContent)
            .lineLimit(1)
    }
}
