import Combine
import SwiftUI

// Library > Recordings (2.4 T10): the Swift copy of Android `A/ui/screens/livetv/LiveTvRecordingsScreen.kt` at
// f017f4c63, without "Save a copy" (copies, WebDAV: generation 3) and without the hold-OK menu (the row's buttons carry
// every action). Drawn inline under Library's chips (`LibraryView.swift`, `LibrarySourceMode.recordings`), which offers
// it only with the "Nuvio Home Live TV" switch on and a provider the saved Dispatcharr login can record. Play hands
// the URL and `Authorization` header to the app's built-in player (`NuvioTVApp.presentPlayback(isUntrackedPlayback:)`);
// the token travels only in that header, never in the URL, and is never logged.

/// Mounted by `LibraryView` only with the switch on: asks the recording centre which sources are recordable for the
/// profile and reports whether the Recordings chip is offered. Nothing here exists with the switch off.
struct LiveTVGlassRecordingsGate: View {
    let profileID: String
    @Binding var available: Bool
    @ObservedObject var centre: LiveTVGlassRecordingCenter = .shared

    /// Android `LibraryScreen.kt:202`'s Recordings tile gate: switch on, the set read for this profile, not empty.
    private var isAvailable: Bool {
        LiveTVGlassSwitch.isOn(profileID: profileID)
            && centre.recordableProfileID == profileID
            && !centre.recordableSourceIDs.isEmpty
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { available = isAvailable }
            .onChange(of: isAvailable) { _, value in available = value }
            .onDisappear { available = false }
            .task(id: profileID) {
                guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return }
                centre.refreshRecordable(profileID: profileID)
            }
    }
}

/// What Play hands the player: the recording's URL and its `Authorization` value (never logged).
struct LiveTVGlassRecordingPlayback: Sendable {
    let url: URL
    let authorization: String

    /// For the Recordings page and Sports. Reads the recording's id, status and file path only, never its titles.
    @MainActor
    static func of(
        _ recording: LiveTVGlassDvrRecording, profileID: String
    ) async -> Result<LiveTVGlassRecordingPlayback, LiveTVGlassDvrError> {
        await LiveTVGlassDvrLoginCenter.shared.withClient(profileID: profileID) {
            client -> Result<LiveTVGlassRecordingPlayback, LiveTVGlassDvrError> in
            // 2.4 T14 (R1-11): the final URL must pass the saved login's recording rule before the header exists.
            guard let url = client.playbackURL(for: recording),
                  LiveTVGlassDvrClient.isRecordingURL(url, serverUrl: client.serverBaseUrl) else { return .failure(.invalidServerUrl) }
            return await client.authorizationValue().map { LiveTVGlassRecordingPlayback(url: url, authorization: $0) }
        }
    }
}

/// Android `LiveTvRecordingsViewModel` (`:91-214`) minus the copy parts.
@MainActor
final class LiveTVGlassRecordingsModel: ObservableObject {
    @Published private(set) var loading = true
    @Published private(set) var loadError: LiveTVGlassDvrError?
    @Published private(set) var groups = LiveTVGlassDvrRecordingGroups(scheduled: [], recorded: [])
    /// Dispatcharr channel id -> its name (Android `channelNames`); a failed read leaves it empty.
    @Published private(set) var channelNames: [Int64: String] = [:]
    /// The recording waiting on the delete or cancel confirmation; nil when none is showing.
    @Published private(set) var pendingDelete: LiveTVGlassDvrRecording?
    @Published private(set) var deleting = false
    /// The last delete, extend or play failure, shown above the lists.
    @Published private(set) var actionError: LiveTVGlassDvrError?
    /// The running recording whose "+1 h" call is in flight; a second press is ignored until it answers.
    @Published private(set) var extendingId: Int64?

    let profileID: String
    private var started = false
    /// Moved on by every reload, so a read that finishes late lands nothing.
    private var loadGeneration = 0
    /// 2.4 T14 (R1-10): the login identity (`LiveTVGlassDvrLoginCenter.clientIdentity`) the shown list was read
    /// with; a delete runs only while it is still the saved login's.
    private var listIdentity: String?

