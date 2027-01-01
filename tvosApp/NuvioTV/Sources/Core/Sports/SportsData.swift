import Foundation
import Observation
import SportsCore

/// A page of the Sports tab, as far as it decides what is read.
enum SportsDataPage: Hashable, Sendable {
    case start
    case myTeams
    /// A team league or a racing series.
    case league(posterKey: String, filter: SportsFixtureFilter)
    case soccer(filter: SportsFixtureFilter)
    case teams(leagueKey: String)
    case fight(posterKey: String)
}

/// The Sports tab's data for one profile: it decides when the open page is read, and holds its content.
///
/// Something is read only while a page is open, the app is in front, no player is up and the profile's Live TV switch is on.
/// When one of these ends, running and waiting reads are cancelled and the content stays; when all hold again, an unfinished
/// load starts over, and a finished one is repeated once it is due by the clock (a page left for a film is read at once).
@MainActor @Observable
final class SportsData {
    let profileID: String

    private(set) var page: SportsDataPage?
    /// Each arrives by itself. They stay when another page opens.
    private(set) var posters: [String: SportsPosterNext] = [:]
    /// The games of My Teams, a league page or the soccer page, as its filter has them.
    private(set) var games: [SportsGame] = []
    /// `games` of the soccer page by league, starred leagues first.
    private(set) var soccerGroups: [SoccerLeagueGroup] = []
    private(set) var teams: [SportsTeam] = []
    private(set) var fights = SportsFightPage()
    private(set) var status = SportsReadStatus()
    private(set) var isLoading = false

    private(set) var settings = SportsSettings()
    private(set) var visibility = SportsScoreVisibility(showsAllScores: false)

    @ObservationIgnored private let reader: SportsFeedReader
    @ObservationIgnored private let memory: SportsSessionMemory
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: SportsFeedReader.Sleep
    @ObservationIgnored private let zone: @MainActor () -> TimeZone
    @ObservationIgnored private let isSwitchOn: @MainActor () -> Bool

    @ObservationIgnored private var isInFront = true
    @ObservationIgnored private var isPlayerUp = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var load: Task<Void, Never>?
    @ObservationIgnored private var teamPicker: Task<SportsRead<[SportsTeam]>, Never>?
    /// Goes up with every load and every stop, so that a late result is known as one.
    @ObservationIgnored private var loadNumber = 0
    @ObservationIgnored private var loadBegan: Date?
    /// Set while the open page needs a load that has not finished yet: whether that one is forced.
    @ObservationIgnored private var unfinishedForce: Bool?
    @ObservationIgnored private nonisolated(unsafe) var observer: (any NSObjectProtocol)?

    /// `sleep` waits between two steps of an open page; tests pass their own.
    init(
        profileID: String,
        reader: SportsFeedReader = .shared,
        memory: SportsSessionMemory = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping SportsFeedReader.Sleep = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        zone: @escaping @MainActor () -> TimeZone = { .current },
        isSwitchOn: (@MainActor () -> Bool)? = nil
    ) {
        self.profileID = profileID
        self.reader = reader
        self.memory = memory
        self.now = now
        self.sleep = sleep
        self.zone = zone
        self.isSwitchOn = isSwitchOn ?? { LiveTVGlassSwitch.isOn(profileID: profileID) }
        readSettings()
        observer = NotificationCenter.default.addObserver(
            forName: SportsSettingsStore.didChange, object: nil, queue: nil
        ) { [weak self] notice in
            guard notice.object as? String == profileID else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.settingsChanged() }
            } else {
                Task { @MainActor in self?.settingsChanged() }
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        loop?.cancel()
        load?.cancel()
        teamPicker?.cancel()
    }
}

// MARK: - What is open

extension SportsData {
    /// Opens a page, or the same page with another filter, and reads it. The content of the page before is cleared.
    func open(_ page: SportsDataPage) {
        guard page != self.page else { return }
        stop()
        games = []
        soccerGroups = []
        teams = []
        fights = SportsFightPage()
        self.page = page
        status = page == .start ? postersStatus : SportsReadStatus()
        loadBegan = nil
        unfinishedForce = false
        checkPermission()
    }

    /// Sports was left.
    func close() {
        page = nil
        unfinishedForce = nil
        checkPermission()
    }

    func setInFront(_ isInFront: Bool) {
        self.isInFront = isInFront
        checkPermission()
    }

