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

    /// The centre's clock; it moves only when a test says so.
    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private var suiteName = ""

    override func tearDown() async throws {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    private func makeCenter(
        on: Bool = true, linkTimeout: TimeInterval = 20, server: ServerLog = ServerLog(), clock: Clock = Clock(),
        retryDelay: TimeInterval = 0.01, checkInterval: TimeInterval = 60
    ) throws -> TestModeCenter {
        suiteName = "TestModeCenterTests.\(UUID().uuidString)"
        let center = makeCenter(
            defaults: try suite(), linkTimeout: linkTimeout, server: server, clock: clock, retryDelay: retryDelay,
            checkInterval: checkInterval
        )
        XCTAssertFalse(center.isOn, "Off by default")
        if on { center.setOn(true) }
        return center
    }

    /// Also the relaunched app: a new centre on the same stored values.
    private func makeCenter(
        defaults: UserDefaults, linkTimeout: TimeInterval = 20, server: ServerLog = ServerLog(), clock: Clock,
        retryDelay: TimeInterval = 0.01, checkInterval: TimeInterval = 60
    ) -> TestModeCenter {
        TestModeCenter(
            defaults: defaults, linkTimeout: linkTimeout, serverRetryDelay: retryDelay, now: { clock.now },
            checkInterval: checkInterval
        ) { changed in
            server.starts += 1
            server.changed = changed
            return { server.stops += 1 }
        }
    }

    private func suite() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    /// Up to 2 s; the assertion after it tells.
    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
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

    // MARK: 2.4 T110: the Dolby override

    func testTheOverrideWorksOnlyWithTheModeOn() throws {
        let center = try makeCenter(on: false)
        center.setCatchUpAsDolby(true)
        XCTAssertFalse(center.catchUpAsDolby)
        center.setOn(true)
        XCTAssertFalse(center.catchUpAsDolby, "Off at the switch-on")
        center.setCatchUpAsDolby(true)
        XCTAssertTrue(center.catchUpAsDolby)
        center.setOn(false)
        XCTAssertFalse(center.catchUpAsDolby)
        center.setOn(true)
        XCTAssertFalse(center.catchUpAsDolby, "Off at every switch-on")
    }

    func testTheOverrideEndsWithTheTwelveHoursAndIsNotStored() throws {
        let clock = Clock()
        let center = try makeCenter(clock: clock)
        let defaults = try suite()
        let stored = defaults.persistentDomain(forName: suiteName)?.keys.sorted()
        center.setCatchUpAsDolby(true)
        XCTAssertEqual(defaults.persistentDomain(forName: suiteName)?.keys.sorted(), stored)
        XCTAssertFalse(makeCenter(defaults: defaults, clock: clock).catchUpAsDolby, "Off after a restart of the app")
        clock.now.addTimeInterval(12 * 3600)
        XCTAssertFalse(center.catchUpAsDolby)
        center.setCatchUpAsDolby(true)
        XCTAssertFalse(center.catchUpAsDolby)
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

    // MARK: - Port

    func testServerStopsInBackground() throws {
        let server = ServerLog()
        let center = try makeCenter(server: server)
        XCTAssertEqual(server.starts, 1)
        center.appBecameActive()
        XCTAssertEqual(server.starts, 1, "Already running")
        center.appEnteredBackground()
        XCTAssertEqual(server.stops, 1)
        center.appBecameActive()
        XCTAssertEqual(server.starts, 2)
    }

    func testServerTriesUntilItIsReady() async throws {
        let server = ServerLog()
        let center = try makeCenter(server: server)
        for expected in 2...8 {
            server.changed?(.failed)
            try await wait { server.starts >= expected }
            XCTAssertEqual(server.starts, expected)
            XCTAssertEqual(server.stops, expected - 1, "The failed one is closed first")
        }
        server.changed?(.ready(try XCTUnwrap(URL(string: "http://127.0.0.1/state"))))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(server.starts, 8)
        server.changed?(.failed)
        try await wait { server.starts >= 9 }
        XCTAssertEqual(server.starts, 9, "Also when an open one fails later")
        XCTAssertTrue(center.isOn)
    }

    func testServerPausesBetweenTriesInOneChain() async throws {
        let server = ServerLog()
        let center = try makeCenter(server: server, retryDelay: 0.4)
        let first = server.changed
        first?(.failed)
        first?(.failed)
        try await wait { server.stops >= 1 }
        XCTAssertEqual(server.stops, 1)
        XCTAssertEqual(server.starts, 1, "Not right away")
        try await wait { server.starts >= 2 }
        first?(.failed)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(server.starts, 2, "An old server's word starts nothing")
        XCTAssertEqual(server.stops, 1)

        server.changed?(.failed)
        try await wait { server.stops >= 2 }
        center.appBecameActive()
        XCTAssertEqual(server.starts, 3, "The return does not wait for the pause")
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(server.starts, 3, "And the pause it replaced starts nothing")
    }

    func testNoTryAfterSwitchOffOrInBackground() async throws {
        let server = ServerLog()
        let center = try makeCenter(server: server, retryDelay: 0.1)
        server.changed?(.failed)
        try await wait { server.stops >= 1 }
        center.appEnteredBackground()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(server.starts, 1, "Background")
        center.appBecameActive()
        XCTAssertEqual(server.starts, 2)
        server.changed?(.failed)
        try await wait { server.stops >= 2 }
        center.setOn(false)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(server.starts, 2, "Off")
    }

    // MARK: - 12 hours

    func testSwitchReadsOffAfterTwelveHours() throws {
        let clock = Clock()
        let center = try makeCenter(clock: clock)
        let defaults = try suite()
        let start = clock.now
        func isOn(after seconds: TimeInterval) -> Bool {
            TestModeSwitch.isOn(in: defaults, now: start.addingTimeInterval(seconds))
        }
        XCTAssertTrue(center.isOn)
        XCTAssertTrue(isOn(after: 0))
        XCTAssertTrue(isOn(after: 12 * 3600 - 1))
        XCTAssertFalse(isOn(after: 12 * 3600))
        XCTAssertFalse(isOn(after: -1), "A clock before the start")
        defaults.removeObject(forKey: TestModeSwitch.sinceKey)
        XCTAssertFalse(isOn(after: 1), "No stored time")
        defaults.set(start.timeIntervalSince1970, forKey: TestModeSwitch.sinceKey)
        defaults.set(false, forKey: TestModeSwitch.key)
        XCTAssertFalse(isOn(after: 1))
    }

    func testOnlyTheSwitchStoresTheTime() throws {
        let clock = Clock()
        let center = try makeCenter(clock: clock)
        let defaults = try suite()
        let start = clock.now.timeIntervalSince1970
        func since() -> Double? { defaults.object(forKey: TestModeSwitch.sinceKey) as? Double }
        XCTAssertEqual(since(), start)
        clock.now.addTimeInterval(3600)
        center.setOn(true)
        let request = try XCTUnwrap(center.begin(.recordings, profileID: "1"))
        center.handOver(request.id)
        center.finish(request.id, .ok)
        center.appEnteredBackground()
        center.appBecameActive()
        XCTAssertEqual(since(), start)
        let relaunched = makeCenter(defaults: defaults, clock: clock)
        XCTAssertTrue(relaunched.isOn)
        relaunched.appBecameActive()
        XCTAssertEqual(since(), start)

        relaunched.setOn(false)
        XCTAssertNil(since())
        relaunched.setOn(true)
        XCTAssertEqual(since(), start + 3600)
        clock.now.addTimeInterval(12 * 3600 - 1)
        XCTAssertTrue(TestModeSwitch.isOn(in: defaults, now: clock.now), "Off and on: 12 new hours")
    }

    func testLaunchAfterTwelveHoursStaysOff() throws {
        let clock = Clock(), server = ServerLog()
        _ = try makeCenter(clock: clock)
        let defaults = try suite()
        let start = clock.now
        clock.now.addTimeInterval(12 * 3600)
        let relaunched = makeCenter(defaults: defaults, server: server, clock: clock)
        XCTAssertFalse(relaunched.isOn)
        relaunched.appBecameActive()
        XCTAssertEqual(server.starts, 0)
        clock.now = start.addingTimeInterval(1)
        XCTAssertFalse(makeCenter(defaults: defaults, clock: clock).isOn, "Setting the clock back does not revive it")
    }

    func testReturnAfterTwelveHoursStaysOff() throws {
        let clock = Clock(), server = ServerLog()
        let center = try makeCenter(server: server, clock: clock)
        center.appEnteredBackground()
        clock.now.addTimeInterval(12 * 3600)
        center.appBecameActive()
        XCTAssertFalse(center.isOn)
        XCTAssertEqual(server.starts, 1)
        XCTAssertEqual(server.stops, 1)
    }

    func testTurnsItselfOffInFront() async throws {
        let clock = Clock(), server = ServerLog()
        let center = try makeCenter(server: server, clock: clock, checkInterval: 0.05)
        center.appBecameActive()
        center.report(TestModeFocus("guide.row", 1), owner: UUID())
        center.report(.live)
        let request = try XCTUnwrap(center.begin(.recordings, profileID: "1"))
        center.handOver(request.id)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(center.isOn, "Not before its time")
        clock.now.addTimeInterval(12 * 3600)
        try await wait { !center.isOn }
        XCTAssertFalse(center.isOn)
        XCTAssertNil(center.focus)
        XCTAssertEqual(center.screen, .other)
        XCTAssertNil(center.pending)
        XCTAssertNil(center.link)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(server.starts, 1)
        XCTAssertEqual(server.stops, 1)
    }

    func testTurnsItselfOffWhenTheClockIsSetBack() async throws {
        let clock = Clock(), server = ServerLog()
        let center = try makeCenter(server: server, clock: clock, checkInterval: 0.05)
        clock.now.addTimeInterval(-60)
        try await wait { !center.isOn }
        XCTAssertFalse(center.isOn)
        XCTAssertEqual(server.stops, 1)
    }

    func testNothingActsAfterTwelveHoursBeforeTheWatchLooks() throws {
        let clock = Clock()
        let center = try makeCenter(clock: clock)
        center.report(.live)
        let request = try XCTUnwrap(center.begin(.play(channel: "One"), profileID: "1"))
        center.handOver(request.id)
        let seq = center.seq
        clock.now.addTimeInterval(12 * 3600)
        XCTAssertTrue(center.isOn, "The watch has not looked yet")
        XCTAssertNil(center.waiting(for: "1", [.play]))
        XCTAssertNil(center.take(for: "1", [.play]))
        XCTAssertFalse(center.isCurrent(request.id))
        XCTAssertFalse(center.mayOpen(request.id, on: .live, profileID: "1"))
        XCTAssertNil(center.begin(.recordings, profileID: "1"))
        center.refuse(.play, .gate)
        center.finish(request.id, .ok)
        center.report(TestModeFocus("guide.row", 1), owner: UUID())
        center.report(.home)
        center.block(UUID())
        XCTAssertEqual(center.seq, seq)
        XCTAssertEqual(center.link, .init(kind: .play, result: .pending))
        XCTAssertNil(center.focus)
        XCTAssertEqual(center.screen, .live)
        XCTAssertFalse(center.linksBlocked)
        var abandoned = false
        center.onAbandon(request.id) { abandoned = true }
        center.expireIfDue()
        XCTAssertFalse(abandoned, "Not taken after the end")
        XCTAssertFalse(center.isOn)
        XCTAssertNil(center.pending)
    }

    func testTheEndStopsARunningRequest() throws {
        let clock = Clock()
        let center = try makeCenter(clock: clock)
        let request = try XCTUnwrap(center.begin(.play(channel: "One"), profileID: "1"))
        var abandoned = false
        center.onAbandon(request.id) { abandoned = true }
        clock.now.addTimeInterval(12 * 3600)
        center.expireIfDue()
        XCTAssertTrue(abandoned)
        XCTAssertFalse(center.isOn)
    }

    // MARK: - Opening

    func testMayOpen() throws {
        let center = try makeCenter()
        center.report(.live)
        let first = try XCTUnwrap(center.begin(.play(channel: "One"), profileID: "1"))
        XCTAssertTrue(center.mayOpen(first.id, on: .live, profileID: "1"))
        XCTAssertFalse(center.mayOpen(first.id, on: .live, profileID: "2"), "Another profile")
        XCTAssertFalse(center.mayOpen(first.id, on: .live, profileID: nil))
        XCTAssertFalse(center.mayOpen(first.id, on: .settings, profileID: "1"), "Another screen")
        center.report(.profiles)
        XCTAssertFalse(center.mayOpen(first.id, on: .live, profileID: "1"), "The chooser is up")
        center.report(.live)
        let token = UUID()
        center.block(token)
        XCTAssertFalse(center.mayOpen(first.id, on: .live, profileID: "1"), "A PIN dialog is up")
        center.unblock(token)
        XCTAssertTrue(center.mayOpen(first.id, on: .live, profileID: "1"))
        let second = try XCTUnwrap(center.begin(.play(channel: "Two"), profileID: "1"))
        XCTAssertFalse(center.mayOpen(first.id, on: .live, profileID: "1"), "Replaced")
        XCTAssertTrue(center.mayOpen(second.id, on: .live, profileID: "1"))
        center.appEnteredBackground()
        XCTAssertFalse(center.mayOpen(second.id, on: .live, profileID: "1"), "Ended by the background")
        let third = try XCTUnwrap(center.begin(.play(channel: "Three"), profileID: "1"))
        XCTAssertFalse(center.mayOpen(third.id, on: .live, profileID: "1"), "In the background")
        center.appBecameActive()
        XCTAssertTrue(center.mayOpen(third.id, on: .live, profileID: "1"))
    }

    /// The root's chooser (`endCurrent`) and the background end a request that is handed over or already taken.
    func testChooserAndBackgroundEndTheRequest() throws {
        let endings: [(String, (TestModeCenter) -> Void)] = [
            ("endCurrent", { $0.endCurrent(.gate) }), ("background", { $0.appEnteredBackground() }),
        ]
        for (name, endIt) in endings {
            for taken in [false, true] {
                let center = try makeCenter()
                let request = try XCTUnwrap(center.begin(.play(channel: "One"), profileID: "1"))
                center.handOver(request.id)
                if taken { XCTAssertEqual(center.take(for: "1", [.play]), request) }
                var abandoned = 0
                center.onAbandon(request.id) { abandoned += 1 }
                endIt(center)
                XCTAssertEqual(abandoned, 1, name)
                XCTAssertEqual(center.link, .init(kind: .play, result: .gate), name)
                XCTAssertFalse(center.isCurrent(request.id), name)
                XCTAssertNil(center.take(for: "1", [.play]), name)
                let seq = center.seq
                endIt(center)
                XCTAssertEqual(center.seq, seq, "\(name): nothing left to end")
                try suite().removePersistentDomain(forName: suiteName)
            }
        }
    }

    func testChooserAndBackgroundDoNothingWithTheModeOff() throws {
        let server = ServerLog()
        let center = try makeCenter(on: false, server: server)
        center.endCurrent(.gate)
        center.appEnteredBackground()
        XCTAssertNil(center.link)
        XCTAssertEqual(center.seq, 0)
        XCTAssertEqual(server.stops, 0)
        center.setOn(true)
        XCTAssertEqual(server.starts, 1, "No background was kept from before")
    }
}
