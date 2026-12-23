import SwiftUI

/// Settings > Live TV: the "Guide", "Playback" and "Data" groups (2.2.1 T6), Android
/// settings/LiveTvGuidePlaybackDataSettings.kt: Guide Theme and Show Country Prefix, Catch-up Offset and Show FPS
/// Counter, Clear Channel Cache and Clear Guide Cache. Reads and writes the profile's `LiveTVGlassDisplayOptions`;
/// a clear asks first through the page's dialog (`onClear`) and runs in `LiveTVGlassCacheClearer`. Shown only with
/// the "Nuvio Home Live TV" switch on (the page is gated). Guide Theme is stored only (the glass guide ignores it,
/// as Android's does); Show FPS Counter is stored only until 2.3's live player. 2.2.1 T7: "Open Live TV to", its
/// "Folder to open" row (the picker is the page's dialog, `onPickFolder`) and "Preview before full screen"
/// (Android LiveTvTellySettings.kt:95-150).
struct LiveTVGlassSettingsOptions: View {
    let accentColor: Color
    let profileID: String
    /// Opens the page's confirm dialog for a clear.
    let onClear: (LiveTVGlassCacheClearer.Kind) -> Void
    /// Set by the page when its clear dialog closes: the row to focus again; consumed (set back to nil) here.
    @Binding var focusRequest: LiveTVGlassCacheClearer.Kind?
    /// Opens the page's "Folder to open" picker.
    let onPickFolder: () -> Void

    @ObservedObject private var clearer = LiveTVGlassCacheClearer.shared
    @State private var settings = LiveTVGlassDisplaySettings()
    /// "Folder to open" choices for the row's value; loaded while "Open Live TV to" is on a folder.
    @State private var folderChoices: [LiveTVGlassFolderChoice]? = nil
    @FocusState private var focusedClear: LiveTVGlassCacheClearer.Kind?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SettingsGroup(title: L10n.string("livetv_display_guide_heading", fallback: "Guide"), subtitle: "") {
                SettingsChoiceRow(
                    title: L10n.string("livetv_display_theme_title", fallback: "Guide Theme"),
                    subtitle: "",
                    selection: guideThemeSelection,
                    options: LiveTVGlassGuideTheme.allCases.map(\.rawValue),
                    optionLabels: [
                        LiveTVGlassGuideTheme.colourful.rawValue: L10n.string("livetv_display_theme_colourful", fallback: "Colourful"),
                        LiveTVGlassGuideTheme.grey.rawValue: L10n.string("livetv_display_theme_grey", fallback: "Grey"),
                        LiveTVGlassGuideTheme.black.rawValue: L10n.string("livetv_display_theme_black", fallback: "Black")
                    ],
                    accentColor: accentColor
                )

                SettingsToggleRow(
                    title: L10n.string("livetv_display_country_prefix_title", fallback: "Show Country Prefix"),
                    subtitle: L10n.string(
                        "livetv_display_country_prefix_subtitle",
                        fallback: "When off, channel names drop a leading country tag such as \"UK:\" or \"US |\""
                    ),
                    isOn: showCountryPrefixBinding,
                    accentColor: accentColor
                )

                SettingsActionRow(
                    title: L10n.string("livetv_open_to_title", fallback: "Open Live TV to"),
                    subtitle: L10n.string(
                        "livetv_open_to_subtitle",
                        fallback: "Where Live TV opens when you start it. A place that is gone or empty leaves the provider list."
                    ),
                    value: openToLabel(settings.openTo),
                    accentColor: accentColor
                ) {
                    stepOpenTo()
                }

                if settings.openTo == .folder {
                    SettingsActionRow(
                        title: L10n.string("livetv_open_to_folder_title", fallback: "Folder to open"),
                        subtitle: L10n.string(
                            "livetv_open_to_folder_subtitle",
                            fallback: "The folder, group or NFL list Live TV opens to"
                        ),
                        value: folderValue,
                        accentColor: accentColor
                    ) {
                        onPickFolder()
                    }
                }

                SettingsToggleRow(
                    title: L10n.string("livetv_preview_first_title", fallback: "Preview before full screen"),
                    subtitle: L10n.string(
                        "livetv_preview_first_subtitle",
                        fallback: "In the guide, the first press on a channel plays it in the preview; a press on the channel being previewed goes full screen. Focus alone starts nothing."
                    ),
                    isOn: previewFirstBinding,
                    accentColor: accentColor
                )
            }

