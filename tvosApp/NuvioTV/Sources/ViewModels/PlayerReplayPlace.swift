import Foundation

/// Where a replay opened from Sports was left: an untracked film whose place only Sports keeps, by `SportsFilm.placeKey`.
enum PlayerReplayPlace {
    /// Nil when there is nothing to note. The end is passed on: the store forgets a finished replay itself.
    static func time(
        seekCheckpoint: PlayerTime?,
        lastStable: PlayerTime?,
        isSaveSuspended: Bool,
        isReplacementStream: Bool,
        isResumeDone: Bool
    ) -> PlayerTime? {
        guard !isSaveSuspended, !isReplacementStream, isResumeDone, let time = seekCheckpoint ?? lastStable,
              time.current.isFinite, time.duration.isFinite, time.current > 0, time.duration > 0 else { return nil }
        return PlayerTime(current: min(time.current, time.duration), duration: time.duration)
    }

    /// In the profile the replay was opened in, which may no longer be the active one.
    static func note(_ key: String, at time: PlayerTime, profileID: String?) {
        guard let profileID, !profileID.isEmpty, LiveTVGlassSwitch.isOn(profileID: profileID) else { return }
        SportsReplayPlaces(profileID: profileID)?
            .note(key, position: time.current, duration: time.duration, now: Date())
    }
}
