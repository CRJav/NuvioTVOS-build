import Foundation

/// Nuvio host patch: gets a live picture going again that stands still although enough is cut ahead of it.
///
/// The field case (Nuvio device check 7, observation F): the source paused about 10 s and the player ran
/// dry. Then 12 to 18 s were cut above the playhead, and AVPlayer held 2.1 s and did not move for 10 s,
/// until the host reconnected. Nothing in the engine covered it: AE#1168 waits for its own target (2.5 s
/// there), the AE#446 watcher only runs for a window that was closed, and the #65 ladder needs whole grace
/// windows without a single fetch.
///
/// Why AVPlayer held so little is not known, so this acts on the state and not on a cause. Two steps, each
/// at most once per stop and item: play from what is held, then the in-place item swap at the place held.
/// Pure, with the clock passed in; the engine asks it every `lookSeconds`.
struct LiveStandstillStep {
    /// How often the engine asks.
    static let lookSeconds: Double = 0.5
    /// A clock that moved less than this since the last look stands still.
    static let stillBelowSeconds: Double = 0.1
    /// A stop is over once the clock moved this long without a break, so a short roll between two steps
    /// does not give the same stop its steps back.
    static let movingSecondsToEnd: Double = 3
    /// How long the state must last before the first step. An ordinary resume is quicker.
    static let resumeAfterSeconds: Double = 1
    /// Least the player must hold for a resume: the floor AE#440 has for starting a join by hand.
    static let resumeLeastHeldSeconds: Double = NativeAVPlayerHost.minimumLiveJoinBufferAhead
    /// How long a resume gets before the swap.
    static let swapAfterResumeSeconds: Double = 1
    /// How long the state must last before a swap when nothing could be resumed. AVPlayer ends an ordinary
    /// stall by itself in about 2 s (one playlist poll).
    static let swapWithoutResumeSeconds: Double = 2.5
    /// A fresh item gets this long to start; the slowest seen took 3.7 s. The session's first item gets it
    /// from its first picture, which can show while the join is still held.
    static let itemSettleSeconds: Double = 5
    /// Between two swaps of this kind, across stops.
    static let secondsBetweenSwaps: Double = 20
    /// A swap refused for this long is worth a line in the log.
    static let refusedSecondsToTell: Double = 5

    /// Everything that must be true for a step to be allowed at all.
    struct Conditions: Equatable {
        /// A live session on the loopback route whose transport has rolled once.
        var isRolledLiveLoopback: Bool
        /// The last play/pause command was play, and neither the engine nor AVPlayer reads paused. A system
        /// interruption (Siri) keeps the command and pauses AVPlayer.
        var wantsPlay: Bool
        var transportIsPaused: Bool
        /// A seek or an item placement is running or waiting.
        var seekRunning: Bool
        var pictureInPicture: Bool
        /// The app is active. An overlay such as Siri makes it inactive.
        var appIsActive: Bool
        /// The window was closed for an outage: the AE#446 watcher owns that swap.
        var outageWatcherOwnsIt: Bool

        var allowsStep: Bool {
            isRolledLiveLoopback && wantsPlay && !transportIsPaused && !seekRunning && !pictureInPicture
                && appIsActive && !outageWatcherOwnsIt
        }
    }

    struct Reading {
        var conditions: Conditions
        var position: Double
        /// Which item the player holds; a new number is a new item.
        var item: Int
        /// AVPlayer is waiting, not playing: only then can a resume do anything.
        var isWaiting: Bool
        /// The item can play (`readyToPlay`).
        var itemIsReady: Bool
        /// Seconds AVPlayer holds above the playhead without a gap.
        var heldSeconds: Double
        /// Seconds cut above the playhead, nil when the producer cannot say.
        var cutAheadSeconds: Double?
        var targetDuration: Double?
        /// The cushion the served HOLD-BACK is built from (`HLSVideoEngine.servedLiveEdgeCushionSeconds`).
        /// The app always sets one of 3 s, so there it is 3 or more; nil only for a host that sets none
        /// and a source that does not deliver in bursts.
        var edgeCushionSeconds: Double? = nil
    }

