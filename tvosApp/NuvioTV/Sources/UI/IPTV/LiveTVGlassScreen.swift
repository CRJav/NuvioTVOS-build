import SwiftUI
import Combine
import UIKit

/// The glass Live TV screen (generation 2), Android LiveTvGlassScreen.kt: the live picture slot, the
/// scrim, then the panels (top row, message line, programme box, guide panel, empty states).
/// Reads `LiveTVGlassModel`; the dropdown and search panels are `LiveTVGlassPanels.swift`; the
/// programme grid is `LiveTVGlassGuide.swift`; the live preview is `LiveTVGlassPreview.swift`; the channel
/// menu (2.2) is `LiveTVGlassMenu.swift`, drawn over everything, as are the group, folder and Recently
/// Watched menus; the PIN dialogs (2.2 T4, `LiveTVGlassLocks.swift`) are modal over all of them.
struct LiveTVGlassScreen: View {
    let profileID: String
    let isActive: Bool
    let loadedCache: IPTVLiveView.LoadedCache
    let onPlay: (URL, NuvioMeta, [String: String], [IPTVProgramme]) -> Void
    /// Opens Multiview (2.4 T3, the channel menu's "Add to Multiview"); nil hides the row.
    let onOpenMultiview: ((IPTVMultiviewLaunchContext) -> Void)?
    /// The host is the sidebar shell (`groupedCollectionTabs`), whose own top safe area (about 118 pt on build 95)
    /// sits below the screen's: the panels then measure from the screen's safe top (2.2 T11, D89).
    let sidebarShell: Bool
    /// Streaming Home is active: a focus claim is checked and repeated (`confirmLanding`, 2.4 T85).
    let streamingHome: Bool
    @Environment(\.scenePhase) private var scenePhase
    /// The tab's isEnabled (tvOS 27.2 sidebar, NuvioTVApp.swift:6251-6258), forwarded into the guide's hosting
    /// controller, which the environment does not cross (2.2 T10).
    @Environment(\.isEnabled) private var inheritedEnabled

    @StateObject private var model: LiveTVGlassModel
    /// Tells this screen from a rebuilt one that shares its model (2.6 T7).
    @State private var screenID = UUID()
    @StateObject private var preview = LiveTVGlassPreview()
    /// The stream probe and quality samples (2.2 T7, `LiveTVGlassProbe.swift`).
    @StateObject private var streamProbe: LiveTVGlassProbe
    /// The Multiview corner window (2.4 T5, `LiveTVGlassMultiviewCorner.swift`), drawn over the guide while it holds a session.
    @ObservedObject private var multiviewCorner = LiveTVGlassMultiviewCorner.shared
    /// The record flows (2.4 T8/T9, `LiveTVGlassRecording.swift`): the channel menu's "Start Recording ›" and its host.
    @ObservedObject private var recording = LiveTVGlassRecordingCenter.shared

    /// Android LiveTvGlassPanel minus NFL; only one is ever open (LiveTvGlassScreen.kt:677).
    enum Panel {
        case none, dropdown, search
    }

    private enum Field: Hashable {
        case dropdown, favorites, recent, probe, search, addProvider
        case channel(String)
        /// A row's "⋯" (2.2).
        case options(String)
    }

    /// The open channel menu (2.2, `LiveTVGlassMenu.swift`) and what opened it.
    private struct ChannelMenuTarget {
        let channel: IPTVBaseChannel
        /// The guide field that opened it; nil for a search result (the search panel restores its own focus).
        let opener: Field?
        /// The opener's row index, for the focus when its row is gone after the menu.
        let rowIndex: Int?
        let showsRemoveRecent: Bool
    }

    /// The open group, folder or Recently Watched menu (2.2 T4) and its heading when it opened.
    private struct ListMenuTarget {
        let kind: LiveTVGlassListMenuKind
        let title: String
    }

    /// The open lock dialog: the PIN prompt, or the set-PIN dialog when no PIN is set (2.2 T4).
    private struct LockPrompt {
        let action: LiveTVGlassLockAction
        let subtitle: String
        let setsPin: Bool
    }

    /// What held Select opens: the channel menu, or a group, folder, Recently Watched or provider menu.
    private enum HeldSelectTarget {
        case channel(IPTVIndexedChannel, opener: Field?)
        case list(LiveTVGlassListMenuKind)
    }

    private struct TopFocusKey: Equatable {
        let selection: LiveTVGlassModel.Selection?
        let channelsEmpty: Bool
        let hasProvider: Bool
        let panel: Panel
    }

    /// What a guide entry is keyed on (Android's LaunchedEffect keys at LiveTvGlassGuide.kt:218-221).
    private struct GuideEntryKey: Equatable {
        let selection: LiveTVGlassModel.Selection?
        let channelsEmpty: Bool
    }

    /// Scroll the guide to a row, then focus `focus` on the next runloop.
    private struct GuideScrollRequest: Equatable {
        let channelID: String
        let focus: Field
        /// `.top` pages the row to the top; nil scrolls it just into view (a one-row Up, 2.2.1 T24).
        let anchor: UnitPoint?
        /// 2.4 T85: set on a repeated claim only: the key count it was made under; a key since then voids its focus.
        var keysAtClaim: Int? = nil
    }

    private typealias T = LiveTVGlassTokens

    @State private var panel: Panel = .none
    /// One-line message under the top row (Android LiveTvGlassMessages): playback-resolve errors.
    @State private var messageText: String?
    /// "Add a provider" opens Settings > Live TV over the screen (2.2.1 T5; Android opens its Settings screen).
    @State private var showingSettings = false
    /// The last folder label, kept while Favorites or Recent is shown (Android LiveTvGlassScreen.kt:725-730).
    @State private var lastFolderLabel: String?
    @State private var focusedChannelID: String?
    @FocusState private var focusedField: Field?
    /// The guide's shared time cursor, window and detail; reset to now on each guide entry.
    @State private var guideCursor = LiveTVGlassGuideCursor.atNow(Date())
    /// The archived programme whose "Play from start" dialog is open (2.2 T9).
    @State private var catchupDetail: LiveTVGlassGuideCursor.Detail?
    @State private var guideScrollRequest: GuideScrollRequest?
    /// The played channel to focus on the next guide entry (set in `playChannel`, consumed on entry; T8's return).
    @State private var restoreChannelID: String?
    /// Android entryGate (LiveTvGlassGuide.kt:240-247): the first guide of a visit, and whether the viewer chose.
    @State private var firstGuideOfVisit = true
    @State private var viewerChoseGuide = false
    @State private var enteredGuideKey: GuideEntryKey?
    /// 2.4 T78: the open check that a focus claim landed (`confirmLanding`); nil once it landed or gave up.
    @State private var landingTask: Task<Void, Never>?
    /// 2.4 T85: `LiveTVGlassEntryKeys.count` at the claim `landingTask` checks; another count means the viewer pressed.
    @State private var landingKeys = 0
    /// 2.4 T78: a field of this screen had focus in this visit, so focus in the top bar later is the viewer's own move.
    @State private var screenHadFocus = false
    /// 2.4 T78: the guide arrived while the viewer was in the top bar; the entry runs when he comes back down.
    @State private var guideEntryWaits = false
    /// The 1 s focus debounce before a preview starts.
    @State private var previewDebounce: Task<Void, Never>?
    /// "Preview before full screen" (2.2.1 T7): the channel a press last previewed; the probe's end keeps it.
    @State private var previewFirstTargetID: String?
    /// The resolve of a channel being played (IPTVLiveView's addon/stalker play tasks).
    @State private var playTask: Task<Void, Never>?
    /// IPTVLiveView's externalFullscreenReturnChannelID: the channel fullscreen returns to.
    @State private var fullscreenReturnChannelID: String?
    /// Start on the last channel's play in flight (2.2.1 T7): its folder is the player's channel list.
    @State private var startLastPlay: LiveTVGlassModel.StartLastPlay?
    @State private var channelMenu: ChannelMenuTarget?
    /// The channel menu whose "Start Recording ›" opened the record menu: focus returns to its opener when that closes.
    @State private var recordMenuOpener: ChannelMenuTarget?
    /// The held Select that opened the menu is still down: the menu ignores Select until it ends (Android key gate).
    @State private var menuHoldDown = false
    /// The search panel's focused result, for held Select.
    @State private var searchFocusedItem: IPTVIndexedChannel?
    /// 2.4 T66 (review 12, 3): bumped for each Up in the search panel; the panel moves its focus one step.
    @State private var searchUpMoves = 0
    @State private var listMenu: ListMenuTarget?
    @State private var lockPrompt: LockPrompt?
    /// The dropdown's focused folder or group row's menu, for held Select.
    @State private var dropdownFocusedMenu: LiveTVGlassListMenuKind?
    /// 2.4 T99: the test link that opens a channel, until that channel's player or Multiview opens. nil with Test Mode off.
    @State private var testChannelLink: (request: UUID, channelID: String)?

    // Copied from IPTVLiveView.swift:275
    private let guideClock = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    init(
        profileID: String,
        isActive: Bool,
        loadedCache: IPTVLiveView.LoadedCache,
        onPlay: @escaping (URL, NuvioMeta, [String: String], [IPTVProgramme]) -> Void,
        onOpenMultiview: ((IPTVMultiviewLaunchContext) -> Void)? = nil,
        sidebarShell: Bool = false,
        streamingHome: Bool
    ) {
        self.profileID = profileID
        self.streamingHome = streamingHome
        self.sidebarShell = sidebarShell
        self.isActive = isActive
        self.loadedCache = loadedCache
        self.onPlay = onPlay
        self.onOpenMultiview = onOpenMultiview
        _model = StateObject(wrappedValue: LiveTVGlassModel.forScreen(profileID: profileID, loadedCache: loadedCache))
        _streamProbe = StateObject(wrappedValue: LiveTVGlassProbe(profileID: profileID))
        // A tab change rebuilds this screen (2.2.1 T25): the first guide focuses this profile's last channel.
        _restoreChannelID = State(initialValue: LiveTVGlassModel.rememberedChannelID(profileID: profileID))
    }

