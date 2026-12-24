import Testing
import Foundation
@testable import AetherEngine

/// AE#479: the `[SWDiag]` audio marker after a seek.
///
/// `lastAudioPts` is the newest audio the pump enqueued, written by the pump alone. A seek flushes the
/// audio queue on the main actor while the pump is still on the pre-seek generation: after a playing
/// seek the pump writes its stale local once more before it notices the generation, and a seek that
/// lands paused parks the pump in its pause wait, where it writes nothing until `play()`. Either way
/// the line printed the old PTS against the re-anchored clock (`aLead=475.49` on a backward scrub in
/// the field, `-23.89` on a forward one on the harness), for one tick or for the whole paused stretch.
@Suite("SWPlaybackDiagState")
struct SWPlaybackDiagStateTests {

    @Test("A write from before the flush cannot republish the flushed queue's PTS")
    func staleWriteIsRefusedForTheMarker() {
        let diag = SWPlaybackDiagState()
        diag.update(lastAudioPts: 16.11, parked: 95, rebuffering: false, generation: 0)
        // The seek path: bump to generation 1, flush, tell the box.
        diag.audioFlushed(generation: 1)
        #expect(diag.snapshot.lastAudioPts.isNaN)
        // The pump's one late write from the iteration that was in flight when the seek arrived.
        diag.update(lastAudioPts: 16.11, parked: 95, rebuffering: false, generation: 0)
        #expect(diag.snapshot.lastAudioPts.isNaN)
    }

    @Test("parked and rebuffering are the pump's own state and land regardless of generation")
    func pumpStateStaysUnconditional() {
        let diag = SWPlaybackDiagState()
        diag.audioFlushed(generation: 3)
        diag.update(lastAudioPts: 16.11, parked: 42, rebuffering: true, generation: 1)
        let s = diag.snapshot
        #expect(s.lastAudioPts.isNaN)
        #expect(s.parked == 42)
        #expect(s.rebuffering)
    }

    /// A long seek's source read outlasts the starvation timeout: the time tick stops the clock and records
    /// the hold while the pump is inside the read. The pump's end-of-pass write used to carry its own,
    /// older "not held" and erase it, so nothing started the clock again.
    @Test("The pump's end-of-pass write keeps a hold taken during its read, and the hold can end")
    func pumpWriteKeepsTheTimeTicksHold() {
        let diag = SWPlaybackDiagState()
        diag.audioFlushed(generation: 1)
        #expect(diag.setRebuffering(true, generation: 1))
        diag.update(lastAudioPts: 3455.05, parked: 228, generation: 1)
        #expect(diag.snapshot.rebuffering)

        let s = diag.snapshot
        let action = SWSoftwareClockStarvationPolicy.action(
            clockArmed: true, isPlaying: true, seekInFlight: false, sourceExhausted: s.sourceExhausted,
            hasAudio: true, rebuffering: s.rebuffering, now: s.lastMediaProgressAt,
            lastMediaProgressAt: s.lastMediaProgressAt, videoFrameGeneration: s.videoFrameGeneration,
            rebufferVideoFrameGeneration: s.rebufferVideoFrameGeneration, audioLead: s.lastAudioPts - 3451.02)
        #expect(action == .resume)
    }

    @Test("A seek during a hold clears it, and the old pass can neither bring it back nor take a new one")
    func seekDuringAHoldClearsIt() {
        let diag = SWPlaybackDiagState()
        #expect(diag.setRebuffering(true, generation: 0))
        // Two seeks in a row; the pump is still finishing its pass from before the first.
        diag.audioFlushed(generation: 1)
        diag.audioFlushed(generation: 2)
        diag.update(lastAudioPts: 16.11, parked: 95, generation: 0)
        #expect(!diag.snapshot.rebuffering)
        #expect(!diag.setRebuffering(true, generation: 0))
        #expect(!diag.setRebuffering(true, generation: 1))
        #expect(!diag.snapshot.rebuffering)
        #expect(diag.setRebuffering(true, generation: 2))
    }

    @Test("The clock is stopped only when the hold is taken, never for a refused one")
    func refusedHoldLeavesTheClockAlone() {
        let diag = SWPlaybackDiagState()
        var stops = 0
        diag.audioFlushed(generation: 1)
        // From before the seek: refused, so nothing would ever start the clock again.
        #expect(!diag.setRebuffering(true, generation: 0, stoppingClock: { stops += 1 }))
        #expect(stops == 0)
        #expect(!diag.snapshot.rebuffering)
        #expect(diag.setRebuffering(true, generation: 1, stoppingClock: { stops += 1 }))
        #expect(stops == 1)
        // The other owner holds already and may be lifting it right now.
        #expect(!diag.setRebuffering(true, generation: 1, stoppingClock: { stops += 1 }))
        #expect(stops == 1)
        #expect(diag.snapshot.rebuffering)
    }

