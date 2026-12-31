import XCTest
@testable import NuvioTV

/// 2.5 T6: where a provider's films come from.
final class IPTVFilmSourcesTests: XCTestCase {
    private let suite = "IPTVFilmSourcesTests"
    private var defaults: UserDefaults!
    private var servers: IPTVFilmServerStore { IPTVFilmServerStore(defaults: defaults) }

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    // MARK: - Remembered values

    func testAnAddressBelongsToItsServer() {
        XCTAssertTrue(servers.setAddress("https://films.example.com/lists/", forServer: "http://192.168.1.100:9191/"))
        XCTAssertEqual(servers.address(forServer: "HTTP://192.168.1.100:9191"), "https://films.example.com/lists")
        XCTAssertNil(servers.address(forServer: "http://192.168.1.100:9192"))
        XCTAssertNil(servers.address(forServer: "http://192.168.1.101:9191"))
        XCTAssertTrue(servers.setAddress("films.example.com", forServer: "http://192.168.1.101"))
        XCTAssertEqual(servers.address(forServer: "http://192.168.1.100:9191"), "https://films.example.com/lists")
    }

    func testABlankAddressRemovesTheEntry() {
        for blank in [nil, "", " \n"] {
            XCTAssertTrue(servers.setAddress("films.example.com", forServer: "http://192.168.1.100"))
            XCTAssertTrue(servers.setAddress(blank, forServer: "http://192.168.1.100"))
            XCTAssertNil(servers.address(forServer: "http://192.168.1.100"))
        }
    }

    func testAnUnreadableAddressChangesNothing() {
        XCTAssertTrue(servers.setAddress("films.example.com", forServer: "http://192.168.1.100"))
        XCTAssertFalse(servers.setAddress("ftp://films.example.com", forServer: "http://192.168.1.100"))
        XCTAssertFalse(servers.setAddress("films.example.com", forServer: ""))
        XCTAssertEqual(servers.address(forServer: "http://192.168.1.100"), "http://films.example.com")
    }

    func testTheRecordingServerIsKept() {
        XCTAssertNil(servers.recordingServer)
        servers.rememberRecordingServer("192.168.1.100:9191/")
        XCTAssertEqual(servers.recordingServer, "http://192.168.1.100:9191")
        servers.rememberRecordingServer(" ")
        XCTAssertEqual(servers.recordingServer, "http://192.168.1.100:9191")
        servers.rememberRecordingServer("https://tv.example.com")
        XCTAssertEqual(servers.recordingServer, "https://tv.example.com:443")
    }

    // MARK: - Addresses

    func testNormalizedAddresses() {
        for (typed, folder) in [
            (" https://films.example.com/ ", "https://films.example.com"),
            ("films.example.com:8080/a//", "http://films.example.com:8080/a"),
            ("HTTPS://films.example.com/a?x=1#y", "https://films.example.com/a"),
            ("https://films.example.com/a/movies-v1.json.gz", "https://films.example.com/a"),
            ("https://films.example.com/movies-tmdb-v1.json.gz?x=1", "https://films.example.com"),
            ("https://films.example.com/a/other.JSON.gz", "https://films.example.com/a"),
            ("192.168.1.100", "http://192.168.1.100")
        ] { XCTAssertEqual(IPTVFilmAddress.normalized(typed), folder, typed) }
        for typed in ["", "  ", "ftp://films.example.com", "http://", "https://me@films.example.com",
                      "https://me" + ":word@films.example.com", "me:word@films.example.com", "films example"] {
            XCTAssertNil(IPTVFilmAddress.normalized(typed), typed)
        }
    }

    func testTheTwoFiles() {
        let files = IPTVFilmAddress.files(folder: "https://films.example.com/a")
        XCTAssertEqual(files?.list.absoluteString, "https://films.example.com/a/movies-v1.json.gz")
        XCTAssertEqual(files?.companion.absoluteString, "https://films.example.com/a/movies-tmdb-v1.json.gz")
        XCTAssertNil(IPTVFilmAddress.files(folder: ""))
    }

    // MARK: - Routes

    private func route(
        _ kind: IPTVSource.Kind = .xtream, address: String? = nil, recording: String? = nil
    ) -> IPTVFilmRoute {
        IPTVFilmRoute.route(
            kind: kind, server: "http://192.168.1.100:9191/", address: address, recordingServer: recording
        )
    }

    func testRoutes() {
        let folder = "https://films.example.com"
        XCTAssertEqual(route(), .serverList)
        XCTAssertEqual(route(address: folder), .list(folder: folder))
        XCTAssertEqual(route(address: folder, recording: "http://192.168.1.100:9191"), .list(folder: folder))
        XCTAssertEqual(route(recording: "http://192.168.1.100:9191"), .noAddress)
        for kind in [IPTVSource.Kind.m3u, .stalker, .addon] {
            XCTAssertEqual(route(kind, address: folder, recording: "http://192.168.1.100:9191"), .none)
        }
    }

    func testOnlyTheHostOfTheRecordingServerCounts() {
        XCTAssertEqual(route(recording: "https://192.168.1.100:443"), .noAddress)
        XCTAssertEqual(route(recording: "http://192.0.2.10:9191"), .serverList)
        XCTAssertEqual(route(recording: "unreadable://"), .serverList)
        XCTAssertEqual(
            IPTVFilmRoute.route(kind: .xtream, server: "TV.example.com", address: nil, recordingServer: "https://tv.example.com:443"),
            .noAddress
        )
    }

    func testOnlyTheServerListAsksTheServer() {
        XCTAssertTrue(IPTVFilmRoute.serverList.mayAskServer)
        for route in [IPTVFilmRoute.none, .noAddress, .list(folder: "https://films.example.com")] {
            XCTAssertFalse(route.mayAskServer)
        }
    }

    func testARouteNeverShowsItsAddress() {
        let route = IPTVFilmRoute.list(folder: "https://films.example.com")
        var dumped = ""
        dump(route, to: &dumped)
        for text in ["\(route)", String(reflecting: route), String(describing: Optional(route)), dumped] {
            XCTAssertFalse(text.contains("example"), text)
        }
    }
}
