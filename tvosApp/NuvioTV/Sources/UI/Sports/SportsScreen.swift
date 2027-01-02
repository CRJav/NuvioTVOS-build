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

/// The Sports tab: the open page, on the start page and My Teams under a header and the status line. What is open and
/// read is up to `SportsScreenModel`; this screen draws it, moves the highlight and tells the model what happens around it.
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
    /// The same for what was found of a finished game.
    let onPlaySportsFilm: SportsPlayerHost.PlayFilm
    let onOpenLiveTV: () -> Void

    private typealias T = LiveTVGlassTokens

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var isEnabled
    /// Tells this screen from a rebuilt one that shares its model.
    @State private var screenID = UUID()
    @State private var now = Date()
    /// Every provider of the profile, in the order of the provider list.
    @State private var providers: [SportsSettingsProvider] = []
    @State private var providersTask: Task<Void, Never>?
    @State private var memory = SportsFocusMemory()
    @State private var claimTask: Task<Void, Never>?
    /// Made with the first press. Kept here, as the opener holds it weakly.
    @State private var playerHost: SportsPlayerHost?
    @State private var heldPress = SportsHeldPress()
    @State private var viewerMoves = SportsViewerMoves()
    @FocusState private var focus: SportsFocusKey?

    private static let startPageBottom: CGFloat = 40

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
            .onPlayPauseCommand(perform: playPauseAction(for: focus))
            // Nil on the start page: the press goes on to the tab bar or sidebar, as on every root tab.
            .onExitCommand(perform: model.canGoBack ? { _ = model.back() } : nil)
            .fullScreenCover(item: shownWindow) { shown in
                content(of: shown.window)
                    .background(selectDown)
                    .modifier(ClearPresentationBackgroundIfAvailable())
            }
            .task(id: isOnScreen) { await runClock() }
            .onAppear {
                // A new screen has no highlight yet, whatever the one before left in the model.
                changeMemory { _ in }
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
                    changeMemory { $0.forget() }
                    model.closeWindow()
                }
                model.setShown(selected)
            }
            .onChange(of: isCovered) { _, covered in model.setCovered(covered) }
            .onChange(of: isInFront) { _, inFront in model.setInFront(inFront) }
            .onReceive(NotificationCenter.default.publisher(for: .iptvSourcesDidChange)) { _ in
                readProviders()
                model.providersChanged()
            }
            .onChange(of: focus) { _, key in
                changeMemory { $0.noteFocus(key, isReachable: isReachable) }
                if case .soccerLeague(let leagueKey) = key { model.noteHighlighted(soccerLeague: leagueKey) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { note in
                let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
                if let context, !context.focusHeading.isEmpty { viewerMoves.directions += 1 }
            }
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
            page
                .padding(.horizontal, T.screenInset)
                .padding(.top, T.spacingXL + (sidebarShell ? T.screenSafeTop : 0))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .ignoresSafeArea(edges: sidebarShell ? .all : [.horizontal, .bottom])
            if let notice = model.recordingNotice { noticeLine(notice) }
        }
    }

    /// Only text over the page: nothing to highlight or press.
    private func noticeLine(_ notice: SportsRecordingNotice) -> some View {
        let names = SportsChannelNames(game: notice.game, visibility: model.data.visibility, displayed: displayedName)
        return Text(SportsWords.text(for: notice, channelName: names.name, now: now))
            .font(T.titleSmall)
            .foregroundColor(T.content)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, T.spacingLG)
            .padding(.vertical, T.spacingSM + T.spacingXXS)
            .background(LiveTVGlassPanelFill(shape: Capsule()))
            .padding(T.screenInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    /// The channel's name as the player shows it.
    private func displayedName(of channel: IPTVBaseChannel) -> String {
        model.channels.model?.displayName(channel) ?? channel.name
    }

    @ViewBuilder
    private var page: some View {
        if case .sport(let posterKey) = model.page {
            sportPage(posterKey)
        } else {
            VStack(alignment: .leading, spacing: T.spacingMD) {
                header
                SportsStatusText(model: model)
                pageContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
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
                HStack(alignment: .firstTextBaseline, spacing: T.spacingMD) {
                    Text(model.page == .myTeams ? SportsWords.myTeams : SportsWords.onToday)
                        .font(.system(size: 56, weight: .bold))
                        .foregroundColor(T.content)
                        .lineLimit(1)
                    if model.page == .start {
                        Text(SportsWords.starHint)
                            .font(T.labelSmall)
                            .foregroundColor(T.mutedContent)
                            .lineLimit(1)
                    }
                }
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
        case .myTeams: model.pressMyTeams()
        case .liveTV: onOpenLiveTV()
        case .settings: model.show(.settings)
        case .refresh: model.data.refresh()
        }
    }

    /// The Live TV button needs a provider that is on.
    private var hasLiveTV: Bool { providers.contains(where: \.isOn) }

    /// Off the main actor: the store reads the Keychain. The last call counts.
    private func readProviders() {
        providersTask?.cancel()
        let profileID = profileID
        providersTask = Task { @MainActor in
            let sources = await Task.detached(priority: .userInitiated) {
                (try? IPTVSourceStore().load(profileID: profileID)) ?? []
            }.value
            guard !Task.isCancelled else { return }
            let read = sources.map { SportsSettingsProvider(id: $0.id.uuidString, name: $0.name, isOn: $0.isEnabled) }
            if providers != read { providers = read }
        }
    }

    // MARK: - Pages

    @ViewBuilder
    private var pageContent: some View {
        if model.page == .start {
            startPage
        } else {
            SportsMyTeamsPage(model: model, focus: $focus, onPressGame: pressGame)
        }
    }

    private func sportPage(_ posterKey: String) -> some View {
        // As it is now: the page must be drawn anew when it changes.
        let memory = memory
        return SportsSportPage(
            model: model, posterKey: posterKey, focus: $focus, highlighted: focus, isHeld: { memory.holds($0) },
            sidebarShell: sidebarShell, onClaim: { claim($0) },
            onPressGame: pressGame, onPressLeague: pressLeague, onPressFightCard: pressFightCard, onPressReplay: pressReplay
        )
    }

    /// The live card's place and the posters share the height down to `startPageBottom`; nothing here scrolls.
    private var startPage: some View {
        VStack(spacing: T.spacingMD) {
            SportsLiveCardSlot(model: model, focus: $focus, onPress: pressLiveCard)
            SportsPosterGrid(model: model, focus: $focus, onOpen: openPage(of:))
        }
        .padding(.bottom, Self.startPageBottom)
        .onChange(of: model.channels.isFirstLoadRunning) { _, isRunning in
            if !isRunning { model.liveCard.update() }
        }
        .onChange(of: model.opener.hasPlaybackError) { _, hasError in
            if hasError { model.liveCard.update() }
        }
    }

    private func openPage(of poster: SportsPoster) {
        guard heldPress.allowsAction() else { return }
        model.open(.sport(posterKey: poster.key))
    }

    private func pressLiveCard() {
        guard heldPress.allowsAction(), let game = model.liveCard.game else { return }
        prepareHost()
        model.opener.press(game, key: .liveCard)
    }

    /// The poster may move to another place; the highlight goes with it.
    private func toggleStar(posterKey: String) {
        model.data.toggleStar(posterKey: posterKey)
        claim(.poster(posterKey))
    }

    /// The same for the pill of a soccer league.
    private func toggleSoccerStar(leagueKey: String) {
        model.data.toggleSoccerStar(leagueKey: leagueKey)
        claim(.soccerLeague(leagueKey))
    }

    // MARK: - Games

    private func pressGame(_ game: SportsGame) {
        guard heldPress.allowsAction() else { return }
        prepareHost()
        model.opener.press(game, key: .item(game.id))
    }

    /// Not by the release of the held OK that starred it.
    private func pressLeague(_ key: String) {
        guard heldPress.allowsAction() else { return }
        model.choose(soccerLeague: key == SoccerLeagueRow.allLeaguesKey ? nil : key)
    }

    private func pressFightCard(_ card: FightCard) {
        guard heldPress.allowsAction() else { return }
        model.openFightCard(card)
    }

    private func pressReplay(_ replay: SportsFightReplay) {
        guard heldPress.allowsAction() else { return }
        prepareHost()
        let title = SportsWords.title(
            of: replay, showsAllScores: model.data.visibility.showsAllScores, cards: model.data.fights.allCards
        )
        model.opener.play(replay.id.replay, title: title)
    }

    /// Before everything that may open a channel or a window of a game. The app's closures are those of this moment.
    private func prepareHost() {
        let host = playerHost ?? SportsPlayerHost(
            profileID: profileID, screenModel: model, onPlay: onPlayLiveChannel, onPlayFilm: onPlaySportsFilm
        )
        host.onPlay = onPlayLiveChannel
        host.onPlayFilm = onPlaySportsFilm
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
            SportsSettingsWindow(data: model.data, providers: providers) { model.closeWindow() }
        case .teamPicker(let picker):
            SportsTeamPickerWindow(picker: picker) { model.closeWindow() }
        case .channels(let chooser):
            SportsChannelChooser(
                chooser: chooser, data: model.data, hasLiveTV: hasLiveTV,
                displayedName: displayedName,
                allowsPress: { heldPress.allowsAction() && model.window == window },
                onChoose: { choose($0, in: chooser) },
                onDone: pressDone,
                onClose: { model.closeWindow() }
            )
        case .ended(let ended, _):
            SportsEndedWindow(
                ended: ended, data: model.data,
                displayedName: displayedName,
                onShowFinalScore: { showFinalScore(of: ended, in: window) },
                onChoose: { play($0, of: ended, in: window) },
                onDone: pressDone,
                onClose: { model.closeWindow() }
            )
        case .fightCard(let card, _):
            SportsFightCardWindow(card: card, onDone: pressDone, onClose: { model.closeWindow() })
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

    private func play(_ choice: SportsEndedChoice, of ended: SportsEndedGame, in window: SportsWindow) {
        guard heldPress.allowsAction(), model.window == window else { return }
        prepareHost()
        model.opener.play(choice, of: ended, title: SportsWords.filmTitle(of: ended.game))
    }

    /// False when the press did not count.
    private func showFinalScore(of ended: SportsEndedGame, in window: SportsWindow) -> Bool {
        guard heldPress.allowsAction(), model.window == window else { return false }
        model.opener.showFinalScore(of: ended)
        return true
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
        SportsSelectDownInstaller {
            heldPress.ended()
            viewerMoves.oks += 1
        }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
    }

    /// Play/Pause lists the channels of a game, as a held OK does. It does not star a poster or a league: only a held OK does,
    /// as on Android.
    private func playPauseAction(for key: SportsFocusKey?) -> (() -> Void)? {
        switch key {
        case .poster, .soccerLeague: return nil
        default: return heldAction(for: key)
        }
    }

    /// What a held OK does on `key`; nil leaves the press alone.
    private func heldAction(for key: SportsFocusKey?) -> (() -> Void)? {
        switch key {
        case .item(let id):
            guard let game = model.data.games.first(where: { $0.id == id }) else { return nil }
            return {
                prepareHost()
                model.opener.hold(game, key: .item(id))
            }
        case .liveCard:
            guard let game = model.liveCard.game else { return nil }
            return {
                prepareHost()
                model.opener.hold(game, key: .liveCard)
            }
        case .poster(let posterKey): return { toggleStar(posterKey: posterKey) }
        case .soccerLeague(let leagueKey) where leagueKey != SoccerLeagueRow.allLeaguesKey:
            return { toggleSoccerStar(leagueKey: leagueKey) }
        case .header, .allSports, .sport, .tab, .filter, .soccerLeague, .team, .fightCategory, nil: return nil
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

    /// The only way to change `memory`: the live card keeps its game while the highlight is on it or comes back to it.
    @discardableResult
    private func changeMemory<Value>(_ change: (inout SportsFocusMemory) -> Value) -> Value {
        var changed = memory
        let result = change(&changed)
        memory = changed
        model.liveCard.isHeld = changed.holds(.liveCard)
        return result
    }

    private func reachabilityChanged(_ reachable: Bool) {
        claimTask?.cancel()
        let remembered = changeMemory { $0.noteReachable(reachable) }
        if reachable { heldPress.ended() }
        if reachable { claim(model.takeFocusRequest() ?? remembered, isReturn: true) }
    }

    /// Moves the highlight to `key`, and again while tvOS drops that or takes it away (`SportsFocusReturn`). Nil: the
    /// highlight is the viewer's. In both cases it is given a place after a second if nothing at all has it then.
    /// The task sees the values of this moment, so `reachabilityChanged` cancels it when the page is covered or left.
    /// `isReturn`: the page was just uncovered, which leaves a line in Export Diagnostics.
    private func claim(_ key: SportsFocusKey?, isReturn: Bool = false) {
        claimTask?.cancel()
        if let key { changeMemory { $0.beginClaim(key) } }
        LiveTVGlassEntryKeys.install(on: Self.keyWindow())
        let keysPressed = LiveTVGlassEntryKeys.count
        let oks = viewerMoves.oks
        let directions = viewerMoves.directions
        claimTask = Task { @MainActor in
            var watch = SportsFocusReturn(wanted: key)
            var isWatched = false
            defer {
                if isReturn {
                    PlaybackDiagnosticLogStore.shared.append(source: "SportsFocus", message: watch.line(wasCut: !isWatched))
                }
            }
            guard !Task.isCancelled else { return }
            if let key, !TVTopBarAlongBarHold.holdsBack("sportsClaim") { focus = key }
            var time: TimeInterval = 0
            for next in SportsFocusReturn.lookTimes {
                let isCut = !(await Self.pause(next - time))
                time = next
                let move: SportsFocusReturn.ViewerMove? = LiveTVGlassEntryKeys.count != keysPressed ? .key
                    : viewerMoves.oks != oks ? .ok
                    : viewerMoves.directions != directions ? .direction : nil
                let step = watch.look(at: time, place: place(seenFrom: key), viewerMove: move, isReachable: memory.isReachable)
                if isCut { return }
                if step == .claimAgain, let key, !TVTopBarAlongBarHold.holdsBack("sportsClaimAgain") {
                    changeMemory { $0.beginClaim(key) }
                    // Writing the value it has already does nothing.
                    if focus == key {
                        focus = nil
                        await Task.yield()
                    }
                    guard !Task.isCancelled else { return }
                    focus = key
                }
                if step == .stop || (step == .wait && time >= SportsFocusReturn.duration) { break }
            }
            isWatched = true
            changeMemory { $0.endClaim(focus: focus) }
            if time < SportsFocusReturn.duration {
                guard await Self.pause(SportsFocusReturn.duration - time) else { return }
            }
            guard Self.focusedItem() == nil else { return }
            if TVTopBarAlongBarHold.holdsBack("sportsRescue") {
                guard TVTopBarAlongBarHold.takeLateRetry(), await Self.pause(TVTopBarHoldRule.lateRetryDelay),
                      Self.focusedItem() == nil, !TVTopBarAlongBarHold.holdsBack("sportsRescueLate") else { return }
            }
            focus = key ?? model.defaultKey
            // What `key` names can be gone from the page: a game that ended under a window.
            guard key != nil, await Self.pause(0.25), Self.focusedItem() == nil,
                  !TVTopBarAlongBarHold.holdsBack("sportsRescueDefault") else { return }
            focus = model.defaultKey
        }
    }

    /// The field alone can name a key whose claim was dropped.
    private func place(seenFrom key: SportsFocusKey?) -> SportsFocusReturn.Place {
        guard Self.focusedItem() != nil else { return .nothing }
        if TVTopBarAlongBarHold.isFocusInBar { return .bar }
        guard let focus else { return .outside }
        return focus == key ? .wanted : .page(focus)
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

/// What only the viewer does, counted beside the keys of `LiveTVGlassEntryKeys`. A class, so that counting draws nothing anew.
private final class SportsViewerMoves {
    var oks = 0
    /// Moves of the highlight that had a direction.
    var directions = 0
}

/// The line under the header or title. It keeps its height when empty, so that the page does not jump.
struct SportsStatusText: View {
    let model: SportsScreenModel
    @Environment(\.sportsNow) private var now

    var body: some View {
        Text(text ?? " ")
            .font(LiveTVGlassTokens.labelSmall)
            .foregroundColor(LiveTVGlassTokens.mutedContent)
            .lineLimit(1)
    }

    /// The pressed game comes before the state of the schedule.
    private var text: String? {
        if model.opener.isRunning { return SportsWords.findingChannel }
        if model.opener.hasPlaybackError { return SportsWords.playbackError }
        if model.needsLeagueForTeams { return nil }
        let data = model.data
        let line = SportsStatusLine(status: data.status, isLoading: data.isLoading, isTeamList: model.choice.tab == .teams)
        return SportsWords.text(for: line, now: now)
    }
}

/// `SportsWindow` for `fullScreenCover`. Two windows never follow each other without a closed one between them, so the card or
/// button that opened it tells them apart.
private struct SportsShownWindow: Identifiable {
    let window: SportsWindow
    var id: SportsFocusKey { window.openerKey }
}

/// The dimmed page, and on it the panel of a window.
struct SportsWindowFrame<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        SportsWindowBackdrop(onBack: onClose) {
            LiveTVGlassPanelShell(width: width, height: height, content: content)
        }
    }
}

/// The dimmed page under a window, for content with a panel of its own. A cover and no panel in the page: nothing beside it can
/// take the highlight, and Back cannot reach the tab under it.
struct SportsWindowBackdrop<Content: View>: View {
    let onBack: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
                .ignoresSafeArea()
            content()
        }
        .onExitCommand(perform: onBack)
    }
}
