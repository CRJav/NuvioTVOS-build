import SwiftUI

/// The glass live player's overlay host (2.3 T1; Android `P/LiveOverlayState.kt:67-75`): drawn in place of
/// `PlayerControls` when the player plays a glass live channel (`PlayerViewModel.isLiveTVGlassPlayer`).
/// 2.3 T3: Android's live info bar (`P/LiveTvPlayerOverlay.kt:167-358`, Up Next `:414-424`;
/// P/ = app/src/main/java/com/nuvio/tv/ui/screens/player/): a bottom row of the left column (logo, name, programme,
/// star, description, progress, chips) and the right column. Points = Android dp x 2 (sp x 2).
struct LiveTVGlassPlayerOverlayHost: View {
    @ObservedObject var viewModel: PlayerViewModel
    /// The layer's `shouldShowControls`: the star takes focus only while true.
    let isVisible: Bool
    /// 2.3 T4: Multiview (Android `P/PlayerScreen.kt:505-560`), the layer's `prepareLiveMultiviewLaunch` hand-off.
    var onOpenMultiview: () -> Void = {}

    @State private var current: IPTVProgramme? = nil
    @State private var next: IPTVProgramme? = nil
    @State private var isFavourite = false
    @State private var showCountryPrefix = true
    @State private var chips: [String] = []
    @State private var now = Date()
    /// Android `programmeDescription` (`:262-270`); the guide carries none here (`IPTVXMLTV.swift:6-11`, D73).
    @State private var programmeDescription: String? = nil
    @FocusState private var starFocused: Bool
    /// 2.3 T4: LIVE and the action row.
    @FocusState private var actionFocus: ActionFocus?
    /// Android `captionsNoteText` (`P/LiveTvPlayerOverlay.kt:433-449`), cleared after 1.8 s.
    @State private var captionsNote: String? = nil
    @State private var captionsNoteTask: Task<Void, Never>? = nil
    /// Set while a held Select on Captions is down (C0009): the Button's own action then does nothing.
    @State private var captionsHoldDown = false
    /// 2.4 T9: Record (Android `P/LiveTvPlayerOverlay.kt:483-490`, `P/PlayerScreen.kt:2462-2466`).
    @ObservedObject private var recording = LiveTVGlassRecordingCenter.shared
    /// Record was pressed here: the record menu it opens shows in the side panel (`.liveTVGlassRecord`).
    @State private var recordRequested = false
    @State private var recordLookupTask: Task<Void, Never>? = nil

    private enum ActionFocus: Hashable {
        case live, sources, captions, multiview, record
    }

    /// 2.4 T99: the focused control's name for Test Mode's state line; none while the bar is hidden.
    private var testFocus: TestModeFocus? {
        guard isVisible else { return nil }
        if starFocused { return TestModeFocus("player.star") }
        guard let action = actionFocus else { return nil }
        switch action {
        case .live: return TestModeFocus("player.action.live")
        case .sources: return TestModeFocus("player.action.sources")
        case .captions: return TestModeFocus("player.action.captions")
        case .multiview: return TestModeFocus("player.action.multiview")
        case .record: return TestModeFocus("player.action.record")
        }
    }

    /// The player's profile, as `openLiveTVGlassSourcesPanel` reads it.
    private var activeProfileID: String { ProfileSettings.activeProfileID ?? "" }

    private var context: LiveTVGlassPlayerContext? { viewModel.liveTVGlass }

