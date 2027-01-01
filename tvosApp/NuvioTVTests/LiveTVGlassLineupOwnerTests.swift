import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T7: one `LiveTVGlassModel` per profile for Live TV and Sports. Requests stay open until a test answers them.
@MainActor
final class LiveTVGlassLineupOwnerTests: XCTestCase {
    // MARK: Opening Sports first, Live TV first

    func testRefreshReachesBothWhenSportsOpensFirst() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.answer(a, ["One"], age: 3600)
        await waitUntil("Sports' lineup") { w.names(sports) == ["One"] }

        let revision = sports.lineupRevision
        let refresh = Task { await sports.refreshChannelNames(olderThan: 1800) }
        await w.answer(a, ["One", "Two"])
        let renewed = await refresh.value
        XCTAssertTrue(renewed)
        XCTAssertEqual(w.names(sports), ["One", "Two"])
        XCTAssertGreaterThan(sports.lineupRevision, revision)

        let live = w.openLiveTV()
        XCTAssertTrue(live.model === sports)
        live.model.select(.folder(sourceID: a.id, folderID: "News"))
        XCTAssertEqual(live.model.channels.map(\.channel.name), ["One", "Two"])
        XCTAssertEqual(w.asked(a), 2, "Live TV asked for nothing")

        await w.reload(a, ["One", "Two", "Three"])
        await waitUntil("the provider menu's refresh") { live.model.channels.count == 3 }
    }

    func testRefreshReachesBothWhenLiveTVOpensFirst() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let live = w.openLiveTV()
        await w.answer(a, ["One"], age: 3600)
        await waitUntil("Live TV's lineup") { w.names(live.model) == ["One"] }
        live.model.select(.folder(sourceID: a.id, folderID: "News"))

        let sports = w.openSports()
        XCTAssertTrue(sports === live.model)
        await w.reload(a, ["One", "Two"], age: 3600)
        await waitUntil("both") { live.model.channels.count == 2 && w.names(sports).count == 2 }

        live.leave()
        XCTAssertFalse(sports.isActive)
        let refresh = Task { await sports.refreshChannelNames(olderThan: 1800) }
        await w.answer(a, ["One", "Two", "Three"])
        let renewed = await refresh.value
        XCTAssertTrue(renewed)
        await w.reload(a, ["One", "Two", "Three", "Four"])
        await waitUntil("a reload while only Sports reads") { w.names(sports).count == 4 }
        let again = w.openLiveTV()
        XCTAssertEqual(again.model.channels.count, 4)
    }

    func testWithoutSportsEveryScreenGetsItsOwnModel() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let first = w.openLiveTV()
        await w.answer(a, ["One"])
        await waitUntil("lineup") { w.names(first.model) == ["One"] }
        XCTAssertEqual(w.homeNames, ["One"])
        first.leave()
        XCTAssertTrue(first.model.isActive, "as before: the model dies with its screen")
        XCTAssertFalse(w.openLiveTV().model === first.model)
    }

    func testAnOldScreenThatLeavesLateStopsNothing() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let old = w.openLiveTV()
        await w.answer(a, ["One"])
        await waitUntil("lineup") { w.names(old.model) == ["One"] }
        _ = w.openSports()
        let new = w.openLiveTV()
        XCTAssertTrue(new.model === old.model)
        old.leave()
        XCTAssertTrue(new.model.isActive)
        new.leave()
        XCTAssertFalse(new.model.isActive)
    }

    func testSportsAfterAScreenThatIsGoneIsNotLiveTV() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let live = w.openLiveTV()
        await w.answer(a, ["One"])
        await waitUntil("lineup") { w.names(live.model) == ["One"] }
        live.leave()
        let sports = w.openSports()
        XCTAssertTrue(sports === live.model)
        XCTAssertFalse(sports.isActive)
    }

    func testSportsLoadsOnWhenLiveTVLeavesInTheMiddle() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let live = w.openLiveTV()
        await w.waitForRequest(a)
        let sports = w.openSports()
        live.leave()
        await waitUntil("Sports' own request") { w.asked(a) == 2 && w.open(a) == 1 }
        await w.answer(a, ["One"])
        await waitUntil("lineup") { w.names(sports) == ["One"] }
        XCTAssertNil(w.settings.data(forKey: World.homeKey))
    }

    func testAModelSportsLeftGivesWayToLiveTVs() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.answer(a, ["One"])
        await waitUntil("lineup") { w.names(sports) == ["One"] && !sports.isFirstLoadRunning }
        sports.endSportsReading()
        let live = w.openLiveTV()
        XCTAssertFalse(live.model === sports)
        XCTAssertEqual(w.names(live.model), ["One"])
        await w.reload(a, ["One", "Two"])
        await waitUntil("the reload reaches Live TV") { w.names(live.model).count == 2 }
        XCTAssertEqual(w.names(sports), ["One"])
        LiveTVGlassModel.toggleStoredFavorite(key: try XCTUnwrap(live.model.favoriteKeys.values.first), profileID: w.profile.id)
        XCTAssertEqual(live.model.favorites.count, 1)
        XCTAssertTrue(sports.favorites.isEmpty, "it stopped listening")
        XCTAssertTrue(w.openSports() === live.model)
    }

    // MARK: Results that come too late

    func testResultForARemovedOrChangedProviderIsDropped() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A"), b = w.source("B"), c = w.source("C"), d = w.source("D")
        try w.save([a, b, c, d])
        let sports = w.openSports()
        for source in [a, b, c, d] { await w.answer(source, [source.name], age: 3600) }
        await waitUntil("lineup") { w.names(sports) == ["A", "B", "C", "D"] && !sports.isFirstLoadRunning }

        let refresh = Task { await sports.refreshChannelNames(olderThan: 1800) }
        for source in [a, b, c, d] { await w.waitForRequest(source) }
        var changed = a
        changed.playlistURL = "http://192.0.2.9/new.m3u"
        try w.save([changed, c, d])
        await w.waitForRequest(changed)
        // While that load runs, a removed provider's old channels are still in memory.
        try w.save([changed, d])
        await waitUntil("the new list") { sports.sources == [changed, d] }
        await w.answer(a, ["A old"])
        await w.answer(b, ["B old"])
        await w.answer(c, ["C old"])
        await w.answer(d, ["D new"])
        let renewed = await refresh.value
        XCTAssertTrue(renewed, "the provider that stayed")
        XCTAssertEqual(w.names(sports), ["D new"])
        XCTAssertNotEqual(w.storedNames(b), ["B old"])
        XCTAssertNotEqual(w.playlistTime(c), w.lastAnswer(c))
        XCTAssertEqual(sports.loadedSourceIDs, [d.id])
        await w.answer(changed, ["A new"])
        await waitUntil("the changed provider") { w.names(sports) == ["A new", "D new"] }
    }

    func testReloadForAChangedProviderIsNotTaken() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.answer(a, ["One"])
        await waitUntil("lineup") { w.names(sports) == ["One"] }
        var old = a
        old.playlistURL = "http://192.0.2.9/old.m3u"
        await w.reload(old, ["Old"])
        await settle()
        XCTAssertEqual(w.names(sports), ["One"])
    }

    func testProfileChangeOrSwitchOffInTheMiddleWritesNothing() async throws {
        for switchOff in [false, true] {
            for firstLoad in [false, true] {
                let w = try World()
                defer { w.end() }
                let a = w.source("A")
                try w.save([a])
                let sports = w.openSports()
                if !firstLoad {
                    await w.answer(a, ["One"], age: 3600)
                    await waitUntil("lineup") { w.names(sports) == ["One"] && !sports.isFirstLoadRunning }
                }
                let stored = w.playlistTime(a)
                let refresh = Task { firstLoad ? false : await sports.refreshChannelNames(olderThan: 1800) }
                await w.waitForRequest(a)
                if switchOff { w.profile.setSwitch(false) } else { ProfileSettings.setActiveProfile("another-\(w.profile.id)") }
                await w.answer(a, ["One", "Two"])
                let renewed = await refresh.value
                await settle()
                XCTAssertFalse(renewed)
                XCTAssertEqual(w.names(sports), firstLoad ? [] : ["One"])
                XCTAssertEqual(w.cache.entry?.preparedLineup?.baseChannels.map(\.name), firstLoad ? nil : ["One"])
                XCTAssertEqual(w.playlistTime(a), stored)
                XCTAssertFalse(sports.loading)
            }
        }
    }

    func testARebuildThatEndsAfterTheSwitchWentOffWritesNothing() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.answer(a, ["One"], age: 3600)
        await waitUntil("lineup") { w.names(sports) == ["One"] && !sports.isFirstLoadRunning }
        sports.rename(channelID: sports.preparedLineup.baseChannels[0].id, to: "Renamed")
        w.profile.setSwitch(false)
        await settle()
        XCTAssertEqual(w.cache.entry?.preparedLineup?.baseChannels.map(\.name), ["One"])
    }

    // MARK: Arrival steps

    func testAWaitingChannelWaitsForLiveTV() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.answer(a, ["One"])
        await waitUntil("lineup") { w.names(sports) == ["One"] && !sports.isFirstLoadRunning }
        let id = sports.preparedLineup.baseChannels[0].id
        IPTVHomeLiveSnapshotStore.shared.setPendingAutoTuneChannelID(id)
        await w.reload(a, ["One", "Two"])
        await waitUntil("reload") { w.names(sports).count == 2 }
        sports.consumePendingAutoTuneIfNeeded()
        XCTAssertNil(sports.autoTuneChannelID)
        XCTAssertEqual(w.openLiveTV().model.autoTuneChannelID, id)
    }

    func testAWaitingChannelIsNotGivenSportsUnfinishedLineup() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.waitForRequest(a)
        XCTAssertTrue(sports.loading)
        IPTVHomeLiveSnapshotStore.shared.setPendingAutoTuneChannelID("waiting")
        let live = w.openLiveTV()
        XCTAssertTrue(live.model === sports)
        XCTAssertEqual(IPTVHomeLiveSnapshotStore.shared.consumePendingAutoTuneChannelID(), "waiting")
    }

    func testStartOnTheLastChannelWaitsForLiveTV() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.answer(a, ["One", "Two"])
        await waitUntil("lineup") { w.names(sports).count == 2 && !sports.isFirstLoadRunning }
        let two = sports.preparedLineup.baseChannels[1]
        IPTVRecentChannelStore(defaults: w.settings).save(try XCTUnwrap(sports.favoriteKeys[two.id]))
        LiveTVGlassStartLast.shared.request(returnTab: .home)
        sports.consumeStartLastIfReady()
        await w.reload(a, ["One", "Two", "Three"])
        await waitUntil("reload") { w.names(sports).count == 3 }
        XCTAssertNil(sports.startLastPlay)
        XCTAssertEqual(w.openLiveTV().model.startLastPlay?.channel.name, "Two")
    }

    func testOpenLiveTVToWaitsForLiveTV() async throws {
        let w = try World()
        defer { w.end() }
        LiveTVGlassModel.openToHandled = false
        let a = w.source("A")
        try w.save([a])
        w.settings.set(LiveTVGlassOpenTo.last.rawValue, forKey: LiveTVGlassStores.openToKey)
        let folder = LiveTVGlassDestination(kind: .providerCategory, sourceID: a.id.uuidString, id: "News")
        LiveTVGlassDisplayOptions(profileID: w.profile.id)?.setLastDestination(folder)
        let sports = w.openSports()
        await w.answer(a, ["One"])
        await waitUntil("lineup") { w.names(sports) == ["One"] && !sports.isFirstLoadRunning }
        XCTAssertNil(sports.selection)
        XCTAssertFalse(LiveTVGlassModel.openToHandled)
        XCTAssertEqual(w.openLiveTV().model.selection, .folder(sourceID: a.id, folderID: "News"))
        XCTAssertTrue(LiveTVGlassModel.openToHandled)
    }

    // MARK: Favourites, Home's row, "Where I left off"

    func testFavouritesHomeAndLeftOffWaitForLiveTV() async throws {
        for modelDies in [false, true] {
            let w = try World()
            defer { w.end() }
            let a = w.source("A")
            try w.save([a])
            let left = LiveTVGlassDestination(kind: .providerCategory, sourceID: a.id.uuidString, id: "News")
            LiveTVGlassDisplayOptions(profileID: w.profile.id)?.setLastDestination(left)
            let keys = ["One", "Two"].map { IPTVFavoritesStore.key(sourceID: a.id, channelID: World.channelID(a, $0)) }
            let favorites = IPTVFavoritesStore(defaults: w.settings)
            favorites.save(Set(keys))
            favorites.saveOrder(["gone", keys[1]])

            var sports: LiveTVGlassModel? = w.openSports()
            await w.answer(a, ["One", "Two", "Three"])
            await waitUntil("lineup") { w.names(sports!).count == 3 && !sports!.isFirstLoadRunning }
            XCTAssertEqual(Set(sports!.favoriteKeys.values).intersection(keys).count, 2)
            XCTAssertEqual(favorites.loadOrder(), ["gone", keys[1]])
            XCTAssertNil(w.settings.data(forKey: World.homeKey))
            XCTAssertEqual(w.leftOff, left)

            if modelDies {
                sports!.endSportsReading()
                sports = nil
                await waitUntil("the model is gone") { LiveTVGlassModel.current == nil }
            }
            let live = w.openLiveTV()
            XCTAssertEqual(favorites.loadOrder(), [keys[1], keys[0]])
            XCTAssertEqual(w.homeNames, ["One", "Two"])
            XCTAssertEqual(w.leftOff, left)
            XCTAssertFalse(LiveTVGlassModel.takeSkippedForSports(profileID: w.profile.id))
            _ = live
        }
    }

    func testSkippedPartIsTakenOnce() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.answer(a, ["One"])
        await waitUntil("lineup") { w.names(sports) == ["One"] }
        XCTAssertTrue(LiveTVGlassModel.takeSkippedForSports(profileID: w.profile.id))
        XCTAssertFalse(LiveTVGlassModel.takeSkippedForSports(profileID: w.profile.id))
    }

    func testGuideForSportsDoesNotPublishHome() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let now = Date()
        LiveTVGlassModel.fetchGuide = { payload, _, _, _ in
            let id = IPTVPreparedLineup.scopedGuideID(sourceID: payload.source.id, rawGuideID: "one.guide")
            return IPTVGuideBatch(
                programmes: [IPTVProgramme(channelID: id, title: "Match", start: now - 60, end: now + 3600)], failedFeedCount: 0
            )
        }
        let sports = w.openSports()
        await w.answer(a, ["One"], guide: true)
        await waitUntil("guide") { !sports.guideByChannel.isEmpty }
        await settle()
        XCTAssertNil(w.settings.data(forKey: World.homeKey))
        _ = w.openLiveTV()
        XCTAssertEqual(w.homeItems.first?.currentProgrammeTitle, "Match")
    }

    func testAnUnfinishedLineupForSportsNeverStandsForLiveTV() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A"), b = w.source("B")
        try w.save([a, b])
        let sports = w.openSports()
        await w.answer(a, ["One"])
        await waitUntil("half a lineup") { w.names(sports) == ["One"] }
        XCTAssertFalse(sports.answersForLiveTV)
        XCTAssertTrue(sports.isFirstLoadRunning)
        NotificationCenter.default.post(name: LiveTVGlassStores.settingsDataDidChange, object: w.profile.id)
        XCTAssertNil(w.settings.data(forKey: World.homeKey))
        await w.answer(b, ["Two"])
        await waitUntil("the whole lineup") { sports.answersForLiveTV && !sports.isFirstLoadRunning }
        LiveTVGlassModel.toggleStoredFavorite(key: try XCTUnwrap(sports.favoriteKeys.values.first), profileID: w.profile.id)
        XCTAssertEqual(w.homeItems.filter(\.isFavorite).count, 1, "the viewer's own change is published")
    }

    // MARK: Live TV's visit

    func testLiveTVDoesNotWaitForASlowSportsRefresh() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.answer(a, ["One"], age: 3600)
        await waitUntil("lineup") { w.names(sports) == ["One"] && !sports.isFirstLoadRunning }
        let refresh = Task { await sports.refreshChannelNames(olderThan: 1800) }
        await w.waitForRequest(a)
        let live = w.openLiveTV()
        XCTAssertFalse(live.model.loading)
        XCTAssertEqual(w.names(live.model), ["One"])
        let renewed = await refresh.value
        XCTAssertFalse(renewed)
        XCTAssertEqual(w.open(a), 0)
    }

    func testLiveTVDoesNotWaitForSportsFirstLoad() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A"), b = w.source("B")
        try w.save([a, b])
        let sports = w.openSports()
        await w.answer(a, ["One"])
        await w.waitForRequest(b)
        await waitUntil("half a lineup") { w.names(sports) == ["One"] }
        let live = w.openLiveTV()
        await waitUntil("Live TV's own request") { w.asked(b) == 2 && w.open(b) == 1 }
        XCTAssertEqual(w.asked(a), 1, "what is in memory stays")
        await w.answer(b, ["Two"])
        await waitUntil("lineup") { w.names(live.model) == ["One", "Two"] }
        XCTAssertEqual(w.homeNames, ["One", "Two"])
    }

    /// The lineup of the last provider is still being built for Sports: the one on hand is not the whole.
    func testLiveTVDoesNotJudgeByTheLineupBeforeTheLastProvider() async throws {
        let w = try World()
        defer { w.end() }
        LiveTVGlassModel.openToHandled = false
        let a = w.source("A"), b = w.source("B")
        try w.save([a, b])
        w.settings.set(LiveTVGlassOpenTo.last.rawValue, forKey: LiveTVGlassStores.openToKey)
        let folder = LiveTVGlassDestination(kind: .providerCategory, sourceID: b.id.uuidString, id: "News")
        LiveTVGlassDisplayOptions(profileID: w.profile.id)?.setLastDestination(folder)
        let waiting = World.channelID(b, "Channel 7")
        let sports = w.openSports()
        await w.answer(a, ["One"])
        await waitUntil("half a lineup") { w.names(sports) == ["One"] }
        IPTVHomeLiveSnapshotStore.shared.setPendingAutoTuneChannelID(waiting)
        // Enough channels for the build to last.
        await w.answer(b, (0..<4_000).map { "Channel \($0)" })
        while sports.loadingSourceIDs.contains(b.id) { try await Task.sleep(nanoseconds: 200_000) }
        XCTAssertEqual(w.names(sports), ["One"], "the build runs")
        XCTAssertEqual(sports.loadedSourceIDs, [a.id], "not before its channels are in the lineup")
        XCTAssertTrue(sports.isFirstLoadRunning)

        let live = w.openLiveTV()
        XCTAssertNil(live.model.selection)
        XCTAssertFalse(LiveTVGlassModel.openToHandled)
        await waitUntil("the whole lineup") { w.names(live.model).count == 4_001 }
        await waitUntil("Open Live TV to") { live.model.selection == .folder(sourceID: b.id, folderID: "News") }
        XCTAssertEqual(live.model.autoTuneChannelID, waiting)
    }

    func testAdoptionShowsTheRememberedPlace() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let first = w.openLiveTV()
        await w.answer(a, ["One"])
        await waitUntil("lineup") { w.names(first.model) == ["One"] && !first.model.isFirstLoadRunning }
        first.model.select(.folder(sourceID: a.id, folderID: "News"))
        let place = w.leftOff
        XCTAssertEqual(place?.id, "News")
        let sports = w.openSports()
        first.leave()
        // The folder is gone for a while: Live TV's place is not Sports' to judge.
        await w.reload(a, ["One"], group: "Other")
        await waitUntil("reload") { sports.preparedLineup.baseChannels.first?.group == "Other" }
        await w.reload(a, ["One", "Two"])
        await waitUntil("reload") { w.names(sports).count == 2 }
        XCTAssertEqual(w.leftOff, place)

        let adopted = LiveTVGlassModel.forScreen(profileID: w.profile.id, loadedCache: w.cache)
        XCTAssertTrue(adopted === sports)
        XCTAssertNil(adopted.selection)
        XCTAssertTrue(adopted.channels.isEmpty)
        XCTAssertEqual(w.leftOff, place)
        adopted.screenAppeared(UUID())
        adopted.setActive(true)
        XCTAssertEqual(adopted.selection, .folder(sourceID: a.id, folderID: "News"))
        XCTAssertEqual(adopted.channels.count, 2)
    }

    func testAProviderTurnedOffWhileSportsReadsIsGoneInBoth() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        var b = w.source("B")
        try w.save([a, b])
        let sports = w.openSports()
        await w.answer(a, ["One"])
        await w.answer(b, ["Two"])
        await waitUntil("lineup") { w.names(sports) == ["One", "Two"] && !sports.isFirstLoadRunning }
        b.isEnabled = false
        try w.save([a, b])
        await waitUntil("without it") { w.names(sports) == ["One"] }
        XCTAssertEqual(w.names(w.openLiveTV().model), ["One"])
    }

    // MARK: Loading for Sports

    func testAnAddressChangedDuringTheLoadIsLoadedOnceMore() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.waitForRequest(a)
        var changed = a
        changed.playlistURL = "http://192.0.2.9/new.m3u"
        try w.save([changed])
        await waitUntil("the new address") { sports.sources == [changed] }
        await w.answer(a, ["Old"])
        await w.fail(changed)
        await settle()
        XCTAssertEqual(w.asked(changed), 1, "a provider that fails is not asked again and again")
        XCTAssertFalse(sports.loading)
        XCTAssertEqual(w.names(sports), [])
    }

    func testNamesAreAskedForOnceAndNotSoonAfterAFailure() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.answer(a, ["One"], age: 3600)
        await waitUntil("lineup") { w.names(sports) == ["One"] && !sports.isFirstLoadRunning }
        let young = await sports.refreshChannelNames(olderThan: 7200)
        XCTAssertFalse(young)

        let first = Task { await sports.refreshChannelNames(olderThan: 1800) }
        await w.waitForRequest(a)
        let second = Task { await sports.refreshChannelNames(olderThan: 1800) }
        await settle()
        first.cancel()
        let stopped = await first.value
        XCTAssertFalse(stopped, "a cancelled caller stops waiting")
        XCTAssertEqual(w.asked(a), 2)
        await w.answer(a, ["One", "Two"], age: 3600)
        let renewed = await second.value
        XCTAssertTrue(renewed)

        let failing = Task { await sports.refreshChannelNames(olderThan: 1800) }
        await w.fail(a)
        let failed = await failing.value
        XCTAssertFalse(failed)
        await w.expectNoRequest(a, from: sports)
        XCTAssertEqual(w.asked(a), 3)
        XCTAssertEqual(w.names(sports), ["One", "Two"])
    }

    // MARK: The channels of a game, on the real model

    func testLockedHiddenAndTheCopyThatPlays() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A"), b = w.source("B")
        try w.save([a, b])
        let names = ["NFL 01: Dallas Cowboys at Houston Texans", "NFL 01: Dallas Cowboys at Houston Texans 4K"]
        let channels = SportsChannels(profileID: w.profile.id, loadedCache: w.cache)
        channels.open()
        defer { channels.close() }
        let sports = try XCTUnwrap(channels.model)
        await w.answer(a, [names[0]])
        await w.answer(b, [names[1]])
        await waitUntil("lineup") { w.names(sports) == [names[1]] && !sports.isFirstLoadRunning }
        let main = sports.preparedLineup.baseChannels[0]
        let copies = [World.channelID(a, names[0]), World.channelID(b, names[1])]
        func offered() async -> [String] { await channels.lookup(w.game).options.map(\.channel.id) }

        let answer = await channels.lookup(w.game)
        XCTAssertTrue(answer.isComplete)
        XCTAssertEqual(answer.options.map(\.channel.id), copies, "the first provider's copy is a backup in the merged row")
        for (option, source) in zip(answer.options, [a, b]) {
            XCTAssertEqual(option.providerName, source.name)
            let stream = try await sports.resolvePlayableChannel(option.channel)
            XCTAssertEqual(stream?.url, option.channel.streamURL)
            XCTAssertTrue(stream?.url.path.contains(source.id.uuidString) == true)
        }

        sports.setFolderLocked(sourceID: a.id, folderID: "News", true)
        sports.setFolderLocked(sourceID: b.id, folderID: "News", true)
        XCTAssertTrue(sports.listableChannels().isEmpty)
        var ids = await offered()
        XCTAssertEqual(ids, copies, "a locked folder leaves nothing out")
        XCTAssertEqual(Set(sports.sportsPicture.lockedFolders.map(\.sourceID)), [a.id.uuidString, b.id.uuidString])

        let group = try XCTUnwrap(sports.createGroup(name: "Mine"))
        sports.toggleGroupMembership(groupID: group, channelID: main.id)
        XCTAssertTrue(sports.setPin("1234"))
        sports.setGroupLocked(id: group, true)
        ids = await offered()
        XCTAssertEqual(ids, [])
        sports.showLocked()
        ids = await offered()
        XCTAssertEqual(ids, copies)
        XCTAssertEqual(sports.sportsPicture.lockedFolders, [], "shown")
        sports.hideLocked()
        ids = await offered()
        XCTAssertEqual(ids, [])
        sports.deleteGroup(id: group)

        sports.setHidden(true, channelID: main.id)
        ids = await offered()
        XCTAssertEqual(ids, [copies[0]])

        channels.close()
        XCTAssertNil(channels.model)
        XCTAssertFalse(sports.isReadBySports)
    }

    func testTheSwitchOffMakesNoModel() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        w.profile.setSwitch(false)
        let before = LiveTVGlassModel.current
        let channels = SportsChannels(profileID: w.profile.id, loadedCache: w.cache)
        channels.open()
        defer { channels.close() }
        let answer = await channels.lookup(w.game)
        XCTAssertEqual(answer, SportsChannelAnswer())
        XCTAssertNil(channels.model)
        XCTAssertTrue(LiveTVGlassModel.current === before)
        XCTAssertEqual(w.asked(a), 0)
    }

    func testAProviderBeingRefreshedIsLeftAlone() async throws {
        let w = try World()
        defer { w.end() }
        let a = w.source("A")
        try w.save([a])
        let sports = w.openSports()
        await w.answer(a, ["One"], age: 3600)
        await waitUntil("lineup") { w.names(sports) == ["One"] && !sports.isFirstLoadRunning }
        let key = LiveTVGlassProviderLock.Key(profileID: w.profile.id, sourceID: a.id)
        try await LiveTVGlassProviderLock.shared.acquire(key)
        await w.expectNoRequest(a, from: sports)
        LiveTVGlassProviderLock.shared.release(key)
    }
}

