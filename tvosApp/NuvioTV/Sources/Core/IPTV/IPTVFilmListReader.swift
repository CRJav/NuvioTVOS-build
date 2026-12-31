import Foundation

/// One film of a provider's prepared film list.
struct IPTVFilmEntry: Equatable, Sendable {
    let streamID: String
    let tmdbID: String?
    let name: String
    /// 0 = unknown.
    let year: Int
    let containerExtension: String
}

/// One of the accounts behind the provider's server; a copy of a film names the account it comes from.
struct IPTVFilmAccount: Equatable, Sendable {
    let id: Int
    let name: String
    let priority: Int
}

/// One copy of a film. `streamID` is the copy's own number at its account, never an id inside the server.
struct IPTVFilmCopy: Equatable, Sendable {
    let accountID: Int
    let streamID: String
    let containerExtension: String
    let category: String
}

/// What TMDB knows about a film. Any field can be missing without the others.
struct IPTVFilmTMDBEntry: Equatable, Sendable {
    let originalLanguage: String?
    let genreIDs: [Int]
    let rating: Double?
    let popularity: Double?
}

/// Why a film list could not be fetched or read.
enum IPTVFilmListError: Error, Equatable {
    case invalidAddress
    case unreachable
    case http(Int)
    /// The server pointed to another server, which is never followed.
    case redirected
    /// The detail is for the log, not for the screen.
    case unreadable(String)

    var message: String {
        switch self {
        case .invalidAddress: return "Invalid movie list address"
        case .unreachable: return "Movie list server unreachable"
        case .http(let code): return "Movie list server returned HTTP \(code)"
        case .redirected: return "Movie list server redirected to another server"
        case .unreadable: return "Movie list could not be read"
        }
    }

    /// Whether the same request may work later.
    var isTransient: Bool {
        switch self {
        case .unreachable: return true
        case .http(let code): return code >= 500
        case .invalidAddress, .redirected, .unreadable: return false
        }
    }
}

/// Reads the film list and its companion file (TMDB data and categories), both already unpacked, entry by entry. Memory
/// stays the same however long the file is.
///
/// Entries are handed on before the verdict is known, so the caller keeps them aside until the read returns:
/// - `.malformed` and `.countMismatch`: discard everything.
/// - `.read` with `extras == nil`: discard the accounts and copies ("no copies"), keep the films.
/// An error thrown by `onEntry` goes out unchanged and ends the read.
///
/// Two differences from Android, on purpose: titles in `movies` are read as UTF-8 (Android reads byte by byte, which breaks
/// a raw accent), and the copies and the companion file are streamed instead of built whole in memory.
enum IPTVFilmListReader {
    enum FilmEvent: Equatable {
        case film(IPTVFilmEntry)
        case account(IPTVFilmAccount)
        /// In the server's own order: the first is the copy it plays by default.
        case copies(streamID: String, [IPTVFilmCopy])
    }

    enum CompanionEvent: Equatable {
        case tmdb(id: String, IPTVFilmTMDBEntry)
        case category(id: Int, name: String)
        case filmCategories(streamID: String, [Int])
    }

    struct Extras: Equatable {
        let copiesStatus: String?
    }

    enum FilmResult: Equatable {
        case read(count: Int, extras: Extras?)
        case malformed
        case countMismatch(declared: Int, actual: Int)

        var error: IPTVFilmListError? {
            switch self {
            case .read: return nil
            case .malformed: return .unreadable("malformed VOD index")
            case .countMismatch(let declared, let actual):
                return .unreadable("movies count (\(actual)) did not match the declared count (\(declared))")
            }
        }
    }

    enum CompanionResult: Equatable {
        case read(tmdbStatus: String, categoriesStatus: String)
        case malformed

        var error: IPTVFilmListError? {
            switch self {
            case .read: return nil
            case .malformed: return .unreadable("malformed tmdb index")
            }
        }
    }

    enum ServerListResult: Equatable {
        case read(count: Int)
        case malformed

        var error: IPTVFilmListError? {
            switch self {
            case .read: return nil
            case .malformed: return .unreadable("malformed server list")
            }
        }
    }

    enum Answer: Equatable {
        case notModified
        case body
        case failure(IPTVFilmListError)
    }