    /// 2.3 T6: the mini guide's held-Select gate. Open guide: the hold closes it. Else nothing over the picture, and
    /// never with Captions focused while shown (that hold is Captions' own).
    private var miniGuideHoldAllowed: Bool {
        if viewModel.sidePanel == .liveTVGlassMiniGuide { return true }
        guard viewModel.sidePanel == nil,
              !viewModel.showSettingsPanel,
              !viewModel.showScenePanel,
              !viewModel.isSceneDetailVisible,
              !viewModel.showPauseOverlay,
              viewModel.currentErrorDiagnostic == nil else { return false }
        return !(isVisible && actionFocus == .captions)
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 0) {
                leftColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
                    .frame(width: LiveTVGlassTokens.spacingXL)
                rightColumn
            }
        }
        .padding(Metrics.spacingXXL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
        .ignoresSafeArea()
        .background(
            // 2.3 T4: held Select on Captions opens the subtitle settings (Android onLongPress `:465-472`; C0009).
            LiveTVGlassHeldSelectInstaller(
                shouldBegin: { isVisible && actionFocus == .captions && !viewModel.showSettingsPanel },
                onBegan: { openCaptionSettings() },
                onEnded: {
                    // After this press's own events, so its release does not reach the Button as a short press.
                    DispatchQueue.main.async { captionsHoldDown = false }
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .background(
            // 2.3 T6: held Select opens or closes the mini guide (stands in for Android's Menu/Guide key): while
            // hidden, or shown with focus off Captions (disjoint from the Captions hold above); C0009 hold flag.
            LiveTVGlassHeldSelectInstaller(
                shouldBegin: { miniGuideHoldAllowed },
                onBegan: {
                    viewModel.liveTVGlassSelectHoldDown = true
                    viewModel.toggleLiveTVGlassMiniGuide()
                },
                onEnded: {
                    // After this press's own events, so its release neither reveals nor presses a button.
                    DispatchQueue.main.async { viewModel.liveTVGlassSelectHoldDown = false }
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .onChange(of: context?.token) { _, _ in refreshProgrammeAndFavourite() }
        // 2.4 T9: which sources the saved login records, for Record (a Home start may not have read it).
        .onAppear { recording.refreshRecordable(profileID: activeProfileID) }
        .onChange(of: recording.recordMenu != nil) { _, open in
            guard open, recordRequested else { return }
            recordRequested = false
            viewModel.openSidePanel(.liveTVGlassRecord)
        }
        .onDisappear {
            recordLookupTask?.cancel()
            recordLookupTask = nil
            // 2.4 T19 (R2-6): leaving the player drops a pending Record open (the generation bump) and an open menu,
            // so it cannot appear over the guide.
            recording.closeRecordMenu()
        }
        .task(id: isVisible) {
            guard isVisible else { return }
            // 2.3 T22 (F3): a reveal ends any held Select's claim, so a hold flag left set cannot swallow the
            // star's or the row's presses. Safe: a hold only opens or closes the mini guide, which never shows the
            // bar (`openSidePanel` sets `showControls = false`).
            if viewModel.liveTVGlassSelectHoldDown {
                viewModel.liveTVGlassSelectHoldDown = false
                PlaybackDiagnosticLogStore.shared.append(source: "LiveTVGlass", message: "star reveal cleared hold=true")
            }
            refreshProgrammeAndFavourite()
            await requestStarFocus()
        }
        .testModeFocus(testFocus)
        .task(id: isVisible) {
            // Android rememberLiveStreamTechnicalInfo (`:686-706`): every 3 s while shown.
            guard isVisible else { return }
            while !Task.isCancelled {
                refreshChips()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        .task(id: isVisible) {
            // Android LiveOverlayProgressRow (`:311-318`): the clock every 15 s.
            guard isVisible else { return }
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }

    // MARK: - Left column (`:223-281`)

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: LiveTVGlassTokens.spacingSM) {
            HStack(spacing: LiveTVGlassTokens.spacingSM) {
                channelLogo
                Text(LiveTVGlassChannelName.display(name: channelName, showCountryPrefix: showCountryPrefix))
                    .font(Metrics.titleMedium)
                    .foregroundStyle(Metrics.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            HStack(spacing: LiveTVGlassTokens.spacingSM) {
                Text(current?.title ?? L10n.string("live_overlay_no_programme", fallback: "No programme information"))
                    .font(Metrics.headlineSmall)
                    .foregroundStyle(Metrics.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                starButton
            }
            if let description = programmeDescription, !description.allSatisfy(\.isWhitespace) {
                Text(description)
                    .font(LiveTVGlassTokens.bodyMedium)
                    .foregroundStyle(Metrics.textSecondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
            if let current {
                progressRow(current)
            }
            if !chips.isEmpty {
                chipsRow
            }
        }
    }

    private var channelName: String {
        context?.channel?.name ?? context?.channelName ?? ""
    }

    /// `:655-678` LiveOverlayChannelLogo: 36dp circle, the image, else the first letter.
    private var channelLogo: some View {
        ZStack {
            Circle().fill(Metrics.backgroundCard)
            if let url = context?.logoURL {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit()
                    } else {
                        Color.clear
                    }
                }
            } else {
                Text(channelName.first.map { String($0).uppercased() } ?? "?")
                    .font(LiveTVGlassTokens.titleSmall)
                    .foregroundStyle(Metrics.textSecondary)
            }
        }
        .frame(width: Metrics.logoSize, height: Metrics.logoSize)
        .clipShape(Circle())
    }

    /// `:621-653` FavouriteStarButton: filled Secondary when favourite, outline otherwise; focused fill.
    private var starButton: some View {
        Button {
            guard !viewModel.liveTVGlassSelectHoldDown else {
                // 2.3 T22 (F3, build 100 5-3): the press the hold flag swallowed, read by Export History.
                PlaybackDiagnosticLogStore.shared.append(source: "LiveTVGlass", message: "star key=\(context?.favoriteKey ?? "nil") hold=true result=ignored")
                return
            } // 2.3 T6, C0009
            // 2.3 T4: the glass screen's toggle (`LiveTVGlassModel.toggleStoredFavorite`) for the active profile.
            if let key = context?.favoriteKey, let profileID = ProfileSettings.activeProfileID {
                isFavourite = LiveTVGlassModel.toggleStoredFavorite(key: key, profileID: profileID)
                PlaybackDiagnosticLogStore.shared.append(source: "LiveTVGlass", message: "star key=\(key) hold=false result=\(isFavourite ? "on" : "off")") // 2.3 T22
            } else {
                PlaybackDiagnosticLogStore.shared.append(source: "LiveTVGlass", message: "star key=\(context?.favoriteKey ?? "nil") hold=false result=noKeyOrProfile") // 2.3 T22
            }
            viewModel.scheduleControlsHide()
        } label: {
            Image(systemName: isFavourite ? "star.fill" : "star")
                .font(.system(size: Metrics.starIconSize))
                .foregroundStyle(starFocused ? LiveTVGlassTokens.focusedContent : (isFavourite ? Metrics.secondary : Metrics.textPrimary))
                .frame(width: Metrics.starButtonSize, height: Metrics.starButtonSize)
                .background(Circle().fill(starFocused ? LiveTVGlassTokens.focusedFill : Color.clear))
        }
        .buttonStyle(StarButtonStyle())
        .focused($starFocused)
        .disabled(!isVisible)
        .accessibilityLabel(isFavourite
            ? L10n.string("live_overlay_unfavourite", fallback: "Remove from Favorites")
            : L10n.string("live_overlay_favourite", fallback: "Add to Favorites"))
    }

    /// `:310-358` LiveOverlayProgressRow: 4dp bar (2dp radius), start · minutes left · end.
    private func progressRow(_ programme: IPTVProgramme) -> some View {
        let nowMs = LiveTVGlassOverlayRules.epochMs(now)
        let startMs = LiveTVGlassOverlayRules.epochMs(programme.start)
        let stopMs = LiveTVGlassOverlayRules.epochMs(programme.end)
        let progress = LiveTVGlassOverlayRules.progressFraction(nowMs: nowMs, startMs: startMs, stopMs: stopMs)
        let minutesLeft = LiveTVGlassOverlayRules.minutesLeft(nowMs: nowMs, stopMs: stopMs)
        return VStack(spacing: LiveTVGlassTokens.spacingXXS) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Metrics.surfaceVariant)
                    Rectangle().fill(Metrics.primary)
                        .frame(width: proxy.size.width * progress)
                }
            }
            .frame(height: LiveTVGlassTokens.progressLineHeight)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.progressRadius))
            HStack(spacing: 0) {
                Text(Self.timeText(programme.start))
                Spacer(minLength: 0)
                Text(L10n.format("live_overlay_minutes_left", fallback: "%1$d min left", minutesLeft))
                Spacer(minLength: 0)
                Text(Self.timeText(programme.end))
            }
            .font(LiveTVGlassTokens.bodySmall)
            .foregroundStyle(Metrics.textTertiary)
        }
    }

    /// `:288-307` LiveStreamInfoChips.
    private var chipsRow: some View {
        HStack(spacing: LiveTVGlassTokens.spacingXS) {
            ForEach(Array(chips.enumerated()), id: \.offset) { _, label in
                Text(label)
                    .font(Metrics.labelMedium)
                    .foregroundStyle(Metrics.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, LiveTVGlassTokens.spacingSM)
                    .padding(.vertical, LiveTVGlassTokens.spacingXXS)
                    .background(Metrics.backgroundCard)
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.radiusSM))
            }
        }
    }

    // MARK: - Right column (`:360-433`)

    private var rightColumn: some View {
        VStack(alignment: .trailing, spacing: LiveTVGlassTokens.spacingSM) {
            liveButton
            if let next {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(L10n.string("live_overlay_up_next", fallback: "Up Next"))
                        .font(LiveTVGlassTokens.labelSmall)
                        .foregroundStyle(Metrics.textTertiary)
                    Text("\(next.title) · \(Self.timeText(next.start))")
                        .font(LiveTVGlassTokens.bodyMedium)
                        .foregroundStyle(Metrics.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            if let captionsNote {
                Text(captionsNote)
                    .font(Metrics.labelMedium)
                    .foregroundStyle(Metrics.textSecondary)
                    .transition(.opacity)
            }
            actionRow
        }
    }

    /// `:385-411`: "LIVE", Error fill (0.35 of it while paused), never a "-M:SS" text (channels report no live
    /// offset); Select reconnects to the live edge.
    private var liveButton: some View {
        let focused = actionFocus == .live
        let fill = viewModel.status == .paused ? LiveTVGlassTokens.error.opacity(0.35) : LiveTVGlassTokens.error
        return Button {
            guard !viewModel.liveTVGlassSelectHoldDown else { return } // 2.3 T6, C0009
            viewModel.reconnectLiveTVGlassToLiveEdge()
            viewModel.scheduleControlsHide()
        } label: {
            Text(L10n.string("live_overlay_live_badge", fallback: "LIVE"))
                .font(Metrics.labelMedium)
                .foregroundStyle(focused ? LiveTVGlassTokens.focusedContent : Metrics.textPrimary)
                .padding(.horizontal, LiveTVGlassTokens.spacingSM)
                .padding(.vertical, LiveTVGlassTokens.spacingXXS)
                .background(
                    RoundedRectangle(cornerRadius: Metrics.radiusSM)
                        .fill(focused ? LiveTVGlassTokens.focusedFill : fill)
                )
                .scaleEffect(focused ? LiveTVGlassTokens.focusedScale : 1)
        }
        .buttonStyle(StarButtonStyle())
        .focused($actionFocus, equals: .live)
        .disabled(!isVisible)
    }

    /// `:451-491`: Sources, Captions, Multiview (icon only), Record (2.4 T9, only where the login records this
    /// provider). No Big plays (not built here).
    private var actionRow: some View {
        HStack(spacing: LiveTVGlassTokens.spacingSM) {
            actionButton(.sources, title: L10n.string("live_overlay_sources", fallback: "Sources"), systemImage: "list.bullet") {
                viewModel.openLiveTVGlassSourcesPanel()
            }
            actionButton(.captions, title: L10n.string("live_overlay_captions", fallback: "Captions"), systemImage: "captions.bubble") {
                // C0009: a held Select's release must not also toggle.
                guard !captionsHoldDown else { return }
                showCaptionsNote(viewModel.toggleLiveTVGlassCaptions())
                viewModel.scheduleControlsHide()
            }
            actionButton(.multiview, title: nil, systemImage: "plus.rectangle.on.rectangle") {
                onOpenMultiview()
            }
            .accessibilityLabel(L10n.string("live_overlay_multiview", fallback: "Multiview"))
            // 2.7: Big plays goes here (P/LiveTvPlayerOverlay.kt:478-482)
            if let context, recording.canRecord(sourceID: context.providerID, profileID: activeProfileID) {
                actionButton(.record, title: L10n.string("live_overlay_record", fallback: "Record"), systemImage: "circle.fill") {
                    viewModel.scheduleControlsHide()
                    openRecordMenu(context)
                }
            }
        }
        .focusSection()
    }

    /// Android `openRecordMenuFor` (`A/ui/screens/livetv/LiveTvRecording.kt:178-185`): the playing channel (the
    /// context's, else from Home found off main in the provider's cached lineup by id, as `findChannel`; none: nothing
    /// opens) with what is on now from the context's programmes. The menu shows in the side panel once it opens.
    private func openRecordMenu(_ context: LiveTVGlassPlayerContext) {
        let profileID = activeProfileID
        let now = Date()
        let current = context.programmes.first { $0.start <= now && now < $0.end }
        recordLookupTask?.cancel()
        if let channel = context.channel {
            recordRequested = true
            recording.open(.recordMenu, channel: channel, programme: current, profileID: profileID)
            return
        }
        let providerID = context.providerID
        let channelID = context.channelID
        let liveBadge = L10n.string("iptv_live_badge", fallback: "Live")
        let miscCategory = L10n.string("iptv_category_misc", fallback: "Other")
        recordLookupTask = Task { @MainActor in
            let channel = await Task.detached(priority: .userInitiated) {
                Self.cachedChannel(
                    profileID: profileID, providerID: providerID, channelID: channelID,
                    liveBadge: liveBadge, miscCategory: miscCategory
                )
            }.value
            guard !Task.isCancelled, let channel, viewModel.liveTVGlass?.token == context.token else { return }
            recordRequested = true
            recording.open(.recordMenu, channel: channel, programme: current, profileID: profileID)
        }
    }

    /// The provider's cached lineup, prepared as the reminders' `firstChannel` does, and its channel with this id.
    /// Reads the source store and the lineup cache: call off main.
    private nonisolated static func cachedChannel(
        profileID: String,
        providerID: UUID,
        channelID: String,
        liveBadge: String,
        miscCategory: String
    ) -> IPTVBaseChannel? {
        guard let source = ((try? IPTVSourceStore().load(profileID: profileID)) ?? []).first(where: { $0.id == providerID }),
              let loaded = IPTVLineupDiskCache.shared.loadLineup(profileID: profileID, source: source) else { return nil }
        let lineup = IPTVPreparedLineup.build(
            channels: loaded.snapshot.channels,
            stalkerChannels: loaded.snapshot.stalkerChannels,
            addonChannels: loaded.snapshot.addonChannels,
            sourceID: source.id,
            liveBadge: liveBadge,
            miscCategory: miscCategory
        )
        return lineup.channel(matchingID: channelID)
    }

    /// `:502-592` LiveOverlayActionButton (icon 18dp, labelLarge, padding md/sm) and `:594-619` the icon-only one
    /// (icon 20dp, padding sm): BackgroundCard fill, the focused fill.
    private func actionButton(
        _ focus: ActionFocus,
        title: String?,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        let focused = actionFocus == focus
        return Button(action: {
            // 2.3 T6 (C0009): a held Select's release that toggled the mini guide does not press the button.
            guard !viewModel.liveTVGlassSelectHoldDown else { return }
            action()
        }) {
            HStack(spacing: LiveTVGlassTokens.spacingXS) {
                Image(systemName: systemImage)
                    .font(.system(size: title == nil ? Metrics.iconOnlySize : Metrics.actionIconSize))
                if let title {
                    Text(title)
                        .font(LiveTVGlassTokens.labelLarge)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(focused ? LiveTVGlassTokens.focusedContent : Metrics.textPrimary)
            .padding(.horizontal, title == nil ? LiveTVGlassTokens.spacingSM : LiveTVGlassTokens.spacingMD)
            .padding(.vertical, LiveTVGlassTokens.spacingSM)
            .background(
                RoundedRectangle(cornerRadius: Metrics.radiusSM)
                    .fill(focused ? LiveTVGlassTokens.focusedFill : Metrics.backgroundCard)
            )
            .scaleEffect(focused ? LiveTVGlassTokens.focusedScale : 1)
        }
        .buttonStyle(StarButtonStyle())
        .focused($actionFocus, equals: focus)
        .disabled(!isVisible)
    }

    /// Android `showLiveCaptionsNote` (`P/PlayerViewModelLiveOverlay.kt:262-270`): fade in 120 ms, out 220 ms after 1.8 s.
    private func showCaptionsNote(_ note: String) {
        captionsNoteTask?.cancel()
        withAnimation(.easeIn(duration: 0.12)) { captionsNote = note }
        captionsNoteTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: LiveTVGlassCaptionsRule.noteNanoseconds)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) { captionsNote = nil }
        }
    }

    /// Held Select on Captions: `PlayerSettingsPanel`, which opens on its Subtitles tab (`PlayerControls.swift:3815`).
    private func openCaptionSettings() {
        captionsHoldDown = true
        viewModel.scheduleControlsHide()
        viewModel.showSettingsPanel = true
    }

    // MARK: - Data

    /// Now/next, the favourite and the prefix setting: on each show and when the context's token changes.
    private func refreshProgrammeAndFavourite() {
        guard let context else {
            current = nil
            next = nil
            isFavourite = false
            return
        }
        let date = Date()
        let nowAndNext = LiveTVGlassOverlayRules.nowAndNext(context.programmes, at: date)
        now = date
        current = nowAndNext.current
        next = nowAndNext.next
        let profileID = ProfileSettings.activeProfileID
        if let key = context.favoriteKey {
            isFavourite = IPTVFavoritesStore(defaults: ProfileSettings.store(for: profileID)).load().contains(key)
        } else {
            isFavourite = false
        }
        showCountryPrefix = profileID.flatMap { LiveTVGlassDisplayOptions(profileID: $0) }?.load().showCountryPrefix ?? true
    }

    /// The playing stream's chips, read off the engine (Android reads ExoPlayer's active Format).
    private func refreshChips() {
        var info = LiveTVGlassOverlayRules.TechnicalInfo(providerName: context?.providerName)
        if let engine = viewModel.aetherController?.engine {
            info.videoHeightPx = Int(engine.sourceVideoHeight)
            info.frameRate = engine.sourceVideoFrameRate
            info.videoCodecRaw = engine.sourceVideoCodecName
            if let activeIndex = engine.activeAudioTrackIndex {
                info.audioCodecRaw = engine.audioTracks.first { $0.id == activeIndex }?.codec
            }
            info.bitrateBps = engine.sourceVideoBitrate > 0 ? engine.sourceVideoBitrate : nil
        }
        let labels = LiveTVGlassOverlayRules.chipLabels(info)
        if labels != chips { chips = labels }
    }

    /// Android `:145-158`: request the star, first after 32 ms then every 50 ms, up to 10 tries, until it holds.
    private func requestStarFocus() async {
        for attempt in 0..<10 {
            try? await Task.sleep(nanoseconds: attempt == 0 ? 32_000_000 : 50_000_000)
            guard !Task.isCancelled, isVisible else { return }
            if starFocused { return }
            starFocused = true
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    /// Android `DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT)` in the system zone.
    private static func timeText(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }
}

/// No system focus lift: the star draws its own focused fill (Android IconButton focusedScale 1f).
private struct StarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// Android theme values not in `LiveTVGlassTokens` (WHITE theme, Android's default `ThemeAccess.kt:32`).
private enum Metrics {
    static let spacingXXL: CGFloat = 64          // Android SpacingTokens.kt:67 xxl 32dp
    static let radiusSM: CGFloat = 16            // Android ShapeTokens.kt:49 sm 8dp
    static let progressRadius: CGFloat = 4       // Android LiveTvPlayerOverlay.kt:330 2dp
    static let logoSize: CGFloat = 72            // Android LiveTvPlayerOverlay.kt:659 36dp
    /// tv-material3 IconButton default 40dp and Icon default 24dp (`:622-653` sets neither).
    static let starButtonSize: CGFloat = 80
    static let starIconSize: CGFloat = 48
    static let actionIconSize: CGFloat = 36      // Android LiveTvPlayerOverlay.kt:581 18dp
    static let iconOnlySize: CGFloat = 40        // Android LiveTvPlayerOverlay.kt:616 20dp
    static let titleMedium = Font.system(size: 32, weight: .medium)   // Android Type.kt:95-101 titleMedium 16sp
    /// Type.kt defines no headlineSmall: tv-material3's default, 24sp normal.
    static let headlineSmall = Font.system(size: 48, weight: .regular)
    static let labelMedium = Font.system(size: 24, weight: .medium)   // Android Type.kt:137-143 labelMedium 12sp
    static let textPrimary = Color.white                                // Android Color.kt:131 white
    static let textSecondary = Color(red: 0xB3 / 255.0, green: 0xB3 / 255.0, blue: 0xB3 / 255.0) // Color.kt:132 neutral400
    static let textTertiary = Color(red: 0x80 / 255.0, green: 0x80 / 255.0, blue: 0x80 / 255.0)  // Color.kt:133 neutral600
    static let primary = Color(red: 0x9E / 255.0, green: 0x9E / 255.0, blue: 0x9E / 255.0)       // Color.kt:123 neutral500
    static let secondary = Color(red: 0xF5 / 255.0, green: 0xF5 / 255.0, blue: 0xF5 / 255.0)     // ThemeColors.kt:85 neutral100
    static let backgroundCard = Color(red: 0x22 / 255.0, green: 0x22 / 255.0, blue: 0x22 / 255.0) // ThemeColors.kt:91 neutral850
    static let surfaceVariant = Color(red: 0x2D / 255.0, green: 0x2D / 255.0, blue: 0x2D / 255.0) // ThemeColors.kt:20 neutral800
}

/// 2.4 T9: the player's record menu (Android `P/PlayerScreen.kt`'s `LiveTvRecordMenuDialog`), centred in the side panel
/// slot. The panel and the centre's menu close together: the menu closing (Back on it, or done) closes the panel, and
/// the panel closing (the player's Back fallback, the player's dismissal) closes the menu, so the centre never keeps
/// a menu the glass screen would find on its return.
struct LiveTVGlassPlayerRecordPanel: View {
    @ObservedObject var viewModel: PlayerViewModel
    @ObservedObject private var recording = LiveTVGlassRecordingCenter.shared

    var body: some View {
        ZStack {
            Color.black.opacity(0.5)
            LiveTVGlassRecordMenuDialog(centre: recording)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onChange(of: recording.recordMenu == nil, initial: true) { _, closed in
            guard closed, viewModel.sidePanel == .liveTVGlassRecord else { return }
            viewModel.closeSidePanel()
        }
        .onDisappear { recording.closeRecordMenu() }
    }
}
