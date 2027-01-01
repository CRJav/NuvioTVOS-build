import Foundation
import Observation
import SportsCore

/// A window over a page of the Sports tab.
enum SportsWindow: Equatable, Sendable {
    case settings
    /// The choice of teams for My Teams. It ends with the window.
    case teamPicker(SportsTeamPicker)
    /// The channels of a game to choose from.
    case channels(SportsChooser)
    /// A pressed game that is over.
    case ended(SportsEndedGame, openerKey: SportsFocusKey)
    /// The bouts of a fight card.
    case fightCard(FightCard, openerKey: SportsFocusKey)

    /// The button or card that opened it.
    var openerKey: SportsFocusKey {
        switch self {
        case .settings: return .header(.settings)
        case .teamPicker: return .header(.myTeams)
        case .channels(let chooser): return chooser.openerKey
        case .ended(_, let openerKey), .fightCard(_, let openerKey): return openerKey
        }
    }
}

struct SportsChooser: Equatable, Sendable {
    /// As it was read right before.
    let game: SportsGame
    /// The best first.
    let options: [SportsChannelOption]
    /// The card that was pressed.
    let openerKey: SportsFocusKey
    /// `SportsChannelAnswer.isComplete`: false when more channels may come.
    let isComplete: Bool
    /// "Record this game". It ends with the window.
    let recording: SportsGameRecording
}

/// Asks the screen to move the highlight. The number tells two requests for the same key apart.
struct SportsFocusRequest: Equatable, Sendable {
    let key: SportsFocusKey
    let number: Int
}

/// The Sports tab of one profile: the open page and window, and when the data and the channels are read. It outlives the
/// screen, which a tab change can rebuild.
@MainActor @Observable
final class SportsScreenModel {
    let data: SportsData
    let channels: SportsChannels
    /// Its `host` is set by the screen.
    let opener: SportsGameOpener
    /// The live game of the start page.
    let liveCard: SportsLiveCard

    private(set) var page = SportsPage.start
    /// On the page of a sport. It stays over a tab change.
    private(set) var choice = SportsPageChoice()
    private(set) var window: SportsWindow? {
        didSet {
            guard oldValue != window else { return }
            // Here and not when the object goes: SwiftUI can keep it, and it would go on asking beside the stream just opened.
            if case .ended(let ended, _) = oldValue { ended.stop() }
            if case .channels(let chooser) = oldValue { chooser.recording.stop() }
        }
    }
    private(set) var focusRequest: SportsFocusRequest?
    /// Shown for a few seconds over the page, without a key press.
    private(set) var recordingNotice: SportsRecordingNotice?

    private static let noticeTime: TimeInterval = 4
    private static let loadStep: TimeInterval = 1

    @ObservationIgnored private let recorder: any SportsRecorder
    @ObservationIgnored private let sleep: SportsFeedReader.Sleep
    @ObservationIgnored private var noticeEnd: Task<Void, Never>?
    @ObservationIgnored private var loadWatch: Task<Void, Never>?
    @ObservationIgnored private var isShown = false
    @ObservationIgnored private var isCovered = false
    @ObservationIgnored private var isInFront = true
    @ObservationIgnored private var screenID: UUID?
    @ObservationIgnored private var requestCount = 0

    /// Tests pass their own `sleep`.
    init(
        data: SportsData, channels: SportsChannels, recorder: any SportsRecorder, memory: SportsSessionMemory = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping SportsFeedReader.Sleep = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) {
        self.data = data
        self.channels = channels
        self.recorder = recorder
        self.sleep = sleep
        opener = SportsGameOpener(data: data, channels: channels, recorder: recorder, memory: memory, now: now)
        liveCard = SportsLiveCard(data: data, channels: channels, memory: memory, now: now, sleep: sleep)
        opener.showWindow = { [weak self] in self?.window = $0 }
        opener.closeWindow = { [weak self] in self?.closeWindow() }
        opener.scheduled = { [weak self] in
            self?.closeWindow()
            self?.showNotice($0)
        }
        data.startPageChanged = { [weak liveCard] in liveCard?.update() }
    }

    /// The posters of the start page, in its order.
    var posters: [SportsPoster] { SportsPoster.ordered(starred: data.settings.starredSports) }

    /// Where the highlight goes on the open page when nothing else says so.
    var defaultKey: SportsFocusKey {
        switch page {
        case .start: return posters.first.map { .poster($0.key) } ?? .header(.myTeams)
        case .myTeams: return .header(.myTeams)
        case .sport(let posterKey):
            return SportsPoster.poster(forKey: posterKey)?.page == .fight ? .fightCategory(nil) : .tab(.fixtures)
        }
    }

    /// The games of the soccer page by league, or those of the chosen league alone.
    var soccerGroups: [SoccerLeagueGroup] {
        guard let league = choice.soccerLeague else { return data.soccerGroups }
        return data.soccerGroups.filter { $0.league.key == league }
    }

    /// Whether the tab lets a channel or window of a game open now.
    var mayOpenPlayer: Bool { isShown && !isCovered && isInFront && window == nil }
}

