import Foundation

/// How old a film list may get before it is fetched again, in milliseconds.
enum IPTVFilmLookInterval: Int64 {
    case day = 86_400_000
    case week = 604_800_000
}

/// What is known about a provider's film list outside Caches, which tvOS may clear.
struct IPTVFilmRemembered: Codable, Equatable, Sendable {
    var count = 0
    var lastSuccessMs: Int64?
    var lastAttemptMs: Int64?
    var lastError: String?
    /// The last attempt that tried to get the categories.
    var categoryAttemptMs: Int64?
}

/// When a provider's film list is fetched again.
enum IPTVFilmRefreshPolicy {
    enum Moment: Equatable, Sendable {
        case appStart
        /// The weekly job in the background.
        case job
    }

    enum Reason: Equatable, Sendable {
        case neverLoaded
        case old
        /// There were films, but tvOS cleared their file.
        case cleared
        case noCategories
    }

    /// The look at app start. The job is always weekly.
    static let atAppStart: IPTVFilmLookInterval = .week // R887

    /// Between two attempts to get missing categories, and between two attempts of the job.
    static let pauseMs: Int64 = 6 * 3_600_000

    /// Why the list is due now, or nil when it is not.
    static func isDue(
        moment: Moment,
        remembered: IPTVFilmRemembered,
        fileExists: Bool,
        route: IPTVFilmRoute,
        hasCategories: Bool,
        nowMs: Int64,
        interval: IPTVFilmLookInterval = atAppStart
    ) -> Reason? {
        if moment == .job, let attempt = remembered.lastAttemptMs, abs(nowMs - attempt) < pauseMs { return nil }
        guard let lastSuccess = remembered.lastSuccessMs else { return .neverLoaded }
        guard route != .none else { return nil }
        let age = nowMs - lastSuccess
        let longest = moment == .job ? IPTVFilmLookInterval.week : interval
        // A success in the future means that the clock was wrong.
        if age > longest.rawValue || -age > IPTVFilmLookInterval.day.rawValue { return .old }
        if remembered.count > 0, !fileExists { return .cleared }
        if case .list = route, !hasCategories {
            let isPausing = remembered.categoryAttemptMs.map { abs(nowMs - $0) <= pauseMs } ?? false
            if !isPausing { return .noCategories }
        }
        return nil
    }

    /// Whether the list is fetched without asking if it changed: a list without its categories or TMDB data would stay that
    /// way as long as it is unchanged.
    static func needsFullDownload(hasCategories: Bool, hasPopularity: Bool, originMatches: Bool) -> Bool {
        !(hasCategories && hasPopularity && originMatches)
    }
}