    func setPlayerUp(_ isPlayerUp: Bool) {
        self.isPlayerUp = isPlayerUp
        checkPermission()
    }

    /// Starts or stops the reading. Also for whoever turns the profile's switch while a page is open; without that call
    /// the next step, a minute later at most, finds it.
    func checkPermission() {
        guard mayRead else { return stop() }
        guard loop == nil else { return }
        if let unfinishedForce {
            startLoad(force: unfinishedForce)
        } else {
            readIfDue()
        }
        startLoop()
    }

    /// The Refresh button: everything is asked again, whatever its age.
    func refresh() {
        needLoad(force: true)
    }

    private var mayRead: Bool {
        page != nil && isInFront && !isPlayerUp && isSwitchOn()
    }

    private func stop() {
        loop?.cancel()
        loop = nil
        load?.cancel()
        load = nil
        teamPicker?.cancel()
        teamPicker = nil
        loadNumber += 1
        isLoading = false
    }
}

// MARK: - When it is read

extension SportsData {
    /// One step of an open page: reads it again when its scores can have changed or it is an hour old. What is really asked
    /// is up to the ages in the reader. A running load goes on. Team lists and fights are only read when opened or refreshed.
    func readIfDue() {
        guard mayRead else { return stop() }
        guard load == nil, let loadBegan else { return }
        let shown: [SportsGame]
        switch page {
        case .start: shown = posters.values.flatMap(\.games)
        case .myTeams, .league, .soccer: shown = games
        case .teams, .fight, nil: return
        }
        let now = now()
        let isActive = shown.contains { $0.isActive(now: now) }
        let age = isActive ? SportsReadRules.pageStep : SportsReadRules.pageAge
        if SportsReadRules.isDue(loadBegan, age: age, now: now) { startLoad(force: false) }
    }

    /// Runs only while something may be read, and holds this object only during a step.
    private func startLoop() {
        loop = Task { [weak self, sleep] in
            while let seconds = self?.secondsToNextStep {
                do { try await sleep(seconds) } catch { return }
                guard !Task.isCancelled else { return }
                self?.readIfDue()
            }
        }
    }

    /// A minute after the last load began, also when the page was away in between; else a minute from now.
    private var secondsToNextStep: TimeInterval {
        let step = SportsReadRules.pageStep
        guard let loadBegan else { return step }
        let passed = now().timeIntervalSince(loadBegan)
        return passed >= 0 && passed < step ? step - passed : step
    }

    private func needLoad(force: Bool) {
        guard page != nil else { return }
        // A refresh that did not finish stays one.
        let force = force || unfinishedForce == true
        unfinishedForce = force
        guard mayRead else { return stop() }
        if loop == nil {
            checkPermission()
        } else {
            startLoad(force: force)
        }
    }

    private func startLoad(force: Bool) {
        guard let page else { return }
        load?.cancel()
        loadNumber += 1
        let number = loadNumber
        unfinishedForce = force
        loadBegan = now()
        isLoading = true
        load = Task { [weak self, reader, settings, now, zone = zone()] in
            let content = await Self.content(
                of: page, settings: settings, reader: reader, now: now, zone: zone, force: force
            ) { key, next in
                self?.land(next, posterKey: key, load: number)
            }
            self?.land(content, load: number)
        }
    }
}

// MARK: - Content

extension SportsData {
    private struct Content: Sendable {
        var games: [SportsGame] = []
        var teams: [SportsTeam] = []
        var fights = SportsFightPage()
        /// Nil on the start page, whose posters have their own.
        var marks: [SportsReadMark]? = []
    }