// MARK: - A profile with providers that answer when told to

@MainActor private final class World {
    @MainActor struct Screen {
        let id = UUID()
        let model: LiveTVGlassModel
        func leave() { model.screenDisappeared(id) }
    }

    private struct Failure: Error {}

    private struct Request {
        let id: UUID
        let source: IPTVSource
        let answer: CheckedContinuation<IPTVLoadedSourcePayload, Error>
    }

    static let homeKey = "iptv.homeLiveSnapshot.v1"

    let profile = FilmTestProfile()
    let cache = IPTVLiveView.LoadedCache()
    private let savedFetch = LiveTVGlassModel.fetchPayload
    private let savedGuide = LiveTVGlassModel.fetchGuide
    private let savedProfileID = ProfileSettings.activeProfileID
    private var requests: [Request] = []
    private var askedFor: [IPTVSource] = []
    private var screens: [Screen] = []
    /// The last lineup answered for a provider, by address: a load stores it on disk a little later.
    private var answered: [String: IPTVLoadedSourcePayload] = [:]

    init() throws {
        ProfileSettings.setActiveProfile(profile.id)
        LiveTVGlassModel.openToHandled = true
        _ = IPTVHomeLiveSnapshotStore.shared.consumePendingAutoTuneChannelID()
        _ = LiveTVGlassStartLast.shared.takePendingStart()
        LiveTVGlassModel.fetchPayload = { [weak self] source, _ in
            guard let self else { throw Failure() }
            return try await self.fetch(source)
        }
        LiveTVGlassModel.fetchGuide = { _, _, _, _ in IPTVGuideBatch(programmes: [], failedFeedCount: 0) }
    }

