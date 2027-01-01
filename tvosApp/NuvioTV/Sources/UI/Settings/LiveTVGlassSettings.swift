import SwiftUI

/// Settings > Integrations > Live TV (generation 2.2 T5), shown only with the "Nuvio Home Live TV" switch on
/// (`IntegrationSettingsView`, docs/live-tv-switch.md). Android LiveTvHiddenAndLockRows
/// (settings/LiveTvHiddenAndLockSettings.kt:70-112): an "Other" card with "Hidden Channels" and "Lock", each opening
/// a dialog. tvOS draws the dialogs over the page in the glass look of the T4 lock dialogs. While a Live TV model for
/// the same profile is alive (`LiveTVGlassModel.current`), writes go through it so the screen sees them; otherwise
/// through the stores.

/// The Integrations row that opens the Live TV page.
struct LiveTVGlassSettingsEntry: View {
    let accentColor: Color
    let profileID: String

    @State private var showingPage = false

    var body: some View {
        SettingsActionRow(
            title: L10n.string("livetv_title", fallback: "Live TV (preview)"),
            subtitle: L10n.string("settings_livetv_subtitle", fallback: "Manage your Live TV providers"),
            value: "",
            accentColor: accentColor
        ) {
            showingPage = true
        }
        .fullScreenCover(isPresented: $showingPage) {
            LiveTVGlassSettingsPage(accentColor: accentColor, profileID: profileID)
                .defaultAppStorage(ProfileSettings.store(for: profileID))
                .modifier(ClearPresentationBackgroundIfAvailable())
        }
    }
}

/// The Live TV page: "Add provider", the provider cards (2.2.1 T4, Android LiveTvProviderCardsSettingsScreen.kt
/// :100-260), the "Other" group, and the open dialog over it.
struct LiveTVGlassSettingsPage: View {
    let accentColor: Color
    let profileID: String

    private typealias Card = LiveTVGlassProviderCard

    private enum Dialog {
        case hiddenChannels
        case lock
        case removeConfirm(UUID)
        case providerForm(editing: UUID?)
        /// "Movie list address" (2.5 T7).
        case filmAddress(UUID)
        /// Clear Channel Cache / Clear Guide Cache confirm (2.2.1 T6).
        case clearCache(LiveTVGlassCacheClearer.Kind)
        /// "Folder to open" picker (2.2.1 T7).
        case folderPicker
        /// Recording group (2.4 T7): drawn from the recording model's state, never stored in `dialog`.
        case recordingLogin
        case autoDeletePicker
        case autoDeleteConfirm
    }

    init(accentColor: Color, profileID: String) {
        self.accentColor = accentColor
        self.profileID = profileID
        _recording = StateObject(wrappedValue: LiveTVGlassRecordingSettingsModel(profileID: profileID))
    }

    @State private var dialog: Dialog?
    @State private var cards: [IPTVSource] = []
    @State private var loaded = false
    @State private var stats: [UUID: Card.Stats] = [:]
    /// Of the Xtream cards (2.5 T7).
    @State private var films: [UUID: Card.Films] = [:]
    /// Providers whose reload this page started; only they show a result line.
    @State private var startedReloads: Set<UUID> = []
    /// The last failed write (`WriteResult.failed`), shown under the cards.
    @State private var writeError: String?
    @FocusState private var focus: Card.Focus?
    /// The open dialog's Cancel button.
    @FocusState private var dialogCancelFocused: Bool
    /// The clear row to focus again after its dialog closed (`LiveTVGlassSettingsOptions` consumes it).
    @State private var clearFocusRequest: LiveTVGlassCacheClearer.Kind?
    @ObservedObject private var reloader = LiveTVGlassReloader.shared
    /// The Test reminder row's result (test aid, not on Android, kept until the developer drops it; 2.2.1 T18).
    @State private var testReminderLine = ""
    /// The Recording group and the cards' "Refresh from provider" (2.4 T7).
    @StateObject private var recording: LiveTVGlassRecordingSettingsModel
    /// Cards whose server is the saved Dispatcharr login's; read off main with the stats.
    @State private var recordable: Set<UUID> = []

