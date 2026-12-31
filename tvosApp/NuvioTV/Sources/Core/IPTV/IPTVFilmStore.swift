import Foundation
import CryptoKit
import SQLite3

/// Only SQLite's own number: never a path or a text from the list.
struct IPTVFilmStoreError: Error, Equatable {
    let code: Int32

    /// The file itself is no use any more, as opposed to a full disk or a file that cannot be opened now.
    var isDamage: Bool { [SQLITE_CORRUPT, SQLITE_NOTADB, SQLITE_ERROR].contains(code & 0xFF) }
}

/// Where the films in a file came from, and when.
struct IPTVFilmStoreState: Equatable, Sendable {
    var lastSuccessMs: Int64
    /// Counted by `finish`.
    var rowCount = 0
    var etag: String?
    var lastModified: String?
    /// Says which route, address, server and user the list came from. Only ever compared.
    var origin: String
}

/// The films of every provider, one database file each, in Caches: tvOS may clear them at any time while the app is not
/// running.
///
/// Every method works on the file at once and may wait for another one: never call them on the main thread. No file answers
/// like an empty one; a damaged file is deleted and then answers the same.
///
/// Nothing may read a file that is replaced or deleted: Apple's SQLite refuses every read once the file under an open
/// connection is unlinked. So the store closes its own connection first, and an open list reads from a copy in `open`.
final class IPTVFilmStore: @unchecked Sendable {
    static let shared = IPTVFilmStore()