    private static let maximumHeaderBytes = 8_192
    private static let maximumRowBytes = 8_192
    private static let maximumValueBytes = 256 * 1024
    private static let maximumTrailerBytes = 8 * 1024 * 1024
    private static let maximumCompanionBytes = 64 * 1024 * 1024
    private static let absentStatus = "missing: absent"

    // MARK: - The download's rules

    static func validatorHeaders(etag: String?, lastModified: String?) -> [String: String] {
        var headers: [String: String] = [:]
        headers["If-None-Match"] = etag
        headers["If-Modified-Since"] = lastModified
        return headers
    }

    static func answer(status: Int) -> Answer {
        switch status {
        case 304: return .notModified
        case 200..<300: return .body
        default: return .failure(.http(status))
        }
    }

    // MARK: - Films

    static func readFilms(at url: URL, onEntry: (FilmEvent) throws -> Void) throws -> FilmResult {
        guard let stream = InputStream(url: url) else { return .malformed }
        return try readFilms(from: stream, onEntry: onEntry)
    }

    static func readFilms(from stream: InputStream, onEntry: (FilmEvent) throws -> Void) throws -> FilmResult {
        let scanner = IPTVFilmJSONScanner(stream)
        defer { scanner.close() }
        let declared: Int
        let actual: Int
        do {
            guard let count = try readHeader(scanner) else { return .malformed }
            declared = count
            actual = try readMovies(scanner, onEntry: onEntry)
        } catch is IPTVFilmJSONFault {
            return .malformed
        }
        guard actual == declared else { return .countMismatch(declared: declared, actual: actual) }
        // The films are complete here: a fault from now on only costs the copies.
        do {
            return .read(count: actual, extras: try readTrailer(scanner, onEntry: onEntry))
        } catch is IPTVFilmJSONFault {
            return .read(count: actual, extras: nil)
        }
    }

    /// Up to and including the `movies` key. The declared count, or nil when the format or the count is missing or wrong.
    private static func readHeader(_ scanner: IPTVFilmJSONScanner) throws -> Int? {
        var format: Int?
        var count: Int?
        try scanner.within(maximumHeaderBytes) {
            try scanner.expect(.openBrace)
            var isFirst = true
            while true {
                guard let key = try scanner.nextKey(isFirst: isFirst) else { throw IPTVFilmJSONFault() }
                isFirst = false
                switch key {
                case "movies": return
                case "format": format = try scanner.value().int
                case "count": count = try scanner.value().int
                default: try scanner.skipValue()
                }
            }
        }
        return format == 1 ? count : nil
    }

    private static func readMovies(_ scanner: IPTVFilmJSONScanner, onEntry: (FilmEvent) throws -> Void) throws -> Int {
        try scanner.expect(.openBracket)
        var total = 0
        while true {
            switch try scanner.peekSignificant() {
            case .comma:
                // Like Android: commas between rows are passed over, not counted.
                try scanner.skipByte()
            case .closeBracket:
                try scanner.skipByte()
                return total
            case .openBracket:
                let row = try scanner.within(maximumRowBytes) { try scanner.value() }
                guard let film = film(from: row) else { throw IPTVFilmJSONFault() }
                try onEntry(.film(film))
                total += 1
            default:
                throw IPTVFilmJSONFault()
            }
        }
    }

    /// `[stream id, tmdb id, name, year, extension]`
    private static func film(from row: IPTVFilmJSONValue) -> IPTVFilmEntry? {
        guard let fields = row.list, fields.count >= 5, let streamID = fields[0].text else { return nil }
        let tmdbID = fields[1].nonEmptyText
        return IPTVFilmEntry(
            streamID: streamID,
            tmdbID: tmdbID == "0" ? nil : tmdbID,
            name: fields[2].text ?? "",
            year: fields[3].int ?? 0,
            containerExtension: fields[4].nonEmptyText ?? "mp4"
        )
    }