            SettingsGroup(title: L10n.string("livetv_display_playback_heading", fallback: "Playback"), subtitle: "") {
                SettingsChoiceRow(
                    title: L10n.string("livetv_display_catchup_offset_title", fallback: "Catch-up Offset"),
                    subtitle: L10n.string(
                        "livetv_display_catchup_offset_subtitle",
                        fallback: "Moves the start of \"Play from start\" when a provider's archive starts early or late"
                    ),
                    selection: catchupOffsetSelection,
                    options: LiveTVGlassDisplaySettings.catchupOffsetChoicesMinutes.map(String.init),
                    optionLabels: catchupOffsetLabels,
                    accentColor: accentColor
                )

                SettingsToggleRow(
                    title: L10n.string("livetv_display_fps_title", fallback: "Show FPS Counter"),
                    subtitle: L10n.string(
                        "livetv_display_fps_subtitle",
                        fallback: "A small frames-per-second number in the corner for 20 seconds after a Live TV channel starts playing"
                    ),
                    isOn: showFpsCounterBinding,
                    accentColor: accentColor
                )

                // 2.2.1 T7 (Android LiveTvTellySettings.kt): Reminders change the channel, Start on the last channel.
                SettingsToggleRow(
                    title: L10n.string("livetv_reminders_switch_title", fallback: "Reminders change the channel"),
                    subtitle: L10n.string(
                        "livetv_reminders_switch_subtitle",
                        fallback: "When a reminded programme starts, switch to its channel by itself. During a movie, recording or Multi-View, or if the app was opened after the start, the Watch / Dismiss dialog is shown instead."
                    ),
                    isOn: remindersChangeChannelBinding,
                    accentColor: accentColor
                )

                SettingsToggleRow(
                    title: L10n.string("livetv_start_last_title", fallback: "Start on the last channel"),
                    subtitle: L10n.string(
                        "livetv_start_last_subtitle",
                        fallback: "When the app opens, play the channel you watched last, full screen. Skipped if the app was opened from a launcher shortcut or link, a reminder is due, or that channel is hidden, locked or gone."
                    ),
                    isOn: startOnLastChannelBinding,
                    accentColor: accentColor
                )
                // 2.3 T8 (Android LiveTvTellySettings.kt, strings.xml:4037-4042): the backup stream rows.
                SettingsToggleRow(
                    title: L10n.string("livetv_backup_title", fallback: "Switch to a backup stream"),
                    subtitle: L10n.string(
                        "livetv_backup_subtitle",
                        fallback: "When a channel will not play, try another provider's copy of the same channel (matched by guide id)"
                    ),
                    isOn: backupEnabledBinding,
                    accentColor: accentColor
                )

                SettingsChoiceRow(
                    title: L10n.string("livetv_backup_after_title", fallback: "Try a backup after"),
                    subtitle: "",
                    selection: backupAfterSelection,
                    options: LiveTVGlassBackupAfter.allCases.map(\.rawValue),
                    optionLabels: [
                        LiveTVGlassBackupAfter.retries.rawValue: L10n.string("livetv_backup_after_retries", fallback: "After retries"),
                        LiveTVGlassBackupAfter.seconds5.rawValue: L10n.string("livetv_backup_after_5s", fallback: "5 s"),
                        LiveTVGlassBackupAfter.seconds10.rawValue: L10n.string("livetv_backup_after_10s", fallback: "10 s")
                    ],
                    accentColor: accentColor
                )
                // 2.3 T9 (Android strings_livetv_tunein.xml:3-6): the tune-in rows. Rejoin is stored only until 2.4.
                SettingsToggleRow(
                    title: L10n.string("livetv_rejoin_title", fallback: "Rejoin after a cold start"),
                    subtitle: L10n.string(
                        "livetv_rejoin_subtitle",
                        fallback: "When a channel starts far ahead of the others watching it, reopen it once so it starts about 5 s behind. Needs the Recording login; never on a one-stream provider"
                    ),
                    isOn: rejoinAfterColdStartBinding,
                    accentColor: accentColor
                )

                SettingsToggleRow(
                    title: L10n.string("livetv_catchup_title", fallback: "Catch up after tune-in"),
                    subtitle: L10n.string(
                        "livetv_catchup_subtitle",
                        fallback: "Play slightly faster until about 8 s is buffered ahead. Dolby tracks keep normal speed and jump forward once instead"
                    ),
                    isOn: catchUpAfterTuneInBinding,
                    accentColor: accentColor
                )
            }

