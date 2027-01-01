import SportsCore
import SwiftUI
import UIKit

private struct SportsNowKey: EnvironmentKey {
    static let defaultValue = Date()
}

extension EnvironmentValues {
    /// The Sports tab's clock: moves once a minute while the tab is on screen.
    var sportsNow: Date {
        get { self[SportsNowKey.self] }
        set { self[SportsNowKey.self] = newValue }
    }
}

extension SportsScreenModel {
    convenience init(profileID: String, loadedCache: IPTVLiveView.LoadedCache) {
        self.init(
            data: SportsData(profileID: profileID),
            channels: SportsChannels(profileID: profileID, loadedCache: loadedCache)
        )
    }
}

/// The Sports tab: the header, the status line under it and the open page. What is open and read is up to `SportsScreenModel`;
/// this screen draws it, moves the highlight and tells the model what happens around it.
struct SportsScreen: View {
    let profileID: String
    let model: SportsScreenModel
    let isSelected: Bool
    /// A player or another full-screen page is over the tab.
    let isCovered: Bool
    /// The sidebar shell, as in `LiveTVGlassScreen`.
    let sidebarShell: Bool
    /// Whether the tab is selected at the moment of asking; `isSelected` is that of the last update.
    let isStillSelected: () -> Bool
    /// Opens the player; for `SportsPlayerHost`.
    let onPlayLiveChannel: SportsPlayerHost.Play
    let onOpenLiveTV: () -> Void

    private typealias T = LiveTVGlassTokens

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var isEnabled
    /// Tells this screen from a rebuilt one that shares its model.
    @State private var screenID = UUID()
    @State private var now = Date()
    @State private var hasLiveTV = false
    @State private var memory = SportsFocusMemory()
    @State private var claimTask: Task<Void, Never>?
    /// Made with the first press. Kept here, as the opener holds it weakly.
    @State private var playerHost: SportsPlayerHost?
    @State private var heldPress = SportsHeldPress()
    @FocusState private var focus: SportsFocusKey?

    private static let postersPerRow = 5

    private var isInFront: Bool { scenePhase == .active }
    private var isOnScreen: Bool { isSelected && !isCovered && isInFront }
    private var isReachable: Bool { isOnScreen && isEnabled && model.window == nil }

    var body: some View {
        layers
            // The sidebar hands the highlight to the page: as on Android it starts on the first poster. Out of the top bar it
            // moves down by itself.
            .defaultFocusIfAvailable($focus, sidebarShell ? model.defaultKey : nil)
            .environment(\.sportsNow, now)
            .background(heldSelect)
            .background(selectDown)
            .onPlayPauseCommand(perform: heldAction(for: focus))
            // Nil on the start page: the press goes on to the tab bar or sidebar, as on every root tab.
            .onExitCommand(perform: model.canGoBack ? { _ = model.back() } : nil)
            .fullScreenCover(item: shownWindow) { shown in
                content(of: shown.window)
                    .background(selectDown)
                    .modifier(ClearPresentationBackgroundIfAvailable())
            }
            .task(id: isOnScreen) { await runClock() }
            .onAppear {
                model.screenAppeared(screenID)
                model.setCovered(isCovered)
                model.setInFront(isInFront)
                model.setShown(isSelected)
                readProviders()
            }
            // A tab change can rebuild the screen without `onChange(of: isSelected)`.
            .onDisappear {
                claimTask?.cancel()
                model.screenDisappeared(screenID, isTabSelected: isStillSelected())
            }
            .onChange(of: isSelected) { _, selected in
                if selected {
                    readProviders()
                } else {
                    memory.forget()
                    model.closeWindow()
                }
                model.setShown(selected)
            }
            .onChange(of: isCovered) { _, covered in model.setCovered(covered) }
            .onChange(of: isInFront) { _, inFront in model.setInFront(inFront) }
            .onReceive(NotificationCenter.default.publisher(for: .iptvSourcesDidChange)) { _ in readProviders() }
            .onChange(of: focus) { _, key in memory.noteFocus(key, isReachable: isReachable) }
            .onChange(of: isReachable, initial: true) { _, reachable in reachabilityChanged(reachable) }
            .onChange(of: model.focusRequest) { _, _ in
                // Not noted as reachable yet: a window closes in this update, and `reachabilityChanged` takes the request.
                guard isReachable, memory.isReachable, let key = model.takeFocusRequest() else { return }
                claim(key)
            }
    }

