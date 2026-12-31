import Foundation
import CryptoKit

/// Fetches a provider's film list and puts it in the store. The old films stay until the new ones are complete, and for good
/// when anything fails.
struct IPTVFilmRefresh {
    struct Outcome: Equatable, Sendable {
        let count: Int
        let failed: Bool
        let message: String
        /// Whether trying again soon may help.
        var isTransient = false
    }

    struct Result: Equatable, Sendable {
        /// Nil when the refresh was cancelled or its films were not wanted any more: nothing was stored or remembered.
        let outcome: Outcome?
        /// To be saved in place of the value that was handed in.
        let remembered: IPTVFilmRemembered
    }

    var store: IPTVFilmStore = .shared
    var servers = IPTVFilmServerStore()
    var session: URLSession = IPTVFilmDownload.session
    /// For each file, packed and unpacked.
    var maximumBytes = 64 * 1024 * 1024

    /// Not on the main actor: reads and writes files between its requests. `isStillWanted` is asked while the store is
    /// locked, so it must not call the store.
    func run(
        source: IPTVSource,
        profileID: String,
        remembered: IPTVFilmRemembered,
        nowMs: Int64,
        isStillWanted: @Sendable () -> Bool
    ) async -> Result {
        var new = remembered
        new.lastAttemptMs = nowMs
        do {
            let done = try await films(
                of: source, profileID: profileID, remembered: &new, nowMs: nowMs, isStillWanted: isStillWanted
            )
            new.count = done.count
            new.lastSuccessMs = nowMs
            new.lastError = nil
            return Result(outcome: Outcome(count: done.count, failed: false, message: done.message), remembered: new)
        } catch {
            let isCancelled = error is CancellationError || Task.isCancelled
            guard !isCancelled else { return Result(outcome: nil, remembered: remembered) }
            let failure = Failure(error)
            new.lastError = failure.reason
            let outcome = Outcome(
                count: failure.showsOldCount ? remembered.count : 0,
                failed: true,
                message: failure.message,
                isTransient: failure.isTransient
            )
            return Result(outcome: outcome, remembered: new)
        }
    }

    // MARK: - The three routes

    private typealias Done = (count: Int, message: String)

    private func films(
        of source: IPTVSource,
        profileID: String,
        remembered: inout IPTVFilmRemembered,
        nowMs: Int64,
        isStillWanted: @Sendable () -> Bool
    ) async throws -> Done {
        guard source.kind == .xtream else { return (0, "No movie list for an M3U provider") }
        guard let server = URL(string: source.playlistURL),
              let username = source.username, !username.isEmpty,
              let password = source.password, !password.isEmpty else {
            throw Failure(reason: "incomplete Xtream account", message: "Incomplete Xtream account")
        }
        let route = IPTVFilmRoute.route(
            kind: source.kind,
            server: source.playlistURL,
            address: servers.address(forServer: source.playlistURL),
            recordingServer: servers.recordingServer
        )
        let target = Target(
            source: source, profileID: profileID, origin: Self.origin(route, source), nowMs: nowMs
        )
        switch route {
        case .none:
            return (0, "No movie list for an M3U provider")
        case .noAddress:
            throw Failure(reason: "No movie list address", message: "No movie list address")
        case .list(let folder):
            do {
                return try await preparedList(folder, target, remembered: &remembered, isStillWanted: isStillWanted)
            } catch where !(error is CancellationError) {
                var failure = Failure(error)
                failure.showsOldCount = true
                throw failure
            }
        case .serverList:
            let credentials = IPTVXtreamCredentials(
                server: server, username: username, password: password, userAgent: source.customUserAgent
            )
            return try await serverList(credentials, target, isStillWanted: isStillWanted)
        }
    }

    private func preparedList(
        _ folder: String,
        _ target: Target,
        remembered: inout IPTVFilmRemembered,
        isStillWanted: @Sendable () -> Bool
    ) async throws -> Done {
        guard let files = IPTVFilmAddress.files(folder: folder) else { throw IPTVFilmListError.invalidAddress }
        let (profileID, sourceID) = (target.profileID, target.source.id)
        let installed = store.state(profileID: profileID, sourceID: sourceID)
        let isFull = IPTVFilmRefreshPolicy.needsFullDownload(
            hasCategories: !store.categories(profileID: profileID, sourceID: sourceID).isEmpty,
            hasPopularity: store.hasPopularity(profileID: profileID, sourceID: sourceID),
            originMatches: installed?.origin == target.origin
        )
        if isFull { remembered.categoryAttemptMs = target.nowMs }
        let known = isFull ? nil : installed

        let builder: IPTVFilmStoreBuilder
        let validators: Validators
        switch try await fetch(
            IPTVFilmDownload.request(files.list, etag: known?.etag, lastModified: known?.lastModified)
        ) {
        case .notModified:
            guard let known else { throw IPTVFilmListError.http(304) }
            guard isStillWanted() else { throw CancellationError() }
            guard store.updateState(profileID: profileID, sourceID: sourceID, lastSuccessMs: target.nowMs) else {
                throw IPTVFilmStoreError.gone
            }
            return (known.rowCount, "Movie list unchanged")
        case .file(let file, let found):
            validators = found
            builder = try store.makeBuilder(profileID: profileID, sourceID: sourceID)
            try readFilms(file, into: builder)
        }
        do {
            try await addCompanion(files.companion, to: builder)
        } catch let error as IPTVFilmListError where error != IPTVFilmDownload.tooLarge {
            // The films do without it.
            try builder.discardCompanion()
        }
        if !builder.hasCategories { try builder.keepCategoriesFromInstalled(origin: target.origin) }
        return try install(builder, target, validators, isStillWanted: isStillWanted)
    }