    var body: some View {
        layers
            .onAppear {
                LiveTVGlassLiveTrace.start() // 2.4 T29 (F2): the glass live trace
                // 2.4 T5: a rebuilt screen with the corner window showing focuses the session's first channel.
                applyCornerReturnFocus()
                model.screenAppeared(screenID)
                syncActive()
                if isActive { beginVisit() }
                syncPreview()
                syncMultiviewChannelSource()
                // 2.4 T7: the saved recording auto-delete rule, at most every 6 h (Android `LiveTvScreen.kt:222`).
                let nowEpochMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
                Task { await LiveTVGlassDvrLoginCenter.shared.applyAutoDeleteIfDue(profileID: profileID, nowEpochMs: nowEpochMs) }
                // 2.4 T9: which sources the saved login records (Android observeRecordableProviderIds).
                recording.refreshRecordable(profileID: profileID)
            }
            .onChange(of: isActive) { _, active in
                // Leaving Live TV stops a running probe (no message) and closes the programme and catch-up dialogs.
                if !active {
                    cancelLanding()
                    streamProbe.stop()
                    guideCursor.detail = nil
                    catchupDetail = nil
                    // 2.4 T9: and this screen's record menu (the player's opens only after this).
                    if recordMenuOpener != nil { recording.closeRecordMenu() }
                }
                syncActive()
                if active { beginVisit() }
                syncPreview()
                // A claim made while the tab was hidden or disabled is dropped (2.2.1 T22).
                if active { scheduleFocusReclaim() }
            }
            .onChange(of: scenePhase) { old, phase in
                if old == .active, isActive { logLeave() } // 2.4 T78
                // Android onPause: the probe stops with the paused message.
                if phase != .active { streamProbe.stop(paused: true) }
                if phase != .active { cancelLanding() }
                syncActive()
                syncPreview()
                if phase == .active { scheduleFocusReclaim() }
            }
            // The lock (reminder prompt, overlays: NuvioTVApp shouldDisableHomeContent) lifting re-enables the
            // tab; focus dropped meanwhile is claimed again (2.2.1 T22).
            .onChange(of: inheritedEnabled) { _, enabled in
                if enabled { scheduleFocusReclaim() } else { cancelLanding() }
            }
            .onDisappear {
                cancelLanding()
                streamProbe.stop()
                // 2.2.2 T1 (3-7 b): a tab change rebuilds this screen without onChange(isActive), so the preview's
                // engine is released here. Only the stop is copied from IPTVLiveView.swift:866: its full-screen
                // early return and discardReturn() are not needed, as a handed-off preview holds no controller
                // (C0008) and the store discards an unadopted return after 2 s (root code review 1 R1-5).
                previewDebounce?.cancel()
                previewDebounce = nil
                preview.stop(release: true)
                // 2.3 T2 (R1-7): a resolve still waiting stops here (its guards call watchCancelled), so it cannot
                // open the player over another tab; a task that reached play() has already handed off (C0021).
                playTask?.cancel()
                playTask = nil
                // 2.6 T7: the model outlives this screen while Sports reads it.
                model.screenDisappeared(screenID)
            }
            // Back (Android liveTvGlassBackAction, LiveTvGlassLayout.kt:86-95): an overlay's own handler fires
            // first; this is the fallback when focus is not inside it (`screenBackAction`).
            .onExitCommand(perform: screenBackAction)
            // As IPTVLiveView.swift:849-851.
            .onReceive(IPTVLivePreviewHandoffStore.shared.$returnGeneration) { _ in
                resumePreviewAfterFullscreenReturnIfNeeded()
            }
            // 2.4 T5 (Android LiveTvGlassScreen.kt:97-98, :145-148): no probe and no preview while the Multiview corner
            // window shows (its tiles are the open streams); on its arrival the guide focuses the session's first channel
            // (Android LiveTvViewModel.kt:2614-2640). Its end resumes the preview where it ends (Back), not here: a
            // full-screen play or a restore ends it too.
            .onChange(of: cornerShowing) { _, showing in
                guard showing else { return }
                streamProbe.stop()
                previewDebounce?.cancel()
                previewDebounce = nil
                preview.stop(release: true)
                applyCornerReturnFocus()
            }
            // Android LiveTvScreen.kt:322-324: Multiview's picker reads the guide's model and folder (2.4 T3).
            .onChange(of: model.channels) { _, _ in
                syncMultiviewChannelSource()
            }
            // 2.4 T9: the recordable set is re-read when the listed providers change, not on every folder change
            // (each read may decode an M3U provider's cached lineup).
            .onChange(of: Set(model.channels.map { $0.channel.sourceID })) { _, _ in
                recording.refreshRecordable(profileID: profileID)
            }
            // 2.4 T9: the record menu opened from the channel menu closing returns focus to that menu's opener.
            .onChange(of: recording.recordMenu == nil) { _, closed in
                guard closed, let target = recordMenuOpener else { return }
                recordMenuOpener = nil
                guard isActive else { return }
                restoreFocus(after: target)
            }
            .onChange(of: focusedChannelID) { _, id in
                model.rememberFocusedChannel(id)
                schedulePreviewForFocus(id)
            }
            // Home's Live TV row (NuvioTVApp openLiveTVChannelFromHome): the model reads and clears the
            // pending id; play it as IPTVLiveView.swift:3742-3747 does (2.1 T9).
            .onChange(of: model.autoTuneChannelID, initial: true) { _, id in
                guard let id else { return }
                model.clearAutoTune()
                let reminders = LiveTVGlassReminderCenter.shared
                guard let channel = model.preparedLineup.channel(matchingID: id) else {
                    reminders.watchFailed(channelID: id)
                    return
                }
                // A reminder's Watch never plays a locked-out channel (Android isChannelLocked); Home's row is unchanged.
                if reminders.pendingWatch?.channelID == channel.id, model.isChannelLockedOut(channel) {
                    reminders.watchFailed(channelID: channel.id)
                    return
                }
                playChannel(IPTVIndexedChannel(number: 0, channel: channel), list: [])
            }
            // Start on the last channel (2.2.1 T7): full screen without changing the selection; preview released first.
            .onChange(of: model.startLastPlay) { _, play in
                guard let play else { return }
                model.clearStartLastPlay()
                startLastPlay = play
                playChannel(IPTVIndexedChannel(number: 0, channel: play.channel), list: [])
            }
            .onReceive(LiveTVGlassStartLast.shared.startRequested) { _ in
                guard isActive else { return }
                model.consumeStartLastIfReady()
            }
            // The reminder pop-up's Watch while Live TV is already shown (2.2 T8): its pending id is set and the
            // tab does not change, so consume it here; otherwise `setActive(true)` consumes it.
            .onReceive(LiveTVGlassReminderCenter.shared.watchRequested) { _ in
                guard isActive else { return }
                model.consumePendingAutoTuneIfNeeded()
            }
            // Copied from IPTVLiveView.swift:836-845 (guide clock), minus sidebar items.
            .onReceive(guideClock) { now in
                guard isActive, scenePhase == .active else { return }
                model.tick(now: now)
            }
            .onChange(of: currentFolderLabel, initial: true) { _, label in
                if let label { lastFolderLabel = label }
            }
            .onChange(of: focusedField) { _, field in
                switch field {
                case .channel(let id)?, .options(let id)?:
                    focusedChannelID = id
                default:
                    break
                }
                if field != nil {
                    screenHadFocus = true
                    if guideEntryWaits, panel == .none { enterGuide() } // 2.4 T78
                }
            }
            .onChange(of: topFocusKey, initial: true) { _, _ in focusTopControlIfNoGuide() }
            .onChange(of: guideEntryKey) { _, key in
                if key.channelsEmpty {
                    enteredGuideKey = nil
                    guideEntryWaits = false
                    return
                }
                guard key != enteredGuideKey, key.selection != nil, panel == .none else { return }
                // 2.4 T78: a late guide does not pull a viewer who went to the top bar back out of it.
                // 2.4 T85 (review 13, 3): only with Streaming Home on; off, it enters as in build 104.
                if streamingHome, LiveTVGlassEntryLanding.arrivalWaits(
                    focusInTopBar: TVTopBarAlongBarHold.isFocusInBar,
                    screenHadFocus: screenHadFocus,
                    claimOpen: landingTask != nil && landingKeys == LiveTVGlassEntryKeys.count
                ) {
                    guideEntryWaits = true
                    return
                }
                enterGuide()
            }
            // 2.4 T51: Down or Select out of the top bar after a move along it; the entry claims stood down.
            .onReceive(TVTopBarAlongBarHold.released) { _ in claimEntryFocusAfterTopBar() }
            // 2.4 T56 (device check 4 fault 1), T67: Down, Select or a swipe down on the tab with no channels.
            .onReceive(TVTopBarAlongBarHold.entryPressed) { _ in claimEntryFocusOnHeldPress() }
            .fullScreenCover(isPresented: $showingSettings) {
                LiveTVGlassSettingsPage(
                    accentColor: SettingsAccent.color(
                        for: ProfileSettings.store(for: profileID).string(forKey: SettingsKey.theme)
                            ?? SettingsAccent.white.rawValue
                    ),
                    profileID: profileID
                )
                .defaultAppStorage(ProfileSettings.store(for: profileID))
                .modifier(ClearPresentationBackgroundIfAvailable())
            }
    }

    // MARK: - Layers (Android LiveTvGlassScreen.kt:462-625)

