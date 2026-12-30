import Testing
@testable import AetherEngine

/// Nuvio host patch: a live picture that stands still with enough cut ahead goes on by itself.
///
/// The player here is a model with a clock of its own. The numbers are those of the field case: once the
/// source was back 12.2 s were cut above the playhead, and the player held 2.1 s and did not move for the
/// 10 s until the host reconnected.
@Suite("Live standstill step")
struct LiveStandstillStepTests {

    private static let good = LiveStandstillStep.Conditions(
        isRolledLiveLoopback: true, wantsPlay: true, transportIsPaused: false, seekRunning: false,
        pictureInPicture: false, appIsActive: true, outageWatcherOwnsIt: false)

    private struct Player {
        var position = 153.4
        var item = 34
        var moving = false
        var held = 2.1
        var cut: Double? = 12.2
        var targetDuration: Double? = 3
        var cushion: Double?
        var waiting = true
        var ready = true
        var conditions = LiveStandstillStepTests.good
    }

    private struct Event: Equatable {
        let at: Double
        let kind: String
    }

    /// Looks every 0.5 s for `seconds`. `change` sets the player before a look, `react` after an action.
    /// A swap happens unless `refusesSwap` says otherwise at that time.
    private func run(_ player: inout Player, step: inout LiveStandstillStep, seconds: Double,
                     change: (inout Player, Double) -> Void = { _, _ in },
                     react: (inout Player, String, Double) -> Void = { _, _, _ in },
                     refusesSwap: (Double) -> Bool = { _ in false }) -> [Event] {
        var events: [Event] = []
        for look in 0..<Int(seconds / LiveStandstillStep.lookSeconds) {
            let now = Double(look) * LiveStandstillStep.lookSeconds
            change(&player, now)
            if player.moving { player.position += LiveStandstillStep.lookSeconds }
            let action = step.look(now: now, reading: .init(
                conditions: player.conditions, position: player.position, item: player.item,
                isWaiting: player.waiting, itemIsReady: player.ready, heldSeconds: player.held,
                cutAheadSeconds: player.cut, targetDuration: player.targetDuration,
                edgeCushionSeconds: player.cushion))
            let kind: String
            switch action {
            case .none: continue
            case .resume: kind = "resume"
            case .swap:
                if refusesSwap(now) { continue }
                step.didSwap(now: now)
                kind = "swap"
            case .over: kind = "over"
            }
            events.append(Event(at: now, kind: kind))
            react(&player, kind, now)
        }
        return events
    }

    private func run(_ player: Player, seconds: Double = 60) -> [Event] {
        var player = player
        var step = LiveStandstillStep()
        return run(&player, step: &step, seconds: seconds)
    }

    @Test("the field case: play from what is held, then the swap, both within 3 s, and nothing after")
    func fieldCase() {
        // The source is back at 3 s with 0.2 s cut, 12.2 s are cut at 4 s; no step moves this player.
        var player = Player()
        var step = LiveStandstillStep()
        let events = run(&player, step: &step, seconds: 60, change: { player, now in
            player.cut = now < 3 ? 0 : (now < 4 ? 0.2 : 12.2 + max(0, now - 10))
        })
        #expect(events == [Event(at: 5, kind: "resume"), Event(at: 6, kind: "swap")])
    }

    @Test("a resume that works needs no swap, and its end is told once")
    func resumeWorks() {
        var player = Player()
        var step = LiveStandstillStep()
        let events = run(&player, step: &step, seconds: 30, react: { player, kind, _ in
            if kind == "resume" { player.moving = true }
        })
        #expect(events.map(\.kind) == ["resume", "over"])
    }

    @Test("a resume that runs dry after 2 s is the same stop: the swap follows, no second resume")
    func resumeRunsDry() {
        var player = Player()
        var step = LiveStandstillStep()
        var resumed: Double?
        let events = run(&player, step: &step, seconds: 60, change: { player, now in
            player.moving = resumed.map { now - $0 <= 2 } ?? false
        }, react: { _, kind, now in if kind == "resume" { resumed = now } })
        #expect(events.map(\.kind) == ["resume", "swap"])
    }

