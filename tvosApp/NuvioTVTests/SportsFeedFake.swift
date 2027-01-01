import Foundation
import SportsCore
@testable import NuvioTV

/// 2.6 T6: stands in for the sports feeds and the clock. It answers from `answers` (a missing one fails), notes every request and
/// can hold requests open. Waits are held open too until they are released, so no test waits for real seconds.
final class SportsFeedFake: @unchecked Sendable {
    struct NoAnswer: Error {}

    private struct Held {
        let id: UUID
        let name: String
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var _answers: [String: String] = [:]
    private var _asked: [String] = []
    private var _now = ESPNSportsFeed.date(from: "2026-11-21T20:00Z")!
    private var _holdsRequests = false
    private var _held: [Held] = []
    private var _running = 0
    private var _mostRunning = 0
    private var _cancelled = 0

    /// A reader of its own, which shares nothing with the app's.
    func makeReader() -> SportsFeedReader {
        SportsFeedReader(
            fetch: { try await self.fetch($0, $1) }, now: { self.now }, sleep: { try await self.sleep($0) }
        )
    }

    /// Saturday afternoon in New York.
    var now: Date {
        get { lock.withLock { _now } }
        set { lock.withLock { _now = newValue } }
    }

    /// By the end of the address (`football/nfl/scoreboard?dates=20261121`).
    subscript(path: String) -> String? {
        get { lock.withLock { _answers[path] } }
        set { lock.withLock { _answers[path] = newValue } }
    }

    /// Every request so far, in the order they were sent.
    var asked: [String] { lock.withLock { _asked } }
    func count(_ path: String) -> Int { asked.filter { $0 == path }.count }
    /// Forgets what was asked until now, and returns it.
    @discardableResult func takeAsked() -> [String] {
        lock.withLock {
            defer { _asked = [] }
            return _asked
        }
    }

    var running: Int { lock.withLock { _running } }
    var mostRunning: Int { lock.withLock { _mostRunning } }
    /// Requests that were cancelled while they ran.
    var cancelled: Int { lock.withLock { _cancelled } }

    /// From now on requests stay open until they are released.
    var holdsRequests: Bool {
        get { lock.withLock { _holdsRequests } }
        set { lock.withLock { _holdsRequests = newValue } }
    }

    /// What is held open: requests by their path, waits as `wait 3`.
    var held: [String] { lock.withLock { _held.map(\.name) } }

    /// Lets one held request or wait go on; without a name all requests, but no wait.
    func release(_ name: String? = nil) {
        let released = lock.withLock {
            let released = _held.filter { name == nil ? !$0.name.hasPrefix("wait ") : $0.name == name }
            _held.removeAll { held in released.contains { $0.id == held.id } }
            return released
        }
        for held in released { held.continuation.resume() }
    }

    func sleep(_ seconds: TimeInterval) async throws {
        try await hold("wait \(Int(seconds.rounded()))")
    }

    private func fetch(_ url: URL, _ limit: SportsFetchLimit) async throws -> Data {
        let text = url.absoluteString
        let path = ["/v2/sports/", "/json/123/"].compactMap { text.range(of: $0) }.first.map { String(text[$0.upperBound...]) } ?? text
        lock.withLock {
            _asked.append(path)
            _running += 1
            _mostRunning = max(_mostRunning, _running)
        }
        defer { lock.withLock { _running -= 1 } }
        do {
            try await hold(path, isRequest: true)
        } catch {
            lock.withLock { _cancelled += 1 }
            throw error
        }
        guard let answer = self[path] else { throw NoAnswer() }
        return Data(answer.utf8)
    }

    /// A request is only held while `holdsRequests` is on, which is looked up in the same step: none is missed by a `release`.
    private func hold(_ name: String, isRequest: Bool = false) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if isRequest, !_holdsRequests {
                        continuation.resume()
                    } else {
                        _held.append(Held(id: id, name: name, continuation: continuation))
                    }
                }
            }
        } onCancel: {
            let held = self.lock.withLock {
                self._held.firstIndex { $0.id == id }.map { self._held.remove(at: $0) }
            }
            held?.continuation.resume(throwing: CancellationError())
        }
    }
}

/// 2.6 T14: stands in for the search for fight replays. It answers with `found`, notes every search and can hold them open.
final class SportsFightReplaysFake: @unchecked Sendable {
    private let lock = NSLock()
    private var _found: [SportsFightReplay] = []
    private var _asked: [[FightCategory]] = []
    private var _isHeld = false
    private var _cancelled = 0

