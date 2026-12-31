import XCTest
@testable import NuvioTV

/// Answers by host and path, and keeps every request.
private final class FilmStubProtocol: URLProtocol {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        var error: URLError.Code?
    }

    private static let lock = NSLock()
    private static var replies: [String: Reply] = [:]
    private static var seen: [URLRequest] = []

    static func reset() { lock.withLock { replies = [:]; seen = [] } }
    static func set(_ address: String, _ reply: Reply) { lock.withLock { replies[address] = reply } }
    static var requests: [URLRequest] { lock.withLock { seen } }

    /// Without the query.
    static func key(_ url: URL) -> String { url.absoluteString.components(separatedBy: "?")[0] }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let reply = Self.lock.withLock {
            Self.seen.append(request)
            return Self.replies[Self.key(url)] ?? Reply(status: 404)
        }
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: URLError(error))
            return
        }
        guard let response = HTTPURLResponse(
            url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers
        ) else { return }
        if let target = reply.headers["Location"].flatMap(URL.init(string:)) {
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// 2.5 T6: fetching a film list, from the request to the store. All films are invented.
final class IPTVFilmRefreshTests: XCTestCase {
    private let suite = "IPTVFilmRefreshTests"
    private let profile = "profile-1"
    private let server = "http://192.168.1.100:9191"
    private let folder = "http://films.example.com/lists"
    private let now: Int64 = 1_800_000_000_000
    private var listURL: String { "\(folder)/movies-v1.json.gz" }
    private var companionURL: String { "\(folder)/movies-tmdb-v1.json.gz" }
    private var serverURL: String { "\(server)/player_api.php" }

    private var directory: URL!
    private var refresh: IPTVFilmRefresh!
    private var source: IPTVSource!

    override func setUp() {
        super.setUp()
        FilmStubProtocol.reset()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("films-\(UUID().uuidString)", isDirectory: true)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FilmStubProtocol.self]
        refresh = IPTVFilmRefresh(
            store: IPTVFilmStore(baseDirectory: directory),
            servers: IPTVFilmServerStore(defaults: defaults),
            session: URLSession(configuration: configuration),
            maximumBytes: 100_000
        )
        source = IPTVSource(
            id: UUID(), name: "Example", playlistURL: server, kind: .xtream, username: "viewer", password: "secret"
        )
    }

    override func tearDown() {
        refresh.session.invalidateAndCancel()
        refresh = nil
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    // MARK: - Helpers

    private func useList() { XCTAssertTrue(refresh.servers.setAddress(folder, forServer: server)) }

    private func list(_ titles: [String], count: Int? = nil) -> Data {
        let rows = titles.enumerated().map { #"["\#($0.offset + 1)","\#($0.offset + 501)","\#($0.element)",2020,"mkv"]"# }
        return Data("""
            {"format":1,"count":\(count ?? titles.count),"movies":[\(rows.joined(separator: ","))],
             "accounts":{"7":{"name":"My TV","priority":1}},"copies":{"1":[[7,"70","mkv","Drama"]]},"copies_status":"ok"}
            """.utf8)
    }

    private let companion = Data("""
        {"format":1,"tmdb_status":"ok","tmdb":{"501":["en",[18],7.5,40.5]},"categories_status":"ok",
         "categories":{"3":"Drama"},"movie_categories":{"1":[3]}}
        """.utf8)

    private func serve(_ titles: [String], etag: String? = "\"one\"") {
        var headers = ["Last-Modified": "Mon, 01 Jan 2029 00:00:00 GMT"]
        headers["ETag"] = etag
        FilmStubProtocol.set(listURL, .init(headers: headers, body: list(titles)))
        FilmStubProtocol.set(companionURL, .init(body: companion))
    }

    private func run(
        _ remembered: IPTVFilmRemembered = IPTVFilmRemembered(), at ms: Int64? = nil,
        isStillWanted: @escaping @Sendable () -> Bool = { true }
    ) async -> IPTVFilmRefresh.Result {
        await refresh.run(
            source: source, profileID: profile, remembered: remembered, nowMs: ms ?? now, isStillWanted: isStillWanted
        )
    }

    private var titles: [String] {
        refresh.store.answer(.titleAZ(after: nil, limit: 100), profileID: profile, sourceID: source.id).map(\.film.title)
    }

    private var categories: [String] { refresh.store.categories(profileID: profile, sourceID: source.id).map(\.name) }

    private var asked: [String] { FilmStubProtocol.requests.compactMap { $0.url.map(FilmStubProtocol.key) } }

    private func failure(_ reason: String, count: Int = 0, isTransient: Bool = false) -> IPTVFilmRefresh.Outcome {
        .init(count: count, failed: true, message: "Movie list refresh failed: \(reason)", isTransient: isTransient)
    }

    private func temporaryFiles() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
        return Set(names.filter { $0.hasPrefix("nuvio-iptv-guide-") })
    }

    /// A gzip file with one stored block. `declared` overrides the size it says it has.
    private func packed(_ data: Data, declared: Int? = nil) -> Data {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0xEDB8_8320 : crc >> 1 }
        }
        func bytes(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        let header: [UInt8] = [0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3, 1] + bytes(data.count, 2) + bytes(~data.count, 2)
        return Data(header) + data + Data(bytes(Int(~crc), 4) + bytes(declared ?? data.count, 4))
    }

    // MARK: - Routes without a request

    func testAnM3UProviderHasNoList() async {
        source.kind = .m3u
        let result = await run()
        XCTAssertEqual(result.outcome, .init(count: 0, failed: false, message: "No movie list for an M3U provider"))
        XCTAssertEqual(result.remembered, IPTVFilmRemembered(count: 0, lastSuccessMs: now, lastAttemptMs: now))
        XCTAssertEqual(asked, [])
    }

    func testAnIncompleteAccount() async {
        source.password = nil
        let result = await run()
        XCTAssertEqual(result.outcome, .init(count: 0, failed: true, message: "Incomplete Xtream account"))
        XCTAssertEqual(result.remembered, IPTVFilmRemembered(lastAttemptMs: now, lastError: "incomplete Xtream account"))
        XCTAssertEqual(asked, [])
    }

    func testTheRecordingServerIsNeverAskedForItsFilms() async {
        refresh.servers.rememberRecordingServer("https://192.168.1.100")
        let result = await run()
        XCTAssertEqual(result.outcome, .init(count: 0, failed: true, message: "No movie list address"))
        XCTAssertEqual(result.remembered.lastError, "No movie list address")
        XCTAssertEqual(asked, [])
    }

    // MARK: - The server's own list

    func testTheServersOwnList() async {
        FilmStubProtocol.set(serverURL, .init(body: Data(#"[{"stream_id":1,"name":"Amber (1999)"},{"stream_id":2,"name":"Copper"}]"#.utf8)))
        source.customUserAgent = " Example/1 "
        let result = await run()
        XCTAssertEqual(result.outcome, .init(count: 2, failed: false, message: "2 movies"))
        XCTAssertEqual(result.remembered, IPTVFilmRemembered(count: 2, lastSuccessMs: now, lastAttemptMs: now))
        XCTAssertEqual(titles, ["Amber (1999)", "Copper"])
        XCTAssertEqual(asked, [serverURL])
        XCTAssertEqual(FilmStubProtocol.requests.first?.url?.query, "username=viewer&password=secret&action=get_vod_streams")
        XCTAssertEqual(FilmStubProtocol.requests.first?.value(forHTTPHeaderField: "User-Agent"), "Example/1")
    }

    func testAnEmptyAnswerKeepsTheFilms() async {
        FilmStubProtocol.set(serverURL, .init(body: Data(#"[{"stream_id":1,"name":"Amber"}]"#.utf8)))
        let first = await run()
        FilmStubProtocol.set(serverURL, .init())
        let second = await run(first.remembered, at: now + 5)
        XCTAssertEqual(second.outcome, failure("Movie list could not be read"))
        XCTAssertEqual(second.remembered, IPTVFilmRemembered(
            count: 1, lastSuccessMs: now, lastAttemptMs: now + 5, lastError: "Movie list could not be read"
        ))
        XCTAssertEqual(titles, ["Amber"])
    }

    func testARejectedAccount() async {
        for status in [401, 403] {
            FilmStubProtocol.set(serverURL, .init(status: status))
            let result = await run()
            XCTAssertEqual(result.outcome, failure("Xtream authentication failed — check the username and password"))
        }
    }

    func testAnotherServerError() async {
        FilmStubProtocol.set(serverURL, .init(status: 502))
        let result = await run()
        XCTAssertEqual(result.outcome, failure("Movie list server returned HTTP 502", isTransient: true))
        FilmStubProtocol.set(serverURL, .init(error: .cannotConnectToHost))
        let second = await run()
        XCTAssertEqual(second.outcome, failure("Movie list server unreachable", isTransient: true))
    }

    // MARK: - The prepared list

    func testAPreparedListWithItsCompanion() async {
        useList()
        // Even for the recording server, once there is an address.
        refresh.servers.rememberRecordingServer(server)
        serve(["Amber", "Copper"])
        let before = temporaryFiles()
        let result = await run()
        XCTAssertEqual(result.outcome, .init(count: 2, failed: false, message: "2 movies"))
        XCTAssertEqual(result.remembered, IPTVFilmRemembered(
            count: 2, lastSuccessMs: now, lastAttemptMs: now, categoryAttemptMs: now
        ))
        XCTAssertEqual(asked, [listURL, companionURL])
        XCTAssertEqual(FilmStubProtocol.requests.first?.value(forHTTPHeaderField: "User-Agent"), "NuvioTV")
        XCTAssertEqual(categories, ["Drama"])
        XCTAssertTrue(refresh.store.hasPopularity(profileID: profile, sourceID: source.id))
        XCTAssertEqual(refresh.store.copies(streamID: "1", profileID: profile, sourceID: source.id).map(\.streamID), ["70"])
        XCTAssertEqual(refresh.store.accountName(7, profileID: profile, sourceID: source.id), "My TV")
        // The session lets go of its last file a moment later.
        for _ in 0..<50 where !temporaryFiles().subtracting(before).isEmpty { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(temporaryFiles().subtracting(before), [])
    }

    func testPackedFiles() async {
        useList()
        FilmStubProtocol.set(listURL, .init(body: packed(list(["Amber"]))))
        FilmStubProtocol.set(companionURL, .init(body: packed(companion)))
        let result = await run()
        XCTAssertEqual(result.outcome?.message, "1 movies")
        XCTAssertEqual(categories, ["Drama"])
    }

    func testAnUnchangedList() async {
        useList()
        serve(["Amber"])
        let first = await run()
        XCTAssertNil(FilmStubProtocol.requests[0].value(forHTTPHeaderField: "If-None-Match"))
        FilmStubProtocol.set(listURL, .init(status: 304))
        let second = await run(first.remembered, at: now + 5)
        XCTAssertEqual(second.outcome, .init(count: 1, failed: false, message: "Movie list unchanged"))
        XCTAssertEqual(second.remembered.lastSuccessMs, now + 5)
        XCTAssertEqual(second.remembered.categoryAttemptMs, now)
        XCTAssertEqual(asked, [listURL, companionURL, listURL])
        XCTAssertEqual(FilmStubProtocol.requests[2].value(forHTTPHeaderField: "If-None-Match"), "\"one\"")
        XCTAssertEqual(FilmStubProtocol.requests[2].value(forHTTPHeaderField: "If-Modified-Since"), "Mon, 01 Jan 2029 00:00:00 GMT")
        XCTAssertEqual(refresh.store.state(profileID: profile, sourceID: source.id)?.lastSuccessMs, now + 5)
        XCTAssertEqual(titles, ["Amber"])
    }

    func testValidatorsOnlyForACompleteStoreOfTheSameOrigin() async {
        useList()
        serve(["Amber"])
        FilmStubProtocol.set(companionURL, .init(status: 404))
        _ = await run()
        serve(["Amber"])
        _ = await run() // no categories yet: a full download again
        source.username = "somebody"
        _ = await run() // another user
        source.username = "viewer"
        _ = await run() // and back
        _ = await run()
        let sent = FilmStubProtocol.requests.filter { $0.url?.absoluteString == listURL }
            .map { $0.value(forHTTPHeaderField: "If-None-Match") }
        XCTAssertEqual(sent, [nil, nil, nil, nil, "\"one\""])
    }

    func testAnUnaskedNotModifiedIsAnError() async {
        useList()
        FilmStubProtocol.set(listURL, .init(status: 304))
        let result = await run()
        XCTAssertEqual(result.outcome, failure("Movie list server returned HTTP 304"))
    }

    func testAMissingCompanionKeepsTheOldCategories() async {
        useList()
        serve(["Amber"])
        _ = await run()
        serve(["Copper", "Amber"])
        for reply in [
            FilmStubProtocol.Reply(status: 404), .init(error: .timedOut), .init(body: Data("{".utf8)),
            .init(body: Data(#"{"format":1,"categories":{"9":"New"},"movie_categories":{}}"#.utf8))
        ] {
            FilmStubProtocol.set(companionURL, reply)
            let result = await run()
            XCTAssertEqual(result.outcome, .init(count: 2, failed: false, message: "2 movies"))
            XCTAssertEqual(categories, ["Drama"])
            XCTAssertFalse(refresh.store.hasPopularity(profileID: profile, sourceID: source.id))
            let kept = refresh.store.answer(
                .inCategories([3], englishPopularOnly: false, limit: nil), profileID: profile, sourceID: source.id
            )
            XCTAssertEqual(kept.map(\.film.title), ["Copper"])
        }
    }

    func testAFailureKeepsFilmsCountAndLastSuccess() async {
        useList()
        serve(["Amber", "Copper"])
        let first = await run()
        let replies: [(FilmStubProtocol.Reply, String, Bool)] = [
            (.init(status: 503), "Movie list server returned HTTP 503", true),
            (.init(status: 401), "Movie list server returned HTTP 401", false),
            (.init(body: list(["New"], count: 2)), "Movie list could not be read", false),
            (.init(body: Data("{}".utf8)), "Movie list could not be read", false),
            (.init(body: Data(repeating: 32, count: 100_001)), "Movie list could not be read", false),
            (.init(body: packed(list(["New"]), declared: 100_001)), "Movie list could not be read", false),
            (.init(body: packed(list(["New"]), declared: 9)), "Movie list could not be read", false)
        ]
        for (index, (reply, reason, isTransient)) in replies.enumerated() {
            FilmStubProtocol.set(listURL, reply)
            let result = await run(first.remembered, at: now + 5)
            XCTAssertEqual(result.outcome, failure(reason, count: 2, isTransient: isTransient), "\(index)")
            var expected = first.remembered
            expected.lastAttemptMs = now + 5
            expected.lastError = reason
            XCTAssertEqual(result.remembered, expected, "\(index)")
            XCTAssertEqual(titles, ["Amber", "Copper"], "\(index)")
        }
    }

    func testATooLargeCompanionFailsTheWholeRefresh() async {
        useList()
        serve(["Amber"])
        _ = await run()
        serve(["New"])
        for body in [Data(repeating: 32, count: 100_001), packed(companion, declared: 100_001)] {
            FilmStubProtocol.set(companionURL, .init(body: body))
            let result = await run()
            XCTAssertEqual(result.outcome, failure("Movie list could not be read"))
            XCTAssertEqual(titles, ["Amber"])
        }
    }

    // MARK: - Redirects

    func testAnotherServerIsNotFollowed() async {
        useList()
        serve(["Amber"])
        for target in ["http://other.example.com/movies-v1.json.gz", "http://films.example.com:8080/movies-v1.json.gz"] {
            FilmStubProtocol.reset()
            FilmStubProtocol.set(listURL, .init(status: 302, headers: ["Location": target]))
            FilmStubProtocol.set(target, .init(body: list(["Wrong"])))
            let result = await run()
            XCTAssertEqual(result.outcome, failure("Movie list server redirected to another server"))
            XCTAssertEqual(asked, [listURL])
        }
    }

    func testTheSecureSideOfTheSameServerIsFollowed() async {
        useList()
        serve(["Amber"])
        let secure = "https://films.example.com/lists/movies-v1.json.gz"
        FilmStubProtocol.set(listURL, .init(status: 301, headers: ["Location": secure]))
        FilmStubProtocol.set(secure, .init(body: list(["Amber", "Copper"])))
        let result = await run()
        XCTAssertEqual(result.outcome?.message, "2 movies")
        XCTAssertEqual(asked, [listURL, secure, companionURL])
    }

    // MARK: - Not wanted any more

    func testNothingIsStoredOrRememberedWhenNotWanted() async {
        useList()
        serve(["Amber"])
        let old = IPTVFilmRemembered(count: 4, lastSuccessMs: 1)
        let result = await run(old) { false }
        XCTAssertNil(result.outcome)
        XCTAssertEqual(result.remembered, old)
        XCTAssertFalse(refresh.store.exists(profileID: profile, sourceID: source.id))
        XCTAssertEqual(refresh.store.byteCount(profileID: profile), 0)
    }

    func testACancelledRefresh() async {
        useList()
        serve(["Amber"])
        let old = IPTVFilmRemembered(count: 4, lastSuccessMs: 1)
        let task = Task { () -> IPTVFilmRefresh.Result in
            withUnsafeCurrentTask { $0?.cancel() }
            return await run(old)
        }
        let result = await task.value
        XCTAssertNil(result.outcome)
        XCTAssertEqual(result.remembered, old)
        XCTAssertFalse(refresh.store.exists(profileID: profile, sourceID: source.id))
    }
}