    private var layers: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: T.spacingMD) {
                header
                SportsStatusText(data: model.data, opener: model.opener)
                pageContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, T.screenInset)
            .padding(.top, T.spacingXL + (sidebarShell ? T.screenSafeTop : 0))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea(edges: sidebarShell ? .all : [.horizontal, .bottom])
        }
    }

    // MARK: - Header

    /// As wide as the screen, so that Down from any place of the top bar lands in it.
    private var header: some View {
        HStack(alignment: .bottom, spacing: T.spacingSM) {
            VStack(alignment: .leading, spacing: 0) {
                Text(SportsWords.sports)
                    .font(T.labelSmall)
                    .foregroundColor(T.mutedContent)
                Text(title)
                    .font(.system(size: 56, weight: .bold))
                    .foregroundColor(T.content)
                    .lineLimit(1)
            }
            Spacer(minLength: T.spacingLG)
            headerButton(.myTeams)
            if hasLiveTV { headerButton(.liveTV) }
            headerButton(.settings)
            headerButton(.refresh)
        }
        .frame(maxWidth: .infinity)
        .focusSection()
    }

    private var title: String {
        switch model.page {
        case .start: return SportsWords.onToday
        case .myTeams: return SportsWords.myTeams
        case .sport(let posterKey): return SportsPoster.poster(forKey: posterKey)?.title ?? SportsWords.sports
        }
    }

    private func headerButton(_ button: SportsHeaderButton) -> some View {
        Button { press(button) } label: { headerLabel(button) }
            .buttonStyle(LiveTVGlassPillButtonStyle(
                selected: button == .myTeams && model.page == .myTeams, standalone: true
            ))
            .focused($focus, equals: .header(button))
            .accessibilityLabel(name(of: button))
    }

    @ViewBuilder
    private func headerLabel(_ button: SportsHeaderButton) -> some View {
        switch button {
        case .myTeams: LiveTVGlassPillLabel(icon: "star", text: SportsWords.myTeams)
        case .liveTV: headerIcon(TVTab.liveTV.symbol)
        case .settings: headerIcon("gearshape")
        case .refresh: headerIcon("arrow.clockwise")
        }
    }

    private func headerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .frame(width: T.controlIconSize, height: T.controlIconSize)
    }

    private func name(of button: SportsHeaderButton) -> String {
        switch button {
        case .myTeams: return SportsWords.myTeams
        case .liveTV: return SportsWords.liveTV
        case .settings: return SportsWords.settings
        case .refresh: return SportsWords.refresh
        }
    }

    private func press(_ button: SportsHeaderButton) {
        switch button {
        case .myTeams: model.open(.myTeams)
        case .liveTV: onOpenLiveTV()
        case .settings: model.show(.settings)
        case .refresh: model.data.refresh()
        }
    }

    /// The Live TV button needs a provider that is on.
    private func readProviders() {
        let sources = (try? IPTVSourceStore().load(profileID: profileID)) ?? []
        let hasOne = sources.contains { $0.isEnabled }
        if hasLiveTV != hasOne { hasLiveTV = hasOne }
    }

    // MARK: - Pages

    @ViewBuilder
    private var pageContent: some View {
        switch model.page {
        case .start: posterRows
        case .myTeams, .sport:
            if let games = model.gamesToday(now: now) {
                gameList(games)
            } else {
                Color.clear
            }
        }
    }

    /// Not lazy: a poster must be there when the highlight is claimed for it.
    private var posterRows: some View {
        let posters = model.posters
        return VStack(spacing: T.spacingMD) {
            ForEach(Array(stride(from: 0, to: posters.count, by: Self.postersPerRow)), id: \.self) { start in
                HStack(spacing: T.spacingMD) {
                    ForEach(posters[start..<min(start + Self.postersPerRow, posters.count)], id: \.key) { poster in
                        posterButton(poster)
                    }
                }
            }
        }
        .focusSection()
    }

    private func posterButton(_ poster: SportsPoster) -> some View {
        Button { model.open(.sport(posterKey: poster.key)) } label: {
            Text(poster.title)
                .font(T.titleSmall)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(LiveTVGlassPillButtonStyle(selected: false, standalone: true))
        .focused($focus, equals: .poster(poster.key))
    }

    // MARK: - Games

    @ViewBuilder
    private func gameList(_ games: [SportsGame]) -> some View {
        if !games.isEmpty {
            ScrollView {
                LazyVStack(spacing: T.spacingSM) {
                    ForEach(games, id: \.id) { gameButton($0) }
                }
                // Room for the highlighted card, which is larger.
                .padding(.horizontal, T.spacingLG)
                .padding(.top, T.spacingXS)
                .padding(.bottom, T.spacingXL)
            }
            .padding(.horizontal, -T.spacingLG)
            .focusSection()
        } else if model.data.status.isComplete {
            Text(SportsWords.noGamesToday)
                .font(T.bodyMedium)
                .foregroundColor(T.mutedContent)
        } else {
            Color.clear
        }
    }

    /// Never disabled, also while its channel is looked for: that would take the highlight away.
    private func gameButton(_ game: SportsGame) -> some View {
        Button {
            guard heldPress.allowsAction() else { return }
            prepareHost()
            model.opener.press(game, key: .item(game.id))
        } label: {
            SportsGameCard(
                game: game, visibility: model.data.visibility, isFinding: model.opener.findingGameID == game.id
            )
        }
        .buttonStyle(SportsGameCardStyle())
        .focused($focus, equals: .item(game.id))
    }

    /// Before everything that may open a channel. The app's closure is that of this moment.
    private func prepareHost() {
        let host = playerHost ?? SportsPlayerHost(profileID: profileID, screenModel: model, onPlay: onPlayLiveChannel)
        host.onPlay = onPlayLiveChannel
        if playerHost == nil { playerHost = host }
        model.opener.host = host
    }

    // MARK: - Windows

    /// Only over its own tab: the page may be left, or a player opened, while the window is up.
    private var shownWindow: Binding<SportsShownWindow?> {
        let shown = isSelected && !isCovered ? model.window.map { SportsShownWindow(window: $0) } : nil
        return Binding(
            get: { shown },
            // The setter closure may be @Sendable in the SDK; SwiftUI calls it on main.
            set: { shown in
                if shown == nil { MainActor.assumeIsolated { model.closeWindow() } }
            }
        )
    }

    @ViewBuilder
    private func content(of window: SportsWindow) -> some View {
        switch window {
        case .settings:
            SportsSettingsWindow { model.closeWindow() }
        case .channels(let chooser):
            SportsChannelChooser(
                chooser: chooser, hasLiveTV: hasLiveTV,
                name: { model.channels.model?.displayName($0) ?? $0.name },
                onChoose: { choose($0, in: chooser) },
                onDone: pressDone,
                onClose: { model.closeWindow() }
            )
        case .ended(let game, _):
            SportsEndedWindow(
                game: game, visibility: model.data.visibility, onDone: pressDone, onClose: { model.closeWindow() }
            )
        }
    }

    private func pressDone() {
        if heldPress.allowsAction() { model.closeWindow() }
    }

    private func choose(_ option: SportsChannelOption, in chooser: SportsChooser) {
        // A second OK while the window goes away would start all over.
        guard heldPress.allowsAction(), model.window == .channels(chooser) else { return }
        prepareHost()
        model.opener.choose(option, in: chooser)
    }

    // MARK: - Held OK and Play/Pause

    private var heldSelect: some View {
        LiveTVGlassHeldSelectInstaller(
            shouldBegin: { isReachable && heldAction(for: focus) != nil },
            onBegan: {
                guard let action = heldAction(for: focus) else { return }
                heldPress.began()
                action()
            },
            // After what the release itself sets off.
            onEnded: { DispatchQueue.main.async { heldPress.ended() } }
        )
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
    }

    private var selectDown: some View {
        SportsSelectDownInstaller { heldPress.ended() }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
    }

    /// What a held OK, or Play/Pause, does on `key`; nil leaves the press alone.
    private func heldAction(for key: SportsFocusKey?) -> (() -> Void)? {
        switch key {
        case .item(let id):
            guard let game = model.data.games.first(where: { $0.id == id }) else { return nil }
            return {
                prepareHost()
                model.opener.hold(game, key: .item(id))
            }
        case .header, .poster, nil: return nil
        }
    }

    // MARK: - Clock

    private func runClock() async {
        guard isOnScreen else { return }
        while !Task.isCancelled {
            now = Date()
            guard await Self.pause(SidebarClockFormat.secondsUntilNextMinute(after: now)) else { return }
        }
    }

    /// False when the task was cancelled.
    private static func pause(_ seconds: TimeInterval) async -> Bool {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        return !Task.isCancelled
    }

    // MARK: - Highlight

    private func reachabilityChanged(_ reachable: Bool) {
        claimTask?.cancel()
        let remembered = memory.noteReachable(reachable)
        if reachable { heldPress.ended() }
        if reachable { claim(model.takeFocusRequest() ?? remembered) }
    }

    /// Moves the highlight to `key`, and once more if tvOS dropped that, unless the viewer moved meanwhile. Nil: the
    /// highlight is the viewer's. In both cases it is given a place after a second if nothing at all has it then.
    /// The task sees the values of this moment, so `reachabilityChanged` cancels it when the page is covered or left.
    private func claim(_ key: SportsFocusKey?) {
        claimTask?.cancel()
        if let key { memory.beginClaim(key) }
        LiveTVGlassEntryKeys.install(on: Self.keyWindow())
        let keysPressed = LiveTVGlassEntryKeys.count
        claimTask = Task { @MainActor in
            if let key {
                guard !Task.isCancelled else { return }
                if !TVTopBarAlongBarHold.holdsBack("sportsClaim") { focus = key }
                // Landed early and elsewhere later: the viewer swiped on, which is no key.
                guard await Self.pause(0.1) else { return }
                let landedEarly = hasLanded(on: key)
                guard await Self.pause(0.15) else { return }
                if !landedEarly, !hasLanded(on: key), LiveTVGlassEntryKeys.count == keysPressed,
                   !TVTopBarAlongBarHold.holdsBack("sportsClaimAgain") {
                    // Writing the value it has already does nothing.
                    if focus == key {
                        focus = nil
                        await Task.yield()
                    }
                    guard !Task.isCancelled else { return }
                    focus = key
                }
                guard await Self.pause(0.75) else { return }
                memory.endClaim(focus: focus)
            } else {
                guard await Self.pause(1) else { return }
            }
            guard Self.focusedItem() == nil else { return }
            if TVTopBarAlongBarHold.holdsBack("sportsRescue") {
                guard TVTopBarAlongBarHold.takeLateRetry(), await Self.pause(TVTopBarHoldRule.lateRetryDelay),
                      Self.focusedItem() == nil, !TVTopBarAlongBarHold.holdsBack("sportsRescueLate") else { return }
            }
            focus = key ?? model.defaultKey
        }
    }

    /// The field alone can name a key whose claim was dropped.
    private func hasLanded(on key: SportsFocusKey) -> Bool {
        focus == key && Self.focusedItem() != nil && !TVTopBarAlongBarHold.isFocusInBar
    }

    private static func focusedItem() -> UIFocusItem? {
        guard let window = keyWindow() else { return nil }
        return UIFocusSystem.focusSystem(for: window)?.focusedItem
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }
}

