import Foundation
import Observation
import SportsCore

/// The channels as Sports reads them: `LiveTVGlassModel`, or a stand-in in tests.
@MainActor protocol SportsLineup: AnyObject {
    /// Rises with every change of `sportsPicture`.
    var lineupRevision: Int { get }
    var sportsPicture: SportsLineupPicture { get }
    /// A load is running and some provider has no channels yet.
    var isFirstLoadRunning: Bool { get }
    func beginSportsReading()
    func endSportsReading()
    /// True when at least one provider was renewed.
    func refreshChannelNames(olderThan age: TimeInterval) async -> Bool
    func refreshGuideForSportsIfDue(now: Date)
}

struct SportsChannelAnswer: Equatable, Sendable {
    /// The best first.
    var options: [SportsChannelOption] = []
    /// False when more may come: channels are still being loaded, or nothing was looked up (Sports closed or in the background,
    /// Live TV switched off, the lookup cancelled).
    var isComplete = false
}

/// Which channels show a game, for one profile. Between `open()` and `close()` it keeps the profile's lineup loaded, while the
/// app is in front and the profile's Live TV switch is on; a player opened from Sports changes nothing.
@MainActor @Observable
final class SportsChannels {
    private static let minute: TimeInterval = 60
    /// Names older than this are refreshed in the background, which is checked at most every `namesCheckPause`.
    private static let namesAge: TimeInterval = 30 * 60
    private static let namesCheckPause: TimeInterval = 30
    /// A reload for a game without a sure channel leaves names younger than this alone.
    private static let reloadAge: TimeInterval = 2 * 60
    /// How often a lookup that waits for the first load looks at it.
    private static let loadStep: TimeInterval = 0.5

    let profileID: String
    /// Nil while closed or switched off. In the background it stays, without reading: a player may need it.
    private(set) var lineup: (any SportsLineup)?

    @ObservationIgnored private let makeLineup: @MainActor () -> any SportsLineup
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: SportsFeedReader.Sleep
    @ObservationIgnored private let isSwitchOn: @MainActor () -> Bool

    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var isInFront = true
    @ObservationIgnored private var isReading = false
    /// Goes up when reading ends, so that a lookup knows that it came too late.
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private var loop: Task<Void, Never>?

    @ObservationIgnored private var kept = SportsKeptLookups<Revision, [SportsChannelOption]>()
    /// By game.
    @ObservationIgnored private var searches: [String: Search] = [:]
    /// Searches begun so far, for the tests.
    @ObservationIgnored private(set) var searchCount = 0
    @ObservationIgnored private var namesCheckedAt: Date?
    @ObservationIgnored private var namesRun: NamesRun?
    /// These outlast a visit.
    @ObservationIgnored private var pauses = SportsReloadPauses()
    @ObservationIgnored private var reload: NamesRun?

    /// `makeLineup` is asked on every visit: a lineup of an earlier one may have been replaced. Tests pass their own `sleep`.
    init(
        profileID: String,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping SportsFeedReader.Sleep = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        isSwitchOn: (@MainActor () -> Bool)? = nil,
        makeLineup: @escaping @MainActor () -> any SportsLineup
    ) {
        self.profileID = profileID
        self.now = now
        self.sleep = sleep
        self.isSwitchOn = isSwitchOn ?? { LiveTVGlassSwitch.isOn(profileID: profileID) }
        self.makeLineup = makeLineup
    }

    deinit { loop?.cancel() }
}

// MARK: - When the lineup is read

extension SportsChannels {
    func open() {
        isOpen = true
        checkPermission()
    }

    /// Sports was left. Needed also before this object is let go: it ends the reading.
    func close() {
        isOpen = false
        checkPermission()
    }

    func setInFront(_ isInFront: Bool) {
        self.isInFront = isInFront
        checkPermission()
    }

    /// Starts or stops the reading. Also for whoever turns the profile's switch while Sports is open; without that call the
    /// next lookup or minute finds it.
    func checkPermission() {
        guard mayRead else {
            stop()
            if lineup != nil, !isOpen || !isSwitchOn() { lineup = nil }
            return
        }
        guard !isReading else { return }
        isReading = true
        let lineup = makeLineup()
        self.lineup = lineup
        lineup.beginSportsReading()
        refreshOldNames()
        startLoop()
    }

    private var mayRead: Bool { isOpen && isInFront && isSwitchOn() }

    private func stop() {
        guard isReading else { return }
        isReading = false
        visit += 1
        loop?.cancel()
        loop = nil
        namesRun?.task.cancel()
        namesRun = nil
        reload?.task.cancel()
        reload = nil
        for search in searches.values { search.task.cancel() }
        searches = [:]
        kept = SportsKeptLookups()
        lineup?.endSportsReading()
    }