    /// Everything after the `movies` array: accounts, copies and their status, in any order.
    private static func readTrailer(_ scanner: IPTVFilmJSONScanner, onEntry: (FilmEvent) throws -> Void) throws -> Extras? {
        var hasKey = false
        var copiesStatus: String?
        try scanner.within(maximumTrailerBytes) {
            while let key = try scanner.nextKey(isFirst: false) {
                hasKey = true
                switch key {
                case "accounts":
                    try eachMember(scanner) { id, value in
                        guard let account = account(id: id, value) else { return }
                        try onEntry(.account(account))
                    }
                case "copies":
                    try eachMember(scanner) { streamID, value in
                        let copies = (value.list ?? []).compactMap(copy(from:))
                        guard !copies.isEmpty else { return }
                        try onEntry(.copies(streamID: streamID, copies))
                    }
                case "copies_status":
                    copiesStatus = try scanner.within(maximumValueBytes) { try scanner.value() }.text
                default:
                    try scanner.skipValue()
                }
            }
            try scanner.expectEnd()
        }
        return hasKey ? Extras(copiesStatus: copiesStatus) : nil
    }

    private static func account(id: String, _ value: IPTVFilmJSONValue) -> IPTVFilmAccount? {
        guard let id = IPTVFilmText.int(id), let name = value.member("name")?.text else { return nil }
        return IPTVFilmAccount(id: id, name: name, priority: value.member("priority")?.int ?? 0)
    }

    /// `[account id, stream id, extension, category]`
    private static func copy(from row: IPTVFilmJSONValue) -> IPTVFilmCopy? {
        guard let fields = row.list, fields.count >= 4,
              let accountID = fields[0].int, let streamID = fields[1].nonEmptyText else { return nil }
        return IPTVFilmCopy(
            accountID: accountID,
            streamID: streamID,
            containerExtension: fields[2].nonEmptyText ?? "mkv",
            category: fields[3].text ?? ""
        )
    }

    // MARK: - The companion file

    static func readCompanion(at url: URL, onEntry: (CompanionEvent) throws -> Void) throws -> CompanionResult {
        guard let stream = InputStream(url: url) else { return .malformed }
        return try readCompanion(from: stream, onEntry: onEntry)
    }

    static func readCompanion(from stream: InputStream, onEntry: (CompanionEvent) throws -> Void) throws -> CompanionResult {
        let scanner = IPTVFilmJSONScanner(stream)
        defer { scanner.close() }
        do {
            return try scanner.within(maximumCompanionBytes) { try readCompanion(scanner, onEntry: onEntry) }
        } catch is IPTVFilmJSONFault {
            return .malformed
        }
    }

    private static func readCompanion(
        _ scanner: IPTVFilmJSONScanner,
        onEntry: (CompanionEvent) throws -> Void
    ) throws -> CompanionResult {
        var hasFormat = false
        var tmdbStatus: String?
        var categoriesStatus: String?
        try scanner.expect(.openBrace)
        var isFirst = true
        while let key = try scanner.nextKey(isFirst: isFirst) {
            isFirst = false
            switch key {
            case "format":
                guard try scanner.within(maximumValueBytes, { try scanner.value() }).int == 1 else { return .malformed }
                hasFormat = true
            case "tmdb_status":
                tmdbStatus = try scanner.within(maximumValueBytes) { try scanner.value() }.text
            case "categories_status":
                categoriesStatus = try scanner.within(maximumValueBytes) { try scanner.value() }.text
            case "tmdb":
                try eachMember(scanner) { id, value in
                    guard !IPTVFilmText.isBlank(id), let entry = tmdbEntry(from: value) else { return }
                    try onEntry(.tmdb(id: id, entry))
                }
            case "categories":
                try eachMember(scanner) { id, value in
                    guard let id = IPTVFilmText.int(id), let name = value.text, !IPTVFilmText.isBlank(name) else { return }
                    try onEntry(.category(id: id, name: name))
                }
            case "movie_categories":
                try eachMember(scanner) { streamID, value in
                    let ids = Set((value.list ?? []).compactMap(\.int)).sorted()
                    guard !IPTVFilmText.isBlank(streamID), !ids.isEmpty else { return }
                    try onEntry(.filmCategories(streamID: streamID, ids))
                }
            default:
                try scanner.skipValue()
            }
        }
        try scanner.expectEnd()
        guard hasFormat else { return .malformed }
        return .read(tmdbStatus: tmdbStatus ?? absentStatus, categoriesStatus: categoriesStatus ?? absentStatus)
    }

    /// `[language, genre ids, rating, popularity]`
    private static func tmdbEntry(from row: IPTVFilmJSONValue) -> IPTVFilmTMDBEntry? {
        guard let fields = row.list, fields.count >= 4 else { return nil }
        return IPTVFilmTMDBEntry(
            originalLanguage: fields[0].nonEmptyText,
            genreIDs: (fields[1].list ?? []).compactMap(\.int),
            rating: fields[2].double,
            popularity: fields[3].double
        )
    }