    init(profileID: String) {
        self.profileID = profileID
    }

    /// Android `init { reload() }`: the first appearance reads the list once.
    func start() {
        guard !started else { return }
        started = true
        reload()
    }

    /// Android `reload` (`:131-154`): the auto-delete rule first, then the list, then the channel names (a names
    /// failure never blocks the list).
    func reload() {
        loading = true
        loadError = nil
        loadGeneration += 1
        let generation = loadGeneration
        let profileID = profileID
        Task { @MainActor in
            let centre = LiveTVGlassDvrLoginCenter.shared
            await centre.applyAutoDeleteIfDue(profileID: profileID, nowEpochMs: LiveTVGlassRecordingCenter.nowEpochMs())
            let identity = centre.clientIdentity(profileID: profileID)
            let result = await centre.listRecordings(profileID: profileID)
            guard generation == self.loadGeneration else { return }
            switch result {
            case .failure(let error):
                self.loading = false
                self.loadError = error
            case .success(let recordings):
                let names = await centre.withClient(profileID: profileID) { await $0.channelNames() }
                guard generation == self.loadGeneration else { return }
                self.loading = false
                self.loadError = nil
                self.groups = LiveTVGlassDvr.groupRecordings(recordings, nowEpochMs: LiveTVGlassRecordingCenter.nowEpochMs())
                self.listIdentity = identity
                self.channelNames = (try? names.get()) ?? [:]
            }
        }
    }

    func requestDelete(_ recording: LiveTVGlassDvrRecording) {
        pendingDelete = recording
        actionError = nil
    }

    /// "Keep" or Back; ignored while the delete call runs.
    func cancelDelete() {
        if !deleting { pendingDelete = nil }
    }

    /// Android `confirmDelete` (`:164-179`) through the repository's delete (a 404 counts as done).
    func confirmDelete() {
        guard let target = pendingDelete, !deleting else { return }
        deleting = true
        let profileID = profileID
        Task { @MainActor in
            let centre = LiveTVGlassDvrLoginCenter.shared
            // 2.4 T14 (R1-10): a list read under another login (or server, or profile) deletes nothing; read it again.
            guard let identity = self.listIdentity, centre.clientIdentity(profileID: profileID) == identity else {
                self.deleting = false
                self.pendingDelete = nil
                self.reload()
                return
            }
            let result = await centre.withClient(profileID: profileID) {
                await $0.deleteRecordingReportingGone(target.id)
            }
            self.deleting = false
            self.pendingDelete = nil
            switch result {
            case .failure(let error):
                self.actionError = error
            case .success:
                self.actionError = nil
                self.reload()
            }
        }
    }

    /// Android `canAddExtraHour` (`:182`), T8's centre (this run's and the device's extended ids).
    func canAddExtraHour(_ recording: LiveTVGlassDvrRecording) -> Bool {
        LiveTVGlassRecordingCenter.shared.canAddExtraHour(recording)
    }

    /// Android `extend` (`:189-197`): T8's `extendRecording`, then the list again for the new end time.
    func extend(_ recording: LiveTVGlassDvrRecording) {
        guard extendingId == nil else { return }
        extendingId = recording.id
        actionError = nil
        let profileID = profileID
        Task { @MainActor in
            let result = await LiveTVGlassRecordingCenter.shared.extendRecording(recording.id, profileID: profileID)
            self.extendingId = nil
            switch result {
            case .failure(let error):
                self.actionError = error
            case .success:
                self.actionError = nil
                self.reload()
            }
        }
    }