    func end() {
        LiveTVGlassModel.current?.endSportsReading()
        for screen in screens { screen.model.setActive(false) }
        for request in requests { request.answer.resume(throwing: CancellationError()) }
        requests = []
        LiveTVGlassModel.fetchPayload = savedFetch
        LiveTVGlassModel.fetchGuide = savedGuide
        _ = LiveTVGlassModel.takeSkippedForSports(profileID: profile.id)
        _ = LiveTVGlassStartLast.shared.takePendingStart()
        _ = IPTVHomeLiveSnapshotStore.shared.consumePendingAutoTuneChannelID()
        IPTVLineupDiskCache.shared.removeProfile(profile.id)
        ProfileSettings.setActiveProfile(savedProfileID)
        profile.remove()
    }

    // MARK: Tabs

    func openSports() -> LiveTVGlassModel {
        let model = LiveTVGlassModel.forSports(profileID: profile.id, loadedCache: cache)
        model.beginSportsReading()
        return model
    }

    func openLiveTV() -> Screen {
        let screen = Screen(model: LiveTVGlassModel.forScreen(profileID: profile.id, loadedCache: cache))
        screen.model.screenAppeared(screen.id)
        screen.model.setActive(true)
        screens.append(screen)
        return screen
    }

    // MARK: Providers

