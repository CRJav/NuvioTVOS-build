import AetherEngine
import Foundation

/// 2.5 T3: where a live channel steps over a stretch its source lost (`AetherEngine.skipsLiveSourceGaps`), instead of
/// showing a still picture for as long as the stretch would have lasted: the full-screen glass player and the guide
/// preview of the glass Live TV screen, nowhere else.
///
/// The engine keeps the property through `stop()` and `load()`, and one engine can change places (preview, player,
/// Multiview). So whoever takes an engine writes the value, on or off. Every place is listed in `docs/live-tv-switch.md`.
enum LiveTVGlassGapJump {
    /// The one constant: false switches it off in both places.
    static let isEnabled = true

    enum Place: String, CaseIterable {
        /// A live channel in the full-screen glass player.
        case glassPlayer = "player"
        /// The guide preview of the glass Live TV screen.
        case glassPreview = "preview"
        /// A tile or the corner window of Multiview, on either side of the switch.
        case multiview
        /// Everything else the player plays: a film, an episode, a recording, a trailer, live with the switch off.
        case otherPlayback
        /// The preview of the Live TV screen with the switch off.
        case switchOffPreview
    }

    static func isOn(_ place: Place, enabled: Bool = isEnabled) -> Bool {
        switch place {
        case .glassPlayer, .glassPreview: return enabled
        case .multiview, .otherPlayback, .switchOffPreview: return false
        }
    }

    /// What the player is about to play. A glass player can also hold something that is not live.
    static func playerPlace(isGlassPlayer: Bool, isLive: Bool) -> Place {
        isGlassPlayer && isLive ? .glassPlayer : .otherPlayback
    }

    /// Writes the value for `place`. On to on changes nothing: the engine keeps the gaps it knows and a running jump.
    @MainActor
    static func apply(_ place: Place, to engine: AetherEngine, enabled: Bool = isEnabled) {
        let on = isOn(place, enabled: enabled)
        // 2.5 T4: gaps from before this moment are not known to a stream that already plays.
        if !on {
            switchedOnUptime.removeObject(forKey: engine)
        } else if !engine.skipsLiveSourceGaps, engine.state != .idle {
            switchedOnUptime.setObject(NSNumber(value: ProcessInfo.processInfo.systemUptime), forKey: engine)
        }
        engine.skipsLiveSourceGaps = on
        if on { lastPlace.set(place) }
    }

    /// 2.5 T4: for how much longer the picture of an engine just taken over may stand in a gap nobody knows, because the
    /// engine came out of Multiview, straight or through the full-screen player.
    @MainActor
    static func unknownGapsMs(of engine: AetherEngine) -> Int64 {
        unknownGapsMs(
            switchedOnUptime: switchedOnUptime.object(forKey: engine)?.doubleValue,
            nowUptime: ProcessInfo.processInfo.systemUptime
        )
    }

    static func unknownGapsMs(switchedOnUptime: TimeInterval?, nowUptime: TimeInterval) -> Int64 {
        guard let switchedOnUptime else { return 0 }
        let sinceMs = Int64(max(0, nowUptime - switchedOnUptime) * 1_000)
        return max(0, LiveTVGlassPreviewStall.UNKNOWN_AFTER_MULTIVIEW_MS - sinceMs)
    }

    /// When the jump was switched on in the middle of a stream.
    @MainActor
    private static let switchedOnUptime = NSMapTable<AetherEngine, NSNumber>.weakToStrongObjects()

    /// For the trace, any thread: the place that switched it on last. The engine's lines do not name their engine, so
    /// with Picture in Picture over a running preview the word can be the other one's.
    static var tracePlace: String? { lastPlace.get()?.rawValue }

    private static let lastPlace = LastPlace()

    private final class LastPlace: @unchecked Sendable {
        private let lock = NSLock()
        private var place: Place?

        func set(_ value: Place) {
            lock.lock()
            defer { lock.unlock() }
            place = value
        }

        func get() -> Place? {
            lock.lock()
            defer { lock.unlock() }
            return place
        }
    }
}
