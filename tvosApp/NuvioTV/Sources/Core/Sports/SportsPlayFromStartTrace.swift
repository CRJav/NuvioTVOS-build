import Foundation

/// 2.6.1 T4.1: what became of a play from start, in one line per open, and how its clock runs. It knows the last one only.
/// A line never has the address, the login, the channel or the provider.
@MainActor
final class SportsPlayFromStartTrace {
    static let shared = SportsPlayFromStartTrace()

    /// What was asked of the provider.
    struct Request: Equatable, Sendable {
        let start: Date
        let minutes: Int
        let days: Int

        /// Both times move by the Catch-up Offset, the minutes are counted as `IPTVCatchupURLBuilder.buildURL` counts them.
        init(start: Date, end: Date, offsetMinutes: Int, days: Int) {
            let sentStart = LiveTVGlassCatchup.shifted(start.timeIntervalSince1970, offsetMinutes: offsetMinutes)
            let sentEnd = LiveTVGlassCatchup.shifted(end.timeIntervalSince1970, offsetMinutes: offsetMinutes)
            self.start = Date(timeIntervalSince1970: sentStart)
            minutes = Int((Double(max(60, Int(sentEnd) - Int(sentStart))) / 60).rounded(.up))
            self.days = days
        }
    }

    enum End: Equatable, Sendable {
        case picture(after: TimeInterval)
        case refused(http: Int)
        case failed(kind: String)
        case left
        case noAddress
    }

    /// The shown clock beside the engine's own; nil is something the player in use does not have.
    struct Position {
        var shown: Double
        var length: Double
        var engine: Double?
        var source: Double?
        var engineLength: Double?
        var item: Double?
        var shift: Double?
        var controllerMs: Int64
        var controllerLengthMs: Int64
        var isCoherent: Bool
        var isSequential: Bool?
        var didRecover: Bool?
        var backend: String
        var route: String?
        var decode: String?
    }

    /// Where the lines go. The app's log is set by `SportsPlayerHost`.
    var log: (String) -> Void
    private let now: () -> TimeInterval

    private var found: (url: String, request: Request)?
    private var played: (url: String, request: Request)?
    /// Set while the open has no outcome yet.
    private var openedAt: TimeInterval?
    private var pictureAt: TimeInterval?
    private var positionsTaken = 0

    init(
        log: @escaping (String) -> Void = { _ in },
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.log = log
        self.now = now
    }

    // MARK: - From the Sports tab

    /// `url` nil: no address could be built. `start` and `end` without the offset.
    func made(_ url: String?, start: Date, end: Date, offsetMinutes: Int, days: Int) {
        let request = Request(start: start, end: end, offsetMinutes: offsetMinutes, days: days)
        guard let url else {
            found = nil
            log(Self.line(request, .noAddress))
            return
        }
        found = (url, request)
    }

    /// A film opens, also by Retry. Does nothing for one that is no play from start.
    func opened(_ url: String) {
        if let found, found.url == url {
            finish(.left) // an open before it that never reached the player
            played = found
            self.found = nil
        }
        guard isPlayFromStart(url) else { return }
        finish(.left)
        openedAt = now()
        pictureAt = nil
        positionsTaken = 0
    }

    // MARK: - From the player

    func isPlayFromStart(_ url: String) -> Bool { played?.url == url }

    func pictureShown(_ url: String) {
        guard isPlayFromStart(url), let openedAt else { return }
        let time = now()
        pictureAt = time
        finish(.picture(after: time - openedAt))
    }

    func failed(_ url: String, httpStatus: Int?, kind: String) {
        guard isPlayFromStart(url) else { return }
        finish(httpStatus.map { .refused(http: $0) } ?? .failed(kind: kind))
    }

    /// True when it had a picture: its last position is wanted.
    func left(_ url: String) -> Bool {
        guard isPlayFromStart(url) else { return false }
        finish(.left)
        defer { pictureAt = nil }
        return pictureAt != nil
    }

    /// True once at each of `positionTimes`.
    func takesPosition(_ url: String) -> Bool {
        guard isPlayFromStart(url), let pictureAt else { return false }
        let elapsed = now() - pictureAt
        let due = Self.positionTimes.filter { $0 <= elapsed }.count
        guard due > positionsTaken else { return false }
        positionsTaken = due
        return true
    }

    func note(_ position: Position) { log(Self.line(position)) }

    /// The error screen's title when the provider does not have it; nil keeps the ordinary error.
    func notFoundSentence(_ url: String, httpStatus: Int?) -> String? {
        guard isPlayFromStart(url), httpStatus == 404 else { return nil }
        return L10n.string("sports_from_start_not_found", fallback: "The provider does not have this programme.")
    }

    private func finish(_ end: End) {
        guard openedAt != nil, let played else { return }
        openedAt = nil
        log(Self.line(played.request, end))
    }

    // MARK: - Lines

    /// Seconds after the first picture.
    nonisolated static let positionTimes: [TimeInterval] = [10, 30]

    nonisolated static func line(_ request: Request, _ end: End) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"
        let how: String
        switch end {
        case .picture(let seconds): how = "picture after=\(number(seconds, digits: 1))s"
        case .refused(let status): how = "refused http=\(status)"
        case .failed(let kind): how = "failed kind=\(kind)"
        case .left: how = "left before the picture"
        case .noAddress: how = "no address"
        }
        return "start=\(formatter.string(from: request.start)) minutes=\(request.minutes) days=\(request.days) end=\(how)"
    }

    nonisolated static func line(_ position: Position) -> String {
        let fields: [(String, String)] = [
            ("shown", number(position.shown)),
            ("length", number(position.length)),
            ("engine", number(position.engine)),
            ("source", number(position.source)),
            ("engineLength", number(position.engineLength)),
            ("item", number(position.item)),
            ("shift", number(position.shift)),
            ("controllerMs", String(position.controllerMs)),
            ("controllerLengthMs", String(position.controllerLengthMs)),
            ("coherent", String(position.isCoherent)),
            ("sequential", position.isSequential.map { String($0) } ?? "-"),
            ("recovered", position.didRecover.map { String($0) } ?? "-"),
            ("backend", position.backend),
            ("route", position.route ?? "-"),
            ("decode", position.decode ?? "-")
        ]
        return "position " + fields.map { "\($0.0)=\($0.1)" }.joined(separator: " ")
    }

    /// By `String(format:)`: no value of a clock can trap.
    nonisolated private static func number(_ value: Double?, digits: Int = 2) -> String {
        guard let value else { return "-" }
        return String(format: "%.\(digits)f", value)
    }
}