    func source(_ name: String) -> IPTVSource {
        IPTVSource(id: UUID(), name: name, playlistURL: "http://192.0.2.1/\(name).m3u", epgNameMatchingEnabled: false)
    }

    func save(_ sources: [IPTVSource]) throws { try profile.save(sources) }

    let game = SportsGame(
        id: "1", eventID: "1", leagueKey: "football/nfl", title: "Dallas Cowboys at Houston Texans", start: Date(), state: .live,
        competitors: [
            SportsCompetitor(teamID: "6", name: "Dallas Cowboys", shortName: "Cowboys", isHome: false, location: "Dallas"),
            SportsCompetitor(teamID: "34", name: "Houston Texans", shortName: "Texans", isHome: true, location: "Houston"),
        ]
    )

    static func channelID(_ source: IPTVSource, _ name: String) -> String { "\(source.id.uuidString)-\(name)" }

    private func payload(_ source: IPTVSource, _ names: [String], age: TimeInterval, group: String, guide: Bool) -> IPTVLoadedSourcePayload {
        IPTVLoadedSourcePayload(
            source: source,
            loadedAt: Date(timeIntervalSinceNow: -age),
            channels: names.map { name in
                IPTVChannel(
                    id: Self.channelID(source, name), sourceID: source.id.uuidString, name: name,
                    streamURL: URL(string: "http://192.0.2.1/\(source.id.uuidString)/\(name.filter { $0.isLetter || $0.isNumber })")!,
                    guideID: guide ? "\(name.lowercased()).guide" : nil, logoURL: nil, group: group
                )
            },
            stalkerChannels: [],
            addonChannels: [],
            addonHasGuide: false,
            guideURLs: guide ? [URL(string: "http://192.0.2.1/guide.xml")!] : [],
            guideNeedsSameOrigin: false
        )
    }

