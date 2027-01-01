import SportsCore
import UIKit

/// Opens a game's channel in the glass player, as Live TV's guide opens one (`LiveTVGlassScreen.playChannel` and `play`). The
/// screen keeps it; `SportsGamePlay` too, for a player that outlives the screen.
@MainActor
final class SportsPlayerHost: SportsPlaybackHost {
    /// The app's: URL, title, request headers, guide.
    typealias Play = (URL, NuvioMeta, [String: String], [IPTVProgramme]) -> Void

    /// The screen renews it before every press.
    var onPlay: Play

    private let profileID: String
    private weak var screenModel: SportsScreenModel?
    /// The lineup of the channel in the player, which keeps it: in Picture in Picture the tab may have let go of its own.
    private weak var playingLineup: LiveTVGlassModel?
    /// The channels offered for the game that is open.
    private var gameChannelIDs: Set<String> = []

    init(profileID: String, screenModel: SportsScreenModel, onPlay: @escaping Play) {
        self.profileID = profileID
        self.screenModel = screenModel
        self.onPlay = onPlay
    }

    private var lineup: LiveTVGlassModel? { screenModel?.channels.model ?? playingLineup }

    var mayOpen: Bool {
        screenModel?.mayOpenPlayer == true
            && UIApplication.shared.applicationState == .active
            && ProfileSettings.activeProfileID == profileID
            && LiveTVGlassSwitch.isOn(profileID: profileID)
            && ProfileSettings.store(for: profileID).bool(forKey: SettingsKey.nativeIPTVEnabled)
    }

    // MARK: - Other streams

    func endOtherStreams(for option: SportsChannelOption) {
        LiveTVGlassMultiviewCorner.shared.endFromCorner()
        LiveTVGlassProbe.current?.stop()
        LiveTVGlassPreview.current?.stop(release: true)
        IPTVLivePreviewHandoffStore.shared.discard()
        IPTVLivePreviewHandoffStore.shared.discardReturn()
        endPictureInPicture(isKept: { $0.meta.id == Self.metaID(option.channel.id) })
    }

    func endPictureInPicture(unless url: URL) {
        endPictureInPicture(isKept: { $0.url == url })
    }

    /// Active or about to start; one that `isKept` stays.
    private func endPictureInPicture(isKept: (ActivePlaybackContext) -> Bool) {
        let manager = PictureInPictureManager.shared
        guard manager.isPictureInPictureActive || manager.isPictureInPictureStarting else { return }
        if let context = manager.activeContext, isKept(context) { return }
        manager.invalidateSession()
    }

    func waitForStops() async {
        await SportsStreamStops.shared.wait(
            guideStop: { LiveTVGlassStreamSettle.lastStopUptime },
            settle: { stop in
                await LiveTVGlassStreamSettle.waitRemainder(
                    since: stop, minimumSeconds: LiveTVGlassStreamSettle.serverCloseSeconds
                )
            }
        )
    }

    // MARK: - The channel

    func resolve(_ option: SportsChannelOption) async throws -> SportsPlayerChannel? {
        guard let lineup else { return nil }
        let channel = lineup.sportsPicture.withBackups(option.channel)
        guard let stream = try await lineup.resolvePlayableChannel(channel) else { return nil }
        return SportsPlayerChannel(stream: stream, name: lineup.displayName(channel)) {
            self.prepare(channel, lineup)
        }
    }

    /// All that belongs to the channel about to open, also when the player goes to the game's next one. Never
    /// `LiveTVGlassPlayerSession.begin`: that would drop the game.
    private func prepare(_ channel: IPTVBaseChannel, _ lineup: LiveTVGlassModel) {
        playingLineup = lineup
        PlaybackDiagnosticsSnapshotStore.shared.setActiveTransportPreference(
            lineup.transportPreference(for: channel.sourceID).rawValue
        )
        IPTVLivePreviewHandoffStore.shared.beginFullscreenSession(channelID: channel.id)
        recordRecent(key: lineup.sportsPicture.recentKey(for: channel))
        configureBridge(channel, lineup)
        LiveTVGlassMultiviewChannelSource.shared.register(model: lineup, profileID: profileID)
    }

