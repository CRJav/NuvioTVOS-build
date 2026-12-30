import Testing
@testable import AetherEngine

/// Nuvio host patch: finding a stretch that a live source lost, in rows of packets like the recorded ones.
@Suite("Live source gap finder")
struct LiveSourceGapFinderTests {

    private enum Packet {
        case picture(pts: Double, dts: Double, key: Bool)
        case sound(Double)
    }

    /// Packets in stream order: a piece of sound comes `lag` after the picture of the same time.
    private struct Row {
        private var packets: [(at: Double, packet: Packet)] = []

        /// Pictures from `from` to `to`, both shown. `keys` are the pictures that are keyframes.
        mutating func pictures(_ from: Double, _ to: Double, fps: Double, keys: (Int) -> Bool) {
            for index in 0...Int(((to - from) * fps).rounded()) {
                let time = to - (((to - from) * fps).rounded() - Double(index)) / fps
                packets.append((time, .picture(pts: time, dts: time, key: keys(index))))
            }
        }

        mutating func sound(_ from: Double, _ to: Double, lag: Double) {
            let steps = Int(((to - from) / 0.024).rounded(.down))
            for index in 0...steps {
                let time = to - Double(steps - index) * 0.024
                packets.append((time + lag, .sound(time)))
            }
        }

        func run(hasSound: Bool = true) -> [LiveSourceGap] {
            var finder = LiveSourceGapFinder(hasSound: hasSound)
            return packets.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
                .compactMap { row in
                    switch row.element.packet {
                    case .picture(let pts, let dts, let key):
                        return finder.notePicture(pts: pts, dts: dts, isKeyframe: key)
                    case .sound(let time):
                        return finder.noteSound(time)
                    }
                }
        }
    }

    private static func every2s(_ fps: Double) -> (Int) -> Bool { { $0 % Int(2 * fps) == 0 } }