    private func fetch(_ source: IPTVSource) async throws -> IPTVLoadedSourcePayload {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                askedFor.append(source)
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    requests.append(Request(id: id, source: source, answer: continuation))
                }
            }
        } onCancel: {
            Task { @MainActor in
                if let index = self.requests.firstIndex(where: { $0.id == id }) {
                    self.requests.remove(at: index).answer.resume(throwing: CancellationError())
                }
            }
        }
    }

    func asked(_ source: IPTVSource) -> Int { askedFor.filter { $0 == source }.count }
    func open(_ source: IPTVSource) -> Int { requests.filter { $0.source == source }.count }

    func waitForRequest(_ source: IPTVSource) async {
        await waitUntil("a request to \(source.name)") { self.open(source) > 0 }
    }

    func answer(_ source: IPTVSource, _ names: [String], age: TimeInterval = 0, guide: Bool = false) async {
        await waitForRequest(source)
        guard let index = requests.firstIndex(where: { $0.source == source }) else { return }
        let payload = payload(source, names, age: age, group: "News", guide: guide)
        answered[source.playlistURL] = payload
        requests.remove(at: index).answer.resume(returning: payload)
    }

    func lastAnswer(_ source: IPTVSource) -> Int64? {
        answered[source.playlistURL].map { LiveTVGlassStores.epochMs($0.loadedAt) }
    }

    /// Asks for new names and finds that the provider is left alone.
    func expectNoRequest(_ source: IPTVSource, from sports: LiveTVGlassModel) async {
        let before = asked(source)
        let refresh = Task { await sports.refreshChannelNames(olderThan: 1800) }
        await settle()
        XCTAssertEqual(asked(source), before)
        refresh.cancel()
        let renewed = await refresh.value
        XCTAssertFalse(renewed)
    }

    func fail(_ source: IPTVSource) async {
        await waitForRequest(source)
        guard let index = requests.firstIndex(where: { $0.source == source }) else { return }
        requests.remove(at: index).answer.resume(throwing: Failure())
    }

    /// A result of `LiveTVGlassReloader` without the network: its guide-only run hands over the lineup on disk, and a feed
    /// with no channel to match is not read.
    func reload(_ source: IPTVSource, _ names: [String], age: TimeInterval = 0, group: String = "News") async {
        if let last = answered.removeValue(forKey: source.playlistURL) {
            await waitUntil("\(source.name) on disk") { self.storedNames(source) == last.channels.map(\.name) }
        }
        let payload = payload(source, names, age: age, group: group, guide: false)
        IPTVLineupDiskCache.shared.saveLineup(
            profileID: profile.id, source: source, channels: payload.channels, stalkerChannels: [], addonChannels: [],
            addonHasGuide: false, addonSupportsLimit: false, guideURLs: [URL(string: "http://192.0.2.1/guide.xml")!],
            guideNeedsSameOrigin: false, savedAt: payload.loadedAt
        )
        _ = await LiveTVGlassReloader.shared.run(profileID: profile.id, source: source, mode: .guideOnly)
    }

    // MARK: What is stored and shown

    var settings: UserDefaults { ProfileSettings.store(for: profile.id) }
    var homeItems: [IPTVHomeLiveChannelItem] {
        settings.data(forKey: Self.homeKey).flatMap { try? JSONDecoder().decode([IPTVHomeLiveChannelItem].self, from: $0) } ?? []
    }
    var homeNames: [String] { homeItems.map(\.name) }
    var leftOff: LiveTVGlassDestination? { LiveTVGlassDisplayOptions(profileID: profile.id)?.load().lastDestination }
    func names(_ model: LiveTVGlassModel) -> [String] { model.preparedLineup.baseChannels.map(\.name) }
    func playlistTime(_ source: IPTVSource) -> Int64? {
        LiveTVGlassRefreshStore(profileID: profile.id)?.load()[source.id.uuidString]?.playlistMs
    }
    func storedNames(_ source: IPTVSource) -> [String]? {
        IPTVLineupDiskCache.shared.loadLineup(profileID: profile.id, source: source)?.snapshot.channels.map(\.name)
    }
}
