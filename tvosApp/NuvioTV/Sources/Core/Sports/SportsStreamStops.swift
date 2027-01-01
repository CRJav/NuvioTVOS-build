import Foundation

/// The ends of streams that the guide's clock (`LiveTVGlassStreamSettle.lastStopUptime`) does not know: a probe, a film, a
/// replay, play from start, a closed Picture in Picture, a stream no preview took back. Only an open from Sports reads them,
/// before it and when it is refused (2.6 T24), so the guide's own waits stay as they are (2.6 T9). Times are `systemUptime`.
@MainActor final class SportsStreamStops {
    static let shared = SportsStreamStops()

    /// How long a player that was closed is waited for when its view never reports that it has gone.
    static let leavingCap: TimeInterval = 2
    private static let step: TimeInterval = 0.05

    private(set) var lastStop: TimeInterval?
    private var leavingSince: TimeInterval?
    private let now: @MainActor () -> TimeInterval

    init(now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    func note() {
        lastStop = now()
    }

    /// The stop before an open at `openedAt` that a refusal of it is measured from: for a player from Sports the later of the
    /// guide's and the one here, for any other the guide's. One after the open did not cause the refusal.
    func stop(before openedAt: TimeInterval, guideStop: TimeInterval?, isFromSports: Bool) -> TimeInterval? {
        guard isFromSports, let lastStop, lastStop <= openedAt else { return guideStop }
        return max(lastStop, guideStop ?? lastStop)
    }

    /// A player was closed. Until its view has gone it still holds its stream, and its clean-up would clear the live session of
    /// a player opened meanwhile.
    func playerIsLeaving() {
        leavingSince = now()
    }

    func playerHasLeft() {
        leavingSince = nil
    }

    /// Returns when a closed player has gone and the time after the last stop has passed, also after one that comes during the
    /// wait; early when the task is cancelled. Without a stop it returns at once.
    /// - Parameters:
    ///   - guideStop: the last stop on the guide's clock.
    ///   - settle: waits for what is left of the time after a stop.
    func wait(
        guideStop: @MainActor () -> TimeInterval?,
        settle: @MainActor (TimeInterval) async -> Void,
        sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) async {
        var waitedFor: TimeInterval?
        while !Task.isCancelled {
            if let leavingSince, now() - leavingSince < Self.leavingCap {
                try? await sleep(Self.step)
                continue
            }
            guard let stop = [lastStop, guideStop()].compactMap({ $0 }).max(), stop != waitedFor else { return }
            waitedFor = stop
            await settle(stop)
        }
    }
}