            SettingsGroup(title: L10n.string("livetv_display_data_heading", fallback: "Data"), subtitle: "") {
                clearRow(.channels)
                clearRow(.guide)
            }
        }
        .onAppear { reloadSettings() }
        .onReceive(NotificationCenter.default.publisher(for: LiveTVGlassDisplayOptions.didChange)) { note in
            guard let changedID = note.object as? String, changedID == profileID else { return }
            reloadSettings()
        }
        .task(id: settings.openTo) {
            guard settings.openTo == .folder else { return }
            folderChoices = await LiveTVGlassFolderChoice.load(profileID: profileID)
        }
        .onChange(of: focusRequest) { _, request in
            guard let request else { return }
            focusRequest = nil
            DispatchQueue.main.async { focusedClear = request }
        }
    }

    // MARK: - Rows

    private func clearRow(_ kind: LiveTVGlassCacheClearer.Kind) -> some View {
        let running = clearer.running(profileID: profileID)
        let subtitle: String
        if running == kind {
            subtitle = L10n.string("livetv_clear_cache_running", fallback: "Reloading from the providers…")
        } else {
            subtitle = clearer.resultLine(profileID: profileID, kind: kind) ?? ""
        }
        return SettingsActionRow(
            title: kind.title,
            subtitle: subtitle,
            value: "",
            accentColor: accentColor
        ) {
            onClear(kind)
        }
        .focused($focusedClear, equals: kind)
        .disabled(running != nil)
        .opacity(running != nil ? 0.5 : 1)
    }

    private var guideThemeSelection: Binding<String> {
        Binding(
            get: { settings.guideTheme.rawValue },
            set: { raw in
                let theme = LiveTVGlassGuideTheme.fromStored(raw)
                settings.guideTheme = theme
                LiveTVGlassDisplayOptions(profileID: profileID)?.setGuideTheme(theme)
            }
        )
    }

    private var showCountryPrefixBinding: Binding<Bool> {
        Binding(
            get: { settings.showCountryPrefix },
            set: { value in
                settings.showCountryPrefix = value
                LiveTVGlassDisplayOptions(profileID: profileID)?.setShowCountryPrefix(value)
            }
        )
    }

    private var catchupOffsetSelection: Binding<String> {
        Binding(
            get: { String(settings.catchupOffsetMinutes) },
            set: { raw in
                guard let minutes = Int(raw),
                      LiveTVGlassDisplaySettings.catchupOffsetChoicesMinutes.contains(minutes) else { return }
                settings.catchupOffsetMinutes = minutes
                LiveTVGlassDisplayOptions(profileID: profileID)?.setCatchupOffsetMinutes(minutes)
            }
        )
    }

    /// Android openToLabel (LiveTvTellySettings.kt:84-93).
    private func openToLabel(_ openTo: LiveTVGlassOpenTo) -> String {
        switch openTo {
        case .providerList:
            return L10n.string("livetv_open_to_provider_list", fallback: "Provider list")
        case .last:
            return L10n.string("livetv_open_to_last", fallback: "Where I left off")
        case .favourites:
            return L10n.string("livetv_open_to_favourites", fallback: "Favorites")
        case .recent:
            return L10n.string("livetv_open_to_recent", fallback: "Recently watched")
        case .folder:
            return L10n.string("livetv_open_to_folder", fallback: "A folder I choose")
        }
    }

    /// OK steps to the next choice, wrapping (LiveTvTellySettings.kt:105-114).
    private func stepOpenTo() {
        let all = LiveTVGlassOpenTo.allCases
        let next = all[((all.firstIndex(of: settings.openTo) ?? 0) + 1) % all.count]
        settings.openTo = next
        LiveTVGlassDisplayOptions(profileID: profileID)?.setOpenTo(next)
    }

    /// The chosen folder's label; else "Not chosen" only when nothing is stored (LiveTvTellySettings.kt:113-121).
    private var folderValue: String {
        if let choice = folderChoices?.first(where: { $0.destination == settings.openToFolder }) {
            return choice.label
        }
        return settings.openToFolder.kind == .providerList
            ? L10n.string("livetv_open_to_folder_not_chosen", fallback: "Not chosen")
            : ""
    }

    private var previewFirstBinding: Binding<Bool> {
        Binding(
            get: { settings.previewBeforeFullScreen },
            set: { value in
                settings.previewBeforeFullScreen = value
                LiveTVGlassDisplayOptions(profileID: profileID)?.setPreviewBeforeFullScreen(value)
            }
        )
    }

    private var remindersChangeChannelBinding: Binding<Bool> {
        Binding(
            get: { settings.remindersChangeChannel },
            set: { value in
                settings.remindersChangeChannel = value
                LiveTVGlassDisplayOptions(profileID: profileID)?.setRemindersChangeChannel(value)
            }
        )
    }

    private var startOnLastChannelBinding: Binding<Bool> {
        Binding(
            get: { settings.startOnLastChannel },
            set: { value in
                settings.startOnLastChannel = value
                LiveTVGlassDisplayOptions(profileID: profileID)?.setStartOnLastChannel(value)
            }
        )
    }

    private var backupEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.backupEnabled },
            set: { value in
                settings.backupEnabled = value
                LiveTVGlassDisplayOptions(profileID: profileID)?.setBackupEnabled(value)
            }
        )
    }

    private var backupAfterSelection: Binding<String> {
        Binding(
            get: { settings.backupAfter.rawValue },
            set: { raw in
                guard let value = LiveTVGlassBackupAfter(rawValue: raw) else { return }
                settings.backupAfter = value
                LiveTVGlassDisplayOptions(profileID: profileID)?.setBackupAfter(value)
            }
        )
    }

    private var rejoinAfterColdStartBinding: Binding<Bool> {
        Binding(
            get: { settings.rejoinAfterColdStart },
            set: { value in
                settings.rejoinAfterColdStart = value
                LiveTVGlassDisplayOptions(profileID: profileID)?.setRejoinAfterColdStart(value)
            }
        )
    }

    private var catchUpAfterTuneInBinding: Binding<Bool> {
        Binding(
            get: { settings.catchUpAfterTuneIn },
            set: { value in
                settings.catchUpAfterTuneIn = value
                LiveTVGlassDisplayOptions(profileID: profileID)?.setCatchUpAfterTuneIn(value)
            }
        )
    }

    private var showFpsCounterBinding: Binding<Bool> {
        Binding(
            get: { settings.showFpsCounter },
            set: { value in
                settings.showFpsCounter = value
                LiveTVGlassDisplayOptions(profileID: profileID)?.setShowFpsCounter(value)
            }
        )
    }

    /// 0 = "Automatic", else "+30 min", "-1 h", "+2 h 30 min" (Android catchupOffsetLabel).
    private var catchupOffsetLabels: [String: String] {
        var labels: [String: String] = [:]
        for minutes in LiveTVGlassDisplaySettings.catchupOffsetChoicesMinutes {
            labels[String(minutes)] = minutes == 0
                ? L10n.string("livetv_display_catchup_offset_automatic", fallback: "Automatic")
                : LiveTVGlassCatchup.offsetLabel(minutes)
        }
        return labels
    }

    private func reloadSettings() {
        settings = LiveTVGlassDisplayOptions(profileID: profileID)?.load() ?? LiveTVGlassDisplaySettings()
    }
}

