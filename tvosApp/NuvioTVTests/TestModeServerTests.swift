import Network
import XCTest
@testable import NuvioTV

/// 2.4 T99: Test Mode's state server: a fixed port and path, its text made anew for each request.
/// Export's own behaviour is `PlaybackDiagnosticTimelineTests`.
final class TestModeServerTests: XCTestCase {
    /// Not the app's port, so a running app does not matter.
    private static let port: UInt16 = 47899

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }
    }

    /// No local network address, the port is taken, or the fixed port does not open at all.
    private struct NeverReady: Error {}

    /// The server's address once it listens; a port still held by the last one is asked for again.
    private func open(_ server: PlaybackDiagnosticExportServer, counter: Counter) async throws -> URL {
        for _ in 0..<5 {
            let states = AsyncStream<PlaybackDiagnosticExportServer.State> { continuation in
                server.start(port: Self.port, path: "/state", text: { reply in
                    let count = counter.next()
                    DispatchQueue.global().async { reply(Data("v=1 seq=\(count)\n".utf8)) }
                }, changed: { continuation.yield($0) })
            }
            wait: for await state in states {
                switch state {
                case .ready(let url): return url
                case .failed: break wait
                case .starting, .stopped: continue
                }
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        // A failure, not a skip: a fixed port that never opens is what this test is for.
        throw NeverReady()
    }

    private func get(_ url: URL) async throws -> (String, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (body, response) = try await URLSession.shared.data(for: request)
        return (String(decoding: body, as: UTF8.self), try XCTUnwrap(response as? HTTPURLResponse))
    }

    func testServesFreshTextOnTheFixedPortBeyondSixteenReads() async throws {
        let server = PlaybackDiagnosticExportServer()
        defer { server.stop() }
        let url = try await open(server, counter: Counter())
        XCTAssertEqual(url.port, Int(Self.port))
        XCTAssertEqual(url.path, "/state")
        for count in 1...20 {
            let (text, response) = try await get(url)
            XCTAssertEqual(response.statusCode, 200)
            XCTAssertEqual(text, "v=1 seq=\(count)\n")
            XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Type"), "text/plain; charset=utf-8")
            XCTAssertNil(response.value(forHTTPHeaderField: "Content-Disposition"))
        }
    }

    func testOnlyTheStateServerTakesWaitingAsNotOpen() {
        let waiting = NWListener.State.waiting(.posix(.ENETDOWN))
        XCTAssertTrue(NWListener.State.isNotOpen(waiting, waitingFails: true), "The state server")
        XCTAssertFalse(NWListener.State.isNotOpen(waiting, waitingFails: false), "Export")
        for waitingFails in [true, false] {
            XCTAssertTrue(NWListener.State.isNotOpen(.failed(.posix(.EADDRINUSE)), waitingFails: waitingFails))
            XCTAssertFalse(NWListener.State.isNotOpen(.setup, waitingFails: waitingFails))
            XCTAssertFalse(NWListener.State.isNotOpen(.ready, waitingFails: waitingFails))
            XCTAssertFalse(NWListener.State.isNotOpen(.cancelled, waitingFails: waitingFails))
        }
    }

    func testOtherPathsAreNotFound() async throws {
        let server = PlaybackDiagnosticExportServer()
        defer { server.stop() }
        let counter = Counter()
        let url = try await open(server, counter: counter)
        for path in ["/", "/state/extra", "/state?x=1", "/report.json"] {
            let (text, response) = try await get(try XCTUnwrap(URL(string: path, relativeTo: url)))
            XCTAssertEqual(response.statusCode, 404, path)
            XCTAssertEqual(text, "", path)
        }
        XCTAssertEqual(counter.next(), 1, "No text is made for a refused request")
    }

    func testOpensTheSamePortAgainAfterAStop() async throws {
        let server = PlaybackDiagnosticExportServer()
        defer { server.stop() }
        let first = try await open(server, counter: Counter())
        _ = try await get(first)
        server.stop()
        let second = try await open(server, counter: Counter())
        XCTAssertEqual(first, second)
        let (text, _) = try await get(second)
        XCTAssertEqual(text, "v=1 seq=1\n")
    }
}