    // MARK: - A server's own list

    /// The answer to `get_vod_streams`: one array of objects. An object instead of the array means "no films", as on Android.
    /// An empty answer is malformed (Android: no films), so a cut-off one never wipes the films.
    static func readServerList(at url: URL, onEntry: (IPTVFilmEntry) throws -> Void) throws -> ServerListResult {
        guard let stream = InputStream(url: url) else { return .malformed }
        return try readServerList(from: stream, onEntry: onEntry)
    }

    static func readServerList(
        from stream: InputStream,
        onEntry: (IPTVFilmEntry) throws -> Void
    ) throws -> ServerListResult {
        let scanner = IPTVFilmJSONScanner(stream)
        defer { scanner.close() }
        do {
            if try scanner.peekSignificant() == .openBrace { return .read(count: 0) }
            try scanner.expect(.openBracket)
            var total = 0
            if try scanner.peekSignificant() == .closeBracket {
                try scanner.skipByte()
            } else {
                while true {
                    let element = try scanner.within(maximumValueBytes) { try scanner.value() }
                    if let film = serverFilm(from: element) {
                        try onEntry(film)
                        total += 1
                    }
                    if try scanner.peekSignificant() == .closeBracket {
                        try scanner.skipByte()
                        break
                    }
                    try scanner.expect(.comma)
                }
            }
            try scanner.expectEnd()
            return .read(count: total)
        } catch is IPTVFilmJSONFault {
            return .malformed
        }
    }

    /// Nil without a stream id: there is nothing to play.
    private static func serverFilm(from element: IPTVFilmJSONValue) -> IPTVFilmEntry? {
        guard let streamID = element.member("stream_id")?.text else { return nil }
        let name = element.member("name")?.text ?? ""
        let tmdbID = (element.member("tmdb_id")?.text ?? element.member("tmdb")?.text).map(IPTVFilmText.trimmed) ?? ""
        let year = element.member("year")?.int ?? 0
        let ext = IPTVFilmText.trimmed(element.member("container_extension")?.text ?? "").lowercased()
        return IPTVFilmEntry(
            streamID: streamID,
            tmdbID: tmdbID.isEmpty || tmdbID == "0" ? nil : tmdbID,
            name: name,
            year: year > 0 ? year : IPTVFilmTitle.trailingYear(in: name) ?? 0,
            containerExtension: ext.isEmpty ? "mp4" : ext
        )
    }

    /// Hands on each member of the object that comes next. Anything but an object counts as an empty one.
    private static func eachMember(
        _ scanner: IPTVFilmJSONScanner,
        _ body: (String, IPTVFilmJSONValue) throws -> Void
    ) throws {
        guard try scanner.peekSignificant() == .openBrace else { return try scanner.skipValue() }
        try scanner.skipByte()
        var isFirst = true
        while let key = try scanner.nextKey(isFirst: isFirst) {
            isFirst = false
            try body(key, scanner.within(maximumValueBytes) { try scanner.value() })
        }
    }
}

/// Broken JSON, a read error, or something longer than its bound.
private struct IPTVFilmJSONFault: Error {}

private enum IPTVFilmJSONValue {
    case null
    case bool(Bool)
    /// The number's own text: an id must not pass through a Double.
    case number(String)
    case string(String)
    case list([IPTVFilmJSONValue])
    case object([(key: String, value: IPTVFilmJSONValue)])

    /// The text of a string, number or bool.
    var text: String? {
        switch self {
        case .string(let text), .number(let text): return text
        case .bool(let value): return value ? "true" : "false"
        case .null, .list, .object: return nil
        }
    }

    var nonEmptyText: String? { text.flatMap { $0.isEmpty ? nil : $0 } }

    var int: Int? { text.flatMap(IPTVFilmText.int) }

    /// Never infinite or NaN: films are sorted by it.
    var double: Double? { text.flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }

    var list: [IPTVFilmJSONValue]? {
        if case .list(let values) = self { return values }
        return nil
    }

    func member(_ key: String) -> IPTVFilmJSONValue? {
        guard case .object(let members) = self else { return nil }
        return members.last { $0.key == key }?.value
    }
}