// MARK: - Folder to open (2.2.1 T7; Android LiveTvTellySettings.kt:60-80, :152-176)

/// One "Folder to open" choice (Android LiveTvFolderChoice): the label shown and the destination stored.
struct LiveTVGlassFolderChoice: Equatable {
    let label: String
    let destination: LiveTVGlassDestination

    /// Android LiveTvOpenToOptionsViewModel.choices minus NFL (2.6): every enabled provider's folders as
    /// "Provider · Folder" (as the provider list shows them: hidden ones out, locked ones only while "Show locked"
    /// is on), then My Groups (locked ones likewise). The live model's lists when it holds a lineup for this
    /// profile; else each enabled provider's disk lineup, built as the model builds it. A folder without an id
    /// ("Uncategorized") is left out: the stored destination cannot carry an empty id (`normalized`).
    @MainActor
    static func load(profileID: String) async -> [LiveTVGlassFolderChoice] {
        let sections: [LiveTVGlassModel.ProviderSection]
        let groups: [(id: String, name: String)]
        if let model = LiveTVGlassModel.current, model.profileID == profileID, !model.preparedLineup.baseChannels.isEmpty {
            sections = model.providerSections
            groups = model.groups.map { (id: $0.id, name: $0.name) }
        } else {
            let showingLocked = LiveTVGlassLockSession.shared.isShowingLocked(profileID: profileID)
            sections = await diskSections(profileID: profileID, showingLocked: showingLocked)
            groups = (LiveTVGlassGroupStore(profileID: profileID)?.load() ?? [])
                .filter { showingLocked || !$0.locked }
                .map { (id: $0.id, name: $0.name) }
        }
        var choices: [LiveTVGlassFolderChoice] = []
        for section in sections {
            for folder in section.folders where !folder.id.isEmpty {
                choices.append(LiveTVGlassFolderChoice(
                    label: "\(section.name) · \(folder.name)",
                    destination: LiveTVGlassDestination(kind: .providerCategory, sourceID: section.id.uuidString, id: folder.id)
                ))
            }
        }
        for group in groups {
            choices.append(LiveTVGlassFolderChoice(
                label: group.name,
                destination: LiveTVGlassDestination(kind: .group, sourceID: nil, id: group.id)
            ))
        }
        return choices
    }

    /// The enabled providers' folders from their disk lineups (LiveTVGlassModel restoreFromDiskCacheAndRefreshIfNeeded
    /// and rebuildLineupFromLoadedSources inputs; the lineup built off main).
    @MainActor
    private static func diskSections(profileID: String, showingLocked: Bool) async -> [LiveTVGlassModel.ProviderSection] {
        guard !profileID.isEmpty else { return [] }
        let sources = ((try? IPTVSourceStore().load(profileID: profileID)) ?? []).filter(\.isEnabled)
        guard !sources.isEmpty else { return [] }
        let settings = ProfileSettings.store(for: profileID)
        let channelPreferences = IPTVChannelPreferencesStore.load(defaults: settings, profileID: profileID)
        let lockedFolders = LiveTVGlassLockStore(profileID: profileID)?.loadLockedFolders() ?? []
        let uncategorized = L10n.string("livetv_folder_uncategorized", fallback: "Uncategorized")
        let baseChannels = await diskLineup(
            profileID: profileID,
            sources: sources,
            channelPreferences: channelPreferences
        ).baseChannels
        return sources.map { source in
            LiveTVGlassModel.ProviderSection(
                id: source.id,
                name: source.name,
                folders: LiveTVGlassModel.folders(
                    sourceID: source.id,
                    baseChannels: baseChannels,
                    preferences: IPTVCategoryPreferencesStore.load(defaults: settings, sourceID: source.id),
                    lockedFolders: lockedFolders,
                    showingLocked: showingLocked,
                    uncategorized: uncategorized
                )
            )
        }
    }

    /// `sources`' disk lineups built into one lineup off main, as the model builds it (shared with
    /// `LiveTVGlassFavoritesOrder`, 2.2.1 T8).
    @MainActor
    fileprivate static func diskLineup(
        profileID: String,
        sources: [IPTVSource],
        channelPreferences: IPTVChannelPreferences
    ) async -> IPTVPreparedLineup {
        let liveBadge = L10n.string("iptv_live_badge", fallback: "Live")
        let miscCategory = L10n.string("iptv_category_misc", fallback: "Other")
        // As the model: the view's @AppStorage("iptv.groupDuplicateChannels") reads .standard.
        let groupDuplicates = UserDefaults.standard.object(forKey: "iptv.groupDuplicateChannels") as? Bool ?? true
        return await Task.detached(priority: .userInitiated) {
            let inputs: [IPTVPreparedSourceInput] = sources.compactMap { source in
                guard let cached = IPTVLineupDiskCache.shared.loadLineup(profileID: profileID, source: source) else {
                    return nil
                }
                let payload = LiveTVGlassReloader.makePayloadFromDiskSnapshot(cached.snapshot, source: source)
                return IPTVPreparedSourceInput(
                    source: payload.source,
                    channels: payload.channels,
                    stalkerChannels: payload.stalkerChannels,
                    addonChannels: payload.addonChannels
                )
            }
            return IPTVPreparedLineup.build(
                sources: inputs,
                liveBadge: liveBadge,
                miscCategory: miscCategory,
                groupDuplicates: groupDuplicates,
                channelPreferences: channelPreferences
            )
        }.value
    }
}

