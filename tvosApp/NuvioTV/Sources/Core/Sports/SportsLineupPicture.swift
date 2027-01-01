import Foundation
import SportsCore

/// A channel offered for a game: one provider's own copy.
struct SportsChannelOption: Identifiable, Equatable, Sendable {
    /// Its key is `IPTVFavoritesStore.key(sourceID:channelID:)`, as `SportsSessionMemory` names channels.
    let match: SportsChannelMatch<String>
    let providerName: String
    /// What its guide has at `SportsGame.guideMoment(now:)`.
    let programme: IPTVProgramme?
    /// Exactly this copy, without backups: `LiveTVGlassModel.resolvePlayableChannel(channel)` plays it.
    let channel: IPTVBaseChannel

    var id: String { match.key }
}

/// The channels and the guide at one moment. Cheap to make: it shares the storage of the model it comes from.
struct SportsLineupPicture: Sendable {
    /// What decides which copies may be offered at all.
    struct Access: Equatable, Sendable {
        /// The enabled providers in the order of the provider list.
        var sources: [IPTVSource] = []
        /// Those whose channels are loaded.
        var loadedSourceIDs: Set<UUID> = []
        /// Ids of channels the viewer hid.
        var hiddenChannelIDs: Set<String> = []
        /// Favourite keys of the members of PIN-locked groups; empty while locked ones are shown.
        var lockedGroupKeys: Set<String> = []
    }

    var access = Access()
    var lineup = IPTVPreparedLineup.empty
    var guideByChannel: [String: [IPTVProgramme]] = [:]
    /// Favourite key to guide id.
    var guideOverrides: [String: String] = [:]
    /// Empty while locked ones are shown. They count only for recording, so they are no part of `Access`, which a lookup for
    /// playing depends on.
    var lockedFolders: Set<LiveTVGlassLockedFolder> = []
}

// MARK: - One channel

extension SportsLineupPicture {
    /// Whether the viewer hid the channel, or it is in a PIN-locked group (its own, or that of the row it was merged into) while
    /// locked ones are not shown: the channels `options(for:)` leaves out. A locked folder does not count there either.
    func isHiddenOrInLockedGroup(channelID: String) -> Bool {
        if access.hiddenChannelIDs.contains(channelID) { return true }
        guard !access.lockedGroupKeys.isEmpty, let row = lineup.channel(matchingID: channelID) else { return false }
        return isInLockedGroup(row) || copies(of: row).contains { $0.id == channelID && isInLockedGroup($0) }
    }

    /// `channel` (that of a `SportsChannelOption`) with the other copies of its merged row as backups, in the row's order. Copies
    /// that are hidden, in a locked group or of a provider that is not loaded are left out, as in `options(for:)`.
    func withBackups(_ channel: IPTVBaseChannel) -> IPTVBaseChannel {
        guard let row = lineup.channel(matchingID: channel.id), !isInLockedGroup(row) else { return channel }
        var played = channel
        played.backups = copies(of: row).filter { copy in
            copy.id != channel.id && access.loadedSourceIDs.contains(copy.sourceID)
                && !access.hiddenChannelIDs.contains(copy.id) && !isInLockedGroup(copy)
        }.map(\.asBackup)
        played.memberSourceIDs = Set(played.backups.map(\.sourceID) + [channel.sourceID])
        return played
    }

    /// What the player can change to: `channel` (from `withBackups`) first, then the other rows. The row it comes from is left
    /// out, as its copies are the channel's backups.
    func playerChannels(playing channel: IPTVBaseChannel) -> [IPTVBaseChannel] {
        let rowID = lineup.channel(matchingID: channel.id)?.id
        return [channel] + lineup.baseChannels.filter { $0.id != channel.id && $0.id != rowID }
    }

    /// The player's lock check. For a channel of the game (`gameChannelIDs`) a locked folder does not count, as it was offered in
    /// spite of it; every other channel follows Live TV's own rule.
    static func isLockedInPlayer(
        _ channel: IPTVBaseChannel, gameChannelIDs: Set<String>, picture: () -> SportsLineupPicture,
        isLockedOut: (IPTVBaseChannel) -> Bool
    ) -> Bool {
        guard gameChannelIDs.contains(channel.id) else { return isLockedOut(channel) }
        return picture().isHiddenOrInLockedGroup(channelID: channel.id)
    }

