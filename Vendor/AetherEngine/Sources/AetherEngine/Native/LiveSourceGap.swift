import Foundation

/// Nuvio host patch: a stretch that a live source lost, pictures and sound, and the step over it.
///
/// Recorded on the Apple TV: a source skips 6 to 8 s and goes on with the later timestamps. The lost
/// stretch never comes, the pieces after it are there, and still the picture stands for as long as the
/// stretch would have lasted, because the player's clock runs through it. `LiveSourceGapFinder` finds the
/// stretch in the packets, `LiveSourceGapJump` decides when the playhead reaches it. Both are pure.
///
/// All times are producer output seconds: the axis of the `onLiveSegmentFinalized` starts and of
/// `residentCeilingOutputSeconds`. Never source, session or item seconds.
struct LiveSourceGap: Equatable, Sendable {
    /// The last picture before the gap.
    var from: Double
    /// The first keyframe after it: playback cannot start from another picture.
    var resume: Double
    var length: Double { resume - from }

    func contains(_ position: Double) -> Bool { from <= position && position < resume }
}

/// Finds the gaps in the packets as they were received. Used on the pump thread only.
struct LiveSourceGapFinder {
    /// Shorter gaps are left alone: a jump costs about as much as it saves.
    static let leastGapSeconds: Double = 1
    /// Sound that goes on later than this after the last one has a gap.
    static let soundGapSeconds: Double = 0.25
    /// The part of the picture gap that must be without sound too. Not equal edges: sound runs up to 2 s
    /// behind the pictures in the stream (recorded: sound ends at 3.944 and pictures at 6.006, then sound
    /// starts at about 10 and pictures at 12.012).
    static let leastSilentPart: Double = 0.5
    /// How far the pictures go on without any sound before the sound counts as missing.
    static let soundWaitSeconds: Double = 3
    /// A step back by more than this is a new timeline.
    static let backwardStepSeconds: Double = 1.5
    private static let soundGapsKept = 16

    private struct Pending {
        let from: Double
        var firstPictureAfter: Double
        var resume: Double?
        /// The newest picture when the last sound came in, at least `firstPictureAfter`.
        var silentSince: Double
    }

    private let hasSound: Bool
    private var progress = VideoPacketProgress()
    private var lastPictureDts: Double?
    private var highestPicture: Double?
    private var lastSound: Double?
    private var soundGaps: [(from: Double, to: Double)] = []
    /// More than one only while the sound of an earlier one is still awaited.
    private var pending: [Pending] = []

    init(hasSound: Bool) {
        self.hasSound = hasSound
    }

    mutating func notePicture(pts: Double, dts: Double, isKeyframe: Bool) -> LiveSourceGap? {
        guard pts.isFinite, dts.isFinite else { return nil }
        if let last = lastPictureDts, dts < last - Self.backwardStepSeconds {
            self = LiveSourceGapFinder(hasSound: hasSound)
        }
        lastPictureDts = dts
        if let gap = progress.observe(dts), gap.seconds >= Self.leastGapSeconds, let from = highestPicture,
           pts > from {
            if let last = pending.indices.last, pending[last].resume == nil {
                pending[last].firstPictureAfter = pts
                pending[last].silentSince = pts
            } else {
                pending.append(Pending(from: from, firstPictureAfter: pts, resume: nil, silentSince: pts))
            }
        }
        if isKeyframe, let last = pending.indices.last, pending[last].resume == nil {
            pending[last].resume = pts
        }
        // B frames: the packet before is not the highest picture.
        highestPicture = max(highestPicture ?? pts, pts)
        return decide()
    }

    mutating func noteSound(_ seconds: Double) -> LiveSourceGap? {
        guard hasSound, seconds.isFinite else { return nil }
        if let last = lastSound {
            if seconds < last - Self.backwardStepSeconds {
                soundGaps.removeAll()
                lastSound = seconds
            } else if seconds > last + Self.soundGapSeconds {
                soundGaps.append((from: last, to: seconds))
                if soundGaps.count > Self.soundGapsKept { soundGaps.removeFirst() }
            }
        }
        lastSound = max(lastSound ?? seconds, seconds)
        if let picture = highestPicture {
            for index in pending.indices { pending[index].silentSince = max(pending[index].silentSince, picture) }
        }
        return decide()
    }

    /// The first gap that is settled as lost, taken out. One that the sound ran through is dropped.
    private mutating func decide() -> LiveSourceGap? {
        var index = 0
        while index < pending.count {
            let one = pending[index]
            switch soundIsMissing(in: one) {
            case .some(false):
                pending.remove(at: index)
            case .some(true):
                guard let resume = one.resume else { index += 1; continue }
                pending.remove(at: index)
                if resume > one.from { return LiveSourceGap(from: one.from, resume: resume) }
            case .none:
                index += 1
            }
        }
        return nil
    }

    /// nil while it cannot be told yet.
    private func soundIsMissing(in one: Pending) -> Bool? {
        guard hasSound else { return true }
        func overlap(_ from: Double, _ to: Double) -> Double {
            max(0, min(to, one.firstPictureAfter) - max(from, one.from))
        }
        let needed = (one.firstPictureAfter - one.from) * Self.leastSilentPart
        let silent = soundGaps.reduce(0) { $0 + overlap($1.from, $1.to) }
        if silent >= needed { return true }
        if let lastSound, lastSound >= one.firstPictureAfter { return false }
        guard let highestPicture, highestPicture >= one.silentSince + Self.soundWaitSeconds else { return nil }
        // No sound comes any more: what has not come counts as missing.
        return silent + overlap(lastSound ?? one.from, one.firstPictureAfter) >= needed
    }
}