    @Test("The first write on the post-seek generation publishes the fresh marker")
    func freshWriteLands() {
        let diag = SWPlaybackDiagState()
        diag.update(lastAudioPts: 16.11, parked: 95, rebuffering: false, generation: 0)
        diag.audioFlushed(generation: 1)
        diag.update(lastAudioPts: 44.01, parked: 12, rebuffering: false, generation: 1)
        #expect(diag.snapshot.lastAudioPts == 44.01)
    }

    @Test("A superseded seek's flush cannot undo the newer one")
    func olderFlushDoesNotRegress() {
        let diag = SWPlaybackDiagState()
        diag.audioFlushed(generation: 2)
        diag.update(lastAudioPts: 44.01, parked: 12, rebuffering: false, generation: 2)
        // A seek from generation 1 finishing its main-actor prologue late.
        diag.audioFlushed(generation: 1)
        #expect(diag.snapshot.lastAudioPts == 44.01)
    }

    @Test("A pump that started on a later generation than the box writes normally")
    func pumpAheadOfBoxWrites() {
        // A host seeks before its pump is up: the pump captures the current generation on entry and
        // must not be refused by a box that has never seen a flush.
        let diag = SWPlaybackDiagState()
        diag.update(lastAudioPts: 4.0, parked: 1, rebuffering: false, generation: 7)
        #expect(diag.snapshot.lastAudioPts == 4.0)
    }
}

/// The buffering flag of a hold the demux loop took. The loop raises it a hop after it took the hold, and the
/// time tick may end that hold before or after the hop lands: the flag must be down once the hold is over,
/// and up while a hold of the loop's own is open.
@Suite("SW buffering flag over a hold two sides can end")
@MainActor
struct SWRebufferingFlagTests {

    private let reading = RebufferProgress(bufferedSeconds: 0.1, targetSeconds: 2)

    @Test("The time tick lowers the flag of a hold the demux loop took")
    func timeTickClearsTheLoopsFlag() {
        let host = SoftwarePlaybackHost()
        let output = AudioOutput()
        defer { output.stop() }
        #expect(host.takeDemuxHoldForTesting())
        host.publishRebufferProgress(reading, flag: true, holdIsRecorded: true)
        #expect(host.isRebuffering)
        #expect(host.rebufferProgress == reading)

        let ended = host.endHoldFromTimeTick(output)
        #expect(ended)
        #expect(!host.isRebuffering)
        #expect(host.rebufferProgress == nil)
    }

    @Test("A flag that lands after the time tick ended its hold stays down")
    func lateFlagStaysDown() {
        let host = SoftwarePlaybackHost()
        let output = AudioOutput()
        defer { output.stop() }
        #expect(host.takeDemuxHoldForTesting())
        let ended = host.endHoldFromTimeTick(output)
        #expect(ended)
        host.publishRebufferProgress(reading, flag: true, holdIsRecorded: true)
        #expect(!host.isRebuffering)
        #expect(host.rebufferProgress == nil)
    }

    @Test("A newer hold keeps its flag, and a tick with no hold to end leaves the flag alone")
    func newerHoldKeepsItsFlag() {
        let host = SoftwarePlaybackHost()
        let output = AudioOutput()
        defer { output.stop() }
        #expect(host.takeDemuxHoldForTesting())
        let first = host.endHoldFromTimeTick(output)
        #expect(first)
        // The loop holds again before the first hold's flag has landed.
        #expect(host.takeDemuxHoldForTesting())
        host.publishRebufferProgress(reading, flag: true, holdIsRecorded: true)
        #expect(host.isRebuffering)

        let second = host.endHoldFromTimeTick(output)
        #expect(second)
        // The DVR feeder's hold is not in the shared record: the tick finds nothing to end.
        host.publishRebufferProgress(reading, flag: true, holdIsRecorded: false)
        let third = host.endHoldFromTimeTick(output)
        #expect(!third)
        #expect(host.isRebuffering)
    }

    @Test("Going to background audio ends the hold and its flag")
    func backgroundAudioClearsTheFlag() {
        let host = SoftwarePlaybackHost()
        #expect(host.takeDemuxHoldForTesting())
        host.publishRebufferProgress(reading, flag: true, holdIsRecorded: true)
        host.enterBackgroundAudioOnly()
        #expect(!host.isRebuffering)
        #expect(host.rebufferProgress == nil)
    }
}

/// AE#395: the DVR feeder arm delivers audio through the ring pump and never writes `demuxDiag`.
@Suite("SWDiag audio marker source")
struct SWDiagAudioMarkerSourceTests {

    @Test("A DVR session reads the pump's fed PTS, not the demux loop's empty marker")
    func dvrSessionReadsThePump() {
        let marker = SoftwarePlaybackHost.diagAudioMarker(
            demuxLoopPts: .nan, dvrPumpPts: 1234.5, isDVRSession: true)
        #expect(marker == 1234.5)
    }

    @Test("Every other session keeps the demux loop's marker")
    func otherSessionsKeepTheDemuxMarker() {
        let marker = SoftwarePlaybackHost.diagAudioMarker(
            demuxLoopPts: 16.11, dvrPumpPts: .nan, isDVRSession: false)
        #expect(marker == 16.11)
    }
}