/// The "Folder to open" picker (Android LiveTvFolderPickerDialog, LiveTvTellySettings.kt:152-176): one row per
/// choice, the stored one marked; Select stores it and closes. Cancel and Back close.
struct LiveTVGlassFolderPickerDialog: View {
    let profileID: String
    let onClose: () -> Void

    private typealias T = LiveTVGlassTokens

    private enum Field: Hashable {
        case choice(Int)
        case cancel
    }

    @State private var choices: [LiveTVGlassFolderChoice] = []
    @State private var selected = LiveTVGlassDestination.providerList
    @FocusState private var focusedField: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: T.spacingSM) {
            Text(L10n.string("livetv_open_to_folder_title", fallback: "Folder to open"))
                .font(T.titleSmall)
                .foregroundColor(T.content)
            if !choices.isEmpty {
                ScrollView {
                    VStack(spacing: T.spacingXS) {
                        // Keyed by position and compared by destination, so two folders with one name stay apart.
                        ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                            Button {
                                LiveTVGlassDisplayOptions(profileID: profileID)?.setOpenToFolder(choice.destination)
                                onClose()
                            } label: {
                                Text(choice.label)
                                    .font(T.bodyMedium)
                                    .lineLimit(1)
                                    .padding(.horizontal, T.spacingMD)
                                    .padding(.vertical, T.spacingXS)
                            }
                            .buttonStyle(LiveTVGlassPickerRowStyle(selected: choice.destination == selected))
                            .focused($focusedField, equals: .choice(index))
                        }
                    }
                    .padding(T.spacingXS)
                }
                .frame(maxHeight: 480)
            }
            Button {
                onClose()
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
            selected = LiveTVGlassDisplayOptions(profileID: profileID)?.openToFolder ?? .providerList
            choices = await LiveTVGlassFolderChoice.load(profileID: profileID)
            let index = choices.firstIndex { $0.destination == selected } ?? (choices.isEmpty ? nil : 0)
            let first: Field = index.map { Field.choice($0) } ?? .cancel
            DispatchQueue.main.async { focusedField = first }
        }
        .onExitCommand { onClose() }
    }
}

// MARK: - Clear Channel Cache / Clear Guide Cache (Android LiveTvRepository.kt:1210-1252)

/// Runs one clear at a time per profile, outside the page, so a reopened page still shows a running clear and the
/// last result. Every card provider (on or off, in stored order; Stalker and add-on sources are not cards), one
/// after another: delete its stored lineup (channels) or guide, then reload it through `LiveTVGlassReloader`.
/// Channel clear reloads channels and guide (there is no channels-only mode). An open Live TV screen keeps what it
/// holds in memory when a reload fails.
@MainActor final class LiveTVGlassCacheClearer: ObservableObject {
    enum Kind: Hashable {
        case channels
        case guide

        var title: String {
            switch self {
            case .channels:
                return L10n.string("livetv_clear_channel_cache_title", fallback: "Clear Channel Cache")
            case .guide:
                return L10n.string("livetv_clear_guide_cache_title", fallback: "Clear Guide Cache")
            }
        }

        var confirmText: String {
            switch self {
            case .channels:
                return L10n.string(
                    "livetv_clear_channel_cache_confirm",
                    fallback: "Delete the stored channel list for every provider and download it again? Favorites, groups and hidden channels are kept. A provider whose download fails stays empty until its next refresh."
                )
            case .guide:
                return L10n.string(
                    "livetv_clear_guide_cache_confirm",
                    fallback: "Delete the stored guide for every provider and download it again? A provider whose download fails has no guide until its next refresh."
                )
            }
        }
    }

    static let shared = LiveTVGlassCacheClearer()

    /// Profile id to the kind of its running clear.
    @Published private(set) var runningKinds: [String: Kind] = [:]
    /// Profile id to each kind's last result line.
    @Published private(set) var results: [String: [Kind: String]] = [:]

    private init() {}

    func running(profileID: String) -> Kind? {
        runningKinds[profileID]
    }

    func resultLine(profileID: String, kind: Kind) -> String? {
        results[profileID]?[kind]
    }