    /// As the guide's `configureLivePlaybackBridge`. The closures hold the lineup: `SportsChannels` lets go of it when the tab is
    /// left, and a player in Picture in Picture still needs it. They go when the player ends.
    private func configureBridge(_ channel: IPTVBaseChannel, _ lineup: LiveTVGlassModel) {
        let rows = lineup.preparedLineup.baseChannels
        let favoriteIDs = Set(rows.compactMap { row in
            lineup.favorites.contains(lineup.favoriteKeys[row.id] ?? row.id) ? row.id : nil
        })
        let recentIDs: [String] = lineup.recentChannelKeys.compactMap { key in
            rows.first(where: { lineup.favoriteKeys[$0.id] == key })?.id
        }
        IPTVLivePlaybackBridge.shared.configure(
            channels: lineup.sportsPicture.playerChannels(playing: channel),
            favoriteChannelIDs: favoriteIDs,
            recentChannelIDs: recentIDs,
            currentChannelID: channel.id,
            guideProvider: { lineup.programmes(for: $0) },
            resolveStream: { channel, backupIndex, addonAttempt in
                try await lineup.resolvePlayableChannel(channel, backupIndex: backupIndex, addonAttempt: addonAttempt)
            },
            onChannelTuned: { [profileID] tuned in
                IPTVLivePreviewHandoffStore.shared.beginFullscreenSession(channelID: tuned.id)
                // A backup is recorded by the player, on its first frame.
                guard !LiveTVGlassPlayerSession.shared.defersRecentRecord else { return }
                LiveTVGlassRecents.record(
                    // The other channels of the player are rows themselves.
                    key: tuned.id == channel.id
                        ? lineup.sportsPicture.recentKey(for: tuned)
                        : IPTVFavoritesStore.key(sourceID: tuned.sourceID, channelID: tuned.rawChannelID),
                    profileID: profileID
                )
            }
        )
        LiveTVGlassPlayerSession.shared.setSourceCandidates { lineup.listableChannels() }
        let gameChannelIDs = gameChannelIDs.union([channel.id])
        LiveTVGlassPlayerSession.shared.setChannelLockCheck { checked in
            SportsLineupPicture.isLockedInPlayer(
                checked, gameChannelIDs: gameChannelIDs, picture: { lineup.sportsPicture },
                isLockedOut: { lineup.isChannelLockedOut($0) }
            )
        }
    }

    /// Not by `LiveTVGlassModel.recordRecent`, which finds no key for a copy that is not the main channel of its row.
    private func recordRecent(key: String) {
        LiveTVGlassRecents.record(key: key, profileID: profileID)
    }

    // MARK: - Open

    func open(_ channel: SportsPlayerChannel, option: SportsChannelOption, game: any SportsPlayerQuestion) {
        let stream = channel.stream
        let played = stream.channel
        gameChannelIDs = (game as? SportsGamePlay)?.channelIDs ?? []
        channel.willOpen()
        LiveTVGlassPlayerSession.shared.begin(LiveTVGlassPlayerContext(
            channelID: played.id, channelName: channel.name, logoURL: played.logoURL,
            providerID: played.sourceID, providerName: played.sourceName, channel: played,
            programmes: stream.programmes, channelList: []
        ))
        LiveTVGlassPlayerSession.shared.setGame(game)
        LiveTVGlassLiveTrace.noteOpen(url: stream.url, site: "sports-play", channel: played.name)
        onPlay(stream.url, NuvioMeta(
            id: Self.metaID(played.id), name: channel.name, description: nil, posterUrl: played.logoURL?.absoluteString,
            backgroundUrl: nil, logoUrl: nil,
            imdbId: nil, tmdbId: nil, type: "channel", year: nil, genres: nil,
            rating: nil, releaseInfo: nil, runtime: nil, cast: nil, director: nil,
            writer: nil, certification: nil, country: nil, released: nil
        ), stream.headers, stream.programmes)
    }

    /// As `LiveTVGlassPlayerContext.metaID`.
    private static func metaID(_ channelID: String) -> String { "iptv:\(channelID)" }
}