    private func expect(_ gaps: [LiveSourceGap], from: Double, resume: Double,
                        sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(gaps.count == 1, sourceLocation: sourceLocation)
        guard let gap = gaps.first else { return }
        #expect(abs(gap.from - from) < 0.001 && abs(gap.resume - resume) < 0.001, "\(gap)",
                sourceLocation: sourceLocation)
    }

    @Test("recorded gap A: sound ends 2 s before the pictures and comes back 2 s before them")
    func recordedA() {
        var row = Row()
        row.pictures(0, 6.006, fps: 60, keys: Self.every2s(60))
        row.sound(0, 3.944, lag: 2.05)
        // The first picture after the gap is not a keyframe, the second one is.
        row.pictures(12.012, 20.012, fps: 60, keys: { $0 % 120 == 1 })
        row.sound(10.0, 18, lag: 2.05)
        expect(row.run(), from: 6.006, resume: 12.012 + 1.0 / 60)
    }

    @Test("recorded gap B")
    func recordedB() {
        var row = Row()
        row.pictures(120, 138.138, fps: 25, keys: Self.every2s(25))
        row.sound(118, 135.866, lag: 2.3)
        row.pictures(146.163, 156.163, fps: 25, keys: Self.every2s(25))
        row.sound(144.0, 154, lag: 2.3)
        expect(row.run(), from: 138.138, resume: 146.163)
    }

    @Test("sound that runs through the gap is no gap of the source")
    func soundRunsThrough() {
        for lag in [2.05, 0, -1] {
            var row = Row()
            row.pictures(0, 6, fps: 25, keys: Self.every2s(25))
            row.sound(0, 30, lag: lag)
            row.pictures(12, 30, fps: 25, keys: Self.every2s(25))
            #expect(row.run().isEmpty, "lag \(lag)")
        }
    }

    @Test("sound missing in less than half of the picture gap is no gap, in more than half it is")
    func halfOfTheGap() {
        for (soundBack, found) in [(8.5, false), (9.5, true)] {
            var row = Row()
            row.pictures(0, 6, fps: 25, keys: Self.every2s(25))
            row.sound(0, 6, lag: 0.1)
            row.pictures(12, 30, fps: 25, keys: Self.every2s(25))
            row.sound(soundBack, 30, lag: 0.1)
            #expect(row.run().count == (found ? 1 : 0), "sound back at \(soundBack)")
        }
    }

    @Test("a gap of less than 1 s is left alone")
    func shortGap() {
        for (length, found) in [(0.8, false), (1.2, true)] {
            var row = Row()
            row.pictures(0, 6, fps: 25, keys: Self.every2s(25))
            row.sound(0, 6, lag: 0.1)
            row.pictures(6 + length, 20, fps: 25, keys: Self.every2s(25))
            row.sound(6 + length, 20, lag: 0.1)
            #expect(row.run().count == (found ? 1 : 0), "\(length) s")
        }
    }

    @Test("the gap ends at the first keyframe, however much later than the first picture")
    func laterKeyframe() {
        var row = Row()
        row.pictures(0, 6, fps: 25, keys: Self.every2s(25))
        row.sound(0, 6, lag: 0.1)
        row.pictures(12, 20, fps: 25, keys: { $0 == 35 })
        row.sound(12, 20, lag: 0.1)
        expect(row.run(), from: 6, resume: 13.4)
    }

    @Test("a second gap before that keyframe extends the first")
    func secondGapExtends() {
        var row = Row()
        row.pictures(0, 6, fps: 25, keys: Self.every2s(25))
        row.sound(0, 6, lag: 0.1)
        row.pictures(12, 13, fps: 25, keys: { _ in false })
        row.sound(12, 13, lag: 0.1)
        row.pictures(18, 26, fps: 25, keys: { $0 == 5 })
        row.sound(18, 26, lag: 0.1)
        expect(row.run(), from: 6, resume: 18.2)
    }

    @Test("two gaps with a keyframe between them are two")
    func twoGaps() {
        var row = Row()
        for start in [0.0, 12, 24] {
            row.pictures(start, start + 6, fps: 25, keys: Self.every2s(25))
            row.sound(start - 2, start + 4, lag: 2.05)
        }
        #expect(row.run().map(\.from) == [6, 18])
        #expect(row.run().map(\.resume) == [12, 24])
    }

    @Test("sound that comes before the pictures in the stream")
    func soundFirst() {
        var row = Row()
        row.pictures(0, 6, fps: 25, keys: Self.every2s(25))
        row.sound(0, 6, lag: -1)
        row.pictures(12, 20, fps: 25, keys: Self.every2s(25))
        row.sound(12, 20, lag: -1)
        expect(row.run(), from: 6, resume: 12)
    }

    @Test("a stream without sound: the pictures alone decide")
    func noSound() {
        var row = Row()
        row.pictures(0, 6, fps: 25, keys: Self.every2s(25))
        row.pictures(12, 13, fps: 25, keys: Self.every2s(25))
        expect(row.run(hasSound: false), from: 6, resume: 12)
        #expect(row.run().isEmpty, "with sound expected, 1 s of pictures is too early to say")
    }

    @Test("sound that never returns is missing after 3 s of pictures, also with a last packet of it left over")
    func soundNeverReturns() {
        for (last, lag) in [(3.944, 2.05), (6.0, 6.5)] {
            for (pictures, found) in [(2.9, false), (4, true)] {
                var row = Row()
                row.pictures(0, 6, fps: 25, keys: Self.every2s(25))
                row.sound(0, last - 0.024, lag: 0)
                row.sound(last, last, lag: lag)
                row.pictures(12, 12 + pictures, fps: 25, keys: Self.every2s(25))
                #expect(row.run().count == (found ? 1 : 0), "last \(last), \(pictures) s of pictures")
            }
        }
    }

    @Test("an ordinary stream with B frames gives nothing, and its gap starts at the highest picture")
    func bFrames() {
        func group(_ start: Double, into finder: inout LiveSourceGapFinder, count: Int) -> [LiveSourceGap] {
            // Decoded I P B B P B B ..., shown in the order of the pts, one picture every 40 ms.
            var gaps: [LiveSourceGap?] = []
            for index in 0..<count {
                let shown = index == 0 ? 0 : (index % 3 == 1 ? index + 2 : index - 1)
                let dts = start + Double(index) * 0.04
                gaps.append(finder.notePicture(pts: start + 0.08 + Double(shown) * 0.04, dts: dts,
                                               isKeyframe: index % 49 == 0))
                gaps.append(finder.noteSound(dts))
            }
            return gaps.compactMap { $0 }
        }
        var finder = LiveSourceGapFinder(hasSound: true)
        // The last packet is a B frame (index 495), shown two pictures before the highest one (493).
        #expect(group(0, into: &finder, count: 496).isEmpty)
        let gaps = group(30, into: &finder, count: 200)
        expect(gaps, from: 0.08 + 495 * 0.04, resume: 30.08)
    }

    @Test("a step back of the pictures forgets what was pending")
    func backwardStep() {
        var row: [LiveSourceGap?] = []
        var finder = LiveSourceGapFinder(hasSound: true)
        for index in 0..<100 {
            row.append(finder.notePicture(pts: Double(index) * 0.04, dts: Double(index) * 0.04, isKeyframe: index == 0))
            row.append(finder.noteSound(Double(index) * 0.04))
        }
        row.append(finder.notePicture(pts: 12, dts: 12, isKeyframe: true))
        for index in 0..<200 {
            row.append(finder.notePicture(pts: 1 + Double(index) * 0.04, dts: 1 + Double(index) * 0.04,
                                          isKeyframe: index == 0))
            row.append(finder.noteSound(1 + Double(index) * 0.04))
        }
        #expect(row.compactMap { $0 }.isEmpty)
    }
}