    /// Starts a clear and returns at once; ignored while one runs for this profile, or with the switch off.
    func clear(profileID: String, kind: Kind) {
        guard runningKinds[profileID] == nil, let providers = LiveTVGlassProviders(profileID: profileID) else { return }
        let sources = (try? providers.providers()) ?? []
        runningKinds[profileID] = kind
        Task { @MainActor in
            var reloaded = 0
            var failures: [String] = []
            for source in sources {
                let outcome: LiveTVGlassReloader.Outcome?
                switch kind {
                case .channels:
                    IPTVLineupDiskCache.shared.removeLineup(profileID: profileID, sourceID: source.id)
                    outcome = await LiveTVGlassReloader.shared.run(profileID: profileID, source: source, mode: .channelsAndGuide)
                case .guide:
                    IPTVLineupDiskCache.shared.removeGuide(profileID: profileID, sourceID: source.id)
                    outcome = await LiveTVGlassReloader.shared.run(profileID: profileID, source: source, mode: .guideOnly)
                }
                if let outcome, !outcome.failed, kind == .channels || outcome.guideFailureMessage == nil {
                    reloaded += 1
                } else {
                    let reason = outcome.flatMap { $0.failureMessage ?? $0.guideFailureMessage } ?? "reload failed"
                    failures.append("\(source.name): \(reason)")
                }
            }
            var line = L10n.format(
                "livetv_clear_cache_result",
                fallback: "Reloaded %1$d of %2$d providers",
                reloaded,
                sources.count
            )
            if !failures.isEmpty {
                line += " · " + failures.joined(separator: ", ")
            }
            self.results[profileID, default: [:]][kind] = line
            self.runningKinds[profileID] = nil
        }
    }
}

// MARK: - Catch-up Offset label (Android LiveTvCatchup.kt:130-140; stdlib only, run locally per cookbook C0007)

extension LiveTVGlassCatchup {
    /// "+30 min", "-1 h", "+2 h 30 min"; 0 gives "0 min" (the row shows "Automatic" for it). Hard-coded English,
    /// as Android's.
    static func offsetLabel(_ minutes: Int) -> String {
        let sign = minutes > 0 ? "+" : (minutes < 0 ? "-" : "")
        let total = abs(minutes)
        let hours = total / 60
        let rest = total % 60
        if hours == 0 { return "\(sign)\(rest) min" }
        if rest == 0 { return "\(sign)\(hours) h" }
        return "\(sign)\(hours) h \(rest) min"
    }
}

// MARK: - Show Country Prefix (Android LiveTvDisplayOptions.kt:59-113; stdlib only, run locally per cookbook C0007)

/// The channel name to show. Android's two regexes, scanned by hand over Unicode scalars:
/// bracket `^\s*[\[(|]\s*([A-Za-z]{2,4})\s*[\])|]\s*[:|\-–]?\s*`, then separator
/// `^\s*([A-Za-z]{2,4})\s*[:|]\s*` or `^\s*([A-Za-z]{2,4})\s+[-–]\s+`. The code is the whole ASCII letter run
/// (the regex cannot match a run longer than four), case-sensitive, and must be a country code; the rest is
/// trimmed, and an empty rest keeps the name.
enum LiveTVGlassChannelName {
    static func display(name: String, showCountryPrefix: Bool) -> String {
        showCountryPrefix ? name : stripCountryPrefix(name)
    }

    static func stripCountryPrefix(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        if let match = bracketMatch(scalars), isCountryCode(match.code) {
            return rest(of: scalars, from: match.end) ?? name
        }
        if let match = separatorMatch(scalars), isCountryCode(match.code) {
            return rest(of: scalars, from: match.end) ?? name
        }
        return name
    }

    /// Java's `\s`: space, tab, LF, VT, FF, CR.
    private static func isRegexSpace(_ s: Unicode.Scalar) -> Bool {
        s == " " || s == "\t" || s == "\n" || s == "\u{0B}" || s == "\u{0C}" || s == "\r"
    }

    private static func isASCIILetter(_ s: Unicode.Scalar) -> Bool {
        (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122)
    }

    private static func skipSpaces(_ scalars: [Unicode.Scalar], from index: Int) -> Int {
        var i = index
        while i < scalars.count, isRegexSpace(scalars[i]) { i += 1 }
        return i
    }

    /// The letter run at `index` when it is 2-4 letters long and not followed by another letter.
    private static func letterRun(_ scalars: [Unicode.Scalar], from index: Int) -> (code: String, end: Int)? {
        var i = index
        while i < scalars.count, isASCIILetter(scalars[i]) { i += 1 }
        let length = i - index
        guard length >= 2, length <= 4 else { return nil }
        var code = ""
        code.unicodeScalars.append(contentsOf: scalars[index..<i])
        return (code, i)
    }

    private static func bracketMatch(_ scalars: [Unicode.Scalar]) -> (code: String, end: Int)? {
        var i = skipSpaces(scalars, from: 0)
        guard i < scalars.count, scalars[i] == "[" || scalars[i] == "(" || scalars[i] == "|" else { return nil }
        i = skipSpaces(scalars, from: i + 1)
        guard let run = letterRun(scalars, from: i) else { return nil }
        i = skipSpaces(scalars, from: run.end)
        guard i < scalars.count, scalars[i] == "]" || scalars[i] == ")" || scalars[i] == "|" else { return nil }
        i = skipSpaces(scalars, from: i + 1)
        if i < scalars.count, scalars[i] == ":" || scalars[i] == "|" || scalars[i] == "-" || scalars[i] == "\u{2013}" {
            i += 1
        }
        return (run.code, skipSpaces(scalars, from: i))
    }