/// The line under the header. It keeps its height when empty, so that the page does not jump.
private struct SportsStatusText: View {
    let data: SportsData
    let opener: SportsGameOpener
    @Environment(\.sportsNow) private var now

    var body: some View {
        Text(text ?? " ")
            .font(LiveTVGlassTokens.labelSmall)
            .foregroundColor(LiveTVGlassTokens.mutedContent)
            .lineLimit(1)
    }

    /// The pressed game comes before the state of the schedule.
    private var text: String? {
        if opener.isRunning { return SportsWords.findingChannel }
        if opener.hasPlaybackError { return SportsWords.playbackError }
        // No page here is a team list: those are read for the picker of My Teams.
        let line = SportsStatusLine(status: data.status, isLoading: data.isLoading, isTeamList: false)
        return SportsWords.text(for: line, now: now)
    }
}

/// `SportsWindow` for `fullScreenCover`. Two windows never follow each other without a closed one between them, so the card or
/// button that opened it tells them apart.
private struct SportsShownWindow: Identifiable {
    let window: SportsWindow
    var id: SportsFocusKey { window.openerKey }
}

/// The dimmed page, and on it the panel of a window. A cover and no panel in the page: nothing beside it can take the
/// highlight, and Back cannot reach the tab under it.
struct SportsWindowFrame<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
                .ignoresSafeArea()
            LiveTVGlassPanelShell(width: width, height: height, content: content)
        }
        .onExitCommand(perform: onClose)
    }
}

/// The window of the Sports settings.
private struct SportsSettingsWindow: View {
    let onClose: () -> Void

    private typealias T = LiveTVGlassTokens

    @FocusState private var isDoneFocused: Bool

    var body: some View {
        SportsWindowFrame(width: 900, height: 320, onClose: onClose) {
            VStack(alignment: .leading, spacing: T.spacingLG) {
                Text(SportsWords.settings)
                    .font(.system(size: 40, weight: .bold))
                    .foregroundColor(T.content)
                Spacer(minLength: 0)
                Button(action: onClose) {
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