    @Test("too little held: the swap alone, within 3 s")
    func swapAlone() {
        var player = Player()
        player.held = 0.4
        var step = LiveStandstillStep()
        // It plays first: a session that has just begun gets the settle time instead.
        let events = run(&player, step: &step, seconds: 60, change: { $0.moving = $1 < 10 })
        #expect(events.map(\.kind) == ["swap"])
        #expect((events.first?.at ?? 99) <= 13)
    }

    @Test("a join still held after its first picture is not swapped for 5 s, however long the open took",
          arguments: [0.0, 4, 12])
    func heldJoin(firstPictureAt: Double) {
        // The first picture shows, the clock stands, too little is held for a resume, enough is cut.
        func swaps(startsAfter: Double) -> [Double] {
            var player = Player()
            player.held = 0.4
            var step = LiveStandstillStep()
            return run(&player, step: &step, seconds: 40, change: { player, now in
                player.conditions.isRolledLiveLoopback = now >= firstPictureAt
                player.moving = now >= firstPictureAt + startsAfter
            }).map(\.at)
        }
        #expect(swaps(startsAfter: 4.5).isEmpty)
        #expect(swaps(startsAfter: 100) == [firstPictureAt + 5], "a join that never starts still gets its swap")
    }

    @Test("a swap that did not happen is not counted: the same stop asks again")
    func refusedSwap() {
        var player = Player()
        player.held = 0.4
        var step = LiveStandstillStep()
        let events = run(&player, step: &step, seconds: 60, refusesSwap: { $0 < 8 })
        #expect(events == [Event(at: 8, kind: "swap")])
    }

    @Test("a swap refused for 5 s is told once per stop")
    func swapRefusedIsTold() {
        var step = LiveStandstillStep()
        let told = (0..<40).compactMap { step.swapRefused(now: 10 + Double($0) * 0.5) }
        #expect(told == [5])
        // The refusals of a real stop are half a second apart, and none came before the swap was asked for.
        #expect(LiveStandstillStep.refusedSecondsToTell == 5)
    }

    @Test("a clock that moves, or a swap that happened, starts the count again")
    func swapRefusedStartsAgain() {
        var step = LiveStandstillStep()
        func look(_ now: Double, at position: Double) {
            _ = step.look(now: now, reading: .init(
                conditions: Self.good, position: position, item: 1, isWaiting: true, itemIsReady: true,
                heldSeconds: 0.4, cutAheadSeconds: 12.2, targetDuration: 3))
        }
        look(0, at: 100)
        #expect(step.swapRefused(now: 0) == nil)
        look(4, at: 100)
        #expect(step.swapRefused(now: 4) == nil)
        look(4.5, at: 101)
        #expect(step.swapRefused(now: 5) == nil, "the clock moved at 4.5 s")
        #expect(step.swapRefused(now: 9.5) == nil)
        #expect(step.swapRefused(now: 10) == 5)
        #expect(step.swapRefused(now: 20) == nil)
        step.didSwap(now: 20)
        #expect(step.swapRefused(now: 21) == nil)
        #expect(step.swapRefused(now: 26) == 5)
    }

    @Test("a fresh item that stands although it holds enough is started once, and not swapped again")
    func freshItemStands() {
        var player = Player()
        var step = LiveStandstillStep()
        let events = run(&player, step: &step, seconds: 60, react: { player, kind, _ in
            if kind == "swap" { player.item += 1 }
        })
        #expect(events.map(\.kind) == ["resume", "swap", "resume"])
    }

    @Test("an item another recovery just mounted is left to settle before a swap")
    func foreignItemSettles() throws {
        var player = Player()
        player.held = 0
        var step = LiveStandstillStep()
        let events = run(&player, step: &step, seconds: 20, change: { player, now in
            if now >= 1 { player.item = 35 }
        })
        #expect(try #require(events.first).at >= 6, "mounted at 1 s, 5 s to settle")
        #expect(events.map(\.kind) == ["swap"])
    }