// MARK: - Pages and windows

extension SportsScreenModel {
    func open(_ page: SportsPage) {
        guard page != self.page else { return }
        opener.stop()
        show(page)
        request(defaultKey)
    }

    /// Whether Back has something to do here; if not, the press belongs to the tab bar or sidebar.
    var canGoBack: Bool { opener.isRunning || window != nil || page != .start }

    /// Stops the opening of a game, else closes the window, else goes to the start page. False when there was nothing to do.
    @discardableResult
    func back() -> Bool {
        if opener.isRunning {
            opener.stop()
            return true
        }
        if window != nil {
            closeWindow()
            return true
        }
        guard page != .start else { return false }
        goToStart()
        return true
    }

    /// The "All sports" pill. Unlike Back it does not stop at a game that is being opened.
    func goToStart() {
        guard page != .start else { return }
        opener.stop()
        let key = page.returnKey
        show(.start)
        request(key ?? defaultKey)
    }

    /// The My Teams button: goes to the page, and on it opens the choice of teams.
    func pressMyTeams() {
        guard page == .myTeams else { return open(.myTeams) }
        if window == nil { show(.teamPicker(SportsTeamPicker(data: data))) }
    }

    /// For a header button. The windows of a game come from `opener`.
    func show(_ window: SportsWindow) {
        opener.stop()
        self.window = window
    }

    func closeWindow() {
        guard let window else { return }
        self.window = nil
        request(window.openerKey)
    }

    /// The key to claim, once.
    func takeFocusRequest() -> SportsFocusKey? {
        guard let focusRequest else { return nil }
        self.focusRequest = nil
        return focusRequest.key
    }

    private func show(_ page: SportsPage) {
        opener.clearError()
        self.page = page
        choice = SportsPageChoice()
        if isShown { readPage() }
        liveCard.update()
    }

    private func readPage() {
        if let dataPage = page.dataPage(for: choice) {
            data.open(dataPage)
        } else {
            data.close()
        }
    }

    private func request(_ key: SportsFocusKey) {
        requestCount += 1
        focusRequest = SportsFocusRequest(key: key, number: requestCount)
    }
}

// MARK: - What is chosen on a page

extension SportsScreenModel {
    func choose(tab: SportsPageTab) {
        guard tab != .teams || page.hasTeams else { return }
        change { $0.tab = tab }
    }

    func choose(filter: SportsFixtureFilter) {
        change { $0.filter = filter }
    }

    /// Nil chooses all leagues. The Fixtures tab has them already and only shows fewer.
    func choose(soccerLeague: String?) {
        change { $0.soccerLeague = soccerLeague }
    }

    /// The soccer league the Teams pill would open now; nil means none, and the tab asks for one.
    var leagueForTeams: String? {
        let highlighted = choice.highlightedSoccerLeague
        return SoccerLeagueRow.teamsLeague(
            lastHighlighted: highlighted == SoccerLeagueRow.allLeaguesKey ? nil : highlighted, selected: choice.soccerLeague
        )
    }

    /// The Teams tab of the soccer page is open without a league. Nothing is read then: `data` has the page before.
    var needsLeagueForTeams: Bool { page.dataPage(for: choice) == nil }

    /// The Teams pill. On the soccer page it also chooses the league highlighted last; without any the tab asks for one.
    func pressTeams() {
        guard page.hasTeams else { return }
        let league = leagueForTeams
        change {
            $0.soccerLeague = league
            $0.tab = .teams
        }
    }

    /// `key`: that of the league, or `SoccerLeagueRow.allLeaguesKey`.
    func noteHighlighted(soccerLeague key: String) {
        if choice.highlightedSoccerLeague != key { choice.highlightedSoccerLeague = key }
    }

    /// Nil chooses all. The page has every category already and only shows fewer.
    func choose(fightCategory: FightCategory?) {
        change { $0.fightCategory = fightCategory }
    }

    private func change(_ edit: (inout SportsPageChoice) -> Void) {
        var changed = choice
        edit(&changed)
        guard changed != choice else { return }
        opener.stop()
        opener.clearError()
        choice = changed
        if isShown { readPage() }
    }
}

// MARK: - Fights

/// What a fight page shows of the chosen category.
extension SportsScreenModel {
    private static let maxFightEvents = 3

    /// Earliest first.
    var upcomingFightCards: [FightCard] { data.fights.upcoming.filter(isChosen) }

    /// The next events of boxing and WWE, whose pages have one category. Pressing one opens nothing: there is no more to tell.
    var fightEvents: [TheSportsDBFeed.Event] { Array(data.fights.events.prefix(Self.maxFightEvents)) }

    /// The cards of the last days nobody has a replay of yet, newest first. They stand before `fightReplays`.
    var fightCardsWithoutReplay: [FightCard] { data.fights.withoutReplay.filter(isChosen) }

    /// The viewer's first source first, in each the newest on top.
    var fightReplays: [SportsFightReplay] {
        guard let category = choice.fightCategory else { return data.fights.replays }
        return data.fights.replays.filter { $0.category == category }
    }