/// Nuvio host patch: the decision at the gap, with a model player that moves in steps of 0.1 s.
@Suite("Live source gap jump")
struct LiveSourceGapJumpDecisionTests {

    struct Case: Sendable, CustomStringConvertible {
        let name: String
        let from, resume, newest: Double
        var gap: LiveSourceGap { LiveSourceGap(from: from, resume: resume) }
        var description: String { name }
    }

    /// Recorded cases; `newest` is the end of the newest finished piece when the playhead got there.
    static let recorded = [
        // Measured, all three numbers.
        Case(name: "A", from: 6.006, resume: 12.029, newest: 44.061),
        // Measured: the gap and the pieces.
        Case(name: "B", from: 138.138, resume: 146.163, newest: 156.173),
        // Inferred.
        Case(name: "B2", from: 54.0, resume: 62.0, newest: 72.5),
        // Measured: the last picture and the pieces. Inferred: the resume.
        Case(name: "C", from: 1.985, resume: 10.027, newest: 28.045),
        // Inferred.
        Case(name: "D", from: 156.05, resume: 160.05, newest: 170),
        // Inferred. The preview in the guide, which jumps too.
        Case(name: "E, guide preview", from: 39.8, resume: 43.8, newest: 61.8),
    ]

    private static let playing = LiveSourceGapJump.Conditions(
        wantsPlay: true, transportIsPaused: false, seekRunning: false, itemPlacementPending: false,
        pictureInPicture: false)

    private struct Jump: Equatable { let from, target: Double }

    /// A player whose clock runs through a gap, as Apple's does. A jump lands at once.
    private struct Player {
        var jump = LiveSourceGapJump()
        var now = 0.0
        var position: Double
        var newest: Double?
        var conditions = LiveSourceGapJumpDecisionTests.playing
        /// Off for a paused player.
        var moves = true
        var lands = true
        var asked = 0
        var wasInside = false
        var jumps: [Jump] = []
        var stays: [LiveSourceGapJump.Reason] = []

        init(at position: Double, newest: Double?, on: Bool = true, gaps: [LiveSourceGap] = []) {
            self.position = position
            self.newest = newest
            jump.isOn = on
            gaps.forEach { jump.note($0) }
        }

        mutating func run(_ seconds: Double, change: (inout Player) -> Void = { _ in }) {
            for _ in 0..<Int((seconds * 10).rounded()) {
                now += 0.1
                if moves { position += 0.1 }
                change(&self)
                wasInside = wasInside || jump.isInside(position)
                let end = newest
                var asks = 0
                let action = jump.look(now: now, position: position, conditions: conditions,
                                       newest: { asks += 1; return end })
                asked += asks
                switch action {
                case .none: break
                case .jump(_, let target, _):
                    jumps.append(Jump(from: position, target: target))
                    if lands { position = target }
                case .stay(_, _, let reason): stays.append(reason)
                }
            }
        }
    }