    private let baseDirectory: URL
    private let fileManager = FileManager.default
    private let lock = NSLock()
    /// The open files, by path.
    private var readers: [String: IPTVFilmDatabase] = [:]
    /// How many files were installed since the start of the app, by profile id.
    private var installs: [String: Int] = [:]
    /// In the name of every file this store builds or copies, to tell them from those an earlier launch left behind.
    private let launchID = UUID().uuidString.lowercased().prefix(8)

    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = caches.appendingPathComponent("IPTVFilms", isDirectory: true)
        }
    }

    // MARK: - Writing

    /// A new, empty file beside the installed one, which stays as it is until `install`.
    func makeBuilder(profileID: String, sourceID: UUID) throws -> IPTVFilmStoreBuilder {
        var directory = profileDirectory(for: profileID)
        try createIfMissing(&directory)
        let name = "\(sourceID.uuidString.lowercased()).new-\(launchID)-\(UUID().uuidString.lowercased())"
        return try IPTVFilmStoreBuilder(
            url: directory.appendingPathComponent(name),
            installedURL: fileURL(profileID: profileID, sourceID: sourceID)
        )
    }

    /// Puts a finished file in the place of the old one, in one step. `ifStillWanted` is asked right before, while nothing
    /// else can change the store; it must not call the store. When it says no, nothing changes and the answer is false.
    func install(
        _ builder: IPTVFilmStoreBuilder,
        profileID: String,
        sourceID: UUID,
        ifStillWanted: () -> Bool
    ) throws -> Bool {
        let newURL = try builder.close()
        let url = fileURL(profileID: profileID, sourceID: sourceID)
        return try lock.withLock {
            guard ifStillWanted() else { return false }
            readers[url.path] = nil
            guard rename(newURL.path, url.path) == 0 else { throw IPTVFilmStoreError(code: SQLITE_IOERR) }
            installs[profileID, default: 0] += 1
            return true
        }
    }

    /// Moves on with every list installed for the profile, not with an answer that says a list is unchanged.
    func revision(for profileID: String) -> Int {
        lock.withLock { installs[profileID] ?? 0 }
    }

    /// For an answer that says the list is unchanged. False when there is no file (any more).
    @discardableResult
    func updateState(profileID: String, sourceID: UUID, lastSuccessMs: Int64) -> Bool {
        read(profileID, sourceID, or: false) { database in
            try database.run("UPDATE state SET last_success = ? WHERE id = 1") { $0.bind(1, lastSuccessMs) }
            return true
        }
    }

    // MARK: - Reading

    func exists(profileID: String, sourceID: UUID) -> Bool {
        fileManager.fileExists(atPath: fileURL(profileID: profileID, sourceID: sourceID).path)
    }

    func state(profileID: String, sourceID: UUID) -> IPTVFilmStoreState? {
        read(profileID, sourceID, or: nil) { try $0.state() }
    }

    func count(profileID: String, sourceID: UUID) -> Int {
        state(profileID: profileID, sourceID: sourceID)?.rowCount ?? 0
    }

    func categories(profileID: String, sourceID: UUID) -> [IPTVFilmCategory] {
        read(profileID, sourceID, or: []) { try $0.categories() }
    }

    /// Whether at least one film has both a popularity and a language.
    func hasPopularity(profileID: String, sourceID: UUID) -> Bool {
        read(profileID, sourceID, or: false) { database in
            try database.rows("SELECT has_popularity FROM state WHERE id = 1") { $0.int(0) == 1 }.first ?? false
        }
    }

    /// Titles as the list has them.
    func answer(_ question: IPTVFilmQuestion, profileID: String, sourceID: UUID) -> [IPTVFilmSummary] {
        read(profileID, sourceID, or: []) { try $0.films(question) }
    }

    /// The list as it is now, for reading it bit by bit. Nil when there is none, or no room for a copy of it.
    func snapshot(profileID: String, sourceID: UUID) -> IPTVFilmListSnapshot? {
        let url = fileURL(profileID: profileID, sourceID: sourceID)
        return read(profileID, sourceID, or: nil) { _ in
            removeEarlierCopies()
            var directory = openDirectory
            try createIfMissing(&directory)
            let copy = directory.appendingPathComponent("\(launchID)-\(UUID().uuidString.lowercased()).sqlite")
            do {
                try fileManager.copyItem(at: url, to: copy)
            } catch {
                try? fileManager.removeItem(at: copy)
                throw error
            }
            return try IPTVFilmListSnapshot(copy: copy)
        }
    }

    // Under the lock like every other read: a list's connection is not for two threads at once.

    /// How many films the question has without its limit. Nil when the file can't be read.
    func count(_ question: IPTVFilmQuestion, in snapshot: IPTVFilmListSnapshot) -> Int? {
        lock.withLock { try? snapshot.database?.count(question) }
    }

    /// The films from place `offset` on, the question's limit at most. Nil when the file can't be read.
    func films(_ question: IPTVFilmQuestion, offset: Int, in snapshot: IPTVFilmListSnapshot) -> [IPTVFilmSummary]? {
        lock.withLock { try? snapshot.database?.films(question, offset: offset) }
    }

    /// The films that could be the one of a page: the same TMDB id, or the same normalised title and year. Never by an
    /// unknown year or an empty title, which match nothing. `IPTVFilmMatching` decides.
    func candidates(
        tmdbID: String?,
        normTitle: String,
        year: Int?,
        providerName: String,
        profileID: String,
        sourceID: UUID
    ) -> [IPTVFilmCandidate] {
        let query = IPTVFilmQuery(candidatesFor: tmdbID, normTitle: normTitle, year: year)
        return read(profileID, sourceID, or: []) { database in
            try database.rows(query.sql, bind: query.bind) { row in
                IPTVFilmCandidate(
                    providerID: sourceID,
                    streamID: row.text(0) ?? "",
                    providerName: providerName,
                    tmdbID: row.text(1),
                    title: row.text(2) ?? "",
                    normTitle: row.text(3) ?? "",
                    year: Int(row.int(4)),
                    containerExtension: row.text(5) ?? ""
                )
            }
        }
    }

    func film(streamID: String, profileID: String, sourceID: UUID) -> IPTVFilmEntry? {
        read(profileID, sourceID, or: nil) { database in
            try database.rows(IPTVFilmQuery.film, bind: { $0.bind(1, streamID) }) { row in
                IPTVFilmEntry(
                    streamID: streamID,
                    tmdbID: row.text(0),
                    name: row.text(1) ?? "",
                    year: Int(row.int(2)),
                    containerExtension: row.text(3) ?? ""
                )
            }.first
        }
    }

    /// In the server's own order.
    func copies(streamID: String, profileID: String, sourceID: UUID) -> [IPTVFilmCopy] {
        read(profileID, sourceID, or: []) { database in
            try database.rows(IPTVFilmQuery.copies, bind: { $0.bind(1, streamID) }) { row in
                IPTVFilmCopy(
                    accountID: Int(row.int(0)),
                    streamID: row.text(1) ?? "",
                    containerExtension: row.text(2) ?? "",
                    category: row.text(3) ?? ""
                )
            }
        }
    }

    func accountName(_ accountID: Int, profileID: String, sourceID: UUID) -> String? {
        read(profileID, sourceID, or: nil) { database in
            try database.rows("SELECT name FROM account WHERE id = ?", bind: { $0.bind(1, Int64(accountID)) }) {
                $0.text(0)
            }.first ?? nil
        }
    }

    /// Bytes of the profile's film files.
    func byteCount(profileID: String) -> Int64 {
        lock.withLock {
            files(in: profileDirectory(for: profileID)).reduce(0) { total, url in
                let values = try? url.resourceValues(forKeys: [.fileSizeKey])
                return total + Int64(values?.fileSize ?? 0)
            }
        }
    }

    // MARK: - Removal

    func removeSource(profileID: String, sourceID: UUID) {
        lock.withLock { removeLocked(fileURL(profileID: profileID, sourceID: sourceID)) }
    }

    func removeProfile(_ profileID: String) {
        lock.withLock {
            let directory = profileDirectory(for: profileID)
            files(in: directory).forEach(removeLocked)
            try? fileManager.removeItem(at: directory)
        }
    }

    /// Everything but the copies of the lists that are open now: each goes away with its list.
    func removeAll() {
        lock.withLock {
            readers.removeAll()
            removeEarlierCopies()
            guard !files(in: openDirectory).isEmpty else {
                try? fileManager.removeItem(at: baseDirectory)
                return
            }
            for url in files(in: baseDirectory) where url.lastPathComponent != openDirectory.lastPathComponent {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    /// Deletes the films of providers that are gone, and unfinished files and copies of an earlier launch.
    func prune(profileID: String, keeping sourceIDs: Set<UUID>) {
        let kept = Set(sourceIDs.map { fileURL(profileID: profileID, sourceID: $0).lastPathComponent })
        lock.withLock {
            removeEarlierCopies()
            for url in files(in: profileDirectory(for: profileID)) {
                let name = url.lastPathComponent
                if !kept.contains(name), !name.contains(".new-\(launchID)-") { removeLocked(url) }
            }
        }
    }

    // MARK: - Private

    private func removeLocked(_ url: URL) {
        readers[url.path] = nil
        try? fileManager.removeItem(at: url)
    }

    /// Copies of lists that were open when an earlier launch ended.
    private func removeEarlierCopies() {
        for url in files(in: openDirectory) where !url.lastPathComponent.hasPrefix("\(launchID)-") {
            try? fileManager.removeItem(at: url)
        }
    }

    private func createIfMissing(_ directory: inout URL) throws {
        guard !fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
    }

    private func files(in directory: URL) -> [URL] {
        // By name, so that a path is always written the same way.
        ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []).map(directory.appendingPathComponent)
    }

    /// The copies the open lists read from.
    private var openDirectory: URL { baseDirectory.appendingPathComponent("open", isDirectory: true) }

    private func profileDirectory(for profileID: String) -> URL {
        let folder = SHA256.hash(data: Data(profileID.utf8)).map { String(format: "%02x", $0) }.joined()
        return baseDirectory.appendingPathComponent(folder, isDirectory: true)
    }

    private func fileURL(profileID: String, sourceID: UUID) -> URL {
        profileDirectory(for: profileID).appendingPathComponent("\(sourceID.uuidString.lowercased()).sqlite")
    }

    private func read<T>(
        _ profileID: String,
        _ sourceID: UUID,
        or empty: T,
        _ body: (IPTVFilmDatabase) throws -> T
    ) -> T {
        let url = fileURL(profileID: profileID, sourceID: sourceID)
        return lock.withLock {
            guard fileManager.fileExists(atPath: url.path) else {
                readers[url.path] = nil
                return empty
            }
            do {
                let database = try readers[url.path] ?? IPTVFilmDatabase(installed: url)
                readers[url.path] = database
                return try body(database)
            } catch {
                readers[url.path] = nil
                if (error as? IPTVFilmStoreError)?.isDamage == true { removeLocked(url) }
                return empty
            }
        }
    }
}

/// One provider's list as it was when it was opened, for as long as this object lives. It reads from a copy of the installed
/// file that is its own and that nobody else changes, replaces or deletes. So a refresh or a removal never touches the films,
/// their order or their number under a page that reads by position, and a refresh never shows a film twice. The copy is
/// deleted when this object goes away. Read it through the store (`count(_:in:)`, `films(_:offset:in:)`).
final class IPTVFilmListSnapshot: @unchecked Sendable {
    let categories: [IPTVFilmCategory]
    private let url: URL
    /// Nil only while this object goes away.
    fileprivate private(set) var database: IPTVFilmDatabase?

    /// Takes over the file, also when it throws.
    fileprivate init(copy url: URL) throws {
        self.url = url
        do {
            let database = try IPTVFilmDatabase(installed: url)
            categories = try database.categories()
            self.database = database
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    deinit {
        // Closed first: the file under an open connection is never deleted.
        database = nil
        try? FileManager.default.removeItem(at: url)
    }
}

/// Writes one provider's films into a new file. Entries go in one by one and nothing is kept in memory; TMDB data and
/// categories wait in temporary tables until `finish` joins them to the films. One caller at a time. A builder that is not
/// installed deletes its file when it goes away.
final class IPTVFilmStoreBuilder: @unchecked Sendable {
    private let url: URL
    private let installedURL: URL
    private var database: IPTVFilmDatabase?
    private var hasCategoryNames = false
    private var hasFilmCategories = false

    /// Whether the companion file brought both the categories and which films are in them.
    var hasCategories: Bool { hasCategoryNames && hasFilmCategories }

    fileprivate init(url: URL, installedURL: URL) throws {
        self.url = url
        self.installedURL = installedURL
        do {
            database = try IPTVFilmDatabase(new: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    deinit {
        database = nil
        // After an install there is nothing left under this name.
        try? FileManager.default.removeItem(at: url)
    }

    /// The first film with a stream id wins. Copies must come after their film; without one they are left out.
    func add(_ event: IPTVFilmListReader.FilmEvent) throws {
        let database = try open()
        switch event {
        case .film(let film):
            try database.run("""
                INSERT OR IGNORE INTO film (stream_id, tmdb_id, title, norm_title, year, ext) VALUES (?, ?, ?, ?, ?, ?)
                """) {
                $0.bind(1, film.streamID)
                $0.bind(2, film.tmdbID)
                $0.bind(3, film.name)
                $0.bind(4, IPTVFilmTitle.normalized(film.name))
                $0.bind(5, Int64(film.year))
                $0.bind(6, film.containerExtension)
            }
        case .account(let account):
            try database.run("INSERT OR REPLACE INTO account (id, name) VALUES (?, ?)") {
                $0.bind(1, Int64(account.id))
                $0.bind(2, account.name)
            }
        case .copies(let streamID, let copies):
            try database.run("DELETE FROM copy WHERE film_id = (SELECT id FROM film WHERE stream_id = ?)") {
                $0.bind(1, streamID)
            }
            for (position, copy) in copies.enumerated() {
                try database.run("""
                    INSERT INTO copy (film_id, position, account_id, stream_id, ext, category)
                    SELECT id, ?, ?, ?, ?, ? FROM film WHERE stream_id = ?
                    """) {
                    $0.bind(1, Int64(position))
                    $0.bind(2, Int64(copy.accountID))
                    $0.bind(3, copy.streamID)
                    $0.bind(4, copy.containerExtension)
                    $0.bind(5, copy.category)
                    $0.bind(6, streamID)
                }
            }
        }
    }

    func add(_ event: IPTVFilmListReader.CompanionEvent) throws {
        let database = try open()
        switch event {
        case .tmdb(let id, let entry):
            let isShown = IPTVFilmQuestion.isEnglishAndPopular(language: entry.originalLanguage, popularity: entry.popularity)
            try database.run("""
                INSERT OR REPLACE INTO temp.tmdb (id, popularity, has_language, is_english_popular) VALUES (?, ?, ?, ?)
                """) {
                $0.bind(1, id)
                $0.bind(2, entry.popularity)
                $0.bind(3, entry.originalLanguage == nil ? 0 : 1)
                $0.bind(4, isShown ? 1 : 0)
            }
        case .category(let id, let name):
            try addCategory(Int64(id), name, to: database)
        case .filmCategories(let streamID, let ids):
            for id in ids { try addFilmCategory(streamID, Int64(id), to: database) }
        }
    }

    /// For a list whose copies could not be read.
    func discardCopies() throws {
        let database = try open()
        try database.execute("DELETE FROM copy; DELETE FROM account;")
    }

    /// For a companion file that could not be read.
    func discardCompanion() throws {
        try open().execute("DELETE FROM temp.tmdb;")
        try discardCategories()
    }

    private func discardCategories() throws {
        try open().execute("DELETE FROM category; DELETE FROM temp.film_category_in;")
        hasCategoryNames = false
        hasFilmCategories = false
    }

    /// The categories of the installed file instead of the companion's, matched by stream id. Only from a list of the same
    /// origin: on another server the same stream id is another film.
    func keepCategoriesFromInstalled(origin: String) throws {
        try discardCategories()
        guard FileManager.default.fileExists(atPath: installedURL.path),
              let installed = try? IPTVFilmDatabase(installed: installedURL),
              (try? installed.state())?.origin == origin else { return }
        let database = try open()
        do {
            try installed.each("SELECT id, name FROM category") { try addCategory($0.int(0), $0.text(1) ?? "", to: database) }
            try installed.each("""
                SELECT f.stream_id, c.category_id FROM film_category c JOIN film f ON f.id = c.film_id
                """) { try addFilmCategory($0.text(0) ?? "", $0.int(1), to: database) }
        } catch let error as IPTVFilmStoreError where error.isDamage {
            try discardCategories()
        }
    }

    /// Joins everything and builds the indexes. Returns the number of films, which also goes into the state.
    func finish(state: IPTVFilmStoreState) throws -> Int {
        let database = try open()
        try database.execute("""
            UPDATE film SET popularity = coalesce(t.popularity, -1), is_english_popular = t.is_english_popular
            FROM temp.tmdb t WHERE t.id = film.tmdb_id;
            INSERT OR IGNORE INTO film_category (category_id, film_id)
            SELECT c.category_id, f.id FROM temp.film_category_in c CROSS JOIN film f ON f.stream_id = c.stream_id
            WHERE c.category_id IN (SELECT id FROM category) ORDER BY 1, 2;
            CREATE INDEX film_by_tmdb ON film (tmdb_id) WHERE tmdb_id IS NOT NULL;
            CREATE INDEX film_by_title ON film (norm_title);
            CREATE INDEX film_by_year ON film (-year, norm_title);
            CREATE INDEX film_by_popularity ON film (popularity DESC, norm_title) WHERE is_english_popular = 1;
            CREATE INDEX film_category_by_film ON film_category (film_id, category_id);
            """)
        let count = try database.rows("SELECT count(*) FROM film") { $0.int(0) }.first ?? 0
        try database.run("""
            INSERT INTO state (id, last_success, row_count, etag, last_modified, origin, has_popularity)
            VALUES (1, ?, ?, ?, ?, ?, EXISTS (
                SELECT 1 FROM film f CROSS JOIN temp.tmdb t ON t.id = f.tmdb_id
                WHERE t.popularity IS NOT NULL AND t.has_language = 1
            ))
            """) {
            $0.bind(1, state.lastSuccessMs)
            $0.bind(2, count)
            $0.bind(3, state.etag)
            $0.bind(4, state.lastModified)
            $0.bind(5, state.origin)
        }
        try database.execute("COMMIT;")
        return Int(count)
    }

    /// Closes the file with everything on disk.
    fileprivate func close() throws -> URL {
        guard let database, !database.isInTransaction else { throw IPTVFilmStoreError(code: SQLITE_MISUSE) }
        self.database = nil
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        try file.synchronize()
        return url
    }

    private func open() throws -> IPTVFilmDatabase {
        guard let database else { throw IPTVFilmStoreError(code: SQLITE_MISUSE) }
        return database
    }

    private func addCategory(_ id: Int64, _ name: String, to database: IPTVFilmDatabase) throws {
        hasCategoryNames = true
        try database.run("INSERT OR REPLACE INTO category (id, name) VALUES (?, ?)") {
            $0.bind(1, id)
            $0.bind(2, name)
        }
    }

    private func addFilmCategory(_ streamID: String, _ id: Int64, to database: IPTVFilmDatabase) throws {
        hasFilmCategories = true
        try database.run("INSERT INTO temp.film_category_in (stream_id, category_id) VALUES (?, ?)") {
            $0.bind(1, streamID)
            $0.bind(2, id)
        }
    }
}

/// The SQL of a question and its values.
struct IPTVFilmQuery {
    static let film = "SELECT tmdb_id, title, year, ext FROM film WHERE stream_id = ?"
    static let copies = """
        SELECT c.account_id, c.stream_id, c.ext, c.category FROM copy c
        WHERE c.film_id = (SELECT id FROM film WHERE stream_id = ?) ORDER BY c.position
        """

    let sql: String
    let bind: (IPTVFilmStatement) -> Void

    /// Every order ends in the store id, so a place in it is always the same film's.
    init(_ question: IPTVFilmQuestion, offset: Int = 0) {
        let limit: Int?
        let order: String
        switch question {
        case .inCategories(_, _, let most), .popularBackfill(_, _, let most):
            (limit, order) = (most, "f.popularity DESC, f.norm_title, f.id")
        case .titleAZ(let most): (limit, order) = (most, "f.norm_title, f.id")
        case .newestYear(let most): (limit, order) = (most, "-f.year, f.norm_title, f.id")
        }
        sql = "SELECT f.stream_id, f.tmdb_id, f.title, f.year \(Self.films(of: question)) ORDER BY \(order) LIMIT ? OFFSET ?"
        bind = {
            // -1 is SQLite's "all".
            $0.bind(1, limit.map { Int64(max(0, $0)) } ?? -1)
            $0.bind(2, Int64(offset))
        }
    }

    init(countOf question: IPTVFilmQuestion) {
        sql = "SELECT count(*) \(Self.films(of: question))"
        bind = { _ in }
    }

    private static func films(of question: IPTVFilmQuestion) -> String {
        // Category ids are whole numbers, so they can stand in the text itself.
        func list(_ ids: Set<Int>) -> String { ids.sorted().map(String.init).joined(separator: ",") }
        switch question {
        case .inCategories(let ids, let englishPopularOnly, _):
            return """
                FROM film f WHERE f.id IN (SELECT film_id FROM film_category WHERE category_id IN (\(list(ids))))
                \(englishPopularOnly ? "AND f.is_english_popular = 1" : "")
                """
        case .popularBackfill(let excluded, let hidden, _):
            let isIn = "SELECT 1 FROM film_category c WHERE c.film_id = f.id"
            return """
                FROM film f WHERE f.is_english_popular = 1
                \(excluded.map { "AND NOT EXISTS (\(isIn) AND c.category_id = \($0))" } ?? "")
                AND (NOT EXISTS (\(isIn)) OR EXISTS (\(isIn) AND c.category_id NOT IN (\(list(hidden)))))
                """
        case .titleAZ, .newestYear:
            return "FROM film f"
        }
    }

    init(candidatesFor tmdbID: String?, normTitle: String, year: Int?) {
        let tmdbID = tmdbID.map(IPTVFilmText.trimmed) ?? ""
        let year = normTitle.isEmpty ? 0 : year ?? 0
        let clauses = (tmdbID.isEmpty ? [] : ["tmdb_id = ?1"]) + (year == 0 ? [] : ["(norm_title = ?2 AND year = ?3)"])
        sql = """
            SELECT stream_id, tmdb_id, title, norm_title, year, ext FROM film
            WHERE \(clauses.isEmpty ? "0" : clauses.joined(separator: " OR ")) ORDER BY id
            """
        bind = {
            if !tmdbID.isEmpty { $0.bind(1, tmdbID) }
            if year != 0 {
                $0.bind(2, normTitle)
                $0.bind(3, Int64(year))
            }
        }
    }
}

/// One prepared statement. Column numbers start at 0, places for values at 1.
final class IPTVFilmStatement {
    /// Tells SQLite to copy the text.
    private static let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    fileprivate let pointer: OpaquePointer

    fileprivate init(_ sql: String, in handle: OpaquePointer) throws {
        var pointer: OpaquePointer?
        let code = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &pointer, nil)
        guard code == SQLITE_OK, let pointer else { throw IPTVFilmStoreError(code: code) }
        self.pointer = pointer
    }

    deinit { sqlite3_finalize(pointer) }

    func bind(_ place: Int32, _ value: Int64) { sqlite3_bind_int64(pointer, place, value) }

    func bind(_ place: Int32, _ value: Double?) {
        if let value { sqlite3_bind_double(pointer, place, value) } else { sqlite3_bind_null(pointer, place) }
    }

    func bind(_ place: Int32, _ value: String?) {
        guard var value else {
            sqlite3_bind_null(pointer, place)
            return
        }
        // With its length: a title may hold a zero character.
        value.withUTF8 { bytes in
            guard let start = bytes.baseAddress, !bytes.isEmpty else {
                sqlite3_bind_text(pointer, place, "", 0, Self.copied)
                return
            }
            start.withMemoryRebound(to: CChar.self, capacity: bytes.count) {
                _ = sqlite3_bind_text(pointer, place, $0, Int32(bytes.count), Self.copied)
            }
        }
    }

    func int(_ column: Int32) -> Int64 { sqlite3_column_int64(pointer, column) }

    func text(_ column: Int32) -> String? {
        guard let start = sqlite3_column_text(pointer, column) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: start, count: Int(sqlite3_column_bytes(pointer, column))), as: UTF8.self)
    }

    /// True for a row, false at the end.
    fileprivate func step() throws -> Bool {
        let code = sqlite3_step(pointer)
        switch code {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw IPTVFilmStoreError(code: code)
        }
    }
}

/// One open database file. Not for two threads at once.
final class IPTVFilmDatabase {
    private static let version: Int64 = 1

    private let handle: OpaquePointer
    private var statements: [String: IPTVFilmStatement] = [:]

    /// A finished file. Throws a damage error for anything else.
    fileprivate convenience init(installed url: URL) throws {
        try self.init(url, flags: SQLITE_OPEN_READWRITE)
        // No journal beside the file: an old one would be applied to the next file with the same name.
        try execute("PRAGMA journal_mode = MEMORY; PRAGMA cache_size = -1024; PRAGMA mmap_size = 0;")
        let version = try rows("PRAGMA user_version") { $0.int(0) }.first
        guard version == Self.version else { throw IPTVFilmStoreError(code: SQLITE_NOTADB) }
    }

    /// A new file with empty tables, inside a transaction. No journal is needed: a file that fails is thrown away. Where
    /// SQLite refuses `OFF` (Apple's seems to), a `-journal` file stands beside it until the transaction ends.
    fileprivate convenience init(new url: URL) throws {
        try self.init(url, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        try execute("""
            PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF; PRAGMA cache_size = -2048; PRAGMA mmap_size = 0;
            PRAGMA temp_store = FILE; PRAGMA temp.cache_size = -2048; PRAGMA user_version = \(Self.version);
            BEGIN;
            CREATE TABLE state (
                id INTEGER PRIMARY KEY, last_success INTEGER NOT NULL, row_count INTEGER NOT NULL, etag TEXT,
                last_modified TEXT, origin TEXT NOT NULL, has_popularity INTEGER NOT NULL
            );
            CREATE TABLE film (
                id INTEGER PRIMARY KEY, stream_id TEXT NOT NULL UNIQUE, tmdb_id TEXT, title TEXT NOT NULL,
                norm_title TEXT NOT NULL, year INTEGER NOT NULL, ext TEXT NOT NULL,
                popularity REAL NOT NULL DEFAULT -1, is_english_popular INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE account (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
            CREATE TABLE copy (
                film_id INTEGER NOT NULL, position INTEGER NOT NULL, account_id INTEGER NOT NULL, stream_id TEXT NOT NULL,
                ext TEXT NOT NULL, category TEXT NOT NULL, PRIMARY KEY (film_id, position)
            ) WITHOUT ROWID;
            CREATE TABLE category (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
            CREATE TABLE film_category (
                category_id INTEGER NOT NULL, film_id INTEGER NOT NULL, PRIMARY KEY (category_id, film_id)
            ) WITHOUT ROWID;
            CREATE TEMP TABLE tmdb (
                id TEXT PRIMARY KEY, popularity REAL, has_language INTEGER NOT NULL, is_english_popular INTEGER NOT NULL
            ) WITHOUT ROWID;
            CREATE TEMP TABLE film_category_in (stream_id TEXT NOT NULL, category_id INTEGER NOT NULL);
            """)
    }

    private init(_ url: URL, flags: Int32) throws {
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &handle, flags | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK, let handle else {
            sqlite3_close_v2(handle)
            throw IPTVFilmStoreError(code: code)
        }
        self.handle = handle
    }

    deinit {
        statements.removeAll()
        sqlite3_close_v2(handle)
    }

    var isInTransaction: Bool { sqlite3_get_autocommit(handle) == 0 }

    fileprivate func execute(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw IPTVFilmStoreError(code: code) }
    }

    /// Runs a statement that answers nothing.
    fileprivate func run(_ sql: String, bind: (IPTVFilmStatement) -> Void) throws {
        try each(sql, bind: bind) { _ in }
    }

    fileprivate func rows<T>(
        _ sql: String,
        bind: (IPTVFilmStatement) -> Void = { _ in },
        _ row: (IPTVFilmStatement) throws -> T
    ) throws -> [T] {
        var result: [T] = []
        try each(sql, bind: bind) { result.append(try row($0)) }
        return result
    }

    /// Statements are prepared once and kept: their number is small.
    fileprivate func each(
        _ sql: String,
        bind: (IPTVFilmStatement) -> Void = { _ in },
        _ row: (IPTVFilmStatement) throws -> Void
    ) throws {
        let statement: IPTVFilmStatement
        if let known = statements[sql] {
            statement = known
        } else {
            statement = try IPTVFilmStatement(sql, in: handle)
            statements[sql] = statement
        }
        defer {
            sqlite3_reset(statement.pointer)
            sqlite3_clear_bindings(statement.pointer)
        }
        bind(statement)
        while try statement.step() { try row(statement) }
    }

    fileprivate func films(_ question: IPTVFilmQuestion, offset: Int = 0) throws -> [IPTVFilmSummary] {
        let query = IPTVFilmQuery(question, offset: offset)
        return try rows(query.sql, bind: query.bind) {
            IPTVFilmSummary(streamID: $0.text(0) ?? "", tmdbID: $0.text(1), title: $0.text(2) ?? "", year: Int($0.int(3)))
        }
    }

    fileprivate func count(_ question: IPTVFilmQuestion) throws -> Int {
        let query = IPTVFilmQuery(countOf: question)
        return Int(try rows(query.sql, bind: query.bind) { $0.int(0) }.first ?? 0)
    }

    fileprivate func categories() throws -> [IPTVFilmCategory] {
        try rows("SELECT id, name FROM category ORDER BY id") { IPTVFilmCategory(id: Int($0.int(0)), name: $0.text(1) ?? "") }
    }

    fileprivate func state() throws -> IPTVFilmStoreState? {
        try rows("SELECT last_success, row_count, etag, last_modified, origin FROM state WHERE id = 1") {
            IPTVFilmStoreState(
                lastSuccessMs: $0.int(0),
                rowCount: Int($0.int(1)),
                etag: $0.text(2),
                lastModified: $0.text(3),
                origin: $0.text(4) ?? ""
            )
        }.first
    }
}