    /// Android `play` (`:203-213`) with the repository's `playbackUrl` (`LiveTvDvrRepository.kt:469-475`): the URL,
    /// then the login checked by asking for the `Authorization` value, which goes to the player as a header (Android's
    /// interceptor adds it per request instead). A failure shows on the action line.
    func play(
        _ recording: LiveTVGlassDvrRecording,
        title: String,
        onReady: @escaping (URL, NuvioMeta, [String: String]) -> Void
    ) {
        let profileID = profileID
        Task { @MainActor in
            switch await LiveTVGlassRecordingPlayback.of(recording, profileID: profileID) {
            case .failure(let error):
                self.actionError = error
            case .success(let playback):
                self.actionError = nil
                guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return }
                let meta = NuvioMeta(id: "dvr:recording:\(recording.id)", name: title, type: "movie")
                onReady(playback.url, meta, ["Authorization": playback.authorization])
            }
        }
    }
}

/// Android `LiveTvRecordingsScreen` (`:216-406`): "Recordings" and "Reload" (focused on appear), the action error,
/// "Loading recordings…", Scheduled then Recorded with their empty lines, the rows, and the delete/cancel confirm.
struct LiveTVGlassRecordingsView: View {
    let profileID: String
    let onPlay: (URL, NuvioMeta, [String: String]) -> Void

    @StateObject private var model: LiveTVGlassRecordingsModel
    @FocusState private var focus: FocusKey?
    @FocusState private var confirmFocus: ConfirmButton?
    /// The last focused control, so focus comes back to it after the player (Library is disabled while it shows).
    @State private var lastFocus: FocusKey?
    @Environment(\.isEnabled) private var isEnabled

    private typealias T = LiveTVGlassTokens

    enum FocusKey: Hashable {
        case reload
        case card(Int64)
        case play(Int64)
        case extend(Int64)
        case delete(Int64)
    }

    enum ConfirmButton: Hashable {
        case keep
        case confirm
    }

    init(profileID: String, onPlay: @escaping (URL, NuvioMeta, [String: String]) -> Void) {
        self.profileID = profileID
        self.onPlay = onPlay
        _model = StateObject(wrappedValue: LiveTVGlassRecordingsModel(profileID: profileID))
    }