    private static func separatorMatch(_ scalars: [Unicode.Scalar]) -> (code: String, end: Int)? {
        let start = skipSpaces(scalars, from: 0)
        guard let run = letterRun(scalars, from: start) else { return nil }
        // `AB:` / `AB |`, spaces optional.
        var i = skipSpaces(scalars, from: run.end)
        if i < scalars.count, scalars[i] == ":" || scalars[i] == "|" {
            return (run.code, skipSpaces(scalars, from: i + 1))
        }
        // `AB - ` / `AB – `, spaces needed on both sides.
        i = run.end
        guard i < scalars.count, isRegexSpace(scalars[i]) else { return nil }
        i = skipSpaces(scalars, from: i)
        guard i < scalars.count, scalars[i] == "-" || scalars[i] == "\u{2013}" else { return nil }
        i += 1
        guard i < scalars.count, isRegexSpace(scalars[i]) else { return nil }
        return (run.code, skipSpaces(scalars, from: i))
    }

    /// The name after the prefix, trimmed (Kotlin `trim()`: Unicode whitespace); nil when nothing is left.
    private static func rest(of scalars: [Unicode.Scalar], from index: Int) -> String? {
        var lower = index
        var upper = scalars.count
        while lower < upper, scalars[lower].properties.isWhitespace { lower += 1 }
        while upper > lower, scalars[upper - 1].properties.isWhitespace { upper -= 1 }
        guard lower < upper else { return nil }
        var text = ""
        text.unicodeScalars.append(contentsOf: scalars[lower..<upper])
        return text
    }

    private static func isCountryCode(_ code: String) -> Bool {
        (iso3166Alpha2.contains(code) || extraCountryCodes.contains(code) || longPrefixes.contains(code))
            && !channelNameCodes.contains(code)
    }

    /// Longer country or region tags seen in IPTV channel names, besides two-letter codes.
    private static let longPrefixes: Set<String> = ["USA", "LAT", "EXYU", "ARB", "AFR"]
    /// Non-ISO two-letter tags IPTV playlists use for a country or region.
    private static let extraCountryCodes: Set<String> = ["UK", "EU"]
    /// ISO codes that are also the usual short name of a channel ("ID: Investigation Discovery", "SD" quality).
    private static let channelNameCodes: Set<String> = ["ID", "CW", "CN", "TV", "SD"]

    /// ISO 3166-1 alpha-2 country codes.
    private static let iso3166Alpha2: Set<String> = Set("""
        AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS
        BT BV BW BY BZ CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE
        EG EH ER ES ET FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM
        HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN KP KR KW KY KZ LA LB LC
        LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ NA
        NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU RW
        SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO
        TR TT TV TW TZ UA UG UM US UY UZ VA VC VE VG VI VN VU WF WS YE YT ZA ZM ZW
        """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
}

// MARK: - Favorites order (2.2.1 T8; Android LiveTvFavouritesOrderRows, LiveTvTellySettings.kt:248-294)

/// Settings > Live TV "Favorites order": each favourite the glass Favorites list shows, by name, with "Move Up"
/// (not on the first) and "Move Down" (not on the last), then "Reset to newest first". The live model's list when it
/// holds a lineup for this profile; else the enabled providers' disk lineups, filtered as the model filters them.
/// Writes go through `LiveTVGlassProviders` (nil with the switch off); the list re-reads on its notification.
struct LiveTVGlassFavoritesOrder: View {
    let accentColor: Color
    let profileID: String

    struct Row: Identifiable, Equatable {
        let key: String
        let name: String
        var id: String { key }
    }

    private enum Field: Hashable {
        case up(String)
        case down(String)
    }

    @State private var rows: [Row] = []
    /// Bumped to re-read; the read runs in `.task`, after every observer of the change (the model's too).
    @State private var reloadToken = 0
    /// The button pressed last, focused again (or its row's other button) once the list is re-read.
    @State private var pendingFocus: Field?
    @FocusState private var focusedField: Field?