private extension UInt8 {
    static let quote = UInt8(ascii: "\"")
    static let backslash = UInt8(ascii: "\\")
    static let comma = UInt8(ascii: ",")
    static let colon = UInt8(ascii: ":")
    static let openBracket = UInt8(ascii: "[")
    static let closeBracket = UInt8(ascii: "]")
    static let openBrace = UInt8(ascii: "{")
    static let closeBrace = UInt8(ascii: "}")
}

/// Strict JSON, pulled byte by byte out of a stream through one reused buffer.
private final class IPTVFilmJSONScanner {
    private static let bufferSize = 64 * 1024
    private static let maximumDepth = 32
    private static let maximumKeyBytes = 256 * 1024

    private let stream: InputStream
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    private var next = 0
    private var filled = 0
    private var isAtEnd = false
    /// Bytes taken so far, and how many may be taken before the thing being read is too long.
    private var taken = 0
    private var limit = Int.max
    /// The string or number in hand.
    private var scratch: [UInt8] = []

    init(_ stream: InputStream) {
        self.stream = stream
        if stream.streamStatus == .notOpen { stream.open() }
    }

    deinit { buffer.deallocate() }

    func close() { stream.close() }

    /// Runs `body`, which may take at most `bytes` more bytes (fewer when an outer bound is nearer).
    func within<T>(_ bytes: Int, _ body: () throws -> T) throws -> T {
        let outer = limit
        limit = min(outer, taken + bytes)
        defer { limit = outer }
        return try body()
    }

    // MARK: Bytes

    /// The next byte without taking it; nil at the end of the file.
    private func peek() throws -> UInt8? {
        if next == filled {
            guard !isAtEnd else { return nil }
            let count = stream.read(buffer, maxLength: Self.bufferSize)
            guard count >= 0 else { throw IPTVFilmJSONFault() }
            next = 0
            filled = count
            guard count > 0 else {
                isAtEnd = true
                return nil
            }
        }
        return buffer[next]
    }

    private func take() throws -> UInt8 {
        guard let byte = try peek(), taken < limit else { throw IPTVFilmJSONFault() }
        next += 1
        taken += 1
        return byte
    }

    func skipByte() throws { _ = try take() }

    /// The next byte that is not whitespace, not taken yet; nil at the end of the file.
    func peekSignificant() throws -> UInt8? {
        while let byte = try peek() {
            guard byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 else { return byte }
            try skipByte()
        }
        return nil
    }

    func expect(_ byte: UInt8) throws {
        guard try peekSignificant() == byte else { throw IPTVFilmJSONFault() }
        try skipByte()
    }

    func expectEnd() throws {
        guard try peekSignificant() == nil else { throw IPTVFilmJSONFault() }
    }

    // MARK: Values

    /// The next key of the object being read, its colon taken too; nil once the object is closed.
    func nextKey(isFirst: Bool) throws -> String? {
        if try peekSignificant() == .closeBrace {
            try skipByte()
            return nil
        }
        if !isFirst { try expect(.comma) }
        guard try peekSignificant() == .quote else { throw IPTVFilmJSONFault() }
        let key = try within(Self.maximumKeyBytes) { try string(keep: true) }
        try expect(.colon)
        return key
    }

    func value() throws -> IPTVFilmJSONValue { try value(keep: true, depth: 0) }

    /// Checks the value like any other but stores nothing of it.
    func skipValue() throws { _ = try value(keep: false, depth: 0) }

    private func value(keep: Bool, depth: Int) throws -> IPTVFilmJSONValue {
        guard let byte = try peekSignificant() else { throw IPTVFilmJSONFault() }
        switch byte {
        case .quote:
            return .string(try string(keep: keep))
        case .openBracket:
            guard depth < Self.maximumDepth else { throw IPTVFilmJSONFault() }
            return .list(try list(keep: keep, depth: depth + 1))
        case .openBrace:
            guard depth < Self.maximumDepth else { throw IPTVFilmJSONFault() }
            return .object(try object(keep: keep, depth: depth + 1))
        case UInt8(ascii: "t"):
            try word("true")
            return .bool(true)
        case UInt8(ascii: "f"):
            try word("false")
            return .bool(false)
        case UInt8(ascii: "n"):
            try word("null")
            return .null
        default:
            return .number(try number(keep: keep))
        }
    }