    /// Runs only while reading, and holds this object only during a step.
    private func startLoop() {
        loop = Task { [weak self, sleep] in
            while !Task.isCancelled {
                do { try await sleep(Self.minute) } catch { return }
                guard !Task.isCancelled, let self else { return }
                self.checkPermission()
                if self.isReading { self.lineup?.refreshGuideForSportsIfDue(now: self.now()) }
            }
        }
    }
}

// MARK: - Loading names again

extension SportsChannels {
    /// A run of `refreshChannelNames`. True: names were renewed.
    private final class NamesRun {
        let gameID: String?
        let task: Task<Bool, Never>

        init(gameID: String? = nil, _ task: Task<Bool, Never>) {
            self.gameID = gameID
            self.task = task
        }
    }

    private func refreshOldNames() {
        guard let lineup else { return }
        let now = now()
        if let namesCheckedAt, (0..<Self.namesCheckPause).contains(now.timeIntervalSince(namesCheckedAt)) { return }
        namesCheckedAt = now
        // One that still runs is the same run.
        guard namesRun == nil else { return }
        let visit = visit
        namesRun = NamesRun(Task { [weak self] in
            let isRenewed = await lineup.refreshChannelNames(olderThan: Self.namesAge)
            if let self, self.visit == visit { self.namesRun = nil }
            return isRenewed
        })
    }

    /// The load for a game without a sure channel: one that runs for it already, or a new one if it is time for that.
    private func startReload(for game: SportsGame, _ lineup: any SportsLineup) -> NamesRun? {
        if let reload, reload.gameID == game.id { return reload }
        guard pauses.startsReload(for: game, now: now()) else { return nil }
        let earlier = namesRun?.task
        let visit = visit
        let run = NamesRun(gameID: game.id, Task { [weak self] in
            // A run that began before only took the names that are 30 minutes old.
            let wasRenewed = await earlier?.value ?? false
            guard !Task.isCancelled else { return false }
            let isRenewed = await lineup.refreshChannelNames(olderThan: Self.reloadAge)
            if let self, self.visit == visit { self.reload = nil }
            return wasRenewed || isRenewed
        })
        reload = run
        return run
    }
}

// MARK: - The lookup

extension SportsChannels {
    /// Some provider's channels are being loaded for the first time, so a game's channel may still come.
    var isFirstLoadRunning: Bool { lineup?.isFirstLoadRunning ?? false }

    /// The channels that show `game` as the lineup is now: unlike `lookup` it waits for no load and starts none.
    /// Nil when nothing may be read, or the caller is cancelled.
    func options(for game: SportsGame) async -> [SportsChannelOption]? {
        checkPermission()
        guard isReading, let lineup else { return nil }
        return await search(game, lineup, visit)
    }

    /// The providers that are turned on. None while closed or switched off.
    var enabledProviderIDs: Set<UUID> { Set((lineup?.sportsPicture.access.sources ?? []).map(\.id)) }

    /// The channels of `providerIDs` that may record `game`, as the lineup is now: like `options(for:)` it waits for no load and
    /// starts none, and nothing is kept. Nil when nothing may be read, or the caller is cancelled.
    func recordingOptions(for game: SportsGame, providerIDs: Set<UUID>) async -> [SportsChannelOption]? {
        checkPermission()
        guard isReading, let lineup else { return nil }
        let visit = visit
        while isCurrent(visit) {
            let picture = lineup.sportsPicture
            let terms = terms(for: picture)
            let now = now()
            let search = Task.detached(priority: .userInitiated) {
                picture.recordingOptions(
                    for: game, providerIDs: providerIDs, providerOrder: terms.providerOrder, homeCity: terms.homeCity, now: now
                )
            }
            let options = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            guard isCurrent(visit) else { return nil }
            // As in `search`, and a folder locked meanwhile.
            let latest = lineup.sportsPicture
            if let options, latest.lockedFolders == picture.lockedFolders, self.terms(for: latest) == terms { return options }
        }
        return nil
    }

    /// The channels that show `game`. Without a sure one it waits for a first load, and for a game that may play now it loads the
    /// names again, `SportsReloadPauses.maxWait` at most in all; that load goes on by itself.
    func lookup(_ game: SportsGame) async -> SportsChannelAnswer {
        checkPermission()
        guard isReading, let lineup else { return SportsChannelAnswer() }
        let visit = visit
        refreshOldNames()
        guard var options = await search(game, lineup, visit) else { return SportsChannelAnswer() }
        var hasSure: Bool { options.contains(where: \.match.isSure) }

        let began = now()
        var timeLeft: TimeInterval {
            let most = SportsReloadPauses.maxWait
            return min(most, most - now().timeIntervalSince(began))
        }
        while !hasSure, lineup.isFirstLoadRunning, timeLeft > 0 {
            let revision = lineup.lineupRevision
            try? await sleep(min(Self.loadStep, timeLeft))
            guard isCurrent(visit) else { return SportsChannelAnswer() }
            guard lineup.lineupRevision != revision || !lineup.isFirstLoadRunning else { continue }
            guard let more = await search(game, lineup, visit) else { return SportsChannelAnswer() }
            options = more
        }

        if !hasSure, timeLeft > 0, let reload = startReload(for: game, lineup) {
            let isRenewed = await outcome(of: reload.task, within: timeLeft)
            guard isCurrent(visit) else { return SportsChannelAnswer() }
            // Nil: it took too long, which says nothing about what it brings.
            if let isRenewed {
                if isRenewed {
                    guard let more = await search(game, lineup, visit) else { return SportsChannelAnswer() }
                    options = more
                }
                pauses.finishedReload(forGame: game.id, foundSure: hasSure, now: now())
            }
        }
        return SportsChannelAnswer(options: options, isComplete: !lineup.isFirstLoadRunning && reload == nil)
    }