    var body: some View {
        ZStack {
            SettingsFeatureSettingsSheet(
                title: L10n.string("livetv_cards_title", fallback: "Live TV"),
                subtitle: L10n.string(
                    "livetv_cards_subtitle",
                    fallback: "Manage your Live TV providers — the top one opens automatically in Live TV"
                )
            ) {
                SettingsActionRow(
                    title: L10n.string("livetv_cards_add", fallback: "Add provider"),
                    subtitle: "",
                    value: "",
                    accentColor: accentColor
                ) {
                    dialog = .providerForm(editing: nil)
                }
                .focused($focus, equals: .add)

                if loaded && cards.isEmpty {
                    Text(L10n.string("livetv_cards_empty", fallback: "No Live TV provider saved yet"))
                        .font(.appFont(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.62))
                }

                ForEach(Array(cards.enumerated()), id: \.element.id) { index, source in
                    Card(
                        source: source,
                        isFirst: index == 0,
                        isLast: index == cards.count - 1,
                        stats: stats[source.id],
                        isReloading: reloader.isRunning(profileID: profileID, sourceID: source.id),
                        resultLine: resultLine(source.id),
                        showsRefresh: recordable.contains(source.id),
                        isRefreshing: recording.refreshingProviderID == source.id,
                        refreshLine: recording.refreshLines[source.id].map { (text: $0.text, failed: $0.failed) },
                        films: films[source.id],
                        focus: $focus,
                        onAction: { action in perform(action, on: source) }
                    )
                }

                if let writeError {
                    Text(writeError)
                        .font(.appFont(size: 18, weight: .medium))
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                SettingsGroup(
                    title: L10n.string("livetv_other_settings_heading", fallback: "Other"),
                    subtitle: ""
                ) {
                    SettingsActionRow(
                        title: L10n.string("livetv_hidden_channels_title", fallback: "Hidden Channels"),
                        subtitle: L10n.string(
                            "livetv_hidden_channels_subtitle",
                            fallback: "Channels hidden from the channel menu's \"Hide Channel\""
                        ),
                        value: "",
                        accentColor: accentColor
                    ) {
                        dialog = .hiddenChannels
                    }

                    SettingsActionRow(
                        title: L10n.string("livetv_lock_title", fallback: "Lock"),
                        subtitle: L10n.string("livetv_lock_subtitle", fallback: "Set, change or remove the Live TV PIN"),
                        value: "",
                        accentColor: accentColor
                    ) {
                        dialog = .lock
                    }
                }

                // Android's order after "Other" (LiveTvProviderCardsSettingsScreen.kt:195-206):
                LiveTVGlassRecordingSettingsGroup(
                    accentColor: accentColor,
                    model: recording,
                    onOpenForm: { recording.openForm(sources: cards) }
                )
                LiveTVGlassSettingsOptions(
                    accentColor: accentColor,
                    profileID: profileID,
                    onClear: { kind in dialog = .clearCache(kind) },
                    focusRequest: $clearFocusRequest,
                    onPickFolder: { dialog = .folderPicker }
                )
                LiveTVGlassFavoritesOrder(accentColor: accentColor, profileID: profileID)

                // Test aid, not on Android, kept until the developer drops it (2.2.1 T18).
                SettingsGroup(title: L10n.string("livetv_test_heading", fallback: "Testing"), subtitle: "") {
                    SettingsActionRow(
                        title: L10n.string("livetv_test_reminder_title", fallback: "Test reminder"),
                        subtitle: L10n.string(
                            "livetv_test_reminder_subtitle",
                            fallback: "Sets a reminder on the first channel; \"Starting soon\" shows in about 30 s"
                        ),
                        value: testReminderLine,
                        accentColor: accentColor
                    ) {
                        switch LiveTVGlassTestReminder.set(profileID: profileID) {
                        case let .set(channelName, fireAt):
                            testReminderLine = "Set: \(channelName) at \(LiveTVGlassReminderTime.label(fireAt, now: Date()))"
                        case .noChannel:
                            testReminderLine = "No channel loaded yet — open Live TV first"
                        case .off:
                            testReminderLine = ""
                        }
                    }
                }
            }
            .disabled(shownDialog != nil)

            if let dialog = shownDialog {
                Color.black.opacity(0.6)
                    .ignoresSafeArea()
                dialogView(dialog)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { loadCards(focusFirst: true) }
        .onReceive(NotificationCenter.default.publisher(for: .iptvSourcesDidChange)) { _ in
            loadCards(focusFirst: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveTVGlassFilmRefresher.didUpdate)) { note in
            if note.object as? String == profileID { reloadFilms() }
        }
        .onChange(of: finishedRunIDs) {
            reloadStats()
        }
        .onChange(of: recording.login) {
            reloadStats()
        }
    }

    /// The page's own dialog, else the Recording group's (login form, auto-delete picker, its confirm).
    private var shownDialog: Dialog? {
        if let dialog { return dialog }
        if recording.form != nil { return .recordingLogin }
        guard recording.login != nil else { return nil }
        if recording.showsAutoDeletePicker { return .autoDeletePicker }
        if recording.pendingRule != nil { return .autoDeleteConfirm }
        return nil
    }

    @ViewBuilder
    private func dialogView(_ dialog: Dialog) -> some View {
        switch dialog {
        case .removeConfirm(let id):
            LiveTVGlassReminderDialogShell(
                title: L10n.string("livetv_cards_remove_confirm_title", fallback: "Remove this provider?"),
                subtitle: L10n.format(
                    "livetv_cards_remove_confirm_message",
                    fallback: "This deletes \"%1$s\"'s saved login and channels from this device.",
                    cards.first { $0.id == id }?.name ?? ""
                )
            ) {
                dialogButton(L10n.string("action_cancel", fallback: "Cancel"), focusedAtOpen: true) {
                    closeDialog(focusing: .action(id, .remove))
                }
                dialogButton(L10n.string("livetv_cards_remove", fallback: "Remove"), focusedAtOpen: false) {
                    confirmRemove(id)
                }
            }
            .onAppear { DispatchQueue.main.async { dialogCancelFocused = true } }
            .onExitCommand { closeDialog(focusing: .action(id, .remove)) }
        case .providerForm(let editing):
            LiveTVGlassProviderDialog(
                existing: editing.flatMap { id in cards.first { $0.id == id } },
                onCancel: { closeDialog(focusing: editing.map { Card.Focus.action($0, .edit) } ?? .add) },
                onSave: { form in saveProvider(form, editing: editing) }
            )
            .testModeBlocksLinks()
        case .filmAddress(let id):
            LiveTVGlassFilmAddressDialog(
                isSet: films[id]?.hasAddress == true,
                onCancel: { closeDialog(focusing: .action(id, .filmAddress)) },
                onSave: { typed in saveFilmAddress(typed, of: id) },
                onClear: {
                    if let source = cards.first(where: { $0.id == id }) {
                        LiveTVGlassFilmRefresher.shared.clearListAddress(of: source)
                    }
                    reloadFilms()
                    closeDialog(focusing: .action(id, .filmAddress))
                }
            )
            .testModeBlocksLinks()
        case .clearCache(let kind):
            LiveTVGlassReminderDialogShell(title: kind.title, subtitle: kind.confirmText) {
                dialogButton(L10n.string("action_cancel", fallback: "Cancel"), focusedAtOpen: true) {
                    closeClearDialog(kind)
                }
                dialogButton(
                    L10n.string("livetv_clear_cache_confirm_action", fallback: "Clear and reload"),
                    focusedAtOpen: false
                ) {
                    closeClearDialog(kind)
                    LiveTVGlassCacheClearer.shared.clear(profileID: profileID, kind: kind)
                }
            }
            .onAppear { DispatchQueue.main.async { dialogCancelFocused = true } }
            .onExitCommand { closeClearDialog(kind) }
        case .folderPicker:
            LiveTVGlassFolderPickerDialog(profileID: profileID) {
                self.dialog = nil
            }
        case .hiddenChannels:
            LiveTVGlassHiddenChannelsDialog(profileID: profileID) {
                self.dialog = nil
            }
        case .lock:
            LiveTVGlassLockSettingsDialog(
                isPinSet: {
                    if let model = liveModel { return model.isPinSet }
                    return LiveTVGlassLockStore(profileID: profileID)?.isPinSet ?? false
                },
                setPin: { pin in
                    if let model = liveModel { return model.setPin(pin) }
                    return LiveTVGlassLockStore(profileID: profileID)?.setPin(pin) ?? false
                },
                verifyPin: { pin in
                    if let model = liveModel { return model.verifyPin(pin) }
                    return LiveTVGlassLockStore(profileID: profileID)?.verifyPin(pin) ?? false
                },
                removePin: {
                    if let model = liveModel {
                        model.removePin()
                    } else {
                        LiveTVGlassLockStore(profileID: profileID)?.removePin()
                    }
                },
                onCancel: { self.dialog = nil }
            )
        case .recordingLogin:
            LiveTVGlassRecordingLoginDialog(model: recording)
                .testModeBlocksLinks()
        case .autoDeletePicker:
            LiveTVGlassAutoDeletePickerDialog(model: recording)
        case .autoDeleteConfirm:
            LiveTVGlassAutoDeleteConfirmDialog(model: recording)
        }
    }

    /// The live Live TV model when it belongs to this page's profile.
    private var liveModel: LiveTVGlassModel? {
        guard let model = LiveTVGlassModel.current, model.profileID == profileID else { return nil }
        return model
    }

    // MARK: - Provider cards

    /// A dialog row button (as the Hidden Channels dialog's Cancel); `focusedAtOpen` takes the open-time focus.
    @ViewBuilder
    private func dialogButton(_ title: String, focusedAtOpen: Bool, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            Text(title)
                .font(LiveTVGlassTokens.titleSmall)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, LiveTVGlassTokens.spacingSM)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        if focusedAtOpen {
            button.focused($dialogCancelFocused)
        } else {
            button
        }
    }

    private func closeDialog(focusing target: Card.Focus) {
        dialog = nil
        DispatchQueue.main.async { focus = target }
    }

    /// Closes a clear's confirm and focuses its row again.
    private func closeClearDialog(_ kind: LiveTVGlassCacheClearer.Kind) {
        dialog = nil
        clearFocusRequest = kind
    }

    /// Ids of this profile's finished runs; a change means a reload ended and the stats are re-read.
    private var finishedRunIDs: Set<UUID> {
        Set(reloader.runs.compactMap { key, run in
            key.profileID == profileID && run.outcome != nil ? run.runID : nil
        })
    }

    private func resultLine(_ id: UUID) -> String? {
        guard startedReloads.contains(id) else { return nil }
        return reloader.runs[LiveTVGlassReloader.Key(profileID: profileID, sourceID: id)]?.outcome?.cardLine
    }

    private func loadCards(focusFirst: Bool) {
        cards = (try? LiveTVGlassProviders(profileID: profileID)?.providers()) ?? []
        loaded = true
        reloadFilms()
        reloadStats()
        guard focusFirst else { return }
        let first: Card.Focus = cards.first.map { Card.Focus.action($0.id, .toggle) } ?? .add
        DispatchQueue.main.async { focus = first }
    }

    private func reloadFilms() {
        let remembered = LiveTVGlassFilmStateStore(profileID: profileID)?.load() ?? [:]
        let useVod = LiveTVGlassUseVodStore(profileID: profileID)
        let replays = LiveTVGlassReplaysStore(profileID: profileID)
        let servers = IPTVFilmServerStore()
        var read: [UUID: Card.Films] = [:]
        for source in cards where source.kind == .xtream {
            read[source.id] = Card.Films(
                remembered: remembered[source.id.uuidString],
                usesVod: useVod?.isOn(sourceID: source.id) != false,
                usesReplays: replays?.isOn(sourceID: source.id) != false,
                hasAddress: servers.address(forServer: source.playlistURL) != nil
            )
        }
        films = read
    }

    /// Saving starts the download. False keeps the dialog open.
    private func saveFilmAddress(_ typed: String, of id: UUID) -> Bool {
        guard let source = cards.first(where: { $0.id == id }),
              LiveTVGlassFilmRefresher.shared.saveListAddress(typed, profileID: profileID, source: source) else {
            return false
        }
        reloadFilms()
        closeDialog(focusing: .action(id, .filmAddress))
        return true
    }

    private func reloadStats() {
        let profileID = profileID
        let sources = cards
        let login = recording.login
        Task { @MainActor in
            let read = await Task.detached(priority: .userInitiated) {
                (
                    stats: Self.readStats(profileID: profileID, sources: sources),
                    recordable: LiveTVGlassDvrLoginCenter.recordableProviderIDs(
                        profileID: profileID,
                        sources: sources,
                        login: login
                    )
                )
            }.value
            stats = read.stats
            recordable = read.recordable
        }
    }

    /// Channel count from the disk lineup and the last guide update, per card; off main.
    private nonisolated static func readStats(profileID: String, sources: [IPTVSource]) -> [UUID: Card.Stats] {
        let times = LiveTVGlassRefreshStore(profileID: profileID)?.load() ?? [:]
        var stats: [UUID: Card.Stats] = [:]
        for source in sources {
            let channels = IPTVLineupDiskCache.shared.loadLineup(profileID: profileID, source: source)?.snapshot.channels.count ?? 0
            stats[source.id] = Card.Stats(channels: channels, guideMs: times[source.id.uuidString]?.guideMs)
        }
        return stats
    }

    private func perform(_ action: Card.Action, on source: IPTVSource) {
        switch action {
        case .toggle:
            write { $0.setEnabled(id: source.id, !source.isEnabled) }
        case .edit:
            dialog = .providerForm(editing: source.id)
        case .reload:
            guard !reloader.isRunning(profileID: profileID, sourceID: source.id) else { return }
            if reloader.start(profileID: profileID, source: source, mode: .channelsAndGuide) {
                startedReloads.insert(source.id)
            }
        case .refreshFromProvider:
            guard recordable.contains(source.id) else { return }
            recording.refreshFromProvider(providerID: source.id)
        case .useVod:
            guard let films = films[source.id] else { return }
            LiveTVGlassFilmRefresher.shared.setUseVod(!films.usesVod, profileID: profileID, sourceID: source.id)
        case .replays:
            guard let films = films[source.id], LiveTVGlassSwitch.isOn(profileID: profileID) else { return }
            LiveTVGlassReplaysStore(profileID: profileID)?.set(!films.usesReplays, sourceID: source.id)
            reloadFilms()
        case .filmAddress:
            dialog = .filmAddress(source.id)
        case .remove:
            dialog = .removeConfirm(source.id)
        case .moveUp, .moveDown:
            write { $0.move(id: source.id, delta: action == .moveUp ? -1 : 1) }
            let target = focusAfterMove(source.id, action)
            DispatchQueue.main.async { focus = target }
        }
    }

    /// Runs a write, reloads the cards and shows or clears the failure line.
    @discardableResult
    private func write(_ change: (LiveTVGlassProviders) -> LiveTVGlassProviders.WriteResult) -> Bool {
        guard let providers = LiveTVGlassProviders(profileID: profileID) else { return false }
        let result = change(providers)
        loadCards(focusFirst: false)
        switch result {
        case .saved:
            writeError = nil
            return true
        case .failed(let text):
            writeError = text
            return false
        }
    }

    /// The Add/Edit dialog's Save (Android saveEdit :248-310): writes; on success reloads the cards, closes onto the
    /// card's Edit pill (or "Add provider") and starts a channels-and-guide reload with the old result line cleared.
    /// A failure is returned to the dialog, which stays open and shows it.
    private func saveProvider(_ form: LiveTVGlassProviders.Form, editing: UUID?) -> LiveTVGlassProviders.WriteResult {
        guard let providers = LiveTVGlassProviders(profileID: profileID) else {
            return .failed("Could not save: switchOff")
        }
        let result: LiveTVGlassProviders.WriteResult
        if let editing {
            result = providers.update(id: editing, form: form)
        } else {
            result = providers.add(form)
        }
        guard case .saved(let id) = result else { return result }
        loadCards(focusFirst: false)
        writeError = nil
        closeDialog(focusing: editing == nil ? .add : .action(id, .edit))
        if let source = cards.first(where: { $0.id == id }) {
            reloader.clearResult(profileID: profileID, sourceID: id)
            if reloader.start(profileID: profileID, source: source, mode: .channelsAndGuide) {
                startedReloads.insert(id)
            }
            // 2.5 T6: its films, after the reload and once no video is open.
            if source.kind == .xtream {
                LiveTVGlassFilmRefresher.shared.startWhenIdle(profileID: profileID, sourceID: id)
            }
        }
        return result
    }

    /// The moved card's same pill; if now hidden, its other Move pill, else its Remove.
    private func focusAfterMove(_ id: UUID, _ action: Card.Action) -> Card.Focus {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return .add }
        let upShown = index > 0
        let downShown = index < cards.count - 1
        if (action == .moveUp && upShown) || (action == .moveDown && downShown) { return .action(id, action) }
        if action == .moveUp && downShown { return .action(id, .moveDown) }
        if action == .moveDown && upShown { return .action(id, .moveUp) }
        return .action(id, .remove)
    }

    /// Removes, then focuses the card now at the same index, else the one above, else "Add provider".
    private func confirmRemove(_ id: UUID) {
        let index = cards.firstIndex { $0.id == id } ?? 0
        let removed = write { $0.remove(id: id) }
        let target: Card.Focus
        if !removed && cards.contains(where: { $0.id == id }) {
            target = .action(id, .remove)
        } else if cards.isEmpty {
            target = .add
        } else {
            target = .action(cards[min(index, cards.count - 1)].id, .toggle)
        }
        startedReloads.remove(id)
        closeDialog(focusing: target)
    }
}

// MARK: - Hidden Channels

/// One hidden channel: its stored key and the name shown.
struct LiveTVGlassHiddenChannel: Equatable, Sendable {
    let key: String
    let name: String
}

/// Android LiveTvHiddenChannelsDialog (:140-181): "Hidden Channels", one row per hidden channel with "Un-hide",
/// "No channels are hidden" when none, and "Cancel".
struct LiveTVGlassHiddenChannelsDialog: View {
    let profileID: String
    let onCancel: () -> Void