    private func list(keep: Bool, depth: Int) throws -> [IPTVFilmJSONValue] {
        var values: [IPTVFilmJSONValue] = []
        try skipByte()
        if try peekSignificant() == .closeBracket {
            try skipByte()
            return values
        }
        while true {
            let element = try value(keep: keep, depth: depth)
            if keep { values.append(element) }
            if try peekSignificant() == .closeBracket {
                try skipByte()
                return values
            }
            try expect(.comma)
        }
    }

    private func object(keep: Bool, depth: Int) throws -> [(key: String, value: IPTVFilmJSONValue)] {
        var members: [(key: String, value: IPTVFilmJSONValue)] = []
        try skipByte()
        var isFirst = true
        while let key = try nextKey(isFirst: isFirst) {
            isFirst = false
            let member = try value(keep: keep, depth: depth)
            if keep { members.append((key, member)) }
        }
        return members
    }

    private func word(_ text: String) throws {
        for byte in text.utf8 {
            guard try take() == byte else { throw IPTVFilmJSONFault() }
        }
    }

    private func number(keep: Bool) throws -> String {
        scratch.removeAll(keepingCapacity: true)
        func takeOne(from first: UInt8, to last: UInt8) throws -> Bool {
            guard let byte = try peek(), byte >= first, byte <= last else { return false }
            try skipByte()
            if keep { scratch.append(byte) }
            return true
        }
        func takeOne(_ character: Unicode.Scalar) throws -> Bool {
            let byte = UInt8(ascii: character)
            return try takeOne(from: byte, to: byte)
        }
        func takeDigits() throws {
            guard try takeOne(from: 48, to: 57) else { throw IPTVFilmJSONFault() }
            while try takeOne(from: 48, to: 57) {}
        }
        _ = try takeOne("-")
        if try !takeOne("0") { try takeDigits() }
        if try takeOne(".") { try takeDigits() }
        if try takeOne("e") || takeOne("E") {
            if try !takeOne("-") { _ = try takeOne("+") }
            try takeDigits()
        }
        return String(decoding: scratch, as: UTF8.self)
    }

    private func string(keep: Bool) throws -> String {
        scratch.removeAll(keepingCapacity: true)
        // The first half of a \u pair, waiting for its second.
        var highHalf: UInt32?
        func append(_ scalar: Unicode.Scalar) {
            if keep { scratch.append(contentsOf: String(Character(scalar)).utf8) }
        }
        func endPair() {
            if highHalf != nil { append("\u{FFFD}") }
            highHalf = nil
        }
        try skipByte()
        while true {
            let byte = try take()
            if byte == .backslash {
                let escape = try take()
                guard escape == UInt8(ascii: "u") else {
                    endPair()
                    let plain = try unescaped(escape)
                    if keep { scratch.append(plain) }
                    continue
                }
                let unit = try hexUnit()
                if let high = highHalf, (0xDC00...0xDFFF).contains(unit) {
                    highHalf = nil
                    append(Unicode.Scalar(0x10000 + ((high - 0xD800) << 10) + (unit - 0xDC00)) ?? "\u{FFFD}")
                } else {
                    endPair()
                    if (0xD800...0xDBFF).contains(unit) {
                        highHalf = unit
                    } else {
                        append(Unicode.Scalar(unit) ?? "\u{FFFD}")
                    }
                }
                continue
            }
            endPair()
            if byte == .quote { break }
            guard byte >= 0x20 else { throw IPTVFilmJSONFault() }
            if keep { scratch.append(byte) }
        }
        return String(decoding: scratch, as: UTF8.self)
    }

    private func unescaped(_ escape: UInt8) throws -> UInt8 {
        switch escape {
        case .quote, .backslash, UInt8(ascii: "/"): return escape
        case UInt8(ascii: "b"): return 0x08
        case UInt8(ascii: "f"): return 0x0C
        case UInt8(ascii: "n"): return 0x0A
        case UInt8(ascii: "r"): return 0x0D
        case UInt8(ascii: "t"): return 0x09
        default: throw IPTVFilmJSONFault()
        }
    }

    private func hexUnit() throws -> UInt32 {
        var unit: UInt32 = 0
        for _ in 0..<4 {
            guard let digit = Character(Unicode.Scalar(try take())).hexDigitValue else { throw IPTVFilmJSONFault() }
            unit = unit << 4 | UInt32(digit)
        }
        return unit
    }
}
