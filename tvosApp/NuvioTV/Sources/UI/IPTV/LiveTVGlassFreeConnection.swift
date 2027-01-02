import Foundation

/// 2.6.1 T5: may this provider open one more stream? Asked before a channel is added to Multiview or replaces a tile
/// there, so that a full provider refuses with words and no tile loses its stream. The rule alone, without network or
/// screen; `mayOpenOneMore` (`LiveTVGlassPlayerSources.swift`) is what callers ask.
/// Android asks this only for its score cards (`SportsLiveController.multiviewHasFreeStream`).
enum LiveTVGlassFreeConnection {
    /// What the provider's account says (`active_cons`, `max_connections`); nil = not said.
    struct Count: Equatable, Sendable {
        let active: Int?
        let max: Int?
    }

    /// Our own streams on that provider, at the moment of the decision.
    struct OwnStreams: Equatable, Sendable {
        /// The tiles that stay, also one that is still opening and so not in the provider's count yet.
        var staying = 0
        /// Connected streams this change itself ends: the old tile of a Replace, the guide's preview.
        var ending = 0
    }

    /// What is in use once the change has ended its own streams: never fewer than the tiles that stay, so two quick
    /// picks can't both take the last connection.
    static func inUse(active: Int, own: OwnStreams) -> Int {
        max(active - own.ending, own.staying)
    }

    /// An unknown count goes ahead (Android's rule): no Xtream, no answer in time, no maximum (0 = none).
    static func isFree(_ count: Count?, own: OwnStreams) -> Bool {
        guard let active = count?.active, let limit = count?.max, limit > 0 else { return true }
        return inUse(active: active, own: own) < limit
    }

    /// Decides by `first`; before a refusal once more by `readAgain` (after a wait), because a stream just closed can
    /// still be counted. `own` is read anew each time. `log` gets one line, numbers alone.
    @MainActor
    static func mayOpen(
        first: Count?,
        own: @MainActor () -> OwnStreams,
        readAgain: @MainActor () async -> Count?,
        log: @MainActor (String) -> Void
    ) async -> Bool {
        var streams = own()
        var free = isFree(first, own: streams)
        var line = "connections " + numbers(first, own: streams)
        if !free {
            let second = await readAgain()
            streams = own()
            free = isFree(second, own: streams)
            line += " again " + numbers(second, own: streams)
        }
        log(line + " free=" + (Task.isCancelled ? "cancelled" : free ? "yes" : "no"))
        return free
    }

    private static func numbers(_ count: Count?, own: OwnStreams) -> String {
        let active = count?.active.map(String.init) ?? "-"
        let limit = count?.max.map(String.init) ?? "-"
        return "active=\(active) max=\(limit) staying=\(own.staying) ending=\(own.ending)"
    }
}
