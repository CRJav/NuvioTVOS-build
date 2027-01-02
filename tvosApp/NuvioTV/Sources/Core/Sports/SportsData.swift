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
    /// The cards arrive before the replays. While it is read again, the replays and the cards without one stay as they were.
    private(set) var fights = SportsFightPage()
    private(set) var status = SportsReadStatus()
    private(set) var isLoading = false

    private(set) var settings = SportsSettings()
    private(set) var visibility = SportsScoreVisibility(showsAllScores: false)

    /// Called while the start page is open: after each poster, after the whole load and after a change of the settings.
    @ObservationIgnored var startPageChanged: @MainActor () -> Void = {}

    /// The game on the large card, or the one it is about to show. Its sport's poster does not repeat it.
    @ObservationIgnored var largeCardGameID: String?

    @ObservationIgnored private let reader: SportsFeedReader
    @ObservationIgnored private let fightReplays: FightReplaySource
    @ObservationIgnored private let memory: SportsSessionMemory
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: SportsFeedReader.Sleep
    @ObservationIgnored private let zone: @MainActor () -> TimeZone
    @ObservationIgnored private let isSwitchOn: @MainActor () -> Bool

    @ObservationIgnored private var isInFront = true
    @ObservationIgnored private var isPlayerUp = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var load: Task<Void, Never>?
    /// Looks for the game after that of the large card.
    @ObservationIgnored private var laterGame: Task<Void, Never>?
    @ObservationIgnored private var teamPicker: Task<SportsRead<[SportsTeam]>, Never>?
    /// Goes up with every load and every stop, so that a late result is known as one.
    @ObservationIgnored private var loadNumber = 0
    @ObservationIgnored private var loadBegan: Date?
    /// The posters that landed since the last load began, with or without an answer.
    @ObservationIgnored private var landedPosters: Set<String> = []
    /// Set while the open page needs a load that has not finished yet: whether that one is forced.
    @ObservationIgnored private var unfinishedForce: Bool?
    @ObservationIgnored private nonisolated(unsafe) var observer: (any NSObjectProtocol)?

    /// Looks for the replays of these categories; what can't be read counts as empty.
    typealias FightReplaySource = @Sendable (_ categories: [FightCategory]) async -> [SportsFightReplay]

    /// `fightReplays` is the app's, which reads the providers. `sleep` waits between two steps of an open page; tests pass their
    /// own.
    init(
        profileID: String,
        reader: SportsFeedReader = .shared,
        fightReplays: @escaping FightReplaySource = { _ in [] },
        memory: SportsSessionMemory = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping SportsFeedReader.Sleep = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        zone: @escaping @MainActor () -> TimeZone = { .current },
        isSwitchOn: (@MainActor () -> Bool)? = nil
    ) {
        self.profileID = profileID
        self.reader = reader
        self.fightReplays = fightReplays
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
        laterGame?.cancel()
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
        landedPosters = []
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

    /// The start page is open and may be read.
    var isStartPageRead: Bool { page == .start && mayRead }

    /// Every poster that can have games has landed in the current load of the start page, a failed read included.
    var hasLandedAllGames: Bool {
        SportsPoster.all.allSatisfy { $0.page == .fight || landedPosters.contains($0.key) }
    }

    /// The large card is about to show the game `id`. When its poster has no other one, later days are read for it now; the
    /// loads after this one do it by themselves.
    func prepareLargeCard(gameID id: String) {
        largeCardGameID = id
        guard isStartPageRead, let poster = SportsPoster.all.first(where: {
            $0.page == .teamLeague && posters[$0.key]?.hasOnly(gameID: id) == true
        }) else { return }
        let number = loadNumber
        laterGame?.cancel()
        laterGame = Task { [weak self, reader, settings, zone = zone()] in
            let next = await reader.posterNext(poster, starredSoccer: settings.starredSoccerLeagues, zone: zone) { id }
            guard !Task.isCancelled, let self else { return }
            self.laterGame = nil
            self.land(next, posterKey: poster.key, load: number)
        }
    }

    var isPreparingLargeCard: Bool { laterGame != nil }

    private var mayRead: Bool {
        page != nil && isInFront && !isPlayerUp && isSwitchOn()
    }

    private func stop() {
        loop?.cancel()
        loop = nil
        load?.cancel()
        load = nil
        laterGame?.cancel()
        laterGame = nil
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
        landedPosters = []
        isLoading = true
        load = Task { [weak self, reader, fightReplays, settings, posters, now, zone = zone()] in
            let content = await Self.content(
                of: page, settings: settings, last: posters, reader: reader, fightReplays: fightReplays, now: now, zone: zone,
                force: force,
                largeCardGameID: { self?.largeCardGameID },
                onPoster: { key, next in self?.land(next, posterKey: key, load: number) },
                onCards: { self?.land(cards: $0, load: number) }
            )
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

    /// Reads a page, off the main actor: sorting a week of soccer by days takes a while. `last`: the posters as they are.
    private nonisolated static func content(
        of page: SportsDataPage, settings: SportsSettings, last: [String: SportsPosterNext], reader: SportsFeedReader,
        fightReplays: @escaping FightReplaySource, now: @Sendable () -> Date, zone: TimeZone, force: Bool,
        largeCardGameID: @escaping @MainActor @Sendable () -> String?,
        onPoster: @escaping @MainActor @Sendable (String, SportsPosterNext) -> Void,
        onCards: @escaping @MainActor @Sendable (SportsFightPage) -> Void
    ) async -> Content {
        switch page {
        case .start:
            await withTaskGroup(of: Void.self) { group in
                for poster in SportsPoster.all {
                    group.addTask {
                        let next = await reader.posterNext(
                            poster, starredSoccer: settings.starredSoccerLeagues, lastGames: last[poster.key]?.games ?? [],
                            zone: zone, force: force, largeCardGameID: { await largeCardGameID() }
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
            // Side by side: the folders of a slow provider must not hold up the cards.
            async let replays = fightReplays(FightCategory.categories(forPosterKey: posterKey))
            let load = await reader.fightPage(poster, force: force)
            await onCards(load.value)
            return Content(fights: load.value.adding(replays: await replays), marks: load.marks)
        }
    }

    private func land(_ next: SportsPosterNext, posterKey: String, load number: Int) {
        guard number == loadNumber, mayRead else { return }
        posters[posterKey] = next
        landedPosters.insert(posterKey)
        startPageChanged()
    }

    /// A Refresh must not blank the list of replays, so that one stays until the whole load lands.
    private func land(cards: SportsFightPage, load number: Int) {
        guard number == loadNumber, mayRead else { return }
        var page = cards
        page.replays = fights.replays
        page.withoutReplay = fights.withoutReplay
        fights = page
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
        if page == .start { startPageChanged() }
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
    /// Stars a sport, or takes its star away.
    func toggleStar(posterKey: String) {
        guard let store = SportsSettingsStore(profileID: profileID) else { return }
        store.setStarredSports(store.starredSports.symmetricDifference([posterKey]))
    }

    /// Stars a soccer league, or takes its star away.
    func toggleSoccerStar(leagueKey: String) {
        guard let store = SportsSettingsStore(profileID: profileID) else { return }
        store.setStarredSoccerLeagues(store.starredSoccerLeagues.symmetricDifference([leagueKey]))
    }

    /// Adds a team to My Teams, or removes it.
    func toggleFollow(_ team: SportsTeam) {
        guard let store = SportsSettingsStore(profileID: profileID) else { return }
        store.setFollowedTeams(store.followedTeams.toggling(Self.followed(team)))
    }

    func isFollowing(_ team: SportsTeam) -> Bool {
        let team = Self.followed(team)
        return settings.followedTeams.contains { $0.isSameTeam(as: team) }
    }

    private static func followed(_ team: SportsTeam) -> FollowedSportsTeam {
        FollowedSportsTeam(leagueKey: team.leagueKey, teamID: team.id, name: team.name, logoURL: team.logoURL)
    }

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
        if page == .start { startPageChanged() }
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
