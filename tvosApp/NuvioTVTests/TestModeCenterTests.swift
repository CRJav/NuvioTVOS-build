import XCTest
@testable import NuvioTV

/// 2.4 T99: Test Mode's switch, links in progress and focus owner; nothing is kept with the mode off.
@MainActor
final class TestModeCenterTests: XCTestCase {
    private final class ServerLog {
        var starts = 0
        var stops = 0
        var changed: (@Sendable (PlaybackDiagnosticExportServer.State) -> Void)?
    }

    private var suiteName = ""

    override func tearDown() async throws {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    private func makeCenter(
        on: Bool = true, linkTimeout: TimeInterval = 20, server: ServerLog = ServerLog()
    ) throws -> TestModeCenter {
        suiteName = "TestModeCenterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let center = TestModeCenter(defaults: defaults, linkTimeout: linkTimeout, serverRetryDelay: 0.01) { changed in
            server.starts += 1
            server.changed = changed
            return { server.stops += 1 }
        }
        XCTAssertFalse(center.isOn, "Off by default")
        if on { center.setOn(true) }
        return center
    }

    func testOffRecordsNothing() throws {
        let server = ServerLog()
        let center = try makeCenter(on: false, server: server)
        center.report(TestModeFocus("guide.row", 1), owner: UUID())
        center.report(.home)
        center.block(UUID())
        center.appBecameActive()
        center.refuse(.play, .gate)
        XCTAssertNil(center.begin(.recordings, profileID: "1"))
        XCTAssertNil(center.focus)
        XCTAssertEqual(center.screen, .other)
        XCTAssertNil(center.pending)
        XCTAssertNil(center.link)
        XCTAssertEqual(center.seq, 0)
        XCTAssertFalse(center.linksBlocked)
        XCTAssertEqual(server.starts, 0)
    }

    func testTurningOffWipes() throws {
        let server = ServerLog()
        let center = try makeCenter(server: server)
        center.report(TestModeFocus("guide.row", 1), owner: UUID())
        center.report(.live)
        let request = try XCTUnwrap(center.begin(.recordings, profileID: "1"))
        center.handOver(request.id)
        var abandoned = false
        center.onAbandon(request.id) { abandoned = true }
        center.setOn(false)
        XCTAssertTrue(abandoned)
        XCTAssertNil(center.focus)
        XCTAssertEqual(center.screen, .other)
        XCTAssertNil(center.pending)
        XCTAssertNil(center.link)
        XCTAssertFalse(center.isCurrent(request.id))
        XCTAssertEqual(server.starts, 1)
        XCTAssertEqual(server.stops, 1)
    }

    func testRequestIsTakenOnceByItsProfile() throws {
        let center = try makeCenter()
        let request = try XCTUnwrap(center.begin(.play(channel: "One"), profileID: "1"))
        XCTAssertEqual(center.link, .init(kind: .play, result: .pending))
        XCTAssertNil(center.take(for: "1", [.play]), "Not before it is handed over")
        center.handOver(request.id)
        XCTAssertNil(center.take(for: "2", [.play]), "Another profile")
        XCTAssertNil(center.take(for: nil, [.play]))
        XCTAssertNil(center.take(for: "1", [.recordings]), "Another kind")
        XCTAssertEqual(center.take(for: "1", [.play, .live]), request)
        XCTAssertNil(center.take(for: "1", [.play]), "Once only")
        XCTAssertTrue(center.isCurrent(request.id))
        center.finish(request.id, .ok)
        XCTAssertEqual(center.link, .init(kind: .play, result: .ok))
    }

    func testSequenceReplacementAndWrongID() throws {
        let center = try makeCenter()
        center.refuse(nil, .unknown)
        XCTAssertEqual(center.seq, 1)
        XCTAssertEqual(center.link, .init(kind: nil, result: .unknown))
        let first = try XCTUnwrap(center.begin(.recordings, profileID: "1"))
        XCTAssertEqual(center.seq, 2)
        center.handOver(first.id)
        var abandoned = false
        center.onAbandon(first.id) { abandoned = true }
        let second = try XCTUnwrap(center.begin(.diagnostics, profileID: "1"))
        XCTAssertEqual(center.seq, 4, "replaced, then pending")
        XCTAssertTrue(abandoned)
        XCTAssertNil(center.pending, "The first is gone, the second is not handed over yet")
        center.finish(first.id, .ok)
        center.finish(UUID(), .ok)
        XCTAssertEqual(center.seq, 4)
        XCTAssertEqual(center.link, .init(kind: .diagnostics, result: .pending))
        center.finish(second.id, .ok)
        center.finish(second.id, .failed)
        XCTAssertEqual(center.seq, 5)
        XCTAssertEqual(center.link, .init(kind: .diagnostics, result: .ok))
    }

    func testTimeLimitClearsTheRequest() async throws {
        let center = try makeCenter(linkTimeout: 0.05)
        let request = try XCTUnwrap(center.begin(.recordings, profileID: "1"))
        center.handOver(request.id)
        for _ in 0..<100 where center.isCurrent(request.id) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(center.link, .init(kind: .recordings, result: .timeout))
        XCTAssertNil(center.pending)
        XCTAssertNil(center.take(for: "1", [.recordings]))
    }

    func testFocusOwner() throws {
        let center = try makeCenter()
        let first = UUID(), second = UUID()
        center.report(TestModeFocus("search.query"), owner: first)
        center.report(TestModeFocus("menu.edit"), owner: second)
        center.report(nil, owner: first)
        XCTAssertEqual(center.focus?.word, "menu.edit", "A late nil of the view that lost focus changes nothing")
        center.report(nil, owner: second)
        XCTAssertNil(center.focus)
    }

    func testBlocks() throws {
        let center = try makeCenter()
        let token = UUID()
        center.block(token)
        XCTAssertTrue(center.linksBlocked)
        center.unblock(token)
        XCTAssertFalse(center.linksBlocked)
    }

    func testServerStopsInBackgroundAndRetriesThreeTimes() async throws {
        let server = ServerLog()
        let center = try makeCenter(server: server)
        XCTAssertEqual(server.starts, 1)
        center.appBecameActive()
        XCTAssertEqual(server.starts, 1, "Already running")
        center.appEnteredBackground()
        XCTAssertEqual(server.stops, 1)
        center.appBecameActive()
        XCTAssertEqual(server.starts, 2)
        for expected in 3...5 {
            server.changed?(.failed)
            for _ in 0..<100 where server.starts < expected { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertEqual(server.starts, expected)
        }
        server.changed?(.failed)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(server.starts, 5, "Three retries, then it waits for the next time the app becomes active")
    }
}
