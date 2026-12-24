/// AVKit start admission, separate from confirmed ownership of the floating window.
/// A failed or cancelled start must leave the fullscreen session mounted.
struct PlayerPiPStartState {
    private enum Phase { case idle, starting, active }
    private var phase: Phase = .idle

    var isStarting: Bool { phase == .starting }
    var isActive: Bool { phase == .active }
    var isInProgress: Bool { phase != .idle }

    @discardableResult
    mutating func begin() -> Bool {
        guard phase == .idle else { return false }
        phase = .starting
        return true
    }

    mutating func confirm() -> Bool {
        guard phase == .starting else { return false }
        phase = .active
        return true
    }

    mutating func fail() -> Bool {
        guard phase == .starting else { return false }
        phase = .idle
        return true
    }

    /// Returns whether a confirmed floating window actually owned playback.
    mutating func stop() -> Bool {
        let wasActive = isActive
        phase = .idle
        return wasActive
    }
}

/// 2.4 T76: why a Picture in Picture press does nothing, for the diagnostics export. Nil when AVKit is asked to start.
enum PlayerPiPStartRefusal {
    static let softwarePathReason = "not possible on the software path"

    static func reason(hasController: Bool, isPossible: Bool, isInProgress: Bool, onSoftwarePath: Bool) -> String? {
        if !hasController { return "no controller" }
        if !isPossible { return onSoftwarePath ? softwarePathReason : "not possible" }
        return isInProgress ? "already starting or active" : nil
    }

    /// 2.4 T83: words for a glass recording on the software path, where tvOS never offers Picture in Picture.
    /// Every other reason may pass by itself, so it stays silent, as do films, live channels and the switch off.
    static func showsRecordingMessage(reason: String?, contentID: String?, glassSwitchOn: Bool) -> Bool {
        glassSwitchOn && reason == softwarePathReason
            && (contentID?.lowercased().hasPrefix("dvr:recording:") ?? false)
    }
}