    var found: [SportsFightReplay] {
        get { lock.withLock { _found } }
        set { lock.withLock { _found = newValue } }
    }
    var isHeld: Bool {
        get { lock.withLock { _isHeld } }
        set { lock.withLock { _isHeld = newValue } }
    }
    var asked: [[FightCategory]] { lock.withLock { _asked } }
    /// Searches that were cancelled while they were held.
    var cancelled: Int { lock.withLock { _cancelled } }

    func search(_ categories: [FightCategory]) async -> [SportsFightReplay] {
        lock.withLock { _asked.append(categories) }
        while isHeld {
            do { try await Task.sleep(nanoseconds: 1_000_000) } catch {
                lock.withLock { _cancelled += 1 }
                return []
            }
        }
        return found
    }

    /// Of Alpha, the first provider, or of Beta. `added`: seconds of 2001.
    static func replay(_ title: String, in folder: String = "UFC", added: TimeInterval = 0, isBeta: Bool = false) -> SportsFightReplay {
        let provider = isBeta ? "Beta" : "Alpha"
        let replay = SportsReplay(
            sourceID: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(isBeta ? 2 : 1)")!, streamID: title,
            containerExtension: "mkv"
        )
        return FightReplay(
            id: SportsFightFilm(replay: replay, sourceLabel: provider), title: title,
            added: Date(timeIntervalSinceReferenceDate: added), folderName: "\(folder) Replays", providerName: provider,
            order: SportsReplayOrder(providerNames: ["Alpha", "Beta"])
        )!
    }
}

/// Small invented answers in ESPN's shape. All teams are made up.
enum SportsFeedText {
    enum State: String {
        case scheduled = "pre", live = "in", finished = "post"
    }

    /// `soccerID` is ESPN's league id, which the answer for all soccer leagues carries.
    static func game(
        _ id: String, _ state: State, _ start: String, score: Int = 0, teams: (away: String, home: String) = ("1", "2"),
        soccerID: String? = nil
    ) -> String {
        func side(_ team: String, _ place: String) -> String {
            """
            {"homeAway":"\(place)","score":"\(score)","team":{"id":"\(team)","displayName":"Team \(team)"}}
            """
        }
        let uid = soccerID.map { #""uid":"s:600~l:\#($0)~e:\#(id)","# } ?? ""
        return """
            {"id":"\(id)",\(uid)"date":"\(start)","name":"Game \(id)","competitions":[{"id":"\(id)","date":"\(start)",
            "status":{"type":{"state":"\(state.rawValue)"}},"competitors":[\(side(teams.away, "away")),\(side(teams.home, "home"))]}]}
            """
    }

    /// One session of a race weekend.
    static func race(_ id: String, _ state: State, _ start: String) -> String {
        """
        {"id":"w\(id)","date":"\(start)","name":"Grand Prix","competitions":[{"id":"\(id)","date":"\(start)",
        "type":{"abbreviation":"Race"},"status":{"type":{"state":"\(state.rawValue)"}}}]}
        """
    }

    static func games(_ games: String...) -> String { #"{"events":[\#(games.joined(separator: ","))]}"# }

    static func teams(_ ids: String...) -> String {
        let rows = ids.map { #"{"team":{"id":"\#($0)","displayName":"Team \#($0)"}}"# }
        return #"{"sports":[{"leagues":[{"teams":[\#(rows.joined(separator: ","))]}]}]}"#
    }

    static func calendar(_ cards: (name: String, start: String)...) -> String {
        let rows = cards.map { #"{"label":"\#($0.name)","startDate":"\#($0.start)"}"# }
        return #"{"leagues":[{"calendar":[\#(rows.joined(separator: ","))]}],"events":[]}"#
    }

    static func card(_ name: String, _ start: String) -> String {
        func fighter(_ id: Int) -> String { #"{"id":"\#(id)","order":\#(id),"athlete":{"displayName":"Fighter \#(id)"}}"# }
        return """
            {"events":[{"name":"\(name)","date":"\(start)","competitions":[{"id":"b","date":"\(start)",
            "competitors":[\(fighter(1)),\(fighter(2))]}]}]}
            """
    }

    static func events(_ title: String) -> String {
        #"{"events":[{"strEvent":"\#(title)","strTimestamp":"2026-11-28T20:00:00"}]}"#
    }
}

extension SportsGame {
    /// The away side's score, for the tests only.
    var awayScore: String? { result(SportsScoreVisibility(showsAllScores: true))?.sides.first?.score }
}