    enum Action: Equatable {
        case none
        case resume(stoodFor: Double)
        /// Counts only once the caller says `didSwap`; a swap that was refused is asked for again.
        case swap(stoodFor: Double)
        /// The picture has moved again long enough after at least one step.
        case over
    }

    private var lastPosition: Double?
    private var movingSince: Double?
    /// Since when the clock stands still with enough cut ahead and a step allowed.
    private var readySince: Double?
    private var item: Int?
    private var itemSince = -Double.infinity
    private var hasRolled = false
    private var resumedAt: Double?
    private var swapped = false
    private var stepTaken = false
    private var lastSwapAt = -Double.infinity
    /// Since when the swap of this stop has been refused, and whether that was told.
    private var refusedSince: Double?
    private var refusalTold = false

    mutating func look(now: Double, reading: Reading) -> Action {
        if item != reading.item {
            // The first item seen is not a change (its time starts at the roll, below); a later one is, and
            // it may be resumed once itself.
            if item != nil { itemSince = now }
            item = reading.item
            resumedAt = nil
        }
        if !hasRolled, reading.conditions.isRolledLiveLoopback {
            hasRolled = true
            itemSince = now
        }
        let moved = lastPosition.map { abs(reading.position - $0) >= Self.stillBelowSeconds } ?? true
        lastPosition = reading.position
        if moved {
            readySince = nil
            refusedSince = nil
            refusalTold = false
            let since = movingSince ?? now
            movingSince = since
            guard now - since >= Self.movingSecondsToEnd else { return .none }
            let wasStopped = stepTaken
            resumedAt = nil
            swapped = false
            stepTaken = false
            return wasStopped ? .over : .none
        }
        movingSince = nil

        guard reading.conditions.allowsStep, let cut = reading.cutAheadSeconds,
              let targetDuration = reading.targetDuration, targetDuration > 0,
              cut >= LiveEdgePolicy.outageResumeLeastAheadSeconds(targetDuration: targetDuration) else {
            readySince = nil
            return .none
        }
        let since = readySince ?? now
        readySince = since
        let stood = now - since

        if resumedAt == nil, stood >= Self.resumeAfterSeconds, reading.isWaiting, reading.itemIsReady,
           reading.heldSeconds.isFinite, reading.heldSeconds >= Self.resumeLeastHeldSeconds {
            resumedAt = now
            stepTaken = true
            return .resume(stoodFor: stood)
        }
        let waitedLongEnough = resumedAt.map { now - max($0, since) >= Self.swapAfterResumeSeconds }
            ?? (stood >= Self.swapWithoutResumeSeconds)
        guard waitedLongEnough, !swapped, cut >= Self.swapLeastAheadSeconds(targetDuration: targetDuration,
                                                edgeCushionSeconds: reading.edgeCushionSeconds),
              now - itemSince >= Self.itemSettleSeconds,
              now - lastSwapAt >= Self.secondsBetweenSwaps else { return .none }
        return .swap(stoodFor: stood)
    }

    /// The item was really swapped, at the look that asked for it.
    mutating func didSwap(now: Double) {
        swapped = true
        stepTaken = true
        lastSwapAt = now
        refusedSince = nil
        refusalTold = false
    }

    /// The swap was asked for and refused. How long it has been refused, once per stop, when that has
    /// lasted `refusedSecondsToTell`.
    mutating func swapRefused(now: Double) -> Double? {
        let since = refusedSince ?? now
        refusedSince = since
        guard !refusalTold, now - since >= Self.refusedSecondsToTell else { return nil }
        refusalTold = true
        return now - since
    }

    /// What must be cut above the place held before this swaps. A fresh item first goes to its own live
    /// place, the holdback behind its newest segment, and is then put on the place held. With less than
    /// the holdback above it, that first place lies before the one held, and the viewer could see a moment
    /// a second time (field export: 4.15 s cut ahead, picture from 5.9 s earlier). A source that delivers in
    /// bursts is served a deeper holdback than three target durations, and that one counts then.
    static func swapLeastAheadSeconds(targetDuration: Double, edgeCushionSeconds: Double? = nil) -> Double {
        max(3 * targetDuration, LiveEdgePolicy.edgeCushion(edgeCushionSeconds) ?? 0)
            + LiveEdgePolicy.outageResumeAheadMarginSeconds
    }
}
