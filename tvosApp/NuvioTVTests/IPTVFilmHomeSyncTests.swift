import XCTest
@testable import NuvioTV

/// Answers an Xtream server's film and series questions, and keeps every request.
private final class PortalStubProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var seen: [String] = []
    private static var isSeriesBroken = false

    static func reset(seriesBroken: Bool = false) { lock.withLock { seen = []; isSeriesBroken = seriesBroken } }
    /// Sorted: films and series are asked for at the same time.
    static var requests: [String] { lock.withLock { seen.sorted() } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let isBroken = Self.lock.withLock {
            Self.seen.append(url.absoluteString)
            return Self.isSeriesBroken
        }
        let action = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "action" }?.value
        var status = 200
        var body = "[]"
        if action == "get_vod_streams" { body = #"[{"stream_id":1,"name":"Paper Lanterns","container_extension":"mkv"}]"# }
        if action == "get_series" {
            body = #"[{"series_id":2,"name":"Paper Harbour"}]"#
            if isBroken { status = 500 }
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// 2.5 T6: what Home's and Search's sync asks a provider for. All names are invented.
final class IPTVFilmHomeSyncTests: XCTestCase {
    private var profile: FilmTestProfile!
    private let source = FilmTestProfile.xtream()
    private let films = ["get_vod_categories", "get_vod_streams"]
    private let series = ["get_series", "get_series_categories"]

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }
    private let loginReads = Counter()
    private var isLoginReadable = true

    override func setUpWithError() throws {
        try super.setUpWithError()
        profile = FilmTestProfile()
        try profile.save([source])
        PortalStubProtocol.reset()
    }

    override func tearDown() {
        profile.remove()
        super.tearDown()
    }

    private func index() -> IPTVVODLibraryIndex {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PortalStubProtocol.self]
        let servers = profile.servers, loginReads = loginReads, isLoginReadable = isLoginReadable
        return IPTVVODLibraryIndex(
            xtreamClient: IPTVXtreamClient(session: URLSession(configuration: configuration)),
            skipsFilms: { source, profileID in
                LiveTVGlassFilmServers.skipsFilms(of: source, profileID: profileID, servers: servers) {
                    loginReads.add()
                    return isLoginReadable
                }
            }
        )
    }

    private var actions: [String] {
        PortalStubProtocol.requests.compactMap {
            URLComponents(string: $0)?.queryItems?.first { $0.name == "action" }?.value
        }.sorted()
    }

    private func setAddress() { XCTAssertTrue(profile.servers.setAddress("http://films.example.com/lists", forServer: source.playlistURL)) }

    func testAProviderWithAnAddressIsNotAskedForFilms() async {
        setAddress()
        let index = index()
        await index.syncConfiguredSources(profileID: profile.id)
        XCTAssertEqual(actions, series)
        await index.syncConfiguredSources(profileID: profile.id, force: true)
        XCTAssertEqual(actions, (series + series).sorted())
    }

    func testTheRecordingServerIsNotAskedForFilms() async {
        profile.servers.rememberRecordingServer("http://one.example.com:9191")
        await index().syncConfiguredSources(profileID: profile.id)
        XCTAssertEqual(actions, series)
        XCTAssertEqual(loginReads.value, 1)
    }

    /// It could be the recording server: nobody knows.
    func testNoServerIsAskedForFilmsWhileTheLoginCannotBeRead() async {
        isLoginReadable = false
        await index().syncConfiguredSources(profileID: profile.id)
        XCTAssertEqual(actions, series)
    }

    func testAnotherServerIsAskedForFilms() async {
        profile.servers.rememberRecordingServer("http://two.example.com:8080")
        await index().syncConfiguredSources(profileID: profile.id)
        XCTAssertEqual(actions, (films + series).sorted())
    }

    func testSearchAsksOnceForTheSeriesOnly() async {
        setAddress()
        let index = index()
        let found = await index.searchCatalog(query: "Paper", profileID: profile.id)
        XCTAssertEqual(found.map(\.name), ["Paper Harbour"])
        _ = await index.searchCatalog(query: "Paper H", profileID: profile.id)
        XCTAssertEqual(actions, series)
    }

    /// As today when a provider answers neither question: every search tries again. Never for films.
    func testSearchTriesAgainWhenTheSeriesFailed() async {
        PortalStubProtocol.reset(seriesBroken: true)
        setAddress()
        let index = index()
        _ = await index.searchCatalog(query: "Paper", profileID: profile.id)
        _ = await index.searchCatalog(query: "Paper H", profileID: profile.id)
        XCTAssertEqual(actions, (series + series).sorted())
    }

    func testWithTheSwitchOffTheRequestsStayTheSame() async {
        profile.setSwitch(false)
        func requests() async -> [[String]] {
            PortalStubProtocol.reset()
            await index().syncConfiguredSources(profileID: profile.id)
            let sync = PortalStubProtocol.requests
            PortalStubProtocol.reset()
            _ = await index().searchCatalog(query: "Paper", profileID: profile.id)
            return [sync, PortalStubProtocol.requests]
        }
        let without = await requests()
        setAddress()
        profile.servers.rememberRecordingServer(source.playlistURL)
        let with = await requests()
        XCTAssertEqual(with, without)
        XCTAssertEqual(without.map(\.count), [4, 4])
        XCTAssertEqual(loginReads.value, 0, "nothing is read with the switch off")
    }

    /// 2.5 T8: with the switch on the provider's films have a group of their own, "Use VOD" on or off.
    func testUseVodOffGivesNoSourceForAFilm() async throws {
        let index = index()
        await index.syncConfiguredSources(profileID: profile.id)
        func sources() async -> Int {
            await index.resolveStreams(videoId: "tt0000001", type: "movie", titleHint: "Paper Lanterns").count
        }
        var count = await sources()
        XCTAssertEqual(count, 0)
        let useVod = try XCTUnwrap(LiveTVGlassUseVodStore(profileID: profile.id))
        useVod.set(false, sourceID: source.id)
        count = await sources()
        XCTAssertEqual(count, 0)
        profile.setSwitch(false)
        count = await sources()
        XCTAssertEqual(count, 1)
    }
}
