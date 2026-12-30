import Testing
@testable import AetherEngine

/// Nuvio host patch: the engine's side of the standstill swap when its guards refuse it, and the switch
/// for lost stretches of a live source. A bare engine has no player, so every swap is refused.
@Suite("Live standstill swap refused")
@MainActor
struct LiveStandstillSwapRefusedTests {

    @Test("a refused swap is not counted: the next look asks for it again")
    func refusedSwapIsNotCounted() throws {
        let engine = try AetherEngine()
        var step = LiveStandstillStep()
        var asked = 0
        for look in 0..<40 {
            let now = Double(look) * LiveStandstillStep.lookSeconds
            // Too little held for a resume, enough cut for a swap.
            let action = step.look(now: now, reading: .init(
                conditions: .init(isRolledLiveLoopback: true, wantsPlay: true, transportIsPaused: false,
                                  seekRunning: false, pictureInPicture: false, appIsActive: true,
                                  outageWatcherOwnsIt: false),
                position: 153.4, item: 34, isWaiting: true, itemIsReady: true, heldSeconds: 0.4,
                cutAheadSeconds: 12.2, targetDuration: 3))
            guard case .swap(let stood) = action else {
                #expect(asked == 0, "asked before, so it has to be asked again at \(now) s")
                continue
            }
            asked += 1
            #expect(!engine.swapStandingLiveItem(step: &step, now: now, stood: stood, position: 153.4))
        }
        #expect(asked > 1)
    }

    @Test("skipsLiveSourceGaps is off on a new engine and survives stop()")
    func switchSurvivesStop() throws {
        let engine = try AetherEngine()
        #expect(!engine.skipsLiveSourceGaps)
        #expect(!engine.isInsideLiveSourceGap)
        #expect(!engine.liveSourceGapMirror.get())
        engine.skipsLiveSourceGaps = true
        engine.liveSourceGapJump.note(LiveSourceGap(from: 50, resume: 56))
        engine.stop()
        #expect(engine.skipsLiveSourceGaps)
        #expect(engine.liveSourceGapJump.isOn && engine.liveSourceGapMirror.get())
        #expect(!engine.liveSourceGapJump.hasGaps, "the gaps belong to the session")
        engine.skipsLiveSourceGaps = false
        #expect(!engine.liveSourceGapJump.isOn && !engine.liveSourceGapMirror.get())
    }
}