    /// The favourite key for Live TV's Recent, which lists rows: that of the channel's row. A copy's own key would be kept there
    /// but never listed; it is the answer only for a channel that has no row (any more).
    func recentKey(for channel: IPTVBaseChannel) -> String {
        lineup.channel(matchingID: channel.id).flatMap { lineup.favoriteKeys[$0.id] }
            ?? IPTVFavoritesStore.key(sourceID: channel.sourceID, channelID: channel.rawChannelID)
    }

    private func copies(of row: IPTVBaseChannel) -> [Copy] {
        [Copy(row: row, backup: nil)] + row.backups.map { Copy(row: row, backup: $0) }
    }

    /// The viewer locked the whole row.
    private func isInLockedGroup(_ row: IPTVBaseChannel) -> Bool {
        lineup.favoriteKeys[row.id].map(access.lockedGroupKeys.contains) ?? false
    }

    private func isInLockedGroup(_ copy: Copy) -> Bool {
        !access.lockedGroupKeys.isEmpty
            && access.lockedGroupKeys.contains(IPTVFavoritesStore.key(sourceID: copy.sourceID, channelID: copy.rawChannelID))
    }

    /// The copy's own folder is locked, or the row it sits in by the rule of `LiveTVGlassModel.isChannelLockedOut`.
    private func isInLockedFolder(_ copy: Copy) -> Bool {
        guard !lockedFolders.isEmpty else { return false }
        func isLocked(_ folder: String, of sourceID: UUID) -> Bool {
            lockedFolders.contains(LiveTVGlassLockedFolder(sourceID: sourceID.uuidString, folderID: folder))
        }
        let row = copy.row
        return isLocked(copy.group, of: copy.sourceID) || isLocked(row.group, of: row.sourceID)
            || row.memberSourceIDs.contains { isLocked(row.group, of: $0) }
    }
}

// MARK: - The search

extension SportsLineupPicture {
    /// One provider's copy of a row: its main channel, or one of the backups.
    fileprivate struct Copy {
        let row: IPTVBaseChannel
        let backup: IPTVChannelBackup?

        var id: String { backup?.id ?? row.id }
        var sourceID: UUID { backup?.sourceID ?? row.sourceID }
        var rawChannelID: String { backup?.rawChannelID ?? row.rawChannelID }
        var name: String { backup?.name ?? row.name }
        var group: String { backup?.group ?? row.group }
        var guideID: String? { backup == nil ? row.guideID : backup?.guideID }
    }

    /// The channels for a game, the best first. Each provider's copy of a merged channel stands for itself, with its own name
    /// and its own guide. A channel in a locked folder is offered (as on Android), a hidden one is not, nor a row with a
    /// channel of a locked group. Nil when the task was cancelled. Takes a while: not for the main actor.
    func options(for game: SportsGame, providerOrder: [String], homeCity: String, now: Date) -> [SportsChannelOption]? {
        search(
            for: game, in: access.loadedSourceIDs, providerOrder: providerOrder, homeCity: homeCity, now: now,
            leavesOut: { _ in false }, offers: { $0.offeredMatches() }
        )
    }

    /// The channels of `providerIDs` that "Record this game" may record, the best first: those that name the game and have a
    /// programme to record. Stricter than `options(for:)`, as on Android: nothing out of a locked folder.
    func recordingOptions(
        for game: SportsGame, providerIDs: Set<UUID>, providerOrder: [String], homeCity: String, now: Date
    ) -> [SportsChannelOption]? {
        search(
            for: game, in: access.loadedSourceIDs.intersection(providerIDs), providerOrder: providerOrder, homeCity: homeCity,
            now: now, leavesOut: isInLockedFolder, offers: { $0.filter(\.isNamed) }
        )?.filter { $0.programme != nil }
    }