    /// OK on a card: the window with its bouts.
    func openFightCard(_ card: FightCard) {
        if window == nil { show(.fightCard(card, openerKey: .fightCard(card))) }
    }

    private func isChosen(_ card: FightCard) -> Bool {
        guard let category = choice.fightCategory else { return true }
        return FightCategory.categories(forLeagueKey: card.leagueKey).contains(category)
    }
}

// MARK: - When it is read

/// `liveCard.update()` at the end of each: the card itself stops when the start page is not read any more.
extension SportsScreenModel {
    /// The tab is selected and on screen, or was left. The page stays over a tab change.
    func setShown(_ shown: Bool) {
        if !shown { opener.stop() }
        guard shown != isShown else { return }
        isShown = shown
        if shown {
            readPage()
            channels.open()
            refreshRecorder()
        } else {
            data.close()
            channels.close()
            loadWatch?.cancel()
            showNotice(nil)
            opener.clearError()
            if window != nil { window = nil }
            if focusRequest != nil { focusRequest = nil }
        }
        liveCard.update()
    }

    /// A player is over the tab. The channels stay open for it: it may need the next one.
    func setCovered(_ isCovered: Bool) {
        self.isCovered = isCovered
        if isCovered {
            opener.stop()
            pauseEndedGame()
            stopRecordingSearch()
        }
        data.setPlayerUp(isCovered)
        if !isCovered {
            resumeTeamPicker()
            resumeEndedGame()
        }
        liveCard.update()
    }

    func setInFront(_ isInFront: Bool) {
        self.isInFront = isInFront
        if !isInFront {
            opener.stop()
            // Before the channels end its lookup, whose empty answer would count.
            pauseEndedGame()
            stopRecordingSearch()
        }
        data.setInFront(isInFront)
        channels.setInFront(isInFront)
        if isInFront {
            resumeTeamPicker()
            resumeEndedGame()
            // The background ended a first load; it begins again now.
            if isShown { watchFirstLoad() }
        }
        liveCard.update()
    }

    /// After `data` may read again.
    private func resumeTeamPicker() {
        if case .teamPicker(let picker) = window { picker.resume() }
    }

    private func pauseEndedGame() {
        if case .ended(let ended, _) = window { ended.pause() }
    }

    /// After `channels` may read again.
    private func resumeEndedGame() {
        if isInFront, !isCovered, case .ended(let ended, _) = window { ended.resume() }
    }

    private func stopRecordingSearch() {
        if case .channels(let chooser) = window { chooser.recording.stopSearch() }
    }

    /// A new screen shows this model; a window of the screen before went with it.
    func screenAppeared(_ id: UUID) {
        guard id != screenID else { return }
        screenID = id
        if window != nil { window = nil }
        if focusRequest != nil { focusRequest = nil }
    }

    /// A screen that leaves after its successor appeared changes nothing, nor does one that tvOS only reports gone because its
    /// own window covers it. `isTabSelected`: as it is now, not as it was when the screen was last drawn.
    func screenDisappeared(_ id: UUID, isTabSelected: Bool) {
        guard id == screenID, !(isTabSelected && window != nil) else { return }
        setShown(false)
    }
}

// MARK: - Recording

extension SportsScreenModel {
    /// A provider was added, changed, turned on or off, or removed.
    func providersChanged() {
        if isShown { refreshRecorder() }
    }

    /// Asked here and not left to Live TV, which may never have been opened.
    private func refreshRecorder() {
        recorder.refresh()
        watchFirstLoad()
    }

    /// Asks the recorder again when a first load that runs now is over: whether a playlist's channels can be recorded may only
    /// show in its stored lineup.
    private func watchFirstLoad() {
        loadWatch?.cancel()
        // In a task also because the lineup may hear of a changed provider after this.
        loadWatch = Task { [weak self, sleep] in
            guard self?.channels.isFirstLoadRunning == true else { return }
            while self?.channels.isFirstLoadRunning == true {
                do { try await sleep(Self.loadStep) } catch { return }
                guard !Task.isCancelled else { return }
            }
            self?.recorder.refresh()
        }
    }

    /// A newer one takes the place of the one before, with its whole time.
    private func showNotice(_ notice: SportsRecordingNotice?) {
        noticeEnd?.cancel()
        if recordingNotice != notice { recordingNotice = notice }
        guard notice != nil else { return }
        noticeEnd = Task { [weak self, sleep] in
            try? await sleep(Self.noticeTime)
            if !Task.isCancelled { self?.recordingNotice = nil }
        }
    }
}

/// The models by profile. Not observable: a model may be made while a view's body runs.
@MainActor
final class SportsModels {
    private var models: [String: SportsScreenModel] = [:]

    nonisolated init() {}

    func model(for profileID: String, make: () -> SportsScreenModel) -> SportsScreenModel {
        if let model = models[profileID] { return model }
        let model = make()
        models[profileID] = model
        return model
    }

    /// Ends and lets go of every model but that of `profileID`.
    func keepOnly(_ profileID: String?) {
        for (id, model) in models where id != profileID {
            model.setShown(false)
            models[id] = nil
        }
    }
}