    /// After a channel of this game failed: the next lookup searches again.
    func forget(gameID: String) {
        kept.forget(gameID: gameID)
        // Whoever waits for it still gets it.
        searches[gameID] = nil
    }

    /// Whether a lookup of `visit` may still answer.
    private func isCurrent(_ visit: Int) -> Bool {
        if !mayRead { checkPermission() }
        return visit == self.visit && !Task.isCancelled
    }

    /// What `work` returns, or nil after `limit` seconds or when the caller is cancelled. The work goes on.
    private func outcome<Value: Sendable>(of work: Task<Value, Never>, within limit: TimeInterval? = nil) async -> Value? {
        let (stream, continuation) = AsyncStream<Value>.makeStream()
        Task {
            continuation.yield(await work.value)
            continuation.finish()
        }
        let timer = limit.map { limit in
            Task { [sleep] in
                try? await sleep(limit)
                continuation.finish()
            }
        }
        defer { timer?.cancel() }
        for await value in stream { return value }
        return nil
    }
}

// MARK: - One search

extension SportsChannels {
    /// What a search is made with. A change of it during the search makes the result wrong, not just old.
    private struct Terms: Equatable, Sendable {
        let access: SportsLineupPicture.Access
        let providerOrder: [String]
        let homeCity: String
    }

    /// All an answer depends on.
    private struct Revision: Equatable {
        let lineup: Int
        let providerOrder: [String]
        let homeCity: String
    }

    private final class Search {
        let revision: Revision
        let task: Task<[SportsChannelOption]?, Never>
        var callers = 0

        init(revision: Revision, task: Task<[SportsChannelOption]?, Never>) {
            self.revision = revision
            self.task = task
        }
    }

    /// The options as the lineup is now: kept ones, those of a search that is running, or of a new one. Nil when the lookup is over.
    private func search(_ game: SportsGame, _ lineup: any SportsLineup, _ visit: Int) async -> [SportsChannelOption]? {
        while isCurrent(visit) {
            let picture = lineup.sportsPicture
            let terms = terms(for: picture)
            let revision = Revision(lineup: lineup.lineupRevision, providerOrder: terms.providerOrder, homeCity: terms.homeCity)
            if let options = kept.answer(forGame: game.id, profileID: profileID, revision: revision, now: now()) { return options }

            let search = searches[game.id].flatMap { $0.revision == revision ? $0 : nil }
                ?? startSearch(game, picture, terms, revision)
            search.callers += 1
            let options = await outcome(of: search.task) ?? nil
            search.callers -= 1
            if search.callers == 0 { search.task.cancel() }
            if searches[game.id] === search, options != nil || search.callers == 0 {
                searches[game.id] = nil
                if let options { kept.keep(options, forGame: game.id, profileID: profileID, revision: revision, now: now()) }
            }
            guard isCurrent(visit) else { return nil }
            // A channel locked, hidden or removed during the search is not offered. Guide or names that came meanwhile are for
            // the next lookup: while they load there is always something newer.
            if let options, self.terms(for: lineup.sportsPicture) == terms { return options }
        }
        return nil
    }

    private func startSearch(_ game: SportsGame, _ picture: SportsLineupPicture, _ terms: Terms, _ revision: Revision) -> Search {
        let now = now()
        let task = Task.detached(priority: .userInitiated) {
            picture.options(for: game, providerOrder: terms.providerOrder, homeCity: terms.homeCity, now: now)
        }
        let search = Search(revision: revision, task: task)
        searches[game.id] = search
        searchCount += 1
        return search
    }

    private func terms(for picture: SportsLineupPicture) -> Terms {
        let sourceIDs = picture.access.sources.map(\.id.uuidString)
        let store = SportsSettingsStore(profileID: profileID)
        return Terms(
            access: picture.access, providerOrder: store?.providerOrder(for: sourceIDs) ?? sourceIDs, homeCity: store?.homeCity ?? ""
        )
    }
}
