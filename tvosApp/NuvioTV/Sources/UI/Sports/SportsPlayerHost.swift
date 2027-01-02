import SportsCore
import UIKit

/// Opens a game's channel in the glass player, as Live TV's guide opens one (`LiveTVGlassScreen.playChannel` and `play`), and
/// what was found of a finished game as a film. The screen keeps it; `SportsGamePlay` too, for a player that outlives the screen.
@MainActor
final class SportsPlayerHost: SportsPlaybackHost {
    /// The app's: URL, title, request headers, guide.
    typealias Play = (URL, NuvioMeta, [String: String], [IPTVProgramme]) -> Void
    typealias PlayFilm = (SportsFilm) -> Void

    /// The screen renews both before every press.
    var onPlay: Play
    var onPlayFilm: PlayFilm

    private let profileID: String
    private weak var screenModel: SportsScreenModel?
    /// The lineup of the channel in the player, which keeps it: in Picture in Picture the tab may have let go of its own.
    private weak var playingLineup: LiveTVGlassModel?
    /// The channels offered for the game that is open.
    private var gameChannelIDs: Set<String> = []

    init(profileID: String, screenModel: SportsScreenModel, onPlay: @escaping Play, onPlayFilm: @escaping PlayFilm) {
        self.profileID = profileID
        self.screenModel = screenModel
        self.onPlay = onPlay
        self.onPlayFilm = onPlayFilm
        SportsPlayFromStartTrace.shared.log = {
            PlaybackDiagnosticLogStore.shared.append(source: "SportsPlayFromStart", message: $0)
        }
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
        endLiveStreams()
        endPictureInPicture(isKept: { $0.meta.id == Self.metaID(option.channel.id) })
    }

    func endOtherStreams() {
        endLiveStreams()
        endPictureInPicture(isKept: { _ in false })
    }

    private func endLiveStreams() {
        LiveTVGlassMultiviewCorner.shared.endFromCorner()
        LiveTVGlassProbe.current?.stop()
        LiveTVGlassPreview.current?.stop(release: true)
        IPTVLivePreviewHandoffStore.shared.discard()
        IPTVLivePreviewHandoffStore.shared.discardReturn()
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

// MARK: - A finished game

extension SportsPlayerHost {
    /// Nothing here reaches the recording server or the Keychain with the Live TV switch off.
    var endedSources: SportsEndedSources {
        let profileID = profileID
        return SportsEndedSources(
            recordableProviderIDs: {
                guard LiveTVGlassSwitch.isOn(profileID: profileID),
                      let login = LiveTVGlassDvrLoginCenter.shared.login else { return [] }
                // Reads the providers and their stored lineups.
                return await Task.detached(priority: .userInitiated) { () -> Set<String> in
                    let sources = (try? IPTVSourceStore().load(profileID: profileID)) ?? []
                    let ids = LiveTVGlassDvrLoginCenter.recordableProviderIDs(
                        profileID: profileID, sources: sources, login: login
                    )
                    return Set(ids.map(\.uuidString))
                }.value
            },
            recordings: {
                guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return [] }
                let answer = await LiveTVGlassDvrLoginCenter.shared.withClient(profileID: profileID) { await $0.listRecordings() }
                return ((try? answer.get()) ?? []).map { SportsRecording($0) }
            },
            recordingChannelID: { [weak self] channel in
                guard LiveTVGlassSwitch.isOn(profileID: profileID),
                      let source = self?.lineup?.sources.first(where: { $0.id == channel.sourceID }) else { return nil }
                return try? await LiveTVGlassRecordingCenter.shared
                    .resolveChannelId(channel, kind: source.kind, profileID: profileID).get()
            },
            replay: { game in
                // Reads the Keychain.
                let reader = await Task.detached(priority: .userInitiated) { SportsReplayReader(profileID: profileID) }.value
                return try? await reader.replay(of: game)
            }
        )
    }

    func film(for choice: SportsEndedChoice, title: String) async throws -> SportsFilm? {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return nil }
        switch choice {
        case .recording(let recording):
            let playback = try await LiveTVGlassRecordingPlayback.of(
                LiveTVGlassDvrRecording(recording), profileID: profileID
            ).get()
            return .recording(
                recording, title: title, url: playback.url, headers: ["Authorization": playback.authorization]
            )
        case .replay(let replay):
            let profileID = profileID
            // As it is now: it may be off or have another login since the search.
            let source = try await Task.detached(priority: .userInitiated) {
                try IPTVSourceStore().load(profileID: profileID).first { $0.id == replay.sourceID && $0.isEnabled }
            }.value
            guard let source, let credentials = SportsReplayReader.credentials(of: source),
                  let url = IPTVXtreamClient.vodURL(
                      credentials: credentials, streamID: replay.streamID, containerExtension: replay.containerExtension
                  ) else { return nil }
            return .replay(replay, title: title, url: url, headers: [:], places: SportsReplayPlaces(profileID: profileID))
        case .playFromStart(let found):
            // The guide's own title of the game can give the score away; only the times are needed.
            let programme = IPTVProgramme(channelID: found.channel.id, title: "", start: found.start, end: found.end)
            let stream = lineup?.catchupStream(channel: found.channel, programme: programme)
            SportsPlayFromStartTrace.shared.made(
                stream?.url.absoluteString, start: found.start, end: found.end,
                offsetMinutes: lineup?.displaySettings.catchupOffsetMinutes ?? 0,
                days: LiveTVGlassCatchup.archiveDays(found.channel)
            )
            guard let stream else { return nil }
            return .playFromStart(found, title: title, url: stream.url, headers: stream.headers)
        }
    }

    /// Clears what belongs to a live channel, as the guide's `playCatchup`; its preview ended in `endOtherStreams`.
    func open(_ film: SportsFilm) {
        IPTVLivePreviewHandoffStore.shared.discard()
        IPTVLivePreviewHandoffStore.shared.endFullscreenSessionWithoutReturn()
        IPTVLivePreviewHandoffStore.shared.discardReturn(notify: false)
        LiveTVGlassPreview.current?.stop(release: true)
        IPTVLivePlaybackBridge.shared.clear()
        LiveTVGlassPlayerSession.shared.clear()
        SportsPlayFromStartTrace.shared.opened(film.url.absoluteString)
        onPlayFilm(film)
    }
}

private extension SportsRecording {
    /// Leaves its titles behind.
    init(_ recording: LiveTVGlassDvrRecording) {
        let status: Status
        switch recording.status {
        case .completed: status = .completed
        case .recording: status = .recording
        // As on Android, which offers no stopped or interrupted one for a game.
        case .scheduled, .stopped, .interrupted, .unknown: status = .other
        }
        self.init(
            id: recording.id, channelID: recording.channelId,
            start: Date(timeIntervalSince1970: Double(recording.startEpochMs) / 1000),
            end: Date(timeIntervalSince1970: Double(recording.endEpochMs) / 1000),
            status: status, path: recording.playbackPath
        )
    }
}

private extension LiveTVGlassDvrRecording {
    /// For its address alone: `playbackPath` gives a path of its own back unchanged.
    init(_ recording: SportsRecording) {
        self.init(
            id: recording.id, channelId: recording.channelID,
            startEpochMs: Int64(recording.start.timeIntervalSince1970 * 1000),
            endEpochMs: Int64(recording.end.timeIntervalSince1970 * 1000),
            status: recording.status == .recording ? .recording : .completed,
            title: nil, subTitle: nil, description: nil, fileUrl: recording.path
        )
    }
}