    var body: some View {
        ZStack(alignment: .top) {
            screen
                .disabled(model.pendingDelete != nil)
            if let pending = model.pendingDelete {
                confirmOverlay(pending)
            }
        }
        .onAppear {
            model.start()
            DispatchQueue.main.async { focus = .reload }
        }
        .onChange(of: focus) { _, value in
            if let value { lastFocus = value }
        }
        .onChange(of: isEnabled) { _, enabled in
            guard enabled, model.pendingDelete == nil else { return }
            let target = lastFocus ?? .reload
            for delay in [0.12, 0.45] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if focus == nil { focus = target }
                }
            }
        }
        .testModeFocus(testFocus)
    }

    /// 2.4 T99: the focused control's name for Test Mode's state line; N counts Scheduled, then Recorded.
    private var testFocus: TestModeFocus? {
        if let confirmFocus {
            return confirmFocus == .keep ? TestModeFocus("recordings.confirm.keep") : TestModeFocus("recordings.confirm.confirm")
        }
        guard let key = focus else { return nil }
        func position(_ id: Int64) -> Int? {
            (model.groups.scheduled + model.groups.recorded).firstIndex { $0.id == id }.map { $0 + 1 }
        }
        switch key {
        case .reload: return TestModeFocus("recordings.reload")
        case .card(let id): return position(id).map { TestModeFocus("recordings.card", $0) }
        case .play(let id): return position(id).map { TestModeFocus("recordings.play", $0) }
        case .extend(let id): return position(id).map { TestModeFocus("recordings.extend", $0) }
        case .delete(let id): return position(id).map { TestModeFocus("recordings.delete", $0) }
        }
    }

    // MARK: - Screen

    private var screen: some View {
        VStack(alignment: .leading, spacing: T.spacingMD) {
            HStack(alignment: .center, spacing: T.spacingMD) {
                Text(L10n.string("livetv_recordings_title", fallback: "Recordings"))
                    .font(.system(size: 34, weight: .bold))
                    .foregroundColor(.white)
                Spacer(minLength: 0)
                Button {
                    model.reload()
                } label: {
                    Text(L10n.string("livetv_recordings_reload", fallback: "Reload"))
                }
                .buttonStyle(LiveTVGlassRecordingsPillStyle(destructive: false))
                .focused($focus, equals: .reload)
            }
            if let actionError = model.actionError {
                errorLine(actionError)
            }
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.loading && model.groups.scheduled.isEmpty && model.groups.recorded.isEmpty {
            Text(L10n.string("livetv_recordings_loading", fallback: "Loading recordings…"))
                .font(.system(size: 26))
                .foregroundColor(.white.opacity(0.7))
        } else if let loadError = model.loadError {
            errorLine(loadError)
        } else {
            let now = LiveTVGlassRecordingCenter.nowEpochMs()
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: T.spacingSM) {
                    sectionHeading(L10n.string("livetv_recordings_scheduled", fallback: "Scheduled"))
                    if model.groups.scheduled.isEmpty {
                        emptyLine(L10n.string("livetv_recordings_empty_scheduled", fallback: "Nothing scheduled."))
                    }
                    ForEach(model.groups.scheduled) { recording in
                        row(recording, inScheduledGroup: true, now: now)
                    }
                    sectionHeading(L10n.string("livetv_recordings_recorded", fallback: "Recorded"))
                    if model.groups.recorded.isEmpty {
                        emptyLine(L10n.string("livetv_recordings_empty_recorded", fallback: "No recordings yet."))
                    }
                    ForEach(model.groups.recorded) { recording in
                        row(recording, inScheduledGroup: false, now: now)
                    }
                }
                .padding(.vertical, T.spacingSM)
                .padding(.horizontal, T.spacingXS)
                .padding(.bottom, T.spacingXL)
            }
        }
    }

    private func sectionHeading(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 30, weight: .semibold))
            .foregroundColor(.white)
            .padding(.top, T.spacingSM)
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 26))
            .foregroundColor(.white.opacity(0.7))
    }

    /// Android `RecordingsErrorLine` (`:432-439`): the failure prefix and the error's words, in the error colour.
    private func errorLine(_ error: LiveTVGlassDvrError) -> some View {
        Text(LiveTVGlassRefreshFormat.failurePrefix + error.message)
            .font(.system(size: 26))
            .foregroundColor(T.error)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Row (Android `RecordingRow`, `:441-528`)

    /// The card plays a playable recording; Play, "+1 h" while it can extend, then Cancel (Scheduled group) or Delete
    /// (Recorded group) after the confirm. The group decides the word, as Android's review fix 3.
    private func row(_ recording: LiveTVGlassDvrRecording, inScheduledGroup: Bool, now: Int64) -> some View {
        let channelName = channelName(for: recording)
        let title = recordingTitle(recording, channelName: channelName)
        let canPlay = !inScheduledGroup && recording.isPlayable
        let canExtend = !inScheduledGroup && model.canAddExtraHour(recording)
        let extending = model.extendingId == recording.id
        return HStack(alignment: .center, spacing: T.spacingSM) {
            Button {
                if canPlay { model.play(recording, title: title, onReady: onPlay) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(recording.subTitle.map { "\(title) · \($0)" } ?? title)
                        .font(.system(size: 28, weight: .semibold))
                        .lineLimit(1)
                    Text([
                        channelName,
                        L10n.format(
                            "livetv_record_programme_time",
                            fallback: "%1$s – %2$s",
                            LiveTVGlassDvr.formatTime(epochMs: recording.startEpochMs, nowEpochMs: now),
                            LiveTVGlassDvr.formatTime(epochMs: recording.endEpochMs, nowEpochMs: now)
                        ),
                        statusLabel(recording.status)
                    ].joined(separator: " · "))
                        .font(.system(size: 22))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(LiveTVGlassRecordingsCardStyle())
            .focused($focus, equals: .card(recording.id))
            if canPlay {
                Button {
                    model.play(recording, title: title, onReady: onPlay)
                } label: {
                    Text(L10n.string("livetv_recordings_play", fallback: "Play"))
                }
                .buttonStyle(LiveTVGlassRecordingsPillStyle(destructive: false))
                .focused($focus, equals: .play(recording.id))
            }
            if canExtend || extending {
                // C0014: busy = "Adding…" and dimmed, still focusable; the model ignores a second press.
                Button {
                    model.extend(recording)
                } label: {
                    Text(extending
                        ? L10n.string("livetv_recordings_extending", fallback: "Adding…")
                        : L10n.string("livetv_recordings_extend", fallback: "+1 h"))
                }
                .buttonStyle(LiveTVGlassRecordingsPillStyle(destructive: false))
                .opacity(extending ? 0.45 : 1)
                .focused($focus, equals: .extend(recording.id))
            }
            Button {
                model.requestDelete(recording)
            } label: {
                Text(inScheduledGroup
                    ? L10n.string("livetv_recordings_cancel", fallback: "Cancel recording")
                    : L10n.string("livetv_recordings_delete", fallback: "Delete recording"))
            }
            .buttonStyle(LiveTVGlassRecordingsPillStyle(destructive: true))
            .focused($focus, equals: .delete(recording.id))
        }
    }

    /// Android `channelNameFor` (`:408-410`).
    private func channelName(for recording: LiveTVGlassDvrRecording) -> String {
        model.channelNames[recording.channelId]
            ?? L10n.format("livetv_recordings_unknown_channel", fallback: "Channel %1$d", Int(recording.channelId))
    }

    /// Android `recordingTitle` (`:412-414`).
    private func recordingTitle(_ recording: LiveTVGlassDvrRecording, channelName: String) -> String {
        recording.title ?? L10n.format("livetv_recordings_untitled", fallback: "%1$s recording", channelName)
    }

    /// Android `statusLabel` (`:530-537`).
    private func statusLabel(_ status: LiveTVGlassDvrRecordingStatus) -> String {
        switch status {
        case .scheduled, .unknown:
            return L10n.string("livetv_recordings_status_scheduled", fallback: "Scheduled")
        case .recording:
            return L10n.string("livetv_recordings_status_recording", fallback: "● Recording now")
        case .completed:
            return L10n.string("livetv_recordings_status_completed", fallback: "Recorded")
        case .stopped:
            return L10n.string("livetv_recordings_status_stopped", fallback: "Stopped early")
        case .interrupted:
            return L10n.string("livetv_recordings_status_interrupted", fallback: "Interrupted")
        }
    }

    // MARK: - Confirm (Android `:376-405`)

    /// "Cancel this recording?" / "Delete this recording?" with the title line, then "Keep" (focused) and the action,
    /// which reads "Cancelling…" / "Deleting…" while the call runs (C0014: dimmed, still focusable, presses ignored).
    /// C0016's hold: the screen behind is disabled, Back keeps the recording, and focus that leaves comes back to Keep.
    private func confirmOverlay(_ recording: LiveTVGlassDvrRecording) -> some View {
        let isScheduled = model.groups.scheduled.contains { $0.id == recording.id }
        let title = recordingTitle(recording, channelName: channelName(for: recording))
        let deleting = model.deleting
        return VStack(alignment: .leading, spacing: T.spacingSM) {
            Text(isScheduled
                ? L10n.string("livetv_recordings_cancel_confirm_title", fallback: "Cancel this recording?")
                : L10n.string("livetv_recordings_delete_confirm_title", fallback: "Delete this recording?"))
                .font(T.titleSmall)
                .foregroundColor(T.content)
                .fixedSize(horizontal: false, vertical: true)
            Text(isScheduled
                ? L10n.format("livetv_recordings_cancel_confirm_message", fallback: "%1$s will not be recorded.", title)
                : L10n.format(
                    "livetv_recordings_delete_confirm_message",
                    fallback: "%1$s will be deleted from Dispatcharr, file included.",
                    title
                ))
                .font(T.bodySmall)
                .foregroundColor(T.mutedContent)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: T.spacingSM) {
                Button {
                    model.cancelDelete()
                } label: {
                    LiveTVGlassMenuRowLabel(
                        text: L10n.string("livetv_recordings_keep", fallback: "Keep"),
                        color: nil,
                        trailing: nil
                    )
                }
                .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
                .focused($confirmFocus, equals: .keep)
                Button {
                    model.confirmDelete()
                } label: {
                    LiveTVGlassMenuRowLabel(
                        text: deleting
                            ? (isScheduled
                                ? L10n.string("livetv_recordings_cancelling", fallback: "Cancelling…")
                                : L10n.string("livetv_recordings_deleting", fallback: "Deleting…"))
                            : (isScheduled
                                ? L10n.string("livetv_recordings_cancel", fallback: "Cancel recording")
                                : L10n.string("livetv_recordings_delete", fallback: "Delete recording")),
                        color: T.error,
                        trailing: nil
                    )
                }
                .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
                .opacity(deleting ? 0.45 : 1)
                .focused($confirmFocus, equals: .confirm)
            }
        }
        .padding(T.spacingMD)
        .frame(width: T.channelMenuWidth, alignment: .topLeading)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
        .focusSection()
        .padding(.top, 120)
        .onAppear { DispatchQueue.main.async { confirmFocus = .keep } }
        .onChange(of: confirmFocus) { _, value in
            guard value == nil else { return }
            DispatchQueue.main.async {
                if model.pendingDelete != nil, confirmFocus == nil { confirmFocus = .keep }
            }
        }
        .onDisappear {
            DispatchQueue.main.async { focus = lastFocus ?? .reload }
        }
        .onExitCommand { model.cancelDelete() }
    }
}

// MARK: - Styles

/// Android `RecordingActionButton` (`:539-565`): a pill; focused = white with dark text, a destructive one focused =
/// the error colour with white text (Android's queue #162 fix), unfocused destructive text in the error colour.
private struct LiveTVGlassRecordingsPillStyle: ButtonStyle {
    let destructive: Bool

    func makeBody(configuration: Configuration) -> some View {
        LiveTVGlassRecordingsPillBody(label: configuration.label, destructive: destructive)
    }
}

private struct LiveTVGlassRecordingsPillBody<Label: View>: View {
    let label: Label
    let destructive: Bool
    @Environment(\.isFocused) private var isFocused

    private typealias T = LiveTVGlassTokens

    var body: some View {
        label
            .font(.system(size: 22, weight: .semibold))
            .lineLimit(1)
            .foregroundColor(foreground)
            .padding(.horizontal, T.spacingMD)
            .frame(height: 56)
            .background(Capsule().fill(fill))
            .scaleEffect(isFocused ? 1.05 : 1)
            .animation(.easeOut(duration: 0.14), value: isFocused)
    }

    private var foreground: Color {
        if isFocused { return destructive ? .white : .black }
        return destructive ? T.error : .white
    }

    private var fill: Color {
        if isFocused { return destructive ? T.error : .white }
        return Color.white.opacity(0.12)
    }
}

/// Android's row `Card` (`:467-481`): a rounded card, focused = white with dark text and a slight scale.
private struct LiveTVGlassRecordingsCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LiveTVGlassRecordingsCardBody(label: configuration.label)
    }
}

private struct LiveTVGlassRecordingsCardBody<Label: View>: View {
    let label: Label
    @Environment(\.isFocused) private var isFocused

    private typealias T = LiveTVGlassTokens

    var body: some View {
        label
            .foregroundColor(isFocused ? .black : .white)
            .padding(.horizontal, T.spacingLG)
            .padding(.vertical, T.spacingSM)
            .background(
                RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.08))
            )
            .scaleEffect(isFocused ? 1.02 : 1)
            .animation(.easeOut(duration: 0.14), value: isFocused)
    }
}