    private var layers: some View {
        ZStack {
            // Layer 1: the live picture (Android LiveTvGlassScreen.kt:462-625).
            Color.black
                .ignoresSafeArea()
            LiveTVGlassPreviewSurface(preview: preview)
                .ignoresSafeArea()
            // Layer 2: the scrim (Android LiveTvGlassTokens.kt:76-90).
            T.videoScrim
                .ignoresSafeArea()
            // Layer 3: the panels; keeps the top safe area only (the top bar's); in the sidebar shell the
            // screen's safe top instead of the shell's (2.2 T11, D89).
            GeometryReader { geo in
                panelLayer(size: geo.size)
            }
            .padding(.top, sidebarShell ? T.screenSafeTop : 0)
            .ignoresSafeArea(edges: panelLayerIgnoredEdges)
            // Layer 4 (2.4 T5): the Multiview corner window, display only (Android LiveTvScreen.kt:705-790).
            if let cornerController = multiviewCorner.controller {
                LiveTVGlassMultiviewCornerWindow(controller: cornerController)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .background(
            // Held Select opens the channel menu (2.2; Android onLongPress, LiveTvGlassGuide.kt:397-405).
            LiveTVGlassHeldSelectInstaller(
                shouldBegin: { heldSelectTarget() != nil },
                onBegan: { openHeldSelectMenu() },
                onEnded: {
                    // After this press's own events, so a release that reaches a menu row is still ignored.
                    DispatchQueue.main.async { menuHoldDown = false }
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .background(
            // 2.4 T99: Test Mode's links and focus name; off, neither does anything.
            TestModeLinkDriver(
                ready: testLinkReady,
                closeCover: { showingSettings = false },
                consume: { consumeTestLink() }
            )
            .testModeFocus(testFocus)
        )
    }

    private var panelLayerIgnoredEdges: Edge.Set {
        sidebarShell ? .all : [.horizontal, .bottom]
    }

    /// Android LiveTvGlassScreen.kt:484-492: topInset is the header case (spacing xl).
    private func panelLayer(size: CGSize) -> some View {
        let topInset = T.spacingXL
        let belowTopRow = topInset + T.topRowHeight + T.layerGap
        let guideChrome = T.guideTimeBarHeight + T.spacingSM * 2 + T.spacingXS
        let rowSlot = T.guideRowHeight + T.spacingXXS
        let available = size.height - topInset - T.guideTopReserve - T.screenInset - guideChrome
        let rowCount = Self.visibleRowCount(available: available, rowSlot: rowSlot)
        let guideHeight = guideChrome + rowSlot * CGFloat(rowCount)
        return ZStack(alignment: .topLeading) {
            // 2.2 T10: Left is the guide's (LiveTVGlassGuideFocusBoundary); Up too (2.2.1 T24, fallback to the rows host).
            LiveTVGlassGuideFocusBoundary(
                consumesLeft: { guideConsumesLeft },
                onLeft: { guideLeft() },
                onUp: { guideUp() },
                consumesTopRow: { topRowTakesKeys }, // 2.2.2 T2
                onTopRow: { topRowMove($0) } // 2.2.2 T2
            ) {
                ZStack(alignment: .topLeading) {
                    topRow
                        .padding(.horizontal, T.screenInset)
                        .padding(.top, topInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    messageSlot
                        .frame(width: size.width * T.messageWidthFraction, alignment: .leading)
                        .padding(.leading, T.screenInset)
                        .padding(.top, belowTopRow)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    programmeBoxSlot(width: size.width * T.programmeBoxWidthFraction)
                        .padding(.trailing, T.screenInset)
                        .padding(.top, belowTopRow)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    // 2.2.1 T10: the boundary tells a guide row from the top row by this host. 2.2.1 T24: it consumes
                    // Up in the rows (Android LiveTvGlassGuide.kt:831-838): the first press runs `guideUp`, repeats are fastScroll.
                    LiveTVGlassGuideRows(consumesUp: { guideConsumesLeft }, onUp: { guideUp() }) {
                        guideOrEmptyState(size: size, guideHeight: guideHeight, rowCount: rowCount)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            // The environment does not cross this host either (C0012).
                            .disabled(!inheritedEnabled || panel != .none || menuOrLockOpen)
                            .onExitCommand(perform: screenBackAction)
                            .ignoresSafeArea()
                    }
                }
                // The environment does not cross the hosting controller: isEnabled and Back are applied again here.
                .disabled(!inheritedEnabled || panel != .none || menuOrLockOpen)
                .onExitCommand(perform: screenBackAction)
                .ignoresSafeArea()
            }
            .frame(width: size.width, height: size.height)
            // An open panel is modal (Android's Dialog): nothing under it takes focus.
            .disabled(panel != .none || menuOrLockOpen)
            panelOverlay(size: size, top: belowTopRow)
                .disabled(menuOrLockOpen)
            channelMenuOverlay
                .disabled(lockPrompt != nil)
            listMenuOverlay
                .disabled(lockPrompt != nil)
            programmeDialogOverlay
                .disabled(lockPrompt != nil)
            catchupDialogOverlay
                .disabled(lockPrompt != nil)
            recordingOverlay
                .disabled(lockPrompt != nil)
            lockOverlay
        }
    }

    /// A menu, the programme or catch-up dialog or a lock dialog is open over the layers and panels.
    private var menuOrLockOpen: Bool {
        channelMenu != nil || listMenu != nil || lockPrompt != nil || programmeDialogChannel != nil
            || catchupDialogItem != nil || recordingHostShown
    }

    /// The record menu or the programme flow's duplicate question is up (2.4 T9). Only while Live TV is shown: the
    /// player's own record menu (its side panel) is the same centre state and is never drawn here.
    private var recordingHostShown: Bool {
        isActive && (recording.recordMenu != nil || recording.programme?.duplicate != nil)
    }

    /// The record menu and the programme flow's duplicate question, centred over everything like the programme dialog.
    @ViewBuilder
    private var recordingOverlay: some View {
        if recordingHostShown {
            LiveTVGlassRecordingHost(centre: recording)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Channel menu (2.2; Android LiveTvChannelMenu.kt, LiveTvViewModel.kt openChannelMenu)

    /// Android LiveTvGlassMenuPanel TopStart (:186-190): at the screen inset, over everything.
    @ViewBuilder
    private var channelMenuOverlay: some View {
        if let target = channelMenu {
            LiveTVGlassChannelMenu(
                model: model,
                channel: target.channel,
                showsRemoveRecent: target.showsRemoveRecent,
                acceptsSelect: !menuHoldDown,
                onClose: { closeChannelMenu() },
                onAddToMultiview: onOpenMultiview == nil ? nil : { addToMultiview(target.channel) },
                onStartRecording: startRecordingAction(target)
            )
            .id(target.channel.id)
            .padding(.leading, T.screenInset)
            .padding(.top, T.screenInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// What held Select would open a menu for: a focused row cell or "⋯", or a focused search result (the
    /// channel menu); the Recent pill (2.2 T4; Android LiveTvGlassScreen.kt:817-822); a focused dropdown folder
    /// or group row (Android LiveTvGlassRows.kt:89-92). The Favorites pill has none (Android :797-803).
    private func heldSelectTarget() -> HeldSelectTarget? {
        guard isActive, scenePhase == .active, !menuOrLockOpen else { return nil }
        // 2.4 T67: a Select held from the top bar only enters the screen; its hold opens no menu here.
        guard !TVTopBarAlongBarHold.entryPressIsDown else { return nil }
        switch panel {
        case .none:
            switch focusedField {
            case .channel(let id)?, .options(let id)?:
                guard let item = model.channels.first(where: { $0.id == id }) else { return nil }
                return .channel(item, opener: focusedField)
            case .recent?:
                return .list(.recent)
            default:
                return nil
            }
        case .search:
            guard let item = searchFocusedItem else { return nil }
            return .channel(item, opener: nil)
        case .dropdown:
            return dropdownFocusedMenu.map { HeldSelectTarget.list($0) }
        }
    }

    private func openHeldSelectMenu() {
        guard let target = heldSelectTarget() else { return }
        menuHoldDown = true
        switch target {
        case .channel(let item, let opener):
            openChannelMenu(item, opener: opener)
        case .list(let kind):
            openListMenu(kind)
        }
    }

    /// Opens the menu; from a guide row it offers "Remove from Recently Watched" while Recent is shown.
    private func openChannelMenu(_ item: IPTVIndexedChannel, opener: Field?) {
        guard channelMenu == nil else { return }
        channelMenu = ChannelMenuTarget(
            channel: item.channel,
            opener: opener,
            rowIndex: opener == nil ? nil : model.channels.firstIndex(where: { $0.id == item.id }),
            showsRemoveRecent: opener != nil && model.selection == .recent
        )
    }

    /// Focus returns to the opener; when its row is gone (hidden, out of Recent, Favorites or the group),
    /// to the row now at its index (the last row past the end), else the top control.
    private func closeChannelMenu() {
        guard let target = channelMenu else { return }
        channelMenu = nil
        restoreFocus(after: target)
    }

    /// `closeChannelMenu`'s focus return, also used when the record menu it opened closes (2.4 T9).
    private func restoreFocus(after target: ChannelMenuTarget) {
        guard let opener = target.opener else { return }
        DispatchQueue.main.async {
            let rows = model.channels
            if let id = Self.channelID(of: opener), rows.contains(where: { $0.id == id }) {
                focusedField = opener
            } else if let index = target.rowIndex, !rows.isEmpty {
                focusedField = .channel(rows[min(index, rows.count - 1)].id)
            } else {
                focusedField = topControlField
            }
        }
    }

    /// The menu's "Start Recording ›" (2.4 T9; Android LiveTvScreen.kt:561-571): only on a recordable channel and not
    /// from filler (opened from a guide row with no programme in the visible window; a search result is never filler).
    /// Closes the menu, then opens the record menu with the programme on now.
    private func startRecordingAction(_ target: ChannelMenuTarget) -> (() -> Void)? {
        let channel = target.channel
        guard recording.canRecord(sourceID: channel.sourceID, profileID: profileID) else { return nil }
        let fromFiller = target.opener != nil && model.programmes(for: channel, in: guideCursor.window).isEmpty
        guard !fromFiller else { return nil }
        return {
            let now = Date()
            let current = model.programmes(for: channel).first { $0.start <= now && now < $0.end }
            closeChannelMenu()
            recordMenuOpener = target
            recording.open(.recordMenu, channel: channel, programme: current, profileID: profileID)
        }
    }

    /// The menu's "Add to Multiview" (2.4 T3; Android LiveTvViewModel.kt:2535-2596). A live session (T5's corner)
    /// selects the channel's tile or adds one; otherwise the resolved stream is staged and Multiview opens with it.
    /// The guide preview stops before a tile opens (Android LiveTvChannelMenu.kt:88-90); the tile's own open waits
    /// the settle clock (the controller's scheduleOpen).
    /// 2.6.1 T5: before anything stops, the provider is asked for a free connection, beside the address.
    /// `mayOpen`: a test link's last word before anything opens (2.4 T103); a viewer's own choice always may.
    private func addToMultiview(_ channel: IPTVBaseChannel, mayOpen: @escaping @MainActor () -> Bool = { true }) {
        if let session = LiveTVGlassMultiviewController.current, let tileID = session.existingTileID(for: channel) {
            stopPreviewForMultiview()
            session.select(tileID)
            closeChannelMenu()
            messageText = nil
            // 2.4 T5: restore from the corner
            restoreMultiviewFromCorner(session)
            return
        }
        let model = self.model
        let name = model.displayName(channel)
        // The tiles and the picker resolve through the guide's model.
        configureLivePlaybackBridge(currentChannelID: channel.id)
        let sourceID = channel.sourceID
        let profileID = self.profileID
        playTask?.cancel()
        playTask = Task { @MainActor in
            async let count = LiveTVGlassFreeConnection.count(sourceID: sourceID, profileID: profileID)
            let stream = await IPTVLivePlaybackBridge.shared.resolve(channel: channel, backupIndex: 0, addonAttempt: 0)
            guard !Task.isCancelled else { return }
            guard let stream else {
                closeChannelMenu()
                messageText = L10n.format("multiview_could_not_open", fallback: "Could not open %1$s", name)
                return
            }
            // A full Multiview opens nothing, so it is not asked: it says so itself below.
            let tileCount = LiveTVGlassMultiviewController.current?.state.tileIDs.count ?? 0
            if tileCount < LiveTVGlassMultiviewLayout.maxTiles {
                let first = await count
                let hasFreeConnection = await LiveTVGlassFreeConnection.mayOpenOneMore(
                    sourceID: sourceID, profileID: profileID, first: first,
                    own: {
                        var own = LiveTVGlassMultiviewController.current?.ownStreams(sourceID: sourceID) ?? .init()
                        if preview.connectedSourceID == sourceID { own.ending += 1 }
                        return own
                    }
                )
                guard !Task.isCancelled else { return }
                guard hasFreeConnection else {
                    closeChannelMenu()
                    messageText = LiveTVGlassFreeConnection.refusal(providerName: channel.sourceName)
                    return
                }
            }
            guard mayOpen() else { return } // no await from here to the opening
            if let session = LiveTVGlassMultiviewController.current {
                stopPreviewForMultiview()
                guard session.add(stream) != nil else {
                    closeChannelMenu()
                    messageText = L10n.string("multiview_full", fallback: "Multiview holds up to 6 channels")
                    return
                }
                closeChannelMenu() // Android :2586: the menu closes after the add too
                messageText = nil
                // 2.4 T5: restore from the corner
                restoreMultiviewFromCorner(session)
                return
            }
            guard isActive, UIApplication.shared.applicationState == .active else { return }
            // Android's resolve records Recently Watched.
            model.recordRecent(channelID: channel.id)
            stopPreviewForMultiview()
            closeChannelMenu()
            LiveTVGlassMultiviewController.stageLockCheck { model.isChannelLockedOut($0) }
            LiveTVGlassMultiviewController.stageInitialStream(stream)
            onOpenMultiview?(IPTVMultiviewLaunchContext(initialChannel: channel))
            if onOpenMultiview != nil { testChannelOpened(channel.id) } // 2.4 T99
        }
    }

    /// 2.4 T5 (Android LiveTvViewModel.kt:2556, :2592 `restoreFullScreen`): when `session` is the corner window's, the
    /// corner closes without releasing and the same controller opens full screen again (the next Multiview screen
    /// takes it, `LiveTVGlassMultiviewCorner.takeForRestore`).
    private func restoreMultiviewFromCorner(_ session: LiveTVGlassMultiviewController) {
        let corner = multiviewCorner
        guard corner.controller === session else { return }
        let origin = session.sessionOrigin
        guard corner.beginRestore() else { return }
        onOpenMultiview?(IPTVMultiviewLaunchContext(initialChannel: origin))
    }

    /// 2.4 T5: the corner window is showing (`LiveTVGlassMultiviewCorner`).
    private var cornerShowing: Bool {
        multiviewCorner.isShowing
    }

    /// 2.4 T5 (Android LiveTvViewModel.kt:2614-2640 `applyMultiviewReturnFocus`): with the corner window showing, the
    /// next guide entry (`enterGuide`) focuses the session's first channel.
    private func applyCornerReturnFocus() {
        guard let origin = multiviewCorner.controller?.sessionOrigin else { return }
        restoreChannelID = origin.id
    }

    /// 2.4 T5 (Android LiveTvViewModel.kt:2605-2609 `endMultiviewFromCorner`): Back with the corner window showing ends
    /// Multiview (every tile released through the controller, settle clock noted); focus on the session's first channel.
    private func endMultiviewFromCorner() {
        let origin = multiviewCorner.endFromCorner()
        if let origin, model.channels.contains(where: { $0.id == origin.id }) {
            guideScrollRequest = GuideScrollRequest(channelID: origin.id, focus: .channel(origin.id), anchor: .top)
        }
        syncPreview()
    }

    /// Stops the guide preview as playChannel does; `preview.stop` notes the settle clock.
    private func stopPreviewForMultiview() {
        streamProbe.stop()
        previewDebounce?.cancel()
        previewDebounce = nil
        IPTVLivePreviewHandoffStore.shared.discard()
        preview.stop(release: true)
    }

    /// Android LiveTvScreen.kt:322-324: Multiview's picker reads the guide's model and its shown folder.
    private func syncMultiviewChannelSource() {
        let source = LiveTVGlassMultiviewChannelSource.shared
        source.register(model: model, profileID: profileID)
        source.setFolder(model.channels.map(\.channel))
    }

    private static func channelID(of field: Field) -> String? {
        switch field {
        case .channel(let id), .options(let id):
            return id
        default:
            return nil
        }
    }

    // MARK: - Group, folder and Recently Watched menus (2.2 T4; Android LiveTvChannelMenu.kt:465-615)

    /// Drawn where the channel menu is (Android's menus open over the dropdown, which stays open).
    @ViewBuilder
    private var listMenuOverlay: some View {
        if let target = listMenu {
            Group {
                switch target.kind {
                case .provider(let sourceID):
                    // 2.2 T6: the provider menu (LiveTVGlassRefresh.swift).
                    LiveTVGlassProviderMenu(
                        model: model,
                        sourceID: sourceID,
                        title: target.title,
                        acceptsSelect: !menuHoldDown,
                        onLockAction: { action in requestLockAction(action) },
                        onClose: { closeListMenu() }
                    )
                default:
                    LiveTVGlassListMenu(
                        model: model,
                        kind: target.kind,
                        title: target.title,
                        acceptsSelect: !menuHoldDown,
                        onLockAction: { action in requestLockAction(action) },
                        onClose: { closeListMenu() }
                    )
                }
            }
            .id(target.kind)
            .padding(.leading, T.screenInset)
            .padding(.top, T.screenInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func openListMenu(_ kind: LiveTVGlassListMenuKind) {
        guard !menuOrLockOpen else { return }
        let title: String
        switch kind {
        case .group(let id):
            title = model.groups.first(where: { $0.id == id })?.name ?? ""
        case .folder(let sourceID, let folderID):
            title = folderName(sourceID: sourceID, folderID: folderID)
        case .recent:
            title = ""
        case .provider(let sourceID):
            title = model.providerSections.first(where: { $0.id == sourceID })?.name ?? ""
        }
        listMenu = ListMenuTarget(kind: kind, title: title)
    }

    /// The dropdown returns its own focus (`menuOpen`); the Recent menu returns focus to the Recent pill.
    /// A provider menu forgets its refresh result unless the refresh still runs (2.2 T6).
    private func closeListMenu() {
        guard let target = listMenu else { return }
        listMenu = nil
        if case .provider(let sourceID) = target.kind {
            model.clearRefreshResult(sourceID: sourceID)
        }
        if target.kind == .recent {
            DispatchQueue.main.async { focusedField = .recent }
        }
    }

    private func folderName(sourceID: UUID, folderID: String) -> String {
        model.providerSections.first(where: { $0.id == sourceID })?
            .folders.first(where: { $0.id == folderID })?.name ?? folderID
    }

    // MARK: - Locks (2.2 T4; Android LiveTvViewModel.kt:3157-3255)

    /// The one entry for a lock action (Android requestLockAction :3191-3199): closes the menu that asked;
    /// with no PIN set, the set-PIN dialog first (saving it applies the action without asking again); else
    /// the PIN prompt; a correct PIN applies the action through the model; Cancel does nothing. Locking and
    /// unlocking both ask. Internal for T6's provider menu ("Show locked folders and groups").
    func requestLockAction(_ action: LiveTVGlassLockAction) {
        if case .provider(let sourceID)? = listMenu?.kind {
            model.clearRefreshResult(sourceID: sourceID)
        }
        listMenu = nil
        lockPrompt = LockPrompt(action: action, subtitle: lockSubtitle(action), setsPin: !model.isPinSet)
    }

    /// Android lockActionDescription (LiveTvScreen.kt:790-802): what entering the PIN will do.
    private func lockSubtitle(_ action: LiveTVGlassLockAction) -> String {
        switch action {
        case .lockFolder(let sourceID, let folderID, let lock):
            let name = folderName(sourceID: sourceID, folderID: folderID)
            return lock
                ? L10n.format("livetv_pin_prompt_lock_folder", fallback: "Lock folder %1$s", name)
                : L10n.format("livetv_pin_prompt_unlock_folder", fallback: "Unlock folder %1$s", name)
        case .lockGroup(let id, let lock):
            let name = model.groups.first(where: { $0.id == id })?.name ?? ""
            return lock
                ? L10n.format("livetv_pin_prompt_lock_group", fallback: "Lock group %1$s", name)
                : L10n.format("livetv_pin_prompt_unlock_group", fallback: "Unlock group %1$s", name)
        case .showLocked:
            return L10n.string("livetv_pin_prompt_show_locked", fallback: "Show locked folders and groups")
        }
    }

    /// Android applyLockAction (:3243-3255).
    private func applyLockAction(_ action: LiveTVGlassLockAction) {
        switch action {
        case .lockFolder(let sourceID, let folderID, let lock):
            model.setFolderLocked(sourceID: sourceID, folderID: folderID, lock)
        case .lockGroup(let id, let lock):
            model.setGroupLocked(id: id, lock)
        case .showLocked:
            model.showLocked()
        }
    }

    /// Clears the dialog, then applies the action, so the dropdown's focus return sees the new lists.
    private func finishLockPrompt(applying action: LiveTVGlassLockAction) {
        lockPrompt = nil
        applyLockAction(action)
    }

    /// Centred and modal over everything (Android's Dialog).
    @ViewBuilder
    private var lockOverlay: some View {
        if let prompt = lockPrompt {
            if prompt.setsPin {
                LiveTVGlassSetPinDialog(
                    save: { pin in model.setPin(pin) },
                    onSaved: { finishLockPrompt(applying: prompt.action) },
                    onCancel: { lockPrompt = nil }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                LiveTVGlassPinPrompt(
                    subtitle: prompt.subtitle,
                    verify: { pin in model.verifyPin(pin) },
                    onVerified: { finishLockPrompt(applying: prompt.action) },
                    onCancel: { lockPrompt = nil }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Panels (Android LiveTvGlassScreen.kt:628-650)

    @ViewBuilder
    private func panelOverlay(size: CGSize, top: CGFloat) -> some View {
        switch panel {
        case .none:
            EmptyView()
        case .dropdown:
            // Android :630-634, :1153-1159: top-start, under the top row.
            LiveTVGlassDropdownPanel(
                model: model,
                size: size,
                onOpened: {
                    // A folder opened: the guide entry rule picks the focus (Android LiveTvGlassGuide.kt:218-254).
                    guard model.selection != nil, !model.channels.isEmpty else {
                        closePanel(focus: topControlField)
                        return
                    }
                    panel = .none
                    enterGuide()
                },
                // 2.2 T4: the folder and group menus open over the dropdown, which stays open and disabled.
                menuOpen: listMenu != nil || lockPrompt != nil,
                onMenu: { kind in openListMenu(kind) },
                onMenuRowFocused: { kind in dropdownFocusedMenu = kind }
            )
            .padding(.leading, T.screenInset)
            .padding(.top, top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onExitCommand { closePanel(focus: .dropdown) }
        case .search:
            // Android :1298-1303: centred (the shell's default alignment, :1073).
            // 2.4 T28 F8: Left stays in the panel (LiveTVGlassPanelLeftContainer); the menu over it keeps Left.
            // 2.4 T39 (G2): Up stays in the panel. 2.4 T66 (review 12, 3): from a result too (was: only with no result
            // focused, so a hold that began on one left the panel); the panel moves the focus itself.
            LiveTVGlassPanelLeftContainer(
                consumesLeft: { panel == .search && !menuOrLockOpen },
                consumesUp: { panel == .search && !menuOrLockOpen },
                onUp: { searchUpMoves += 1 }
            ) {
                LiveTVGlassSearchPanel(
                    model: model,
                    size: size,
                    hasProvider: hasProvider,
                    onAddProvider: {
                        closePanel(focus: .search)
                        showingSettings = true
                    },
                    onPlay: { item in
                        // A hold that opened the menu may still deliver this press: ignore it (2.2).
                        guard channelMenu == nil else { return }
                        // Android :1323-1330: close, then play.
                        closePanel(focus: .search)
                        playChannel(item, list: [])
                    },
                    menuOpen: channelMenu != nil,
                    // Android :1331-1332: the menu opens over the search panel, which stays open.
                    onMenu: { item in openChannelMenu(item, opener: nil) },
                    onResultFocused: { item in searchFocusedItem = item },
                    upMoves: searchUpMoves
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The environment and Back do not cross the hosting controller (C0012): applied again inside.
                .disabled(!inheritedEnabled || menuOrLockOpen)
                .onExitCommand { closePanel(focus: .search) }
                .ignoresSafeArea()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 2.4 T66: the engine no longer repeats a held Up here; the guide's hold timer does, one result at a time.
            .background(
                LiveTVGlassHeldKeyInstaller(onHeld: { sign in
                    guard sign < 0, panel == .search, !menuOrLockOpen else { return }
                    searchUpMoves += 1
                })
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            )
            .onExitCommand { closePanel(focus: .search) }
        }
    }

    /// Back, or a choice made in a panel, closes it first (Android onClose); focus returns to `focus`.
    private func closePanel(focus target: Field) {
        panel = .none
        DispatchQueue.main.async { focusedField = target }
        confirmLanding(on: target)
        // A focus claim dropped while the panel tears down is claimed again when nothing is focused (2.2.1 T31).
        scheduleFocusReclaim()
    }

    /// The screen's play action: IPTVLiveView.swift:2640-2722 on its inline-preview branch. Remembers the
    /// channel for the next guide entry.
    /// `list`: the player's channel list for the glass context (2.3 T1); `play` keeps Start on the last channel's folder.
    /// `mayOpen`: as `addToMultiview`'s.
    private func playChannel(
        _ item: IPTVIndexedChannel, list: [IPTVBaseChannel], mayOpen: @escaping @MainActor () -> Bool = { true }
    ) {
        // 2.4 T5 (Android LiveTvViewModel.kt:2209 `endMultiviewThen`): a full-screen play ends a showing corner window
        // first (every tile stop notes the settle clock the player's open waits); a no-op otherwise.
        multiviewCorner.endFromCorner()
        let channel = item.channel
        let programmes = model.programmes(for: channel)
        // Full screen stops a running probe (no message).
        streamProbe.stop()
        playTask?.cancel()
        playTask = nil
        previewDebounce?.cancel()
        previewDebounce = nil
        restoreChannelID = channel.id
        messageText = nil
        // Any other play ends Start on the last channel's (2.2.1 T7).
        if startLastPlay?.channel.id != channel.id { startLastPlay = nil }

        // IPTVLiveView.swift:2656-2697: a preview showing this channel hands its engine to fullscreen.
        if let session = preview.detachForHandoff(channelID: channel.id) {
            streamProbe.recordPlayback(channel: channel, sourceProbe: session.probe, engine: session.engine)
            IPTVLivePreviewHandoffStore.shared.stage(session)
            model.recordRecent(channelID: channel.id)
            play(url: session.url, channel: channel, headers: session.headers, programmes: programmes, list: list)
            return
        }

        // IPTVLiveView.swift:2700-2704.
        IPTVLivePreviewHandoffStore.shared.discard()
        preview.stop(release: true) // Single connection (one-stream provider): the preview is released before the player opens.
        let model = self.model
        playTask = Task { @MainActor in
            do {
                let resolved = try await model.resolvePlayableChannel(channel)
                guard !Task.isCancelled else {
                    LiveTVGlassReminderCenter.shared.watchCancelled(channelID: channel.id)
                    return
                }
                // 2.4 T1 (review 6 R6-1): no stream is a failure; a launch stopped for activity is a cancel.
                guard let resolved else {
                    LiveTVGlassReminderCenter.shared.watchFailed(channelID: channel.id)
                    return
                }
                guard isActive else {
                    LiveTVGlassReminderCenter.shared.watchCancelled(channelID: channel.id)
                    return
                }
                // 2.3 T24 (R4-3): the stopped preview's client goes before the player connects.
                await LiveTVGlassStreamSettle.waitRemainder(since: LiveTVGlassStreamSettle.lastStopUptime)
                guard !Task.isCancelled else {
                    LiveTVGlassReminderCenter.shared.watchCancelled(channelID: channel.id)
                    return
                }
                // 2.3 T25 (R5-1): the captured isActive is stale; the app must still be in the foreground.
                guard isActive, UIApplication.shared.applicationState == .active, mayOpen() else {
                    LiveTVGlassReminderCenter.shared.watchCancelled(channelID: channel.id)
                    return
                }
                model.recordRecent(channelID: channel.id)
                LiveTVGlassLiveTrace.noteOpen(url: resolved.url, site: "screen-play", channel: channel.name) // 2.4 T29
                play(url: resolved.url, channel: channel, headers: resolved.headers, programmes: programmes, list: list)
            } catch is CancellationError {
                LiveTVGlassReminderCenter.shared.watchCancelled(channelID: channel.id)
                return
            } catch IPTVAddonError.noPlayableStream {
                guard !Task.isCancelled else {
                    LiveTVGlassReminderCenter.shared.watchCancelled(channelID: channel.id)
                    return
                }
                LiveTVGlassReminderCenter.shared.watchFailed(channelID: channel.id)
                guard isActive else { return }
                messageText = L10n.string(
                    "iptv_addon_no_stream",
                    fallback: "This channel has no stream available right now. Try again later or pick another channel."
                )
            } catch {
                guard !Task.isCancelled else {
                    LiveTVGlassReminderCenter.shared.watchCancelled(channelID: channel.id)
                    return
                }
                LiveTVGlassReminderCenter.shared.watchFailed(channelID: channel.id)
                guard isActive else { return }
                messageText = L10n.string("iptv_play_error", fallback: "Could not open this channel. Try loading the source again.")
            }
        }
    }

    /// IPTVLiveView.swift:3272-3299, inline-preview branch.
    private func play(
        url: URL, channel: IPTVBaseChannel, headers: [String: String], programmes: [IPTVProgramme], list: [IPTVBaseChannel]
    ) {
        fullscreenReturnChannelID = channel.id
        IPTVLivePreviewHandoffStore.shared.beginFullscreenSession(channelID: channel.id)
        PlaybackDiagnosticsSnapshotStore.shared.setActiveTransportPreference(model.transportPreference(for: channel.sourceID).rawValue)
        // Start on the last channel (2.2.1 T7): its folder is the list, and Back returns to the tab shown before.
        let startLastChannels = startLastPlay?.channel.id == channel.id ? startLastPlay?.channels : nil
        if startLastChannels != nil { LiveTVGlassStartLast.shared.playerShown() }
        startLastPlay = nil
        configureLivePlaybackBridge(currentChannelID: channel.id, startLastChannels: startLastChannels)
        // 2.3 T1 (Android P/LiveOverlayState.kt:67-75): the glass player's context, begun right before the player opens.
        LiveTVGlassPlayerSession.shared.begin(LiveTVGlassPlayerContext(
            channelID: channel.id, channelName: model.displayName(channel), logoURL: channel.logoURL,
            providerID: channel.sourceID, providerName: channel.sourceName, channel: channel,
            programmes: programmes, channelList: startLastChannels ?? list
        ))
        onPlay(url, NuvioMeta(
            id: "iptv:\(channel.id)", name: model.displayName(channel), description: nil, posterUrl: channel.logoURL?.absoluteString,
            backgroundUrl: nil, logoUrl: nil,
            imdbId: nil, tmdbId: nil, type: "channel", year: nil, genres: nil,
            rating: nil, releaseInfo: nil, runtime: nil, cast: nil, director: nil,
            writer: nil, certification: nil, country: nil, released: nil
        ), headers, programmes)
        LiveTVGlassReminderCenter.shared.watchSucceeded(channelID: channel.id)
        testChannelOpened(channel.id) // 2.4 T99
    }

    // MARK: - Test Mode (2.4 T99, docs/reviews/test-mode-plan.md)

    private static let testLinkKinds: Set<TestModeLink.Kind> = [.live, .play, .multiview]

    private var testLinkReady: Bool {
        TestModeSwitch.isOn && isActive && scenePhase == .active && model.sourcesLoaded && !model.loading
            && !model.preparedLineup.baseChannels.isEmpty
    }

    /// Takes a handed-over link once and opens its folder or channel through the screen's own actions. Asks again while
    /// the tab's reload runs (it starts after `ready` was read) or another screen shows; the time limit ends that.
    private func consumeTestLink() {
        let center = TestModeCenter.shared
        guard center.waiting(for: profileID, Self.testLinkKinds) != nil else { return }
        guard center.screen == .live, model.isActive, model.sourcesLoaded, !model.loading,
              !model.preparedLineup.baseChannels.isEmpty else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { consumeTestLink() }
            return
        }
        guard let request = center.take(for: profileID, Self.testLinkKinds) else { return }
        guard !menuOrLockOpen else {
            center.finish(request.id, .covered)
            return
        }
        switch request.link {
        case .live(let folder):
            openTestFolder(folder, request: request.id)
        case .play(let name):
            openTestChannel(name, request: request.id) { channel, mayOpen in
                playChannel(IPTVIndexedChannel(number: 0, channel: channel), list: [], mayOpen: mayOpen)
            }
        case .multiview(let name):
            openTestChannel(name, request: request.id) { channel, mayOpen in
                addToMultiview(channel, mayOpen: mayOpen)
            }
        case .profile, .recordings, .diagnostics:
            break // not in `testLinkKinds`
        }
    }

    private struct TestFolderID: Hashable {
        let sourceID: UUID
        let folderID: String
    }

    /// The folders of the provider list, and the locked ones it leaves out (so a locked folder says so).
    private func testFolders() -> [TestModeLink.Candidate<TestFolderID>] {
        var candidates = model.providerSections.flatMap { section in
            section.folders.map { folder in
                TestModeLink.Candidate(
                    id: TestFolderID(sourceID: section.id, folderID: folder.id),
                    names: [folder.name, folder.id],
                    isLocked: folder.isLocked
                )
            }
        }
        var seen = Set(candidates.map(\.id))
        let settings = ProfileSettings.store(for: profileID)
        var customNames: [UUID: [String: String]] = [:]
        for channel in model.preparedLineup.baseChannels {
            for sourceID in channel.memberSourceIDs.union([channel.sourceID]) {
                let id = TestFolderID(sourceID: sourceID, folderID: channel.group)
                guard seen.insert(id).inserted,
                      model.isFolderLocked(sourceID: sourceID, folderID: channel.group) else { continue }
                let names = customNames[sourceID]
                    ?? IPTVCategoryPreferencesStore.load(defaults: settings, sourceID: sourceID).customNames
                customNames[sourceID] = names
                candidates.append(TestModeLink.Candidate(
                    id: id, names: [channel.group, names[channel.group]].compactMap { $0 }, isLocked: true
                ))
            }
        }
        return candidates
    }

    /// As a folder chosen in the dropdown (`onOpened`); without a match an open panel and the focus stay.
    private func openTestFolder(_ name: String, request: UUID) {
        guard let id = testMatch(TestModeLink.pick(name, from: testFolders()), request: request) else { return }
        let panelWasOpen = panel != .none
        panel = .none
        viewerChoseGuide = true
        model.select(.folder(sourceID: id.sourceID, folderID: id.folderID))
        if model.selection == nil || model.channels.isEmpty {
            closePanel(focus: topControlField)
        } else {
            enterGuide()
            if panelWasOpen { scheduleFocusReclaim() } // as `closePanel`
        }
        TestModeCenter.shared.finish(request, .ok)
    }

    /// The channel by its name, then `start`: a corner window ends, and a Multiview just left has released its streams.
    /// `start` gets the check it must pass again right before it opens: resolving takes time.
    private func openTestChannel(
        _ name: String, request: UUID, start: @escaping (IPTVBaseChannel, @escaping @MainActor () -> Bool) -> Void
    ) {
        let hidden = model.channelPreferences.hiddenChannelKeys
        let channels = model.preparedLineup.baseChannels.filter { !hidden.contains($0.id) }
        let candidates = channels.indices.map { index in
            TestModeLink.Candidate(
                id: index,
                names: [channels[index].name, model.displayName(channels[index])],
                isLocked: model.isChannelLockedOut(channels[index])
            )
        }
        guard let index = testMatch(TestModeLink.pick(name, from: candidates), request: request) else { return }
        let channel = channels[index]
        multiviewCorner.endFromCorner()
        let model = self.model
        Task { @MainActor in
            let center = TestModeCenter.shared
            let mayOpen: @MainActor () -> Bool = {
                center.mayOpen(request, on: .live, profileID: ProfileSettings.activeProfileID)
            }
            for _ in 0..<60 where LiveTVGlassMultiviewController.current != nil {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard center.isCurrent(request) else { return }
            guard mayOpen(), LiveTVGlassMultiviewController.current == nil, model.isActive, !menuOrLockOpen else {
                center.finish(request, .failed)
                return
            }
            // An open panel closes first, as the search panel's `onPlay`.
            switch panel {
            case .none: break
            case .dropdown: closePanel(focus: .dropdown)
            case .search: closePanel(focus: .search)
            }
            testChannelLink = (request, channel.id)
            defer { if testChannelLink?.request == request { testChannelLink = nil } }
            start(channel, mayOpen)
            // Already opened when the preview's engine was handed over.
            guard center.isCurrent(request) else { return }
            guard let task = playTask else {
                center.finish(request, .failed)
                return
            }
            center.onAbandon(request) { task.cancel() }
            await task.value
            center.finish(request, .failed) // ignored when it opened (`testChannelOpened`)
        }
    }

    private func testMatch<ID: Equatable>(_ pick: TestModeLink.Pick<ID>, request: UUID) -> ID? {
        let result: TestModeResult
        switch pick {
        case .one(let id): return id
        case .locked: result = .locked
        case .none: result = .noMatch
        case .many: result = .manyMatches
        }
        TestModeCenter.shared.finish(request, result)
        return nil
    }

    private func testChannelOpened(_ channelID: String) {
        guard let link = testChannelLink, link.channelID == channelID else { return }
        testChannelLink = nil
        TestModeCenter.shared.finish(link.request, .ok)
    }

    private var testFocus: TestModeFocus? {
        guard isActive, let field = focusedField else { return nil }
        switch field {
        case .dropdown: return TestModeFocus("top.dropdown")
        case .favorites: return TestModeFocus("top.favorites")
        case .recent: return TestModeFocus("top.recent")
        case .probe: return TestModeFocus("top.probe")
        case .search: return TestModeFocus("top.search")
        case .addProvider: return TestModeFocus("top.addProvider")
        case .channel(let id):
            return model.channels.firstIndex { $0.id == id }.map { TestModeFocus("guide.row", $0 + 1) }
        case .options(let id):
            return model.channels.firstIndex { $0.id == id }.map { TestModeFocus("guide.options", $0 + 1) }
        }
    }

    /// IPTVLiveView.swift:3301-3333 over the model, inline-preview branch.
    /// `startLastChannels`: Start on the last channel's folder (2.2.1 T7), else the listed channels as before.
    private func configureLivePlaybackBridge(currentChannelID: String, startLastChannels: [IPTVBaseChannel]? = nil) {
        let model = self.model
        let lineup = model.preparedLineup.baseChannels
        let orderedChannels = startLastChannels.flatMap { $0.isEmpty ? nil : $0 }
            ?? (model.channels.isEmpty ? lineup : model.channels.map(\.channel))
        // IPTVLiveView.swift:3674 isFavorite.
        let favIDs = Set(lineup.compactMap { channel in
            model.favorites.contains(model.favoriteKeys[channel.id] ?? channel.id) ? channel.id : nil
        })
        let recIDs: [String] = model.recentChannelKeys.compactMap { key in
            lineup.first(where: { model.favoriteKeys[$0.id] == key })?.id
        }
        IPTVLivePlaybackBridge.shared.configure(
            channels: orderedChannels,
            favoriteChannelIDs: favIDs,
            recentChannelIDs: recIDs,
            currentChannelID: currentChannelID,
            guideProvider: { channel in
                model.programmes(for: channel)
            },
            resolveStream: { channel, backupIndex, addonAttempt in
                try await model.resolvePlayableChannel(channel, backupIndex: backupIndex, addonAttempt: addonAttempt)
            },
            onChannelTuned: { tunedChannel in
                // 2.3 T10 (Android P/PlayerViewModelLiveOverlay.kt:569-574): a channel from outside the player's list
                // (another provider's copy, a backup) is not in the guide folder; Back stays on the list's channel.
                if orderedChannels.contains(where: { $0.id == tunedChannel.id }) {
                    restoreChannelID = tunedChannel.id
                }
                fullscreenReturnChannelID = tunedChannel.id
                IPTVLivePreviewHandoffStore.shared.beginFullscreenSession(channelID: tunedChannel.id)
                // 2.3 T10: a backup records Recently Watched on its first frame (the player's task), not here.
                if !LiveTVGlassPlayerSession.shared.defersRecentRecord {
                    model.recordRecent(channelID: tunedChannel.id)
                }
            }
        )
        // 2.3 T5 (Android candidateLiveSources): the player's Sources panel matches over every listable channel.
        LiveTVGlassPlayerSession.shared.setSourceCandidates {
            model.listableChannels()
        }
        // 2.3 T6 (Android isChannelLockedFor): the player's zap steps past locked channels.
        LiveTVGlassPlayerSession.shared.setChannelLockCheck { channel in
            model.isChannelLockedOut(channel)
        }
    }

    // MARK: - Preview (Android LiveTvScreen.kt:3679-3732)

    /// Focus starts the debounce, except with "Preview before full screen" on, where only a press previews
    /// (2.2.1 T7, Android LiveTvGlassScreen.kt:188-193).
    private func schedulePreviewForFocus(_ channelID: String?) {
        guard model.displaySettings.previewBeforeFullScreen else {
            schedulePreview(channelID)
            return
        }
        previewDebounce?.cancel()
        previewDebounce = nil
    }

    /// Focus debounce: the preview starts 1 s after a channel is focused, if it still is.
    private func schedulePreview(_ channelID: String?) {
        previewDebounce?.cancel()
        previewDebounce = nil
        guard let channelID else { return }
        previewDebounce = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, focusedChannelID == channelID, isActive, scenePhase == .active,
                  !cornerShowing else { return } // 2.4 T5: no preview while the corner window shows
            previewDebounce = nil
            // The preview stays off while the probe runs.
            guard !streamProbe.running else { return }
            // Already previewing (or ended as "No picture" on) this channel: nothing reopens.
            guard preview.channelID != channelID else { return }
            // 2.4 T14 (R1-7): a locked channel (`isChannelLockedOut`) is never previewed.
            guard let channel = model.channels.first(where: { $0.id == channelID })?.channel
                    ?? model.preparedLineup.channel(matchingID: channelID),
                  channel.streamURL != nil, !model.isChannelLockedOut(channel) else {
                preview.stop(release: false)
                return
            }
            preview.start(channel: channel, model: model)
        }
    }

    /// Active: resume after fullscreen or preview the focused channel; inactive: release the preview.
    private func syncPreview() {
        let active = isActive && scenePhase == .active
        preview.screenActive = active
        guard active else {
            if scenePhase != .active { LiveTVGlassLiveTrace.log("release background site=preview") } // 2.4 T29
            previewDebounce?.cancel()
            previewDebounce = nil
            preview.stop(release: true)
            // 2.3 T25 (review 5 R5-1): a full-screen launch still resolving or settling dies with the screen's
            // activity (scene left .active, tab or overlay change); its guards report watchCancelled.
            playTask?.cancel()
            playTask = nil
            return
        }
        // 2.4 T5 (Android LiveTvGlassScreen.kt:97-98): no preview while the Multiview corner window shows.
        if cornerShowing {
            previewDebounce?.cancel()
            previewDebounce = nil
            preview.stop(release: true)
            return
        }
        if fullscreenReturnChannelID != nil {
            resumePreviewAfterFullscreenReturnIfNeeded()
        } else {
            schedulePreviewForFocus(focusedChannelID)
        }
    }

    /// IPTVLiveView.swift:3134-3208 minus sidebar, PiP and credentials.
    private func resumePreviewAfterFullscreenReturnIfNeeded() {
        guard isActive, scenePhase == .active, !cornerShowing, let channelID = fullscreenReturnChannelID else { return }

        if let returned = IPTVLivePreviewHandoffStore.shared.consumeReturn(for: channelID) {
            fullscreenReturnChannelID = nil
            previewDebounce?.cancel()
            previewDebounce = nil
            let returnedChannel = model.preparedLineup.channel(matchingID: channelID)
            // 2.4 T14 (R1-7): an engine handed back for a locked channel is stopped, not adopted.
            if let returnedChannel, model.isChannelLockedOut(returnedChannel) {
                // 2.4 T36 (R8-2): note first, so the engine stop's in-flight requests are marked (was stop, then note).
                LiveTVGlassStreamSettle.noteStop(reason: "return-locked", url: returned.url)
                returned.engine.stop(resetDisplayCriteria: true)
                return
            }
            if let returnedChannel {
                streamProbe.recordPlayback(channel: returnedChannel, sourceProbe: returned.probe, engine: returned.engine)
            }
            preview.adopt(
                returned,
                providerName: returnedChannel.map { providerName(for: $0) } ?? "",
                channel: returnedChannel,
                model: model
            )
            focusReturnedChannel(channelID)
            return
        }

        // Fullscreen is still dismissing; wait for its returnGeneration update (IPTVLiveView.swift:3191-3195).
        if IPTVLivePreviewHandoffStore.shared.activeFullscreenChannelID == channelID {
            return
        }

        // Fullscreen exited without an engine: preview this channel again through the debounce.
        fullscreenReturnChannelID = nil
        // 2.4 T14 (R1-7): the player's lock dismissal (a locked channel) neither refocuses nor previews it.
        let returnChannel = model.channels.first(where: { $0.id == channelID })?.channel
            ?? model.preparedLineup.channel(matchingID: channelID)
        if let returnChannel, model.isChannelLockedOut(returnChannel) { return }
        focusReturnedChannel(channelID)
        schedulePreview(channelID)
    }

    /// IPTVLiveView.swift:3183-3187 (previewFocusRequestID): the returned channel's row takes focus.
    private func focusReturnedChannel(_ channelID: String) {
        // After the player's dismissal (2.2 T10): focusedChannelID is the played row, so it is no guard here.
        guard panel == .none, !menuOrLockOpen,
              model.channels.contains(where: { $0.id == channelID }),
              focusedField != .channel(channelID) else { return }
        guideScrollRequest = GuideScrollRequest(channelID: channelID, focus: .channel(channelID), anchor: .top)
    }

    /// Android livetv-core LiveTvGlassLayout.kt:199-207 liveTvGlassVisibleRowCount.
    private static func visibleRowCount(available: CGFloat, rowSlot: CGFloat) -> Int {
        guard rowSlot > 0, available > 0 else { return 1 }
        let fits = Int(available / rowSlot)
        return min(max(fits, 1), max(T.guideMaxRows, 1))
    }

    // MARK: - Guide or empty states (Android LiveTvGlassScreen.kt:558-625)

    private var hasProvider: Bool { model.sourcesLoaded && !model.sources.isEmpty }

    @ViewBuilder
    private func guideOrEmptyState(size: CGSize, guideHeight: CGFloat, rowCount: Int) -> some View {
        if model.selection != nil && !model.sources.isEmpty {
            guidePanel(height: guideHeight, rowCount: rowCount)
                .padding(.horizontal, T.screenInset)
                .padding(.bottom, T.screenInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        } else if model.sourcesLoaded && model.sources.isEmpty {
            noProviderState(width: size.width * T.emptyStateWidthFraction)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if hasProvider && panel == .none {
            // Not under an open panel, whose backing lets it show through (2.2 T11, D89; Android draws it, :620-625).
            Text(L10n.string("livetv_guide_select_folder", fallback: "Select a folder to see its guide"))
                .font(T.bodyMedium)
                .foregroundColor(T.mutedContent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Android LiveTvGlassScreen.kt:612-618, LiveTvEmptyState.
    private func noProviderState(width: CGFloat) -> some View {
        VStack(spacing: T.spacingMD) {
            Text(L10n.string("livetv_empty_state_message", fallback: "No Live TV provider saved yet"))
                .font(T.bodyMedium)
                .foregroundColor(T.content)
                .multilineTextAlignment(.center)
            Button {
                showingSettings = true
            } label: {
                Text(L10n.string("livetv_empty_state_button", fallback: "Add a provider"))
                    .font(T.titleSmall)
                    .lineLimit(1)
            }
            .buttonStyle(LiveTVGlassPillButtonStyle(selected: false, standalone: true))
            .focused($focusedField, equals: .addProvider)
            .onAppear {
                // 2.4 T51: not while held in the top bar (`claimEntryFocusAfterTopBar` claims on release).
                guard !TVTopBarAlongBarHold.holdsBack("liveAddProvider") else { return }
                DispatchQueue.main.async { focusedField = .addProvider }
            }
        }
        .padding(T.spacingMD)
        .frame(width: width, height: T.emptyStateHeight)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
    }

    // MARK: - Guide panel (Android LiveTvGlassGuide.kt:276-326, :497-600; grid in LiveTVGlassGuide.swift)

    /// One GeometryReader for the panel: grid width = inner width - channel column - options column, and
    /// minute width = grid width / 150 (LiveTvGlassLayout.kt:186-187). Filler slots once per window (:276-282).
    private func guidePanel(height: CGFloat, rowCount: Int) -> some View {
        let now = Date()
        let window = guideCursor.window
        let fillerSlots = LiveTVGlassGuideLayout.fillerSlotRanges(window: window)
        return GeometryReader { geo in
            let gridWidth = geo.size.width - T.guideChannelColumnWidth - T.guideOptionsColumnWidth
            let minuteWidth = gridWidth > 0 ? gridWidth / CGFloat(T.guideWindowMinutes) : T.guideMinuteWidthFallback
            VStack(alignment: .leading, spacing: T.spacingXS) {
                LiveTVGlassGuideTimeBar(window: window, now: now, minuteWidth: minuteWidth, gridWidth: gridWidth)
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: T.spacingXXS) {
                            if model.channels.isEmpty && panel == .none {
                                guideEmptyText
                            }
                            ForEach(model.channels) { item in
                                channelRow(item, now: now, fillerSlots: fillerSlots, minuteWidth: minuteWidth, gridWidth: gridWidth)
                                    .id(item.id)
                            }
                        }
                    }
                    .onChange(of: guideScrollRequest, initial: true) { _, request in
                        guard let request else { return }
                        proxy.scrollTo(request.channelID, anchor: request.anchor)
                        guideScrollRequest = nil
                        DispatchQueue.main.async {
                            if let keys = request.keysAtClaim, keys != LiveTVGlassEntryKeys.count { return }
                            focusedField = request.focus
                        }
                    }
                    .background(
                        LiveTVGlassHeldKeyInstaller(onHeld: { sign in fastScroll(sign, pageSize: rowCount) })
                            .frame(width: 0, height: 0)
                            .allowsHitTesting(false)
                    )
                }
            }
        }
        .padding(.horizontal, T.spacingMD)
        .padding(.vertical, T.spacingSM)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: height)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
    }

    /// Android LiveTvGlassGuide.kt:314-326.
    private var guideEmptyText: some View {
        Text(guideEmptyWords)
            .font(T.bodyMedium)
            .foregroundColor(T.mutedContent)
    }

    private var guideEmptyWords: String {
        switch model.selection {
        case .favorites?:
            return L10n.string("livetv_row_favourites_empty", fallback: "Star a channel from the player to add it here")
        case .recent?:
            return L10n.string("livetv_row_recently_watched_empty", fallback: "Channels you play will show up here")
        default:
            return L10n.string("livetv_guide_select_folder", fallback: "Select a folder to see its guide")
        }
    }

    /// One row per channel (Android LiveTvGlassGuide.kt:497-600): the channel column (not focusable), the "⋯"
    /// button, then the grid as the focusable cell. Its schedule is read here, so only rows the LazyVStack
    /// builds read one. Select on "⋯", Play/Pause on either, or held Select (the window installer) opens the menu.
    private func channelRow(
        _ item: IPTVIndexedChannel,
        now: Date,
        fillerSlots: [LiveTVGlassGuideLayout.Span],
        minuteWidth: CGFloat,
        gridWidth: CGFloat
    ) -> some View {
        let isFirst = item.id == model.channels.first?.id
        let schedule = model.programmes(for: item.channel)
        let noGuideData = !LiveTVGlassGuideLayout.hasAnyProgrammeInWindow(schedule, window: guideCursor.window)
        let rowFillers: [LiveTVGlassGuideLayout.Span] = noGuideData ? fillerSlots : []
        return HStack(spacing: 0) {
            LiveTVGlassGuideChannelColumn(
                channel: item.channel,
                displayName: model.displayName(item.channel),
                quality: streamProbe.sample(for: item.channel)
            )
            // Android LiveTvGlassGuide.kt:547-553, :621-676; Right goes to the cell through the focus engine.
            Button {
                // A hold that opened the menu may still deliver this press: ignore it.
                guard channelMenu == nil else { return }
                openChannelMenu(item, opener: .options(item.id))
            } label: {
                Text(L10n.string("livetv_guide_more_options", fallback: "⋯"))
            }
            .buttonStyle(LiveTVGlassGuideOptionsButtonStyle())
            .focused($focusedField, equals: .options(item.id))
            .onPlayPauseCommand { openChannelMenu(item, opener: .options(item.id)) }
            // Up is the rows host's (`guideUp`, 2.2.1 T24).
            channelCell(item, schedule: schedule, noGuideData: noGuideData, rowFillers: rowFillers, isFirst: isFirst,
                        fillerSlots: fillerSlots, now: now, minuteWidth: minuteWidth, gridWidth: gridWidth)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: T.guideRowHeight)
    }

    /// The row's focusable cell: the programme grid; Select runs `selectAtCursor`, Play/Pause opens the menu.
    private func channelCell(
        _ item: IPTVIndexedChannel,
        schedule: [IPTVProgramme],
        noGuideData: Bool,
        rowFillers: [LiveTVGlassGuideLayout.Span],
        isFirst: Bool,
        fillerSlots: [LiveTVGlassGuideLayout.Span],
        now: Date,
        minuteWidth: CGFloat,
        gridWidth: CGFloat
    ) -> some View {
        Button {
            // A hold that opened the menu may still deliver this press: ignore it (2.2).
            guard channelMenu == nil else { return }
            // Android "ok-preview": Select stops a running probe; the pressed channel previews after it ended.
            if streamProbe.running {
                stopProbe(previewing: item.channel)
                return
            }
            selectAtCursor(item)
        } label: {
            LiveTVGlassGuideRow(
                channel: item.channel,
                displayName: model.displayName(item.channel),
                schedule: schedule,
                guide: guideCursor,
                noGuideDataInWindow: noGuideData,
                fillerSlots: fillerSlots,
                now: now,
                minuteWidth: minuteWidth,
                gridWidth: gridWidth,
                isFocused: focusedField == .channel(item.id)
            )
        }
        .buttonStyle(LiveTVGlassGuideRowButtonStyle())
        .focused($focusedField, equals: .channel(item.id))
        .onPlayPauseCommand { openChannelMenu(item, opener: .channel(item.id)) }
        .onMoveCommand { direction in
            switch direction {
            case .right:
                // Android LiveTvGlassGuide.kt:839-842 -> LiveTvViewModel.kt:2099-2118.
                guideCursor.moveRight(programmes: schedule, fillerRanges: rowFillers)
            // Up is the rows host's (`guideUp`, 2.2.1 T24); Left is the focus boundary's (`guideLeft`, 2.2 T10).
            default:
                break
            }
        }
    }

    /// Select on a row: Android LiveTvViewModel.kt:2188-2248 selectAtCursor minus Multiview; its three live-play
    /// branches go through `playLive` ("Preview before full screen", 2.2.1 T7).
    private func selectAtCursor(_ item: IPTVIndexedChannel) {
        // 2.4 T5 (Android LiveTvViewModel.kt:2200-2211): with the corner window showing, Select on any row ends Multiview
        // and plays the channel live full screen (playChannel ends it): no programme lookup, no preview first.
        if cornerShowing {
            playChannel(item, list: model.channels.map(\.channel))
            return
        }
        let now = Date()
        let cursor = guideCursor.cursor
        guard let programme = model.programmes(for: item.channel).first(where: { cursor >= $0.start && cursor < $0.end }) else {
            playLive(item)
            return
        }
        if programme.end <= now {
            // 2.2 T9: a past programme in its channel's archive opens "Play from start"; else the channel plays live.
            if LiveTVGlassCatchup.isInArchive(programme, channel: item.channel, now: now) {
                catchupDetail = LiveTVGlassGuideCursor.Detail(channelID: item.id, programme: programme)
            } else {
                playLive(item)
            }
            return
        }
        if programme.start <= now {
            playLive(item)
            return
        }
        // A future programme opens the programme dialog (Android LiveTvRecording.kt:594-632).
        guideCursor.detail = LiveTVGlassGuideCursor.Detail(channelID: item.id, programme: programme)
    }

    /// A live-play press from `selectAtCursor` (2.2.1 T7, Android LiveTvGlassGuide.kt:368-381 interceptLivePlay): with
    /// "Preview before full screen" on, the press previews the channel (stopping a running probe) unless the preview
    /// already shows it; a channel without a stream URL (which the preview cannot show) plays full screen. Off: plays.
    private func playLive(_ item: IPTVIndexedChannel) {
        let channel = item.channel
        let previewFirst = model.displaySettings.previewBeforeFullScreen
        guard previewFirst, channel.streamURL != nil, isActive, scenePhase == .active, !cornerShowing,
              LiveTVGlassOpenToRules.shouldPreviewInsteadOfPlaying(
                previewBeforeFullScreen: previewFirst,
                previewingChannelID: preview.channelID,
                pressedChannelID: channel.id,
                probeRunning: streamProbe.running
              ) else {
            playChannel(item, list: model.channels.map(\.channel))
            return
        }
        streamProbe.stop()
        previewDebounce?.cancel()
        previewDebounce = nil
        previewFirstTargetID = channel.id
        preview.start(channel: channel, model: model)
    }

    /// Left in the guide (2.2 T10), from the focus boundary: on a cell, LiveTvViewModel.kt:2148-2168 moves the
    /// cursor (the floor is the folder's earliest archived start, 2.2 T9); at the floor "⋯" takes focus
    /// (Android LiveTvGlassGuide.kt:845-846). On "⋯" nothing (Android :650-651).
    private func guideLeft() {
        guard case .channel(let id)? = focusedField,
              let item = model.channels.first(where: { $0.id == id }) else { return }
        let window = guideCursor.window
        let schedule = model.programmes(for: item.channel)
        // As channelRow's rowFillers.
        let rowFillers: [LiveTVGlassGuideLayout.Span] = LiveTVGlassGuideLayout.hasAnyProgrammeInWindow(schedule, window: window)
            ? []
            : LiveTVGlassGuideLayout.fillerSlotRanges(window: window)
        if !guideCursor.moveLeft(
            programmes: schedule,
            fillerRanges: rowFillers,
            earliest: model.earliestGuideCursor(openedAt: guideCursor.openedAt)
        ) {
            focusedField = .options(id)
        }
    }

    /// The focus boundary consumes Left: a guide cell or "⋯" is focused and nothing is open over the guide.
    private var guideConsumesLeft: Bool {
        guard panel == .none, !menuOrLockOpen else { return false }
        switch focusedField {
        case .channel?, .options?:
            return true
        default:
            return false
        }
    }

    /// Up in the guide (2.2.1 T24), from the rows host or the focus boundary, once per press: Android consumes the Up
    /// key (LiveTvGlassGuide.kt:831-838, LiveTvGlassLayout.kt:267-268), so the first press acts and repeats are
    /// fastScroll. The row above takes focus in the same column; from the first row the guide's own top control
    /// (Android LiveTvGlassScreen.kt:586-595, LiveTvGlassGuide.kt:649-653).
    private func guideUp() {
        let id: String
        let onOptions: Bool
        switch focusedField {
        case .channel(let channelID)?:
            id = channelID
            onOptions = false
        case .options(let channelID)?:
            id = channelID
            onOptions = true
        default:
            return
        }
        guard let index = model.channels.firstIndex(where: { $0.id == id }) else { return }
        if index == 0 {
            focusedField = topControlField
            return
        }
        let previousID = model.channels[index - 1].id
        guideScrollRequest = GuideScrollRequest(
            channelID: previousID,
            focus: onOptions ? .options(previousID) : .channel(previousID),
            anchor: nil
        )
    }

    /// Held Up/Down (Android LiveTvGlassGuide.kt:257-272 fastScroll): pages `pageSize` rows, then focuses the row.
    /// Held Up on "⋯" walks one row (Android LiveTvGlassGuide.kt:651-655; 2.2.1 T24); held Down there is the engine's.
    private func fastScroll(_ sign: Int, pageSize: Int) {
        guard panel == .none else { return }
        if case .options(let id)? = focusedField, sign < 0 {
            guard let index = model.channels.firstIndex(where: { $0.id == id }) else { return }
            let target = LiveTVGlassGuideLayout.fastScrollTargetIndex(
                index, sign, pageSize: 1, rowCount: model.channels.count
            )
            guard target != index else { return }
            let targetID = model.channels[target].id
            guideScrollRequest = GuideScrollRequest(channelID: targetID, focus: .options(targetID), anchor: nil)
            return
        }
        guard case .channel(let id)? = focusedField,
              let index = model.channels.firstIndex(where: { $0.id == id }) else { return }
        let target = LiveTVGlassGuideLayout.fastScrollTargetIndex(
            index, sign, pageSize: pageSize, rowCount: model.channels.count
        )
        guard target != index else { return }
        let targetID = model.channels[target].id
        guideScrollRequest = GuideScrollRequest(channelID: targetID, focus: .channel(targetID), anchor: .top)
    }

    // MARK: - Programme dialog (2.2 T8; Android LiveTvRecording.kt:594-632, replaces 2.1's detail card)

    /// Centred and modal over the layers and panels (Android's Dialog); Back closes it.
    @ViewBuilder
    private var programmeDialogOverlay: some View {
        if let detail = guideCursor.detail, let channel = programmeDialogChannel {
            LiveTVGlassProgrammeDialog(
                model: model,
                channel: channel,
                programme: detail.programme,
                onClose: { closeProgrammeDialog() }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The open dialog's channel; nil (no dialog, nothing disabled) once its row has left the list.
    private var programmeDialogChannel: IPTVBaseChannel? {
        guard let detail = guideCursor.detail else { return nil }
        return model.channels.first(where: { $0.id == detail.channelID })?.channel
    }

    /// Closes the dialog and focuses the cell that opened it (its row, else the top control).
    private func closeProgrammeDialog() {
        guard let detail = guideCursor.detail else { return }
        guideCursor.detail = nil
        DispatchQueue.main.async {
            if model.channels.contains(where: { $0.id == detail.channelID }) {
                focusedField = .channel(detail.channelID)
            } else {
                focusedField = topControlField
            }
        }
    }

    // MARK: - Catch-up dialog (2.2 T9; Android LiveTvCatchup.kt, playCatchup LiveTvViewModel.kt:2271-2302)

    /// Centred and modal like the programme dialog; Cancel or Back closes it.
    @ViewBuilder
    private var catchupDialogOverlay: some View {
        if let detail = catchupDetail, let item = catchupDialogItem {
            LiveTVGlassCatchupDialog(
                channel: item.channel,
                programme: detail.programme,
                onPlay: { playCatchup(item, programme: detail.programme) },
                onClose: { closeCatchupDialog() }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The open catch-up dialog's row; nil (no dialog, nothing disabled) once it has left the list.
    private var catchupDialogItem: IPTVIndexedChannel? {
        guard let detail = catchupDetail else { return nil }
        return model.channels.first(where: { $0.id == detail.channelID })
    }

    /// Closes the catch-up dialog and focuses the cell that opened it (its row, else the top control).
    private func closeCatchupDialog() {
        guard let detail = catchupDetail else { return }
        catchupDetail = nil
        DispatchQueue.main.async {
            if model.channels.contains(where: { $0.id == detail.channelID }) {
                focusedField = .channel(detail.channelID)
            } else {
                focusedField = topControlField
            }
        }
    }

    /// "Play from start" (IPTVLiveView.swift:3210-3270 on the glass screen). No fullscreen session: the archive
    /// engine never returns as the preview; on return `resumePreviewAfterFullscreenReturnIfNeeded` refocuses the
    /// row and previews live. Records no recent and no reminder outcome (Android playCatchup records neither).
    private func playCatchup(_ item: IPTVIndexedChannel, programme: IPTVProgramme) {
        multiviewCorner.endFromCorner() // 2.4 T5: a full-screen play ends a showing corner window first
        let channel = item.channel
        closeCatchupDialog()
        // As `playChannel`: full screen stops a running probe (no message).
        streamProbe.stop()
        playTask?.cancel()
        playTask = nil
        previewDebounce?.cancel()
        previewDebounce = nil
        restoreChannelID = channel.id
        messageText = nil

        guard let stream = model.catchupStream(channel: channel, programme: programme) else {
            messageText = L10n.string("livetv_playback_resolve_error", fallback: "Could not prepare this channel for playback")
            return
        }

        IPTVLivePreviewHandoffStore.shared.discard()
        IPTVLivePreviewHandoffStore.shared.endFullscreenSessionWithoutReturn()
        IPTVLivePreviewHandoffStore.shared.discardReturn(notify: false)
        preview.stop(release: true)
        IPTVLivePlaybackBridge.shared.clear()
        LiveTVGlassPlayerSession.shared.clear() // 2.3 T1: catch-up is not a glass live channel.
        fullscreenReturnChannelID = channel.id

        let title = programme.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let timeRange = LiveTVGlassReminderTime.range(start: programme.start, end: programme.end, now: Date())
        let meta = NuvioMeta(
            id: "catchup:\(channel.id):\(Int(programme.start.timeIntervalSince1970))",
            name: title.isEmpty ? channel.name : "\(channel.name) · \(title)",
            description: "\(channel.name)  •  \(timeRange)",
            posterUrl: channel.logoURL?.absoluteString,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: "movie",
            year: nil,
            genres: nil,
            rating: nil,
            releaseInfo: timeRange,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )
        onPlay(stream.url, meta, stream.headers, [])
    }

    // MARK: - Programme box (Android LiveTvGlassScreen.kt:965-1064)

    private var infoChannel: IPTVBaseChannel? {
        guard let focusedChannelID else { return nil }
        return model.channels.first(where: { $0.id == focusedChannelID })?.channel
    }

    @ViewBuilder
    private func programmeBoxSlot(width: CGFloat) -> some View {
        if let channel = infoChannel {
            programmeBox(for: channel)
                .frame(width: width)
        }
    }

    private func programmeBox(for channel: IPTVBaseChannel) -> some View {
        let now = model.guideNow
        // The box follows the guide cursor (Android LiveTvGlassScreen.kt:228-230).
        let box = model.programmeBox(for: channel, at: guideCursor.cursor, now: now)
        return LiveTVGlassProgrammeBox(
            channel: channel, displayName: model.displayName(channel), box: box, now: now,
            quality: streamProbe.sample(for: channel)
        )
    }

    // MARK: - Message slot (Android LiveTvGlassScreen.kt:529-541, :893-919)

    private var messageSlot: some View {
        VStack(alignment: .leading, spacing: T.spacingXS) {
            // The playback-resolve error first, then the preview's (Android LiveTvGlassScreen.kt:893-919).
            if let text = messageText ?? preview.errorMessage {
                Text(text)
                    .font(T.bodySmall)
                    .foregroundColor(T.error)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, T.spacingMD)
                    .padding(.vertical, T.spacingXS)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LiveTVGlassPanelFill(shape: Capsule()))
            }
            // The probe's progress or end message, under the message line (Android LiveTvGlassScreen.kt:929-952).
            LiveTVGlassProbeProgressBox(probe: streamProbe)
        }
    }

    // MARK: - Top row (Android LiveTvGlassScreen.kt:709-874, minus NFL Today and Probe)

    private var topRow: some View {
        HStack(spacing: T.spacingSM) {
            dropdownBar
            // Natural widths; the dropdown takes the rest (Android Row: weight 1f on group 1 only, :778, :794, :842).
            shortcutsBar
                .fixedSize(horizontal: true, vertical: false)
            // Android LiveTvGlassScreen.kt:841 Spacer xs.
            Color.clear
                .frame(width: T.spacingXS, height: 1)
            rightBar
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(height: T.topRowHeight)
    }

    private var dropdownBar: some View {
        let focused = focusedField == .dropdown
        let showingFolder = currentFolderLabel != nil
        return LiveTVGlassBar(showEdge: !focused, showFill: !focused, expands: true) {
            Button {
                viewerChoseGuide = true
                panel = .dropdown
            } label: {
                LiveTVGlassPillLabel(icon: "tv", text: dropdownLabel, trailingIcon: "chevron.down")
            }
            .buttonStyle(LiveTVGlassPillButtonStyle(selected: panel == .dropdown || showingFolder))
            .focused($focusedField, equals: .dropdown)
        }
    }

    private var shortcutsBar: some View {
        let focused = focusedField == .favorites || focusedField == .recent
        return LiveTVGlassBar(showEdge: !focused) {
            Button {
                viewerChoseGuide = true
                panel = .none
                model.select(.favorites)
            } label: {
                LiveTVGlassPillLabel(icon: "star", text: L10n.string("livetv_row_favourites", fallback: "Favorites"))
            }
            .buttonStyle(LiveTVGlassPillButtonStyle(selected: model.selection == .favorites))
            .focused($focusedField, equals: .favorites)
            Button {
                // A hold that opened the Recently Watched menu may still deliver this press: ignore it (2.2 T4).
                guard listMenu == nil, !menuHoldDown else { return }
                viewerChoseGuide = true
                panel = .none
                model.reloadRecents()
                model.select(.recent)
            } label: {
                LiveTVGlassPillLabel(icon: "clock.arrow.circlepath", text: L10n.string("livetv_glass_recent", fallback: "Recent"))
            }
            .buttonStyle(LiveTVGlassPillButtonStyle(selected: model.selection == .recent))
            .focused($focusedField, equals: .recent)
            // Android LiveTvGlassScreen.kt:814-815 (Info): the Recently Watched menu.
            .onPlayPauseCommand { openListMenu(.recent) }
        }
    }

    private var rightBar: some View {
        LiveTVGlassBar(showEdge: focusedField != .search && focusedField != .probe) {
            // Not focusable: a plain count (Android LiveTvGlassScreen.kt:843-850).
            Text(channelCountText)
                .font(T.bodySmall)
                .foregroundColor(T.mutedContent)
                .lineLimit(1)
                .padding(.horizontal, T.spacingSM)
            // Android LiveTvGlassScreen.kt:854-856: Probe, or Stop while running; a disabled one stays focusable.
            Button {
                toggleProbe()
            } label: {
                LiveTVGlassPillLabel(
                    icon: streamProbe.running ? "stop.fill" : "speedometer",
                    text: streamProbe.running
                        ? L10n.string("livetv_probe_stop", fallback: "Stop")
                        : L10n.string("livetv_probe", fallback: "Probe")
                )
                .opacity(probeEnabled ? 1 : 0.5)
            }
            .buttonStyle(LiveTVGlassPillButtonStyle(selected: streamProbe.running))
            .focused($focusedField, equals: .probe)
            Button {
                viewerChoseGuide = true
                panel = .search
            } label: {
                LiveTVGlassPillLabel(icon: "magnifyingglass", text: L10n.string("livetv_glass_search", fallback: "Search"))
            }
            .buttonStyle(LiveTVGlassPillButtonStyle(selected: panel == .search))
            .focused($focusedField, equals: .search)
        }
    }

    // MARK: - Probe (2.2 T7; Android LiveTvStreamQualityUi.kt:562-692)

    /// Back, Android liveTvGlassBackAction order (LiveTvGlassLayout.kt:86-95; dialogs first): the lock dialog, the
    /// catch-up dialog, the programme dialog, the channel menu, the list menu, an open panel, a running probe;
    /// nil leaves Back to the app's root. Overlays keep their own handlers; this is the fallback (2.2 T10).
    private var screenBackAction: (() -> Void)? {
        if lockPrompt != nil { return { lockPrompt = nil } }
        if catchupDetail != nil { return { closeCatchupDialog() } }
        if guideCursor.detail != nil { return { closeProgrammeDialog() } }
        if channelMenu != nil { return { closeChannelMenu() } }
        if listMenu != nil { return { closeListMenu() } }
        switch panel {
        case .search:
            return { closePanel(focus: .search) }
        case .dropdown:
            return { closePanel(focus: .dropdown) }
        case .none:
            break
        }
        if streamProbe.running { return { stopProbe() } }
        // 2.4 T5 (Android LiveTvViewModel.kt:2605-2609): Back with the corner window showing ends Multiview.
        if cornerShowing { return { endMultiviewFromCorner() } }
        return nil
    }

    private var probeEnabled: Bool {
        // 2.4 T5 (Android LiveTvGlassScreen.kt:514): no new probe while the corner window shows.
        streamProbe.running || (!cornerShowing && !model.channels.isEmpty)
    }

    private func toggleProbe() {
        if streamProbe.running {
            stopProbe()
            return
        }
        guard !cornerShowing else { return } // 2.4 T5 (Android LiveTvGlassScreen.kt:263)
        guard probeEnabled else { return }
        previewDebounce?.cancel()
        previewDebounce = nil
        // Single connection (one-stream provider): the preview is released before the probe opens (C0008).
        preview.stop(release: true)
        streamProbe.start(channels: model.channels.map(\.channel), label: dropdownLabel, model: model)
    }

    /// Stops the probe, then previews `pressed` (Select's "ok-preview"), else the focused channel as usual.
    /// With "Preview before full screen" on (2.2.1 T7), no `pressed` previews the last pressed one again (the
    /// probe's end keeps the old preview target) and focus starts nothing.
    private func stopProbe(previewing pressed: IPTVBaseChannel? = nil) {
        streamProbe.stop()
        let previewFirst = model.displaySettings.previewBeforeFullScreen
        var target = pressed
        if target == nil, previewFirst, let id = previewFirstTargetID {
            target = model.channels.first(where: { $0.id == id })?.channel ?? model.preparedLineup.channel(matchingID: id)
        }
        if let channel = target, channel.streamURL != nil, isActive, scenePhase == .active, !cornerShowing {
            previewDebounce?.cancel()
            previewDebounce = nil
            if previewFirst { previewFirstTargetID = channel.id }
            preview.start(channel: channel, model: model)
        } else {
            syncPreview()
        }
    }

    /// The channel's provider name, for the preview's error words.
    private func providerName(for channel: IPTVBaseChannel) -> String {
        model.sources.first(where: { $0.id == channel.sourceID })?.name ?? channel.sourceName
    }

    private var channelCountText: String {
        let count = model.channels.count
        if count == 1 {
            return L10n.format("livetv_glass_channel_count_one", fallback: "%1$d channel", count)
        }
        return L10n.format("livetv_glass_channel_count_other", fallback: "%1$d channels", count)
    }

    private var pickFolderText: String {
        L10n.string("livetv_glass_pick_folder", fallback: "Choose a folder")
    }

    /// Android liveTvGlassDropdownLabel (LiveTvGlassScreen.kt:877-890, fun at :878); nil when no folder or group is shown.
    private var currentFolderLabel: String? {
        switch model.selection {
        case .folder(let sourceID, let folderID)?:
            let section = model.providerSections.first(where: { $0.id == sourceID })
            let folderName = section?.folders.first(where: { $0.id == folderID })?.name ?? ""
            let hasFolderName = !folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if let providerName = section?.name, hasFolderName {
                return L10n.format("livetv_glass_provider_folder", fallback: "%1$s · %2$s", providerName, folderName)
            }
            return hasFolderName ? folderName : pickFolderText
        case .group(let id)?:
            let name = model.groups.first(where: { $0.id == id })?.name ?? ""
            return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? pickFolderText : name
        default:
            return nil
        }
    }

    /// Android LiveTvGlassScreen.kt:725-730.
    private var dropdownLabel: String {
        currentFolderLabel ?? lastFolderLabel ?? pickFolderText
    }

    // MARK: - Focus

    /// The top row's focusable controls in order (2.2.2 T2): Android `LiveTvGlassTopControl.row` minus NFL.
    private let topRowFields: [Field] = [.dropdown, .favorites, .recent, .probe, .search]

    /// The top row takes the arrow keys (2.2.2 T2; Android LiveTvGlassScreen.kt:755-772 at f017f4c63).
    private var topRowTakesKeys: Bool {
        guard panel == .none, !menuOrLockOpen, let field = focusedField else { return false }
        return topRowFields.contains(field)
    }

    /// An arrow on the top row, once per press (2.2.2 T2; Android LiveTvGlassScreen.kt:755-772 at f017f4c63, every
    /// arrow consumed). Up does nothing (Developer decides 1: copy all; Menu opens the sidebar). Down leaves for the
    /// guide; Left/Right step along the row, swallowed at its ends.
    private func topRowMove(_ direction: MoveCommandDirection) {
        if direction == .down {
            topRowLeaveDown()
            return
        }
        guard direction == .left || direction == .right else { return }
        let sign = direction == .left ? -1 : 1
        let index = focusedField.flatMap { topRowFields.firstIndex(of: $0) } ?? -1
        if topRowConsumesHorizontal(index: index, sign: sign, count: topRowFields.count) {
            return
        }
        focusedField = topRowFields[index + sign]
    }

    /// Android livetv-core LiveTvGlassLayout.kt:55-59 liveTvGlassTopRowConsumesHorizontal (2.2.2 T2).
    private func topRowConsumesHorizontal(index: Int, sign: Int, count: Int) -> Bool {
        if count <= 0 { return true }
        if !(0..<count).contains(index) { return true }
        return sign < 0 ? index == 0 : index == count - 1
    }

    /// Down from the top row (2.2.2 T2; Android LiveTvGlassScreen.kt:235-250 focusGuide): no provider focuses
    /// "Add a provider"; else the last focused row, else the first row; no rows does nothing.
    private func topRowLeaveDown() {
        if model.sourcesLoaded && model.sources.isEmpty {
            focusedField = .addProvider
            return
        }
        let target = model.channels.first(where: { $0.id == focusedChannelID }) ?? model.channels.first
        guard let id = target?.id else { return }
        guideScrollRequest = GuideScrollRequest(channelID: id, focus: .channel(id), anchor: nil)
    }

    /// Android livetv-core LiveTvGlassLayout.kt:38-47 liveTvGlassTopControlFor (no NFL).
    private var topControlField: Field {
        switch model.selection {
        case .favorites?:
            return .favorites
        case .recent?:
            return .recent
        default:
            return .dropdown
        }
    }

    private var topFocusKey: TopFocusKey {
        TopFocusKey(
            selection: model.selection,
            channelsEmpty: model.channels.isEmpty,
            hasProvider: hasProvider,
            panel: panel
        )
    }

    /// Android LiveTvGlassScreen.kt:655-665: no guide to show while providers exist focuses the top-row control.
    private func focusTopControlIfNoGuide() {
        // With a menu or lock dialog open, closing it picks the focus (`closeChannelMenu`, `closeListMenu`).
        // 2.4 T51: a tab reached along the top bar keeps the highlight there (`claimEntryFocusAfterTopBar`).
        // 2.4.1 T21: asked last, so its log line stands for a real claim.
        guard panel == .none, !menuOrLockOpen, hasProvider, model.channels.isEmpty else { return }
        guard !TVTopBarAlongBarHold.holdsBack("liveTopControl") else { return }
        let target = topControlField
        DispatchQueue.main.async { focusedField = target }
        // 2.4 T78: rows that vanished under the focus; a first claim of a visit stays a single one.
        if screenHadFocus { confirmLanding(on: target) }
    }

    private var guideEntryKey: GuideEntryKey {
        GuideEntryKey(selection: model.selection, channelsEmpty: model.channels.isEmpty)
    }

    /// A new visit of the screen: the first guide may focus the dropdown again (Android entryGate).
    private func beginVisit() {
        firstGuideOfVisit = true
        viewerChoseGuide = false
        enteredGuideKey = nil
        screenHadFocus = false
        guideEntryWaits = false
        if panel == .none, model.selection != nil, !model.channels.isEmpty {
            enterGuide()
        }
    }

    /// First focus on entering a guide (Android LiveTvGlassLayout.kt:252-262 liveTvGlassEntryFocus, applied
    /// LiveTvGlassGuide.kt:218-254): cursor to now; the channel to restore if it is listed; else the dropdown on
    /// the first guide of a visit the viewer did not choose; else the first row.
    private func enterGuide() {
        // 2.4 T51: held in the top bar, before `enteredGuideKey`/`restoreChannelID`, so both stay for the entry.
        guard model.selection != nil, let first = model.channels.first else { return }
        guard !TVTopBarAlongBarHold.holdsBack("liveGuide") else { return }
        enteredGuideKey = guideEntryKey
        guideEntryWaits = false
        guideCursor = LiveTVGlassGuideCursor.atNow(Date())
        let restoreID = restoreChannelID
        restoreChannelID = nil
        let request: GuideScrollRequest
        if let restoreID, model.channels.contains(where: { $0.id == restoreID }) {
            request = GuideScrollRequest(channelID: restoreID, focus: .channel(restoreID), anchor: .top)
        } else if firstGuideOfVisit && !viewerChoseGuide {
            request = GuideScrollRequest(channelID: first.id, focus: .dropdown, anchor: .top)
        } else {
            request = GuideScrollRequest(channelID: first.id, focus: .channel(first.id), anchor: .top)
        }
        guideScrollRequest = request
        firstGuideOfVisit = false
        confirmLanding(on: request.focus)
    }

    /// 2.4 T78 (device check 5 new fault 3): a claim is one `focusedField` write, and tvOS drops it when its row is not
    /// drawn or enabled yet (the guide sits two hosting controllers deep). The highlight that the closed folder list
    /// gave up then stays in the top bar, where `reclaimFocusIfLost` sees a focused item and does nothing. So: check
    /// that it landed and claim again while it did not. The rules are `LiveTVGlassEntryLanding`.
    /// 2.4 T85 (review 13, 3): only with Streaming Home on, whose bar hold stops the repeats for a viewer who paused on the
    /// tab; off, a claim is made once, as in build 104.
    private func confirmLanding(on target: Field) {
        guard streamingHome else { return }
        landingTask?.cancel()
        LiveTVGlassEntryKeys.install(on: Self.keyWindow())
        // 2.4 T85 (review 13, 7): the key that led here (Menu out of the player) went down before this and does not count.
        let keys = LiveTVGlassEntryKeys.count
        landingKeys = keys
        landingTask = Task { @MainActor in
            var landing = LiveTVGlassEntryLanding()
            while true {
                try? await Task.sleep(nanoseconds: UInt64(LiveTVGlassEntryLanding.interval * 1_000_000_000))
                guard !Task.isCancelled else { return }
                let step = landing.step(
                    focus: Self.landingFocus(),
                    field: focusedField == target ? .target : (focusedField == nil ? .none : .other),
                    claimPending: guideScrollRequest != nil,
                    blocked: panel != .none || menuOrLockOpen || showingSettings || TVTopBarAlongBarHold.isHeld,
                    viewerPressed: LiveTVGlassEntryKeys.count != keys
                )
                switch step {
                case .wait:
                    continue
                case .claimAgain:
                    claimAgain(target, keys: keys)
                case .landed, .standDown, .viewerPressed:
                    if landing.claimsAgain > 0 || step == .viewerPressed {
                        LiveTVGlassLiveTrace.log("entry focus \(step) claimsAgain=\(landing.claimsAgain)")
                    }
                    landingTask = nil
                    return
                }
            }
        }
    }

    /// The same claim once more. A field that kept its value although focus is elsewhere is cleared first: writing the
    /// same value again would do nothing. A key pressed before it takes effect voids it (2.4 T85).
    private func claimAgain(_ target: Field, keys: Int) {
        if focusedField == target { focusedField = nil }
        if case .channel(let id) = target {
            guard model.channels.contains(where: { $0.id == id }) else { return }
            guideScrollRequest = GuideScrollRequest(channelID: id, focus: target, anchor: .top, keysAtClaim: keys)
        } else {
            DispatchQueue.main.async {
                guard keys == LiveTVGlassEntryKeys.count else { return }
                focusedField = target
            }
        }
    }

    /// 2.4 T78 (device check 5 new fault 1: one Menu left the app, cause unknown): where the highlight was when Live TV
    /// left the foreground. `focus=topBar` with `barFor` longer than the Menu press: something had moved the highlight
    /// there before it. `focus=elsewhere`: it was still in the screen, so tvOS left the app from there.
    private func logLeave() {
        let field: String
        switch focusedField {
        case .channel?: field = "row"
        case .options?: field = "rowOptions"
        case .some(let control): field = String(describing: control)
        case nil: field = "none"
        }
        let barFor = TVTopBarAlongBarHold.secondsSinceFocusEnteredBar.map { String(format: "%.1fs", $0) } ?? "never"
        LiveTVGlassLiveTrace.log(
            "leave focus=\(Self.landingFocus()) field=\(field) panel=\(panel) menu=\(menuOrLockOpen) "
                + "enabled=\(inheritedEnabled) barFor=\(barFor)"
        )
    }

    private func cancelLanding() {
        landingTask?.cancel()
        landingTask = nil
    }

    private static func landingFocus() -> LiveTVGlassEntryLanding.Focus {
        if TVTopBarAlongBarHold.isFocusInBar { return .topBar }
        return keyWindowFocusedItem() == nil ? .nothing : .elsewhere
    }

    /// 2.4 T51: focus left the top bar after a move along it: the claim the hold skipped (Add a provider, the
    /// guide entry with the remembered channel, else the top control).
    private func claimEntryFocusAfterTopBar() {
        guard isActive, scenePhase == .active, inheritedEnabled, panel == .none, !menuOrLockOpen else { return }
        if model.sourcesLoaded && model.sources.isEmpty {
            DispatchQueue.main.async { focusedField = .addProvider }
        } else if model.selection != nil && !model.channels.isEmpty {
            enterGuide()
        } else {
            focusTopControlIfNoGuide()
        }
    }

    /// 2.4 T56 (device check 4 fault 1): with no channels there is no focusable field below the bar, so a press
    /// out of the top bar moves nothing natively; claim Add a provider (no provider) or the top control.
    /// 2.4 T67: held or not; a native move that left the bar first wins.
    private func claimEntryFocusOnHeldPress() {
        guard isActive, scenePhase == .active, inheritedEnabled, panel == .none, !menuOrLockOpen,
              model.channels.isEmpty else { return }
        let target: Field = model.sourcesLoaded && model.sources.isEmpty ? .addProvider : topControlField
        DispatchQueue.main.async {
            guard TVTopBarAlongBarHold.isFocusInBar else { return }
            focusedField = target
        }
    }

    // MARK: - Lifecycle and provider import

    private func syncActive() {
        model.setActive(isActive && scenePhase == .active)
    }

    /// Runs `reclaimFocusIfLost` now and twice more, as the lock lifting, the tab showing and the player's
    /// dismissal settle over several runloop turns (2.2.1 T22).
    private func scheduleFocusReclaim() {
        DispatchQueue.main.async { reclaimFocusIfLost() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { reclaimFocusIfLost() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { reclaimFocusIfLost(isLastTry: true) }
    }

    /// A focus claim made while the screen was disabled under the reminder prompt or at alpha 0 under the player
    /// is dropped and never retried, leaving no focused item in the sidebar shell (2.2.1 T22). With nothing
    /// focused anywhere, focus the remembered row, else the top control, else Add provider.
    /// 2.4.1 T21 (build 111, fault 1): not while the top bar holds the highlight. With nothing focused that is 0.8 s at
    /// most, so of `scheduleFocusReclaim`'s tries the one at 1.0 s can still rescue a highlight that did not come back.
    /// Highlight lost only after the first try: the hold's time starts later and the last try is held back too, so one
    /// more follows when that time is over, once per tab change (code review 2, N1).
    private func reclaimFocusIfLost(isLastTry: Bool = false) {
        let uiFocused = Self.keyWindowFocusedItem()
        guard isActive, scenePhase == .active, inheritedEnabled, panel == .none, !menuOrLockOpen,
              focusedField == nil, uiFocused == nil else { return }
        guard !TVTopBarAlongBarHold.holdsBack("liveReclaim") else {
            if isLastTry, TVTopBarAlongBarHold.takeLateRetry() {
                DispatchQueue.main.asyncAfter(deadline: .now() + TVTopBarHoldRule.lateRetryDelay) { reclaimFocusIfLost() }
            }
            return
        }
        if let id = focusedChannelID, model.channels.contains(where: { $0.id == id }) {
            focusedField = .channel(id)
        } else if hasProvider {
            focusedField = topControlField
        } else {
            focusedField = .addProvider
        }
    }

    /// The key window's UIKit focused item (as LiveTVGlassReminders.swift updateModalUp walks to the key window).
    private static func keyWindowFocusedItem() -> UIFocusItem? {
        guard let window = keyWindow() else { return nil }
        return UIFocusSystem.focusSystem(for: window)?.focusedItem
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }
}

// MARK: - Programme box view

/// Android LiveTvGlassProgrammeBox (LiveTvGlassScreen.kt:965-1064): logo, name and minutes left; title;
/// start - end; progress line. Never focusable.
private struct LiveTVGlassProgrammeBox: View {
    let channel: IPTVBaseChannel
    /// The channel's name as shown (`LiveTVGlassModel.displayName`, 2.2.1 T6).
    let displayName: String
    let box: LiveTVGlassModel.ProgrammeBox
    let now: Date
    /// The stream quality line, under the time line and before the title (2.2 T7; Android LiveTvGlassScreen.kt:1018).
    let quality: LiveTVGlassStreamQuality?

    private typealias T = LiveTVGlassTokens

    var body: some View {
        VStack(alignment: .leading, spacing: T.spacingXXS) {
            header
            LiveTVGlassQualityLine(sample: quality)
            if let programme = box.programme {
                programmeLines(programme)
            } else {
                Text(L10n.string("livetv_guide_no_programme", fallback: "No programme"))
                    .font(T.labelSmall)
                    .foregroundColor(T.mutedContent)
                    .lineLimit(1)
            }
        }
        .padding(T.spacingSM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
    }

    private var header: some View {
        HStack(spacing: T.spacingXS) {
            IPTVChannelBadgeView(channel: channel, size: CGSize(width: T.programmeLogoSize, height: T.programmeLogoSize))
            Text(displayName)
                .font(T.labelLarge)
                .foregroundColor(T.content)
                .lineLimit(1)
                .truncationMode(.tail)
            if let timing = timingText {
                Spacer(minLength: 0)
                Text(timing)
                    .font(T.labelSmall)
                    .foregroundColor(T.mutedContent)
                    .lineLimit(1)
            }
        }
    }

    /// Android LiveTvGlassScreen.kt:996-1012: a future programme shows its start time, a current one its minutes left.
    private var timingText: String? {
        guard box.programme != nil else { return nil }
        if box.isFuture, let start = box.programme?.start {
            return Self.shortTime(start)
        }
        guard let minutesLeft = box.minutesLeft else { return nil }
        return L10n.format("livetv_glass_minutes_left", fallback: "%1$d min left", minutesLeft)
    }

    private func programmeLines(_ programme: IPTVProgramme) -> some View {
        VStack(alignment: .leading, spacing: T.spacingXXS) {
            Text(programme.title)
                .font(T.titleSmall)
                .foregroundColor(T.content)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(L10n.format(
                "livetv_glass_programme_times",
                fallback: "%1$s – %2$s",
                Self.shortTime(programme.start),
                Self.shortTime(programme.end)
            ))
            .font(T.labelSmall)
            .foregroundColor(T.mutedContent)
            .lineLimit(1)
            progressLine(Self.progress(of: programme, now: now))
        }
    }

    private func progressLine(_ fraction: CGFloat) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(T.track)
                Capsule()
                    .fill(T.accent)
                    .frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: T.progressLineHeight)
    }

    private static func progress(of programme: IPTVProgramme, now: Date) -> CGFloat {
        let total = programme.end.timeIntervalSince(programme.start)
        guard total > 0 else { return 0 }
        let fraction = now.timeIntervalSince(programme.start) / total
        return CGFloat(min(max(fraction, 0), 1))
    }

    /// Android uses DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT) (LiveTvGlassScreen.kt:1004, :1027).
    private static func shortTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppLocaleManager.shared.locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

// MARK: - Glass pieces

/// A glass panel's layers: optional live blur, backing 0.74, glass fill, hairline border.
/// Android moving blur is off on Live TV (GlassLocals.kt:54-55, GlassScaffold.kt:182).
struct LiveTVGlassPanelFill<S: InsettableShape>: View {
    let shape: S
    var showFill = true
    var showEdge = true

    private typealias T = LiveTVGlassTokens

    var body: some View {
        ZStack {
            if showFill {
                if T.liveBlur {
                    shape.fill(.ultraThinMaterial)
                }
                shape.fill(T.panelBacking)
                shape.fill(T.fill)
            }
            if showEdge {
                shape.strokeBorder(T.border, lineWidth: T.borderWidth)
            }
        }
    }
}

/// Android GlassBar (GlassSurface.kt:89-130): a pill holding controls, padding xs, spacing xxs.
private struct LiveTVGlassBar<Content: View>: View {
    let showEdge: Bool
    let showFill: Bool
    let expands: Bool
    let content: Content

    private typealias T = LiveTVGlassTokens

    init(showEdge: Bool = true, showFill: Bool = true, expands: Bool = false, @ViewBuilder content: () -> Content) {
        self.showEdge = showEdge
        self.showFill = showFill
        self.expands = expands
        self.content = content()
    }

    var body: some View {
        HStack(spacing: T.spacingXXS) {
            content
        }
        .padding(T.spacingXS)
        .frame(maxWidth: expands ? .infinity : nil, alignment: .leading)
        .background(LiveTVGlassPanelFill(shape: Capsule(), showFill: showFill, showEdge: showEdge))
    }
}

/// Android GlassButton content (GlassControls.kt:322-345): icon 22dp, label titleSmall, optional trailing icon.
struct LiveTVGlassPillLabel: View {
    let icon: String
    let text: String
    var trailingIcon: String?

    private typealias T = LiveTVGlassTokens

    var body: some View {
        HStack(spacing: T.spacingSM) {
            Image(systemName: icon)
                .resizable()
                .scaledToFit()
                .frame(width: T.controlIconSize, height: T.controlIconSize)
            Text(text)
                .font(T.titleSmall)
                .lineLimit(1)
                .truncationMode(.tail)
            if let trailingIcon {
                Image(systemName: trailingIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: T.controlIconSize * 0.6, height: T.controlIconSize * 0.6)
            }
        }
    }
}

/// Pill control: padding lg / sm+xxs (GlassControls.kt:327-331); focused = white-ish fill, dark content, scale 1.03;
/// no ring in the top row (Android F8, LiveTvGlassScreen.kt:700-707).
struct LiveTVGlassPillButtonStyle: ButtonStyle {
    let selected: Bool
    var standalone = false

    func makeBody(configuration: Configuration) -> some View {
        LiveTVGlassPillBody(label: configuration.label, selected: selected, standalone: standalone)
    }
}

struct LiveTVGlassPillBody<Label: View>: View {
    let label: Label
    let selected: Bool
    let standalone: Bool
    @Environment(\.isFocused) private var isFocused

    private typealias T = LiveTVGlassTokens

    var body: some View {
        label
            .foregroundColor(isFocused ? T.focusedContent : T.content)
            .padding(.horizontal, T.spacingLG)
            .padding(.vertical, T.spacingSM + T.spacingXXS)
            .background(background)
            .scaleEffect(isFocused ? T.focusedScale : 1)
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }

    @ViewBuilder
    private var background: some View {
        if isFocused {
            Capsule().fill(T.focusedFill)
        } else if selected {
            Capsule().fill(T.selectedFill)
        } else if standalone {
            LiveTVGlassPanelFill(shape: Capsule())
        } else {
            Color.clear
        }
    }
}

/// Guide row: draws nothing of its own (no scale, no ring); the cursor cell carries the focus look
/// (Android LiveTvGlassGuide.kt:722-726: dense, no focus scale).
private struct LiveTVGlassGuideRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