    private typealias T = LiveTVGlassTokens

    private enum Field: Hashable {
        case unhide(String)
        case cancel
    }

    @State private var channels: [LiveTVGlassHiddenChannel] = []
    @State private var loaded = false
    @FocusState private var focusedField: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: T.spacingSM) {
            Text(L10n.string("livetv_hidden_channels_title", fallback: "Hidden Channels"))
                .font(T.titleSmall)
                .foregroundColor(T.content)
            if loaded && channels.isEmpty {
                Text(L10n.string("livetv_hidden_channels_empty", fallback: "No channels are hidden"))
                    .font(T.bodyMedium)
                    .foregroundColor(T.mutedContent)
            } else if !channels.isEmpty {
                ScrollView {
                    VStack(spacing: T.spacingXS) {
                        ForEach(channels, id: \.key) { channel in
                            row(channel)
                        }
                    }
                    .padding(T.spacingXS)
                }
                .frame(maxHeight: 480)
            }
            Button {
                onCancel()
            } label: {
                Text(L10n.string("action_cancel", fallback: "Cancel"))
                    .font(T.titleSmall)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, T.spacingSM)
            }
            .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
            .focused($focusedField, equals: .cancel)
        }
        .padding(T.spacingMD)
        .frame(width: T.pinDialogWidth, alignment: .topLeading)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
        .focusSection()
        .task {
            await reload()
            let first: Field = channels.first.map { Field.unhide($0.key) } ?? .cancel
            DispatchQueue.main.async { focusedField = first }
        }
        .onExitCommand { onCancel() }
    }

    private func row(_ channel: LiveTVGlassHiddenChannel) -> some View {
        HStack(spacing: T.spacingSM) {
            Text(channel.name)
                .font(T.bodyMedium)
                .foregroundColor(T.content)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Task { await unhide(channel.key) }
            } label: {
                Text(L10n.string("livetv_hidden_channels_unhide", fallback: "Un-hide"))
                    .font(T.labelLarge)
                    .lineLimit(1)
                    .padding(.horizontal, T.spacingMD)
                    .padding(.vertical, T.spacingXS)
            }
            .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
            .focused($focusedField, equals: .unhide(channel.key))
            .fixedSize()
        }
    }

    private func reload() async {
        channels = await LiveTVGlassHiddenChannels.load(profileID: profileID)
        loaded = true
    }

    /// Un-hides, reloads, then focuses the row now at the same place (else the one above), or Cancel.
    private func unhide(_ key: String) async {
        let index = channels.firstIndex { $0.key == key } ?? 0
        LiveTVGlassHiddenChannels.unhide(key, profileID: profileID)
        await reload()
        let next: Field
        if channels.isEmpty {
            next = .cancel
        } else {
            next = .unhide(channels[min(index, channels.count - 1)].key)
        }
        DispatchQueue.main.async { focusedField = next }
    }
}

