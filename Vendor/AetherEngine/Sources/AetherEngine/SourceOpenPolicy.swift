import Foundation

/// HTTP VOD startup policy. These budgets bound the initial data wait and the entire fallback
/// recovery respectively, not decoding, seeking, or the lifetime of playback. An unanswered
/// data request retries once within `sizeProbeTimeout`, retaining the recovered body. If neither
/// request answers, opening fails instead of classifying the source as forward-only. Size-only
/// discovery remains available for responses that actually arrive without a usable length.
public struct SourceOpenPolicy: Sendable, Equatable {
    public let firstByteTimeout: TimeInterval
    public let sizeProbeTimeout: TimeInterval
    /// 2.4 T58: how long the held pump waits for an origin slot before going on the link un-granted
    /// (`AVIOReader.pumpSlotWaitSeconds`). 0 = never wait (glass Multiview tiles: every other tile's
    /// pump holds the host's one slot). Nonfinite/negative values use 10; values above 10 are capped.
    public let pumpSlotWait: TimeInterval

    /// Shorter budgets reach an alternate request shape sooner, but can abandon a slow healthy
    /// request. Nonfinite/nonpositive values use the defaults; values above 120 seconds are capped.
    /// `pumpSlotWait` default 10 is `AVIOReader.pumpSlotWaitSeconds`, written as a literal because a
    /// public default argument cannot name an internal constant.
    public init(firstByteTimeout: TimeInterval = 15, sizeProbeTimeout: TimeInterval = 25,
                pumpSlotWait: TimeInterval = 10) {
        self.firstByteTimeout = Self.normalized(firstByteTimeout, fallback: 15)
        self.sizeProbeTimeout = Self.normalized(sizeProbeTimeout, fallback: 25)
        self.pumpSlotWait = pumpSlotWait.isFinite && pumpSlotWait >= 0 ? min(10, pumpSlotWait) : 10
    }

    private static func normalized(_ value: TimeInterval, fallback: TimeInterval) -> TimeInterval {
        value.isFinite && value > 0 ? min(120, value) : fallback
    }
}
