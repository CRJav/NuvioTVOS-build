import Foundation
import SportsCore

/// How long a request may take.
enum SportsFetchLimit: Hashable, Sendable {
    /// A page's own read.
    case page
    /// The read before a game is opened: the viewer is waiting.
    case quick
}

/// The one reader of the sports feeds, for all pages and all profiles (the answers are public). It keeps every answer with
/// the time it arrived, asks again only when the answer's age says so, and sends at most four requests at once.
///
/// A failed read never changes a kept answer or its time; it is marked as failed until a read succeeds.
/// Nothing in here is logged: an answer holds scores the viewer may not want to see.
actor SportsFeedReader {
    typealias Fetch = @Sendable (URL, SportsFetchLimit) async throws -> Data
    typealias Sleep = @Sendable (TimeInterval) async throws -> Void

    static let maxRequests = 4
    /// The limit of a quick read in all, the wait for a free place included.
    static let quickSeconds: TimeInterval = 3

    private enum Answer: Sendable {
        case games([SportsGame])
        case teams([SportsTeam])
        case events([TheSportsDBFeed.Event])
        /// Fight calendars and fight days: how they are read depends on the card that is looked for.
        case data(Data)

        var games: [SportsGame] { if case .games(let games) = self { games } else { [] } }
        var teams: [SportsTeam]? { if case .teams(let teams) = self { teams } else { nil } }
        var events: [TheSportsDBFeed.Event]? { if case .events(let events) = self { events } else { nil } }
        var data: Data? { if case .data(let data) = self { data } else { nil } }
    }

    private enum Age: Sendable {
        /// An hour.
        case schedule
        /// Under a minute while one of its games is active, else an hour.
        case byGames
        /// Under a minute whatever it holds.
        case live
        /// TheSportsDB: six hours, and a pause after a failure. Never forced.
        case events
    }

    private struct Request: Sendable {
        let url: URL
        let source: SportsReadSource
        let age: Age
        let parse: @Sendable (Data) -> Answer
    }

    private struct Kept {
        var answer: Answer?
        var readAt: Date?
        /// When `answer` was asked for: its age counts from here. Counted from when it came, an answer that took some seconds
        /// would still be too young at the page's next step, and new scores would only come every second minute.
        var askedAt: Date?
        /// The number of the request that brought `answer`.
        var number = 0
        /// When the last try failed; nil again after a success.
        var failedAt: Date?
        var usedAt: Date
    }

    /// A quick read never waits for a slow page read of the same address, so the two are apart.
    private struct FlightKey: Hashable {
        let url: URL
        let limit: SportsFetchLimit
    }

    /// A running request and everyone who waits for it.
    private struct Flight {
        let number: Int
        let task: Task<Void, Never>
        var callers: [Int: CheckedContinuation<Answer?, Never>] = [:]
    }

    private let fetch: Fetch
    private let now: @Sendable () -> Date
    private let sleep: Sleep

    private var kept: [URL: Kept] = [:]
    private var flights: [FlightKey: Flight] = [:]
    private var running = 0
    /// Who waits for a place, the next one first. They are told whether they got it.
    private var queue: [(number: Int, continuation: CheckedContinuation<Bool, Never>)] = []
    private var lastNumber = 0

    /// `sleep` ends a quick read; tests pass their own.
    init(
        fetch: @escaping Fetch,
        now: @escaping @Sendable () -> Date,
        sleep: @escaping Sleep = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) {
        self.fetch = fetch
        self.now = now
        self.sleep = sleep
    }
}

// MARK: - Pages

/// The loads run outside the actor: only the kept answers and the running requests are inside it.
extension SportsFeedReader {
    /// The games of one league on `days` (`yyyyMMdd`).
    nonisolated func leagueDays(_ leagueKey: String, days: [String], force: Bool = false) async -> SportsLoad<[SportsGame]> {
        await gameDays(days.compactMap { Self.day($0, leagueKey: leagueKey) }, force: force)
    }

    /// The games of all our soccer leagues on `days`.
    nonisolated func soccerDays(_ days: [String], force: Bool = false) async -> SportsLoad<[SportsGame]> {
        await gameDays(days.compactMap { Self.soccerDay($0) }, force: force)
    }