/// Decides, when the playhead reaches a known gap, whether to step over it. The clock is passed in; the
/// engine asks at every tick of the player's clock.
struct LiveSourceGapJump {
    /// Least that must be finished after the gap. Two of the usual 2 s pieces: the field record in
    /// `LiveEdgePolicy.outageResumeLeastAheadSeconds` has an item change onto 4.15 s that played on after
    /// 0.38 s, and one onto 2.2 s that stood 2.8 s more. It is above the app's `liveRebufferResumeSeconds`
    /// (2.5) and `liveEdgeCushionSeconds` (3.0), and the recorded gaps had about 10 s or more ready. Not
    /// taken from the target duration, which is 12 to 15 s after a gap and more than was ever ready, and
    /// not from the held-back distance, which differs from one opening to the next.
    static let leastReadySeconds: Double = 4
    /// The host's seek rounds to 1/600 s and must not land on the picture before the gap.
    static let landingMarginSeconds: Double = 0.01
    /// A gap is armed again once the playhead is this far before it.
    static let rearmSeconds: Double = 1
    /// The same gap is not jumped again sooner: no loop if Apple's player lands somewhere else.
    static let secondsBetweenJumps: Double = 10
    private static let gapsKept = 32

    struct Conditions: Equatable {
        /// The last play/pause command was play, and neither the engine nor AVPlayer reads paused.
        var wantsPlay: Bool
        var transportIsPaused: Bool
        /// A seek is running or waiting. Positions are not the playhead then.
        var seekRunning: Bool
        /// A fresh item has not been placed yet. The same holds.
        var itemPlacementPending: Bool
        var pictureInPicture: Bool

        fileprivate var hindrance: Reason? {
            if !wantsPlay || transportIsPaused { return .paused }
            return pictureInPicture ? .pictureInPicture : nil
        }
    }

    enum Reason: String {
        case readyUnknown = "how much is ready is not known"
        case tooLittleReady = "too little ready"
        case justJumped = "jumped a moment ago"
        case paused = "paused"
        case pictureInPicture = "picture in picture"
    }

    enum Action: Equatable {
        case none
        case jump(LiveSourceGap, target: Double, ready: Double)
        case stay(LiveSourceGap, ready: Double?, reason: Reason)
    }

    private struct Known {
        var gap: LiveSourceGap
        var armed = true
        /// Why the playhead could not be moved when it reached the gap, until that is settled.
        var hindrance: Reason?
        var jumpedAt = -Double.infinity
    }

    private var known: [Known] = []

    /// Switched off, nothing is noted and what was known is forgotten.
    var isOn = false {
        didSet { if !isOn { known.removeAll() } }
    }

    var hasGaps: Bool { !known.isEmpty }

    /// A repeated or overlapping gap widens the known one.
    mutating func note(_ gap: LiveSourceGap) {
        guard isOn, gap.resume > gap.from else { return }
        if let index = known.firstIndex(where: { $0.gap.from < gap.resume && $0.gap.resume > gap.from }) {
            known[index].gap.from = min(known[index].gap.from, gap.from)
            known[index].gap.resume = max(known[index].gap.resume, gap.resume)
            return
        }
        known.append(Known(gap: gap))
        if known.count > Self.gapsKept { known.removeFirst() }
    }

    /// The session ended. The switch stays as it is.
    mutating func forgetSession() {
        known.removeAll()
    }

    func isInside(_ position: Double) -> Bool {
        isOn && known.contains { $0.gap.contains(position) }
    }

    /// `newest` is the end of the newest finished piece, asked for only when a decision needs it.
    mutating func look(now: Double, position: Double, conditions: Conditions,
                       newest: () -> Double?) -> Action {
        guard isOn, !known.isEmpty, position.isFinite,
              !conditions.seekRunning, !conditions.itemPlacementPending else { return .none }
        for index in known.indices where position < known[index].gap.from - Self.rearmSeconds {
            known[index].armed = true
            known[index].hindrance = nil
        }
        if let index = known.firstIndex(where: { $0.armed && $0.gap.contains(position) }) {
            if let hindrance = conditions.hindrance {
                known[index].hindrance = hindrance
                return .none
            }
            // Once per pass: what becomes ready later in the same pass does not change it.
            known[index].armed = false
            known[index].hindrance = nil
            return decide(index, now: now, newest: newest)
        }
        if let index = known.firstIndex(where: { $0.hindrance != nil && position >= $0.gap.resume }),
           let reason = known[index].hindrance {
            known[index].armed = false
            known[index].hindrance = nil
            return .stay(known[index].gap, ready: nil, reason: reason)
        }
        return .none
    }

    private mutating func decide(_ index: Int, now: Double, newest: () -> Double?) -> Action {
        let gap = known[index].gap
        guard now - known[index].jumpedAt >= Self.secondsBetweenJumps else {
            return .stay(gap, ready: nil, reason: .justJumped)
        }
        guard let end = newest() else { return .stay(gap, ready: nil, reason: .readyUnknown) }
        let ready = end - gap.resume
        guard ready >= Self.leastReadySeconds else {
            return .stay(gap, ready: ready, reason: .tooLittleReady)
        }
        known[index].jumpedAt = now
        return .jump(gap, target: gap.resume + Self.landingMarginSeconds, ready: ready)
    }
}
