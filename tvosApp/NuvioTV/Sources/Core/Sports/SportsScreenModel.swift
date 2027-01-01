import Foundation
import Observation
import SportsCore

/// A window over a page of the Sports tab.
enum SportsWindow: Equatable, Sendable {
    case settings
    /// The channels of a game to choose from.
    case channels(SportsChooser)
    /// A pressed game that is over.
    case ended(SportsGame, openerKey: SportsFocusKey)

    /// The button or card that opened it.
    var openerKey: SportsFocusKey {
        switch self {
        case .settings: return .header(.settings)
        case .channels(let chooser): return chooser.openerKey
        case .ended(_, let openerKey): return openerKey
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

    private(set) var page = SportsPage.start
    private(set) var window: SportsWindow?
    private(set) var focusRequest: SportsFocusRequest?

    @ObservationIgnored private var isShown = false
    @ObservationIgnored private var isCovered = false
    @ObservationIgnored private var isInFront = true
    @ObservationIgnored private var screenID: UUID?
    @ObservationIgnored private var requestCount = 0

    init(
        data: SportsData, channels: SportsChannels, memory: SportsSessionMemory = .shared,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.data = data
        self.channels = channels
        opener = SportsGameOpener(data: data, channels: channels, memory: memory, now: now)
        opener.showWindow = { [weak self] in self?.window = $0 }
        opener.closeWindow = { [weak self] in self?.closeWindow() }
    }

    /// The posters of the start page, in its order.
    var posters: [SportsPoster] { SportsPoster.ordered(starred: data.settings.starredSports) }

    /// Where the highlight goes on the open page when nothing else says so.
    var defaultKey: SportsFocusKey {
        guard page == .start, let first = posters.first else { return .header(.myTeams) }
        return .poster(first.key)
    }

    /// Whether the tab lets a channel or window of a game open now.
    var mayOpenPlayer: Bool { isShown && !isCovered && isInFront && window == nil }

    /// The games of this device's day on the page of a team league, soccer or racing; nil on every other page.
    func gamesToday(now: Date, zone: TimeZone = .current) -> [SportsGame]? {
        guard case .sport = page else { return nil }
        switch page.dataPage {
        case .league, .soccer: return data.games.filtered(by: .today, now: now, zone: zone)
        case .start, .myTeams, .teams, .fight: return nil
        }
    }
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
        let key = page.returnKey
        show(.start)
        request(key ?? defaultKey)
        return true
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
        if isShown { data.open(page.dataPage) }
    }

    private func request(_ key: SportsFocusKey) {
        requestCount += 1
        focusRequest = SportsFocusRequest(key: key, number: requestCount)
    }
}

// MARK: - When it is read

extension SportsScreenModel {
    /// The tab is selected and on screen, or was left. The page stays over a tab change.
    func setShown(_ shown: Bool) {
        if !shown { opener.stop() }
        guard shown != isShown else { return }
        isShown = shown
        if shown {
            data.open(page.dataPage)
            channels.open()
        } else {
            data.close()
            channels.close()
            opener.clearError()
            if window != nil { window = nil }
            if focusRequest != nil { focusRequest = nil }
        }
    }

    /// A player is over the tab. The channels stay open for it: it may need the next one.
    func setCovered(_ isCovered: Bool) {
        self.isCovered = isCovered
        if isCovered { opener.stop() }
        data.setPlayerUp(isCovered)
    }

    func setInFront(_ isInFront: Bool) {
        self.isInFront = isInFront
        if !isInFront { opener.stop() }
        data.setInFront(isInFront)
        channels.setInFront(isInFront)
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