    /// Reads a page, off the main actor: sorting a week of soccer by days takes a while.
    private nonisolated static func content(
        of page: SportsDataPage, settings: SportsSettings, reader: SportsFeedReader, now: @Sendable () -> Date,
        zone: TimeZone, force: Bool, onPoster: @escaping @MainActor @Sendable (String, SportsPosterNext) -> Void
    ) async -> Content {
        switch page {
        case .start:
            await withTaskGroup(of: Void.self) { group in
                for poster in SportsPoster.all {
                    group.addTask {
                        let next = await reader.posterNext(
                            poster, starredSoccer: settings.starredSoccerLeagues, zone: zone, force: force
                        )
                        await onPoster(poster.key, next)
                    }
                }
            }
            return Content(marks: nil)
        case .myTeams:
            let window = SportsMyTeamsWindow.range(now: now(), zone: zone)
            let load = await reader.myTeams(settings.followedTeams, window: window, force: force)
            return Content(games: load.value, marks: load.marks)
        case .league(let posterKey, let filter):
            guard let key = SportsPoster.poster(forKey: posterKey)?.leagueKeys.first else { return Content() }
            let load = await reader.leagueDays(key, days: filter.feedDays(now: now(), zone: zone), force: force)
            return Content(games: load.value.filtered(by: filter, now: now(), zone: zone), marks: load.marks)
        case .soccer(let filter):
            let load = await reader.soccerDays(filter.feedDays(now: now(), zone: zone), force: force)
            return Content(games: load.value.filtered(by: filter, now: now(), zone: zone), marks: load.marks)
        case .teams(let leagueKey):
            let read = await reader.teams(leagueKey: leagueKey, force: force)
            let mark = SportsReadMark(
                source: .league(leagueKey), readAt: read.readAt, failed: read.failed, holdsActiveGames: false
            )
            return Content(teams: read.value ?? [], marks: [mark])
        case .fight(let posterKey):
            guard let poster = SportsPoster.poster(forKey: posterKey) else { return Content() }
            let load = await reader.fightPage(poster, force: force)
            return Content(fights: load.value, marks: load.marks)
        }
    }

    private func land(_ next: SportsPosterNext, posterKey: String, load number: Int) {
        guard number == loadNumber, mayRead else { return }
        posters[posterKey] = next
    }

    private func land(_ content: Content, load number: Int) {
        guard number == loadNumber else { return }
        guard mayRead else { return stop() }
        load = nil
        unfinishedForce = nil
        isLoading = false
        games = content.games
        teams = content.teams
        fights = content.fights
        status = content.marks.map { SportsReadStatus(marks: $0) } ?? postersStatus
        groupSoccer()
    }

    private func groupSoccer() {
        guard case .soccer = page else { return }
        soccerGroups = games.groupedBySoccerLeague(starred: settings.starredSoccerLeagues)
    }

    private var postersStatus: SportsReadStatus {
        SportsReadStatus(marks: SportsPoster.all.flatMap { posters[$0.key]?.marks ?? [] })
    }
}

// MARK: - Single reads

extension SportsData {
    /// The game as it is now, before it is opened: the one read that is allowed while the player is up.
    /// Nil when it could not be read in three seconds, and with the profile's switch off.
    func freshGame(_ game: SportsGame) async -> SportsGame? {
        guard isSwitchOn() else { return nil }
        return await reader.freshGame(game)
    }

    /// The teams to choose from for My Teams; a series without teams is one entry. Under the same conditions as a page: when
    /// they do not hold or end meanwhile, there is neither a value nor a failure. Asking for another league ends this read.
    func teams(ofLeague leagueKey: String) async -> SportsRead<[SportsTeam]> {
        teamPicker?.cancel()
        teamPicker = nil
        guard mayRead else { return SportsRead() }
        if let league = SportsLeague.league(forKey: leagueKey), league.kind == .racing {
            let whole = SportsTeam(
                leagueKey: league.key, id: SportsLeague.wholeLeagueTeamID, name: league.displayName,
                shortName: league.displayName, abbreviation: nil, logoURL: nil
            )
            return SportsRead(value: [whole])
        }
        let picker = Task { [reader] in await reader.teams(leagueKey: leagueKey) }
        teamPicker = picker
        return await withTaskCancellationHandler { await picker.value } onCancel: { picker.cancel() }
    }
}

// MARK: - Settings

extension SportsData {
    private func settingsChanged() {
        let old = settings
        readSettings()
        switch page {
        case .myTeams where old.followedTeams != settings.followedTeams,
             .start where old.starredSoccerLeagues != settings.starredSoccerLeagues:
            needLoad(force: false)
        case .soccer where old.starredSoccerLeagues != settings.starredSoccerLeagues:
            groupSoccer()
        default:
            break
        }
    }

    private func readSettings() {
        let stored = SportsSettingsStore(profileID: profileID)?.load() ?? SportsSettings()
        if settings != stored { settings = stored }
        let shown = SportsScoreVisibility(
            showsAllScores: stored.showsScoreSpoilers, shownGameIDs: memory.shownGameIDs(profileID: profileID)
        )
        if visibility != shown { visibility = shown }
    }
}