    var body: some View {
        SettingsGroup(title: L10n.string("livetv_fav_order_title", fallback: "Favorites order"), subtitle: "") {
            if rows.isEmpty {
                Text(L10n.string(
                    "livetv_fav_order_empty",
                    fallback: "No favorites yet. Star a channel in the Live TV player to add one."
                ))
                .font(.appFont(size: 18, weight: .medium))
                .foregroundColor(.white.opacity(0.56))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    Text(row.name)
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, index == 0 ? 0 : 8)
                    if index > 0 {
                        SettingsActionRow(
                            title: L10n.string("livetv_cards_move_up", fallback: "Move Up"),
                            subtitle: "",
                            value: "",
                            accentColor: accentColor
                        ) {
                            move(row.key, delta: -1, field: .up(row.key))
                        }
                        .focused($focusedField, equals: .up(row.key))
                    }
                    if index < rows.count - 1 {
                        SettingsActionRow(
                            title: L10n.string("livetv_cards_move_down", fallback: "Move Down"),
                            subtitle: "",
                            value: "",
                            accentColor: accentColor
                        ) {
                            move(row.key, delta: 1, field: .down(row.key))
                        }
                        .focused($focusedField, equals: .down(row.key))
                    }
                }
                SettingsActionRow(
                    title: L10n.string("livetv_fav_order_reset", fallback: "Reset to newest first"),
                    subtitle: L10n.string(
                        "livetv_fav_order_reset_subtitle",
                        fallback: "Puts every favorite back in the order you added them, newest on top"
                    ),
                    value: "",
                    accentColor: accentColor
                ) {
                    pendingFocus = nil
                    LiveTVGlassProviders(profileID: profileID)?.resetFavoritesToNewestFirst()
                }
            }
        }
        .task(id: reloadToken) {
            let read = await Self.load(profileID: profileID)
            guard !Task.isCancelled else { return }
            rows = read
            restoreFocus()
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveTVGlassStores.settingsDataDidChange)) { note in
            guard let changedID = note.object as? String, changedID == profileID else { return }
            reloadToken += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .iptvSourcesDidChange)) { _ in
            reloadToken += 1
        }
    }

    private func move(_ key: String, delta: Int, field: Field) {
        pendingFocus = field
        LiveTVGlassProviders(profileID: profileID)?.moveFavorite(key: key, delta: delta, visibleKeys: rows.map(\.key))
    }

    /// Android: focus stays on the moved favourite's same button if it is still shown, else its other button.
    private func restoreFocus() {
        guard let wanted = pendingFocus else { return }
        pendingFocus = nil
        let key: String
        switch wanted {
        case .up(let movedKey), .down(let movedKey):
            key = movedKey
        }
        guard let index = rows.firstIndex(where: { $0.key == key }) else { return }
        let hasUp = index > 0
        let hasDown = index < rows.count - 1
        let target: Field?
        switch wanted {
        case .up:
            target = hasUp ? .up(key) : (hasDown ? .down(key) : nil)
        case .down:
            target = hasDown ? .down(key) : (hasUp ? .up(key) : nil)
        }
        guard let target else { return }
        DispatchQueue.main.async { focusedField = target }
    }

    /// The favourites the glass Favorites list shows, in its order, one row per favourite key.
    @MainActor
    static func load(profileID: String) async -> [Row] {
        if let model = LiveTVGlassModel.current, model.profileID == profileID, !model.preparedLineup.baseChannels.isEmpty {
            return unique(model.favoriteOrderRows().map { Row(key: $0.key, name: $0.name) })
        }
        guard !profileID.isEmpty else { return [] }
        let sources = ((try? IPTVSourceStore().load(profileID: profileID)) ?? []).filter(\.isEnabled)
        guard !sources.isEmpty else { return [] }
        let settings = ProfileSettings.store(for: profileID)
        let favoriteStore = IPTVFavoritesStore(defaults: settings)
        let favorites = favoriteStore.load()
        guard !favorites.isEmpty else { return [] }
        let order = favoriteStore.loadOrder()
        let channelPreferences = IPTVChannelPreferencesStore.load(defaults: settings, profileID: profileID)
        // As the model's listableChannels (LiveTVGlassModel.swift:411-431).
        let showingLocked = LiveTVGlassLockSession.shared.isShowingLocked(profileID: profileID)
        var foldersBySource: [UUID: Set<String>] = [:]
        var lockedGroupKeys = Set<String>()
        if !showingLocked {
            for folder in LiveTVGlassLockStore(profileID: profileID)?.loadLockedFolders() ?? [] {
                if let sourceID = UUID(uuidString: folder.sourceID) {
                    foldersBySource[sourceID, default: []].insert(folder.folderID)
                }
            }
            let groups = LiveTVGlassGroupStore(profileID: profileID)?.load() ?? []
            lockedGroupKeys = Set(groups.filter(\.locked).flatMap { $0.members.map(\.key) })
        }
        let lineup = await LiveTVGlassFolderChoice.diskLineup(
            profileID: profileID,
            sources: sources,
            channelPreferences: channelPreferences
        )
        let hiddenChannelKeys = channelPreferences.hiddenChannelKeys
        let favoriteKeys = lineup.favoriteKeys
        let listed = lineup.baseChannels.filter { channel in
            if hiddenChannelKeys.contains(channel.id) { return false }
            let key = favoriteKeys[channel.id] ?? channel.id
            guard favorites.contains(key) else { return false }
            if let groupKey = favoriteKeys[channel.id], lockedGroupKeys.contains(groupKey) { return false }
            if foldersBySource[channel.sourceID]?.contains(channel.group) == true { return false }
            return !channel.memberSourceIDs.contains { foldersBySource[$0]?.contains(channel.group) == true }
        }
        var positions: [String: Int] = [:]
        for (index, key) in order.enumerated() where positions[key] == nil {
            positions[key] = index
        }
        let sorted = listed.enumerated().sorted { lhs, rhs in
            let lhsPosition = positions[favoriteKeys[lhs.element.id] ?? lhs.element.id] ?? Int.max
            let rhsPosition = positions[favoriteKeys[rhs.element.id] ?? rhs.element.id] ?? Int.max
            return lhsPosition == rhsPosition ? lhs.offset < rhs.offset : lhsPosition < rhsPosition
        }.map(\.element)
        return unique(sorted.map { Row(key: favoriteKeys[$0.id] ?? $0.id, name: $0.name) })
    }

    /// First row per key: the moves work on keys, and the list's ids are keys.
    private static func unique(_ rows: [Row]) -> [Row] {
        var seen = Set<String>()
        return rows.filter { seen.insert($0.key).inserted }
    }
}