    @Test("a source that stops the picture every 12 s gets a swap at most every 20 s")
    func neverLoops() {
        var player = Player()
        var step = LiveStandstillStep()
        let events = run(&player, step: &step, seconds: 600, change: { player, now in
            player.held = 0
            player.moving = now.truncatingRemainder(dividingBy: 12) < 5
        }, react: { player, kind, _ in if kind == "swap" { player.item += 1 } })
        let swaps = events.filter { $0.kind == "swap" }.map(\.at)
        #expect(swaps.count > 1)
        #expect(zip(swaps, swaps.dropFirst()).allSatisfy { $1 - $0 >= 20 })
    }

    @Test("an ordinary stall that AVPlayer ends itself within 2 s is not swapped")
    func ordinaryStall() {
        var player = Player()
        player.held = 1.2
        var step = LiveStandstillStep()
        #expect(run(&player, step: &step, seconds: 30, change: { $0.moving = $1 >= 2 }).isEmpty)
    }

    @Test("a source gap with little cut is left alone; between the two depths only the resume acts")
    func depths() {
        for cut in [0, 0.2, 2.1, 3.9] {
            var player = Player()
            player.cut = cut
            #expect(run(player).isEmpty, "\(cut) s cut")
        }
        var player = Player()
        player.cut = 9.9
        #expect(run(player).map(\.kind) == ["resume"], "a swap here could show a moment twice")
        player.cut = nil
        #expect(run(player).isEmpty)
        player = Player()
        player.targetDuration = nil
        #expect(run(player).isEmpty)
    }

    @Test("a source served a deeper holdback is swapped only with that much cut ahead")
    func burstHoldback() {
        // 16 s is what a source that delivers in bursts is served; the app's own 3 s cushion changes nothing.
        var player = Player()
        player.cushion = 16
        #expect(run(player).map(\.kind) == ["resume"], "12.2 s cut lies inside the 16 s holdback")
        player.cut = 17
        #expect(run(player).map(\.kind) == ["resume", "swap"])
        player.cut = 12.2
        player.cushion = 3
        #expect(run(player).map(\.kind) == ["resume", "swap"])
    }

    @Test("every excluded state keeps both steps away",
          arguments: ["film, recording or software", "viewer's pause", "paused by the system", "seek",
                      "picture in picture", "app not active", "outage watcher"])
    func excluded(state: String) {
        var player = Player()
        switch state {
        case "film, recording or software": player.conditions.isRolledLiveLoopback = false
        case "viewer's pause": player.conditions.wantsPlay = false
        case "paused by the system": player.conditions.transportIsPaused = true
        case "seek": player.conditions.seekRunning = true
        case "picture in picture": player.conditions.pictureInPicture = true
        case "app not active": player.conditions.appIsActive = false
        default: player.conditions.outageWatcherOwnsIt = true
        }
        #expect(run(player).isEmpty)
    }

    @Test("the time in an excluded state does not count toward a step")
    func excludedTimeDoesNotCount() throws {
        var player = Player()
        var step = LiveStandstillStep()
        let events = run(&player, step: &step, seconds: 20, change: { player, now in
            player.conditions.wantsPlay = now >= 10
        })
        #expect(try #require(events.first).at >= 11)
    }

    @Test("an item that is not ready, or a player that is not waiting, is not resumed")
    func resumeNeedsAReadyWaitingItem() {
        var player = Player()
        player.ready = false
        #expect(run(player).map(\.kind) == ["swap"])
        player = Player()
        player.waiting = false
        #expect(run(player).map(\.kind) == ["swap"])
    }

    @Test("a picture that moves is never touched")
    func moving() {
        var player = Player()
        player.moving = true
        #expect(run(player, seconds: 300).isEmpty)
    }
}