/// The hidden keys of a profile and their names: the live model's lineup, else each saved source's disk lineup
/// (ids built as IPTVChannelGrouping.swift:385-480), else the key as stored.
enum LiveTVGlassHiddenChannels {
    @MainActor
    static func load(profileID: String) async -> [LiveTVGlassHiddenChannel] {
        let preferences = IPTVChannelPreferencesStore.load(
            defaults: ProfileSettings.store(for: profileID),
            profileID: profileID
        )
        let keys = preferences.hiddenChannelKeys
        guard !keys.isEmpty else { return [] }

        var names: [String: String] = [:]
        if let model = LiveTVGlassModel.current, model.profileID == profileID {
            let lineup = model.preparedLineup
            for channel in lineup.baseChannels where keys.contains(channel.id) {
                names[channel.id] = channel.name
            }
            for channel in lineup.baseChannels {
                for backup in channel.backups where keys.contains(backup.id) && names[backup.id] == nil {
                    names[backup.id] = backup.name
                }
            }
        }

        let missing = keys.subtracting(names.keys)
        if !missing.isEmpty {
            let found = await Task.detached(priority: .userInitiated) {
                diskNames(profileID: profileID, keys: missing, preferences: preferences)
            }.value
            names.merge(found) { current, _ in current }
        }

        let channels = keys.map { LiveTVGlassHiddenChannel(key: $0, name: names[$0] ?? $0) }
        return channels.sorted { lhs, rhs in
            let order = lhs.name.caseInsensitiveCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.key < rhs.key
        }
    }