    @Test("the recorded gaps: one jump, at the gap and not before, to just after its end", arguments: recorded)
    func recordedGaps(_ one: Case) throws {
        var player = Player(at: one.from - 1.5, newest: one.newest, gaps: [one.gap])
        player.run(20)
        let jump = try #require(player.jumps.first)
        #expect(player.jumps.count == 1 && player.stays.isEmpty)
        #expect(jump.from >= one.from && jump.from < one.from + 0.11, "nothing before the gap is cut")
        #expect(jump.target == one.resume + LiveSourceGapJump.landingMarginSeconds)
        // The host rounds to 1/600 s.
        #expect((jump.target * 600).rounded() / 600 > one.resume)
        #expect(player.asked == 1)
        #expect(!player.jump.isInside(player.position))
    }

    @Test("switched off nothing happens and nothing is asked", arguments: recorded)
    func off(_ one: Case) {
        var player = Player(at: one.from - 1.5, newest: one.newest, on: false, gaps: [one.gap])
        player.run(20)
        #expect(player.jumps.isEmpty && player.stays.isEmpty)
        #expect(player.asked == 0 && !player.wasInside && !player.jump.hasGaps)
    }

    private static let gap = LiveSourceGap(from: 50, resume: 56)

    @Test("less than 4 s ready: no jump; exactly 4 s: a jump")
    func limit() {
        #expect(LiveSourceGapJump.leastReadySeconds == 4)
        for (newest, jumps) in [(52.0, 0), (59.9, 0), (60.0, 1)] {
            var player = Player(at: 48, newest: newest, gaps: [Self.gap])
            player.run(20)
            #expect(player.jumps.count == jumps, "newest \(newest)")
            #expect(player.stays == (jumps == 0 ? [.tooLittleReady] : []))
            #expect(player.asked == 1 && player.wasInside)
        }
        var player = Player(at: 48, newest: nil, gaps: [Self.gap])
        player.run(20)
        #expect(player.jumps.isEmpty && player.stays == [.readyUnknown])
    }

    @Test("what becomes ready later in the same pass changes nothing")
    func enoughLater() {
        var player = Player(at: 48, newest: 58, gaps: [Self.gap])
        player.run(20) { if $0.position > 51 { $0.newest = 80 } }
        #expect(player.jumps.isEmpty && player.stays == [.tooLittleReady])
    }

    @Test("the distance held back from the newest does not matter, only what is ready after the gap")
    func heldBack() {
        // The playhead 16 s behind the newest piece, or right behind it: the gap has the same 5 s ready.
        for start in [45.0, 49.9] {
            var player = Player(at: start, newest: 61, gaps: [Self.gap])
            player.run(10)
            #expect(player.jumps.map(\.target) == [56.01], "from \(start)")
        }
    }

    @Test("a second pass jumps again, but not within 10 s")
    func secondPass() {
        for (wait, jumps) in [(20.0, 2), (3, 1)] {
            var player = Player(at: 49, newest: 90, gaps: [Self.gap])
            player.run(2)
            #expect(player.jumps.count == 1)
            player.run(wait)
            player.position = 48
            player.run(4)
            #expect(player.jumps.count == jumps, "after \(wait) s")
            #expect(player.stays == (jumps == 1 ? [.justJumped] : []))
        }
    }

    @Test("a player that lands before the gap again and again is not jumped in a loop")
    func noLoop() {
        var player = Player(at: 49, newest: 90, gaps: [Self.gap])
        player.run(40) { if $0.position > 51 { $0.position = 48.5 } }
        #expect(player.jumps.count >= 2)
        #expect(player.jumps.count <= 5)
    }

    @Test("a small step back does not arm a gap that was decided")
    func smallStepBack() {
        var player = Player(at: 49, newest: 57, gaps: [Self.gap])
        player.run(2)
        player.newest = 90
        player.position = 49.2
        player.run(3)
        #expect(player.jumps.isEmpty && player.stays == [.tooLittleReady])
    }

