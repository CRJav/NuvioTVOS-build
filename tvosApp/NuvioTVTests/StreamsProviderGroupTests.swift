import XCTest
@testable import NuvioTV

/// 2.5 T8: the Live TV providers' groups in the shared source list. All names are invented.
@MainActor final class StreamsProviderGroupTests: XCTestCase {
    private let filmID = StreamSourceOrder.providerGroupID(UUID())
    private let otherFilmID = StreamSourceOrder.providerGroupID(UUID())
    private let portalID = StreamSourceOrder.portalGroupID

    private func stream(_ url: String, _ description: String = "MKV") -> NuvioStream {
        NuvioStream(url: "http://one.example.com/\(url)", name: "Paper Lanterns", description: description, addonName: "A", filename: "a.mkv")
    }

    private func group(_ id: String, _ urls: String..., loading: Bool = false) -> AddonStreamGroup {
        AddonStreamGroup(addonId: id, displayName: id, streams: urls.map { stream($0) }, isLoading: loading)
    }

    private let subtitle = NuvioSubtitle(url: "http://sub.example.com/1", language: "en", label: nil)

    func testProviderCopiesDoNotEndTheWaitForAddOns() {
        let providers = [group(filmID, "a"), group(portalID, "b")]
        XCTAssertFalse(StreamsRepository.hasGraceTriggeringStream(in: providers))
        XCTAssertTrue(StreamsRepository.hasGraceTriggeringStream(in: [group("addon:a:b", "c")] + providers))
    }

    func testFilmGroupsStandBeforeThePortal() {
        let groups = [group("local.plex", "p"), group("addon:a:b"), group(filmID, "old"), group(portalID, "i")]
        let films = [group(otherFilmID, "x"), group(filmID, "new")]
        let replaced = StreamsRepository.replacingFilmGroups(films, in: groups)
        XCTAssertEqual(replaced.map(\.addonId), ["local.plex", "addon:a:b", otherFilmID, filmID, portalID])
        XCTAssertEqual(replaced[3].streams, films[1].streams)
        XCTAssertEqual(StreamsRepository.replacingFilmGroups([], in: groups).map(\.addonId), ["local.plex", "addon:a:b", portalID])
        XCTAssertEqual(
            StreamsRepository.replacingFilmGroups(films, in: [group("addon:a:b")]).map(\.addonId), ["addon:a:b", otherFilmID, filmID]
        )
    }

    func testDetailsChangeOneDescriptionOnly() {
        var films = group(filmID, "a", "b")
        films.streams[1] = films.streams[1].mergingExternalSubtitles([subtitle])
        let groups = [group("addon:a:b", "b"), films]
        let result = StreamsRepository.applyingFilmLines([filmID: [films.streams[1].id: "MKV · 1080p"]], to: groups)
        XCTAssertEqual(result.map { $0.streams.map(\.id) }, groups.map { $0.streams.map(\.id) })
        XCTAssertEqual(result.map { $0.streams.map(\.description) }, [["MKV"], ["MKV", "MKV · 1080p"]])
        XCTAssertEqual(result[1].streams[1].subtitles, [subtitle])
        XCTAssertEqual(result[1].streams[1].withDescription("MKV"), films.streams[1])
    }

    /// Everything about the provider groups may have changed while the subtitles were merged.
    func testProviderGroupsAreTheCurrentOnesAfterTheSubtitles() {
        let before = [group("local.smb", "s"), group("addon:a:b", "c"), group(filmID, "old"), group(portalID, "i")]
        let now = [group("local.smb", "s"), group("local.plex", "p"), group("addon:a:b", "c"), group(otherFilmID, "new"), group(portalID, "i")]
        let result = StreamsRepository.joiningLateGroups(before, current: now, subtitles: [subtitle], followsFilms: true)
        XCTAssertEqual(result.map(\.addonId), ["local.smb", "local.plex", "addon:a:b", otherFilmID, portalID])
        XCTAssertEqual([1, 3, 4].map { result[$0].streams[0].subtitles }, [[subtitle], [subtitle], [subtitle]])
    }

    func testWithTheSwitchOffLateGroupsJoinAsBefore() {
        let before = [group("local.smb", "s"), group("addon:a:b", "c"), group(portalID, "i")]
        let now = [group("local.smb", "s"), group("local.plex", "p"), group("addon:a:b", "c"), group(portalID, "other")]
        let result = StreamsRepository.joiningLateGroups(before, current: now, subtitles: [subtitle], followsFilms: false)
        XCTAssertEqual(result.map(\.addonId), ["local.smb", "local.plex", "addon:a:b", portalID])
        XCTAssertEqual(result[3].streams, before[2].streams)
    }

    func testAGroupStaysAIOStreamsWhenItIsReplaced() {
        var waiting = group("starting", loading: true)
        waiting.isAIOStreams = true
        let answer = group("addon:x:y", "a")
        XCTAssertTrue(StreamsRepository.replacement(answer, for: waiting).isAIOStreams)
        XCTAssertEqual(StreamsRepository.replacement(answer, for: waiting).addonId, "addon:x:y")
        XCTAssertFalse(StreamsRepository.replacement(answer, for: group("addon:x:y")).isAIOStreams)
    }

    func testAListIsHandedOverWithItsOrigins() {
        let state = StreamsDiscoveryState(groups: [group("addon:a:b", "a"), group("local.plex", "p"), group(filmID, "f")])
        let stamped = state.handedOver(stamped: true)
        XCTAssertEqual(stamped.map(\.id), state.allStreams.map(\.id))
        XCTAssertEqual(stamped.map { $0.origin?.groupID }, ["addon:a:b", "local.plex", filmID])
        XCTAssertEqual(stamped.map(\.isProviderCopy), [false, false, true])
        let plain = state.handedOver(stamped: false)
        XCTAssertEqual(plain, state.allStreams)
        XCTAssertTrue(plain.allSatisfy { $0.origin == nil })
    }
}