    private func serverList(
        _ credentials: IPTVXtreamCredentials,
        _ target: Target,
        isStillWanted: @Sendable () -> Bool
    ) async throws -> Done {
        guard let url = IPTVXtreamClient.apiURL(credentials: credentials, action: "get_vod_streams") else {
            throw Failure(refresh: "Server URL must start with http:// or https://")
        }
        let builder: IPTVFilmStoreBuilder
        do {
            let answer = try await fetch(IPTVFilmDownload.request(url, userAgent: credentials.userAgent))
            guard case .file(let file, _) = answer else { throw IPTVFilmListError.http(304) }
            builder = try store.makeBuilder(profileID: target.profileID, sourceID: target.source.id)
            var pace = Pace()
            let result = try withExtendedLifetime(file) {
                try IPTVFilmListReader.readServerList(at: file.url) { film in
                    try pace.step()
                    try builder.add(.film(film))
                }
            }
            if let error = result.error { throw error }
        } catch IPTVFilmListError.http(let code) where code == 401 || code == 403 {
            throw Failure(refresh: "Xtream authentication failed — check the username and password")
        }
        return try install(builder, target, Validators(), isStillWanted: isStillWanted)
    }

    // MARK: - Steps

    private struct Target {
        let source: IPTVSource
        let profileID: String
        let origin: String
        let nowMs: Int64
    }

    private struct Validators {
        var etag: String?
        var lastModified: String?
    }

    private enum Fetched {
        case notModified
        case file(IPTVGuideTemporaryFile, Validators)
    }

    /// The file, unpacked when it is packed: a server may have done that already. The packed one is gone afterwards.
    private func fetch(_ request: URLRequest) async throws -> Fetched {
        let answer = try await IPTVFilmDownload.toFile(request, in: session, maximumBytes: maximumBytes)
        guard case .file(let file, _, let etag, let lastModified) = answer else { return .notModified }
        let validators = Validators(etag: etag, lastModified: lastModified)
        do {
            guard try IPTVGuideGzip.isGzip(.file(file)) else { return .file(file, validators) }
            return .file(try IPTVGuideGzip.decompress(.file(file), maximumBytes: maximumBytes).file, validators)
        } catch IPTVGuideGzip.Failure.tooLarge {
            throw IPTVFilmDownload.tooLarge
        } catch let error as CancellationError {
            throw error
        } catch {
            throw IPTVFilmListError.unreadable("not unpacked")
        }
    }

    private func readFilms(_ file: IPTVGuideTemporaryFile, into builder: IPTVFilmStoreBuilder) throws {
        var pace = Pace()
        let result = try withExtendedLifetime(file) {
            try IPTVFilmListReader.readFilms(at: file.url) { event in
                try pace.step()
                try builder.add(event)
            }
        }
        if let error = result.error { throw error }
        if case .read(_, nil) = result { try builder.discardCopies() }
    }

    private func addCompanion(_ url: URL, to builder: IPTVFilmStoreBuilder) async throws {
        guard case .file(let file, _) = try await fetch(IPTVFilmDownload.request(url)) else {
            throw IPTVFilmListError.http(304)
        }
        var pace = Pace()
        let result = try withExtendedLifetime(file) {
            try IPTVFilmListReader.readCompanion(at: file.url) { event in
                try pace.step()
                try builder.add(event)
            }
        }
        if let error = result.error { throw error }
    }

    private func install(
        _ builder: IPTVFilmStoreBuilder,
        _ target: Target,
        _ validators: Validators,
        isStillWanted: @Sendable () -> Bool
    ) throws -> Done {
        try Task.checkCancellation()
        let count = try builder.finish(state: IPTVFilmStoreState(
            lastSuccessMs: target.nowMs,
            etag: validators.etag,
            lastModified: validators.lastModified,
            origin: target.origin
        ))
        try Task.checkCancellation()
        let isInstalled = try store.install(
            builder, profileID: target.profileID, sourceID: target.source.id, ifStillWanted: isStillWanted
        )
        guard isInstalled else { throw CancellationError() }
        return (count, "\(count) movies")
    }

    /// A digest: it is stored, and the address and the user name must not be.
    private static func origin(_ route: IPTVFilmRoute, _ source: IPTVSource) -> String {
        var parts = [route.description, source.playlistURL, source.username ?? ""]
        if case .list(let folder) = route { parts.append(folder) }
        return SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Looks for a cancellation now and then, not at every entry.
    private struct Pace {
        private var count = 0

        mutating func step() throws {
            count += 1
            if count.isMultiple(of: 512) { try Task.checkCancellation() }
        }
    }

    // MARK: - Failures

    private struct Failure: Error {
        /// What is remembered as the last error.
        let reason: String
        /// What the user sees.
        let message: String
        var isTransient = false
        var showsOldCount = false

        init(reason: String, message: String) {
            self.reason = reason
            self.message = message
        }

        init(refresh reason: String, isTransient: Bool = false) {
            self.reason = reason
            message = "Movie list refresh failed: \(reason)"
            self.isTransient = isTransient
        }

        init(_ error: Error) {
            switch error {
            case let failure as Failure: self = failure
            case let error as IPTVFilmListError: self.init(refresh: error.message, isTransient: error.isTransient)
            // A full disk, or tvOS took the file away.
            default: self.init(refresh: "Movie list could not be saved")
            }
        }
    }
}

private extension IPTVFilmStoreError {
    static let gone = IPTVFilmStoreError(code: 14) // SQLITE_CANTOPEN
}
