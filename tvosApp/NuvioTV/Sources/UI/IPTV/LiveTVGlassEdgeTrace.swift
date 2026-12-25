import AetherEngine
import AVFoundation
import Foundation

/// 2.4 T109: the live trace's line for the end of a glass live item: where the playhead and the item's live edge were, and
/// why the player last changed its rate. The engine's own `eng-end` line has only the item's number. Reads the engine's
/// published values, never the item; nothing here plays, stops or reopens anything. Glass sites only, so with the switch
/// off nothing is observed.
@MainActor
final class LiveTVGlassEdgeTrace {
    static let shared = LiveTVGlassEdgeTrace()

    private final class PlayerRate {
        let change: LiveTVGlassEdgeReading.RateChange
        init(_ change: LiveTVGlassEdgeReading.RateChange) { self.change = change }
    }

    private let engines = NSHashTable<AetherEngine>.weakObjects()
    private let rates = NSMapTable<AVPlayer, PlayerRate>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    private var observers: [NSObjectProtocol] = []

    private static var nowMs: Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1_000) }

    /// An engine that plays a glass live stream (preview, full screen, tile). Weak; asking again changes nothing.
    func follow(_ engine: AetherEngine) {
        if !engines.contains(engine) { engines.add(engine) }
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        // On the main queue without a second hop: the engine can change the item 0.01 s after its end.
        observers.append(center.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            MainActor.assumeIsolated { LiveTVGlassEdgeTrace.shared.noteEnd(of: item) }
        })
        // Read here, not in the closure: the SDK marks the key main actor-isolated (as in the engine).
        let reasonKey = AVPlayer.rateDidChangeReasonKey
        observers.append(center.addObserver(
            forName: AVPlayer.rateDidChangeNotification, object: nil, queue: .main
        ) { notification in
            guard let player = notification.object as? AVPlayer,
                  let reason = notification.userInfo?[reasonKey] as? String else { return }
            MainActor.assumeIsolated { LiveTVGlassEdgeTrace.shared.noteRate(of: player, reason: reason) }
        })
    }

    func reading(_ engine: AetherEngine) -> LiveTVGlassEdgeReading {
        LiveTVGlassEdgeReading(
            positionSec: engine.clock.currentTime,
            liveEdgeSec: engine.currentItemLiveEdgeTime,
            targetDurationSec: engine.liveTargetDurationSeconds,
            lastRateChange: engine.currentAVPlayer.flatMap { rates.object(forKey: $0)?.change }
        )
    }

    func text(_ engine: AetherEngine) -> String {
        reading(engine).text(nowMs: Self.nowMs)
    }

    private func noteEnd(of item: AVPlayerItem) {
        guard let engine = engines.allObjects.first(where: { $0.currentAVPlayer?.currentItem === item }),
              engine.isLive else { return }
        LiveTVGlassLiveTrace.log("\(LiveTVGlassTraceDetail.itemEnd.rawValue) item \(text(engine))")
    }

    private func noteRate(of player: AVPlayer, reason rawValue: String) {
        guard engines.allObjects.contains(where: { $0.currentAVPlayer === player }) else { return }
        rates.setObject(
            PlayerRate(.init(reason: Self.name(rawValue), rate: player.rate, atMs: Self.nowMs)), forKey: player
        )
    }

    /// tvOS 26.4 names the player's own fall from over 1.0 back to 1.0 at the live edge.
    private static func name(_ rawValue: String) -> String {
        if #available(tvOS 26.4, iOS 26.4, *),
           AVPlayer.RateDidChangeReason(rawValue: rawValue) == .playheadReachedLiveEdge {
            return "playheadReachedLiveEdge"
        }
        return LiveTVGlassEdgeReading.shortReason(rawValue)
    }
}