    @Test("an item change between noting and reaching: the same output position")
    func itemChange() throws {
        for before in [2.0, 3.0] {
            var player = Player(at: 40, newest: 90, gaps: [Self.gap])
            var offset = 0.0
            // The new item's clock starts at 0; until it is placed the offset is not known, so the position
            // that is handed in is wrong, and could even lie in the gap.
            player.run(20) {
                if $0.now >= 10 - before, $0.now < 10.5 - before {
                    $0.conditions.itemPlacementPending = true
                    offset = 50 - before - 0.5
                    $0.position = $0.now.truncatingRemainder(dividingBy: 0.2) < 0.1 ? 0.3 : 52
                } else if $0.conditions.itemPlacementPending {
                    $0.conditions.itemPlacementPending = false
                    $0.position = offset + 0.5
                }
            }
            #expect(player.jumps.count == 1)
            let jump = try #require(player.jumps.first)
            #expect(jump.from >= 50 && jump.from < 50.11 && jump.target == 56.01)
        }
    }

    private typealias Hindrance = (LiveSourceGapJump.Reason, WritableKeyPath<LiveSourceGapJump.Conditions, Bool>, Bool)
    private static var hindrances: [Hindrance] {
        [(.paused, \.wantsPlay, false), (.paused, \.transportIsPaused, true),
         (.pictureInPicture, \.pictureInPicture, true)]
    }

    @Test("paused or picture in picture: not then, but as soon as it ends inside the gap")
    func hindered() {
        for (_, field, value) in Self.hindrances {
            var player = Player(at: 49, newest: 90, gaps: [Self.gap])
            player.conditions[keyPath: field] = value
            player.run(3)
            #expect(player.jumps.isEmpty && player.stays.isEmpty && player.asked == 0)
            player.moves = false
            player.run(5)
            #expect(player.jumps.isEmpty && player.stays.isEmpty)
            player.conditions = Self.playing
            player.moves = true
            player.run(1)
            #expect(player.jumps.map(\.target) == [56.01])
        }
    }

    @Test("a gap left while hindered is told once, with the reason")
    func leftWhileHindered() {
        for (reason, field, value) in Self.hindrances {
            var player = Player(at: 49, newest: 90, gaps: [Self.gap])
            player.conditions[keyPath: field] = value
            player.run(12)
            player.conditions = Self.playing
            player.run(5)
            #expect(player.jumps.isEmpty && player.stays == [reason] && player.asked == 0)
        }
    }

    @Test("while a seek runs positions count for nothing; when it ends inside the gap it is decided")
    func seekRunning() {
        var player = Player(at: 49, newest: 90, gaps: [Self.gap])
        player.conditions.seekRunning = true
        player.run(3)
        #expect(player.jumps.isEmpty && player.stays.isEmpty && player.asked == 0)
        player.conditions.seekRunning = false
        player.run(1)
        #expect(player.jumps.map(\.target) == [56.01])
        // A seek over the gap says nothing at all.
        player = Player(at: 49, newest: 90, gaps: [Self.gap])
        player.conditions.seekRunning = true
        player.run(12)
        player.conditions.seekRunning = false
        player.run(2)
        #expect(player.jumps.isEmpty && player.stays.isEmpty)
    }

    @Test("switched off and on again, the earlier gap is not known")
    func offAndOn() {
        var player = Player(at: 48, newest: 90, gaps: [Self.gap])
        player.jump.isOn = false
        #expect(!player.jump.hasGaps)
        player.jump.isOn = true
        player.run(12)
        #expect(player.jumps.isEmpty && !player.wasInside)
    }

    @Test("the end of a session forgets the gaps and keeps the switch")
    func forgetSession() {
        var jump = LiveSourceGapJump()
        jump.isOn = true
        jump.note(Self.gap)
        #expect(jump.isInside(50) && jump.isInside(55.9) && !jump.isInside(56) && !jump.isInside(49.9))
        jump.forgetSession()
        #expect(jump.isOn && !jump.hasGaps && !jump.isInside(52))
        jump.note(Self.gap)
        #expect(jump.hasGaps)
    }

    @Test("a repeated or overlapping gap widens the known one; only the newest 32 are kept")
    func noting() {
        var player = Player(at: 47, newest: 90, gaps: [Self.gap, Self.gap, LiveSourceGap(from: 55, resume: 58)])
        player.run(20)
        #expect(player.jumps.map(\.target) == [58.01])

        var jump = LiveSourceGapJump()
        jump.isOn = true
        for index in 0..<33 { jump.note(LiveSourceGap(from: Double(index) * 10, resume: Double(index) * 10 + 5)) }
        #expect(!jump.isInside(1) && jump.isInside(11) && jump.isInside(321))
    }
}
