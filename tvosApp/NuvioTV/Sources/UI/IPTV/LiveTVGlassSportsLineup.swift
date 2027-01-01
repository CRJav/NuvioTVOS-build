import Foundation

/// 2.6 T7: what Sports reads of the profile's one lineup model.
extension LiveTVGlassModel: SportsLineup {
    var sportsPicture: SportsLineupPicture {
        SportsLineupPicture(
            access: .init(
                sources: sources.filter(\.isEnabled),
                loadedSourceIDs: loadedSourceIDs,
                hiddenChannelIDs: channelPreferences.hiddenChannelKeys,
                lockedGroupKeys: hiddenLockedGroupKeys
            ),
            lineup: preparedLineup,
            guideByChannel: guideByChannel,
            guideOverrides: guideOverrides,
            lockedFolders: hiddenLockedFolders
        )
    }
}

extension SportsChannels {
    convenience init(profileID: String, loadedCache: IPTVLiveView.LoadedCache) {
        self.init(profileID: profileID) { LiveTVGlassModel.forSports(profileID: profileID, loadedCache: loadedCache) }
    }

    /// Plays an option (`resolvePlayableChannel`).
    var model: LiveTVGlassModel? { lineup as? LiveTVGlassModel }
}