    /// `leavesOut` is asked only for a copy that may show the game; `offers` picks from the ranked ones.
    private func search(
        for game: SportsGame, in sourceIDs: Set<UUID>, providerOrder: [String], homeCity: String, now: Date,
        leavesOut: (Copy) -> Bool, offers: ([SportsChannelMatch<String>]) -> [SportsChannelMatch<String>]
    ) -> [SportsChannelOption]? {
        let terms = SportsSearchTerms(game: game, homeCity: homeCity)
        let moment = game.guideMoment(now: now)
        let guidePrefixes = Dictionary(
            uniqueKeysWithValues: sourceIDs.map { ($0, IPTVPreparedLineup.guidePrefix(for: $0)) }
        )
        var candidates: [SportsChannelCandidate<String>] = []
        var found: [String: (copy: Copy, programme: IPTVProgramme?)] = [:]

        func consider(_ copy: Copy) {
            guard let guidePrefix = guidePrefixes[copy.sourceID], !access.hiddenChannelIDs.contains(copy.id) else { return }
            let programme = programme(of: copy, guidePrefix: guidePrefix, at: moment)
            guard terms.findsChannel(named: copy.name)
                    || terms.findsProgramme(title: programme?.title, subtitle: programme?.subtitle) else { return }
            // A digest, so only for the few that get here.
            let key = IPTVFavoritesStore.key(sourceID: copy.sourceID, channelID: copy.rawChannelID)
            guard !access.lockedGroupKeys.contains(key), found[key] == nil, !leavesOut(copy) else { return }
            found[key] = (copy, programme)
            candidates.append(SportsChannelCandidate(
                key: key, providerID: copy.sourceID.uuidString, channelName: copy.name,
                programmeTitle: programme?.title, programmeSubtitle: programme?.subtitle
            ))
        }

        for (index, row) in lineup.baseChannels.enumerated() {
            if index.isMultiple(of: 256), Task.isCancelled { return nil }
            // The viewer locked the whole row.
            if !access.lockedGroupKeys.isEmpty, let key = lineup.favoriteKeys[row.id], access.lockedGroupKeys.contains(key) { continue }
            consider(Copy(row: row, backup: nil))
            for backup in row.backups { consider(Copy(row: row, backup: backup)) }
        }
        if Task.isCancelled { return nil }
        let ranked = game.rankedChannels(among: candidates, providerOrder: providerOrder, homeCity: homeCity)
        return offers(ranked).compactMap { match in
            guard let (copy, programme) = found[match.key], let guidePrefix = guidePrefixes[copy.sourceID] else { return nil }
            let channel = copy.channel(guidePrefix: guidePrefix)
            return SportsChannelOption(match: match, providerName: channel.sourceName, programme: programme, channel: channel)
        }
    }

    /// As `LiveTVGlassModel.programmes(for:)`, but never from another copy's guide.
    private func programme(of copy: Copy, guidePrefix: String, at moment: Date) -> IPTVProgramme? {
        guard !guideByChannel.isEmpty else { return nil }
        func entries(_ guideID: String?) -> [IPTVProgramme]? {
            guard let guideID, let entries = guideByChannel[guideID], !entries.isEmpty else { return nil }
            return entries
        }
        var chosen: String?
        if copy.backup == nil, !guideOverrides.isEmpty, let key = lineup.favoriteKeys[copy.id] { chosen = guideOverrides[key] }
        let schedule = entries(chosen) ?? entries(copy.ownGuideID(guidePrefix: guidePrefix))
            ?? entries(IPTVPreparedLineup.syntheticNameGuideID(sourceID: copy.sourceID, rawChannelID: copy.rawChannelID))
        return schedule.flatMap { IPTVChannelGuideLookup.currentProgramme(in: $0, at: moment) }
    }
}

fileprivate extension SportsLineupPicture.Copy {
    /// Nil when the merged row borrowed its guide from another provider's copy.
    func ownGuideID(guidePrefix: String) -> String? {
        guideID.flatMap { $0.hasPrefix(guidePrefix) ? $0 : nil }
    }

    /// The main channel of a row becomes a backup when another copy plays.
    var asBackup: IPTVChannelBackup {
        backup ?? IPTVChannelBackup(
            id: row.id,
            sourceID: row.sourceID,
            sourceName: row.sourceName,
            rawChannelID: row.rawChannelID,
            name: row.name,
            streamURL: row.streamURL,
            guideID: ownGuideID(guidePrefix: IPTVPreparedLineup.guidePrefix(for: row.sourceID)),
            logoURL: row.logoURL,
            catchupInfo: row.catchupInfo,
            group: row.group
        )
    }

    func channel(guidePrefix: String) -> IPTVBaseChannel {
        IPTVBaseChannel(
            id: id,
            sourceID: sourceID,
            sourceName: backup?.sourceName ?? row.sourceName,
            rawChannelID: rawChannelID,
            name: name,
            logoURL: backup?.logoURL ?? row.logoURL,
            group: group,
            category: backup?.group ?? row.category,
            guideID: ownGuideID(guidePrefix: guidePrefix),
            brandColorIndex: backup.map { IPTVBaseChannel.colorIndex(for: $0.name) } ?? row.brandColorIndex,
            logoText: String(name.prefix(3)).uppercased(),
            streamURL: backup == nil ? row.streamURL : backup?.streamURL,
            catchupInfo: backup == nil ? row.catchupInfo : backup?.catchupInfo
        )
    }
}