    /// The teams of a league. A league followed as a whole has none.
    nonisolated func teams(leagueKey: String, force: Bool = false) async -> SportsRead<[SportsTeam]> {
        guard let league = SportsLeague.league(forKey: leagueKey), let url = ESPNSportsFeed.teamsURL(league: league) else {
            return SportsRead(failed: true)
        }
        let read = await read(Request(url: url, source: .league(leagueKey), age: .schedule) {
            .teams(ESPNSportsFeed.teams(from: $0, leagueKey: leagueKey))
        }, force: force)
        return SportsRead(value: read.value?.teams, readAt: read.readAt, failed: read.failed)
    }

    /// The games of the followed teams in `window`, and any that is still on.
    ///
    /// Team schedules are an hour old at most, so the scores of active games come from the scoreboards of their days. Of those
    /// only the games of the schedules are taken. A racing series is read by scoreboards in the first place.
    nonisolated func myTeams(
        _ followed: [FollowedSportsTeam], window: Range<Date>, force: Bool = false
    ) async -> SportsLoad<[SportsGame]> {
        var urls = Set<URL>()
        let requests = followed.flatMap { Self.games(of: $0, window: window) }.filter { urls.insert($0.url).inserted }
        let reads = await readAll(requests, force: force)
        let base = reads.flatMap { $0.value?.games ?? [] }.merged(with: []).filter { $0.isFollowed(in: followed) }
        let now = now()

        var marks: [SportsReadMark] = []
        for (request, read) in zip(requests, reads) {
            // A schedule is not where the score of an active game comes from.
            marks.append(Self.mark(read, request.source, holdsActive: request.age == .byGames && Self.isActive(read, now)))
        }

        let live = base
            .filter { $0.isActive(now: now) && SportsLeague.league(forKey: $0.leagueKey)?.kind != .racing }
            .compactMap { Self.day($0.feedDay, leagueKey: $0.leagueKey, age: .live) }
            .filter { urls.insert($0.url).inserted }
        let liveReads = await readAll(live, force: force)
        marks += zip(live, liveReads).map { Self.mark($1, $0.source, holdsActive: true) }

        let ids = Set(base.map(\.id))
        let fresh = liveReads.flatMap { $0.value?.games ?? [] }.filter { ids.contains($0.id) }
        return SportsLoad(value: base.merged(with: fresh).inWindow(window), marks: marks)
    }

    /// What a poster of the start page shows next. `starredSoccer` leagues come before the others. `lastGames` are those of the
    /// poster's last answer: the day of a soccer game that was still on is read too, as after midnight it is no longer today's.
    /// `largeCardGameID` is the game on the large card, which a team league's poster does not repeat; it is asked for once the
    /// league's first day with a game is there, as the card may choose meanwhile.
    nonisolated func posterNext(
        _ poster: SportsPoster, starredSoccer: Set<String>, lastGames: [SportsGame] = [], zone: TimeZone, force: Bool = false,
        largeCardGameID: @Sendable () async -> String? = { nil }
    ) async -> SportsPosterNext {
        switch poster.page {
        case .teamLeague:
            guard let key = poster.leagueKeys.first else { return SportsPosterNext() }
            return await teamLeagueNext(key, zone: zone, force: force, largeCardGameID: largeCardGameID)
        case .racing:
            let load = await gameDays(poster.leagueKeys.prefix(1).compactMap { Self.currentDay(leagueKey: $0) }, force: force)
            return SportsPosterNext(next: load.value.nextGame.map { .game($0) }, games: load.value, marks: load.marks)
        case .soccer:
            let today = SportsFixtureFilter.today.feedDays(now: now(), zone: zone)
            let liveDays = Set(lastGames.filter { $0.state == .live }.map(\.feedDay)).subtracting(today)
            let load = await soccerDays(liveDays.sorted() + today, force: force)
            let leagues = load.value.groupedBySoccerLeague(starred: starredSoccer)
            let next = leagues.lazy.compactMap(\.games.nextGame).first
            return SportsPosterNext(next: next.map { .game($0) }, games: load.value, marks: load.marks)
        case .fight:
            if let league = SportsReadRules.eventLeague(forPosterKey: poster.key) {
                let load = await events(league, source: .poster(poster.key))
                let next = load.value.first
                    .map { SportsPosterNext.Next.event(title: $0.title, start: $0.start, isTimeKnown: $0.isTimeKnown) }
                return SportsPosterNext(next: next, marks: load.marks)
            }
            let calendars = await fightCalendars(poster.leagueKeys, force: force)
            let now = now()
            let card = calendars.value.first { !$0.isOver(now: now) }
            return SportsPosterNext(
                next: card.map { .event(title: $0.name, start: $0.start, isTimeKnown: true) }, marks: calendars.marks
            )
        }
    }