    @MainActor
    static func unhide(_ key: String, profileID: String) {
        if let model = LiveTVGlassModel.current, model.profileID == profileID {
            model.setHidden(false, channelID: key)
        } else {
            IPTVChannelPreferencesStore.setHidden(
                false,
                channelKey: key,
                defaults: ProfileSettings.store(for: profileID),
                profileID: profileID
            )
        }
    }

    /// Names for `keys` from every saved source's cached lineup; a stalker channel matches both id forms.
    private static func diskNames(
        profileID: String,
        keys: Set<String>,
        preferences: IPTVChannelPreferences
    ) -> [String: String] {
        guard !profileID.isEmpty,
              let sources = try? IPTVSourceStore().load(profileID: profileID) else { return [:] }
        var names: [String: String] = [:]
        func add(_ id: String, _ name: String) {
            guard keys.contains(id), names[id] == nil else { return }
            names[id] = IPTVChannelPreferencesStore.displayName(for: id, defaultName: name, preferences: preferences)
        }
        for source in sources {
            guard let snapshot = IPTVLineupDiskCache.shared.loadLineup(profileID: profileID, source: source)?.snapshot else {
                continue
            }
            for channel in snapshot.channels {
                add(channel.id, channel.name)
            }
            for channel in snapshot.stalkerChannels {
                add("\(source.id.uuidString):\(channel.id)", channel.name)
                add(channel.id, channel.name)
            }
            for channel in snapshot.addonChannels {
                add(channel.id, channel.name)
            }
        }
        return names
    }
}