    /// The cards of an MMA page, or the events of boxing and WWE.
    nonisolated func fightPage(_ poster: SportsPoster, force: Bool = false) async -> SportsLoad<SportsFightPage> {
        if let league = SportsReadRules.eventLeague(forPosterKey: poster.key) {
            let load = await events(league, source: .poster(poster.key))
            return SportsLoad(value: SportsFightPage(events: load.value), marks: load.marks)
        }
        let calendars = await fightCalendars(poster.leagueKeys, force: force)
        let now = now()
        let recent = calendars.value.filter { $0.isOver(now: now) }
        let upcoming = calendars.value.filter { !$0.isOver(now: now) }.prefix(SportsReadRules.maxUpcomingCards)
        let cards = await Self.inOrder(upcoming + recent) { await self.fightCard($0, force: force) }
        return SportsLoad(
            value: SportsFightPage(
                upcoming: cards.prefix(upcoming.count).compactMap(\.value),
                recent: cards.dropFirst(upcoming.count).compactMap(\.value)
            ),
            marks: calendars.marks + cards.flatMap(\.marks)
        )
    }

    /// The game as ESPN has it now, before it is opened; nil when that fails, takes over three seconds (the wait for a free
    /// place included) or its day does not list it. A failure here leaves no mark: it says nothing about the page's scores.
    nonisolated func freshGame(_ game: SportsGame) async -> SportsGame? {
        let isSoccer = game.leagueKey.hasPrefix("soccer/")
        guard let request = isSoccer ? Self.soccerDay(game.feedDay) : Self.day(game.feedDay, leagueKey: game.leagueKey) else {
            return nil
        }
        let sleep = sleep
        return await withTaskGroup(of: SportsGame?.self) { group in
            group.addTask { await self.ask(request, limit: .quick)?.games.first { $0.id == game.id } }
            group.addTask {
                try? await sleep(Self.quickSeconds)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    // MARK: Parts of the loads

    /// Day after day until one has a game on or to come: the scoreboard without a day holds nothing to come once its games
    /// have ended, so it is only the last resort. When the large card has the only game, it goes on through the same days until
    /// there is another.
    private nonisolated func teamLeagueNext(
        _ leagueKey: String, zone: TimeZone, force: Bool, largeCardGameID: @Sendable () async -> String?
    ) async -> SportsPosterNext {
        var result = SportsPosterNext()
        func nextGame(_ request: Request?) async -> SportsGame? {
            guard let request else { return nil }
            let load = await gameDays([request], force: force)
            result.games = result.games.merged(with: load.value)
            result.marks += load.marks
            return load.value.nextGame
        }
        let days = SportsFixtureFilter.all.feedDays(now: now(), zone: zone)
        var next = await SportsFixtureFilter.firstAnswer(over: days) { await nextGame(Self.day($0, leagueKey: leagueKey)) }
        if next == nil { next = await nextGame(Self.currentDay(leagueKey: leagueKey)) }
        result.next = next.map { .game($0) }

        let cardGameID = await largeCardGameID()
        // Each day read so far left one mark.
        for day in days.dropFirst(result.marks.count) where result.hasOnly(gameID: cardGameID) {
            _ = await nextGame(Self.day(day, leagueKey: leagueKey))
            // The next game may be on the day that is missing, so none after it is named.
            if result.marks.last?.failed == true { break }
        }
        return result
    }

    private nonisolated func gameDays(_ requests: [Request], force: Bool) async -> SportsLoad<[SportsGame]> {
        let reads = await readAll(requests, force: force)
        let now = now()
        return SportsLoad(
            value: reads.flatMap { $0.value?.games ?? [] }.merged(with: []),
            marks: zip(requests, reads).map { Self.mark($1, $0.source, holdsActive: Self.isActive($1, now)) }
        )
    }

    private nonisolated func events(
        _ league: TheSportsDBFeed.League, source: SportsReadSource
    ) async -> SportsLoad<[TheSportsDBFeed.Event]> {
        guard let url = TheSportsDBFeed.nextEventsURL(league) else { return SportsLoad(value: [], marks: []) }
        let read = await read(Request(url: url, source: source, age: .events) {
            .events(TheSportsDBFeed.events(from: $0))
        }, force: false)
        return SportsLoad(value: read.value?.events ?? [], marks: [Self.mark(read, source)])
    }

    /// The cards of the last days and all to come, earliest first.
    private nonisolated func fightCalendars(
        _ leagueKeys: [String], force: Bool
    ) async -> SportsLoad<[FightCalendarEntry]> {
        let calendars = leagueKeys.compactMap { key in
            ESPNSportsFeed.fightCalendarURL(leagueKey: key).map { (key: key, request: Self.fightData($0, leagueKey: key)) }
        }
        let reads = await readAll(calendars.map(\.request), force: force)
        let since = now() - SportsReadRules.recentCardsAge
        let entries = zip(calendars, reads).flatMap { calendar, read in
            read.value?.data.map { ESPNSportsFeed.fightCalendar(from: $0, leagueKey: calendar.key, since: since) } ?? []
        }
        return SportsLoad(
            value: entries.sorted { ($0.start, $0.leagueKey, $0.name) < ($1.start, $1.leagueKey, $1.name) },
            marks: zip(calendars, reads).map { Self.mark($1, $0.request.source) }
        )
    }

    /// ESPN files a card under its own day or one beside it.
    private nonisolated func fightCard(_ entry: FightCalendarEntry, force: Bool) async -> SportsLoad<FightCard?> {
        var marks: [SportsReadMark] = []
        let card = await SportsFixtureFilter.firstAnswer(over: entry.feedDays) { day -> FightCard? in
            guard let url = ESPNSportsFeed.scoreboardURL(leagueKey: entry.leagueKey, day: day) else { return nil }
            let request = Self.fightData(url, leagueKey: entry.leagueKey)
            let read = await self.read(request, force: force)
            marks.append(Self.mark(read, request.source))
            return read.value?.data.flatMap {
                ESPNSportsFeed.fightCard(from: $0, leagueKey: entry.leagueKey, name: entry.name, start: entry.start)
            }
        }
        return SportsLoad(value: card, marks: marks)
    }

    // MARK: Requests

    private static func day(_ day: String, leagueKey: String, age: Age = .byGames) -> Request? {
        ESPNSportsFeed.scoreboardURL(leagueKey: leagueKey, day: day).map { scoreboard($0, leagueKey: leagueKey, age: age) }
    }

    private static func currentDay(leagueKey: String) -> Request? {
        ESPNSportsFeed.currentScoreboardURL(leagueKey: leagueKey).map { scoreboard($0, leagueKey: leagueKey, age: .byGames) }
    }

    private static func scoreboard(_ url: URL, leagueKey: String, age: Age) -> Request {
        Request(url: url, source: .league(leagueKey), age: age) { .games(ESPNSportsFeed.games(from: $0, leagueKey: leagueKey)) }
    }

    private static func soccerDay(_ day: String) -> Request? {
        ESPNSportsFeed.scoreboardURL(leagueKey: ESPNSportsFeed.allSoccerKey, day: day).map { url in
            Request(url: url, source: .soccer, age: .byGames) { .games(ESPNSportsFeed.soccerGames(from: $0)) }
        }
    }

    private static func fightData(_ url: URL, leagueKey: String) -> Request {
        Request(url: url, source: .league(leagueKey), age: .schedule) { .data($0) }
    }

    /// The requests for a followed team, or for each day of a series followed as a whole.
    private static func games(of team: FollowedSportsTeam, window: Range<Date>) -> [Request] {
        guard let league = SportsLeague.league(forKey: team.leagueKey) else { return [] }
        if league.kind == .racing {
            // The window ends before its last moment.
            return SportsReadRules.feedDays(from: window.lowerBound, through: window.upperBound - 0.001)
                .compactMap { day($0, leagueKey: league.key) }
        }
        // Soccer sends the games to come and the results apart, other leagues the whole season.
        return (league.kind == .soccer ? [true, false] : [false]).compactMap { upcoming in
            ESPNSportsFeed.teamScheduleURL(league: league, teamID: team.teamID, upcoming: upcoming).map { url in
                Request(url: url, source: .team(team), age: .schedule) {
                    .games(ESPNSportsFeed.games(from: $0, leagueKey: league.key))
                }
            }
        }
    }

    private static func mark(
        _ read: SportsRead<Answer>, _ source: SportsReadSource, holdsActive: Bool = false
    ) -> SportsReadMark {
        SportsReadMark(source: source, readAt: read.readAt, failed: read.failed, holdsActiveGames: holdsActive)
    }

    private static func isActive(_ read: SportsRead<Answer>, _ now: Date) -> Bool {
        read.value?.games.contains { $0.isActive(now: now) } ?? false
    }

    /// All at once, as far as there are free places; the results in the order of `requests`.
    private nonisolated func readAll(_ requests: [Request], force: Bool) async -> [SportsRead<Answer>] {
        await Self.inOrder(requests) { await self.read($0, force: force) }
    }

    private static func inOrder<Item: Sendable, Result: Sendable>(
        _ items: [Item], _ work: @escaping @Sendable (Item) async -> Result
    ) async -> [Result] {
        await withTaskGroup(of: (Int, Result).self) { group in
            for (index, item) in items.enumerated() {
                group.addTask { (index, await work(item)) }
            }
            var results: [Int: Result] = [:]
            for await (index, result) in group { results[index] = result }
            return items.indices.compactMap { results[$0] }
        }
    }
}

// MARK: - Kept answers

extension SportsFeedReader {
    /// The kept answer, after asking again when it is out of date. A cancelled caller gets what is kept at once.
    private func read(_ request: Request, force: Bool) async -> SportsRead<Answer> {
        let now = now()
        kept[request.url]?.usedAt = now
        if !Task.isCancelled, mustAsk(request, force: force, now: now) {
            _ = await ask(request, limit: .page)
        }
        let entry = kept[request.url]
        return SportsRead(value: entry?.answer, readAt: entry?.readAt, failed: entry?.failedAt != nil)
    }

    private func mustAsk(_ request: Request, force: Bool, now: Date) -> Bool {
        guard let entry = kept[request.url] else { return true }
        if request.age == .events, let failedAt = entry.failedAt,
           !SportsReadRules.isDue(failedAt, age: SportsReadRules.eventsFailurePause, now: now) { return false }
        guard let answer = entry.answer, let askedAt = entry.askedAt else { return true }
        let age: TimeInterval
        switch request.age {
        case .events:
            age = SportsReadRules.eventsAge
        case _ where force:
            return true
        case .schedule:
            age = SportsReadRules.scheduleAge
        case .byGames:
            let isActive = answer.games.contains { $0.isActive(now: now) }
            age = isActive ? SportsReadRules.activeAge : SportsReadRules.scheduleAge
        case .live:
            age = SportsReadRules.activeAge
        }
        return SportsReadRules.isDue(askedAt, age: age, now: now)
    }

    /// Notes what a request brought; nil when it failed.
    private func keep(_ answer: Answer?, askedAt: Date?, at date: Date, number: Int, from key: FlightKey) {
        var entry = kept[key.url] ?? Kept(usedAt: date)
        // A slow request that began before the one that brought the kept answer knows nothing newer.
        guard number > entry.number else { return }
        if let answer {
            entry.answer = answer
            entry.readAt = date
            entry.askedAt = askedAt
            entry.number = number
            entry.failedAt = nil
        } else if key.limit == .page {
            entry.failedAt = date
        } else {
            return
        }
        kept[key.url] = entry
        // A date in the future (the clock was set back) stays until it is used again.
        kept = kept.filter { date.timeIntervalSince($0.value.usedAt) < SportsReadRules.unusedAge }
    }
}

// MARK: - Requests

extension SportsFeedReader {
    /// Asks for an address, or waits for the request that already runs for it. Nil when it failed or this caller was cancelled.
    private func ask(_ request: Request, limit: SportsFetchLimit) async -> Answer? {
        let key = FlightKey(url: request.url, limit: limit)
        let caller = nextNumber()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Cancelled before it came here: `leave` finds nobody, whether it ran already or not.
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                if flights[key] == nil { start(request, key: key) }
                flights[key]?.callers[caller] = continuation
            }
        } onCancel: {
            Task { await self.leave(key, caller: caller) }
        }
    }

    /// The request has a task of its own, so that one caller who leaves does not end it for the others.
    private func start(_ request: Request, key: FlightKey) {
        let number = nextNumber()
        flights[key] = Flight(number: number, task: Task { await self.run(request, key: key, number: number) })
    }

    private func leave(_ key: FlightKey, caller: Int) {
        guard let continuation = flights[key]?.callers.removeValue(forKey: caller) else { return }
        continuation.resume(returning: nil)
        if flights[key]?.callers.isEmpty == true {
            flights.removeValue(forKey: key)?.task.cancel()
        }
    }

    private func run(_ request: Request, key: FlightKey, number: Int) async {
        let fetched = try? await fetchInTurn(key, number: number)
        let date = now()
        var answer: Answer?
        if let fetched { answer = await Self.parsed(fetched.data, request) }
        // Not listed any more: its last caller has left, and a cancelled read is not a failure.
        guard let flight = flights[key], flight.number == number else { return }
        flights[key] = nil
        keep(answer, askedAt: fetched?.askedAt, at: date, number: number, from: key)
        for caller in flight.callers.values { caller.resume(returning: answer) }
    }

    /// The place is free again as soon as the answer is there: reading it needs none.
    private func fetchInTurn(_ key: FlightKey, number: Int) async throws -> (data: Data, askedAt: Date) {
        guard await takePlace(number, first: key.limit == .quick) else { throw CancellationError() }
        defer { givePlace() }
        try Task.checkCancellation()
        let askedAt = now()
        return (try await fetch(key.url, key.limit), askedAt)
    }

    /// Nil when the answer is no JSON object. A hotel network answers every address with its login page and the status 200,
    /// and that must not wipe the scores. Detached, since a soccer day has 2 MB: neither the actor nor the screen waits for it.
    private static func parsed(_ data: Data, _ request: Request) async -> Answer? {
        await Task.detached(priority: .userInitiated) {
            let blanks: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
            guard data.first(where: { !blanks.contains($0) }) == UInt8(ascii: "{") else { return nil }
            return request.parse(data)
        }.value
    }

    private func nextNumber() -> Int {
        lastNumber += 1
        return lastNumber
    }

    // MARK: Places

    /// Waits for one of the places; false when cancelled before there was one.
    private func takePlace(_ number: Int, first: Bool) async -> Bool {
        if running < Self.maxRequests {
            running += 1
            return true
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                queue.insert((number, continuation), at: first ? 0 : queue.count)
            }
        } onCancel: {
            Task { await self.leaveQueue(number) }
        }
    }

    /// Hands the place to the next in the queue, so that nobody who comes later can take it first.
    private func givePlace() {
        if queue.isEmpty {
            running -= 1
        } else {
            queue.removeFirst().continuation.resume(returning: true)
        }
    }

    private func leaveQueue(_ number: Int) {
        guard let index = queue.firstIndex(where: { $0.number == number }) else { return }
        queue.remove(at: index).continuation.resume(returning: false)
    }
}
