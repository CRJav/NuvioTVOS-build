import XCTest
@testable import NuvioTV

/// The order of the source list, its buttons, the player's list and automatic play with "Nuvio Home Live TV" on (2.5 T8).
final class StreamSourceOrderTests: XCTestCase {
    private let target = StreamEpisodeTarget(season: 1, episode: 2)
    private let providerA = StreamSourceOrder.providerGroupID(UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!)
    private let providerB = StreamSourceOrder.providerGroupID(UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!)

    // MARK: Fixtures

    private func source(_ key: String, _ name: String, group: String? = nil, notPlayable: Bool? = nil) -> NuvioStream {
        NuvioStream(url: "http://one.example.com/\(key)", name: name, description: nil, addonName: nil,
                    bingeGroup: group, notPlayable: notPlayable)
    }

    private func group(_ id: String, _ name: String, _ sources: [NuvioStream] = [], loading: Bool = false,
                       error: String? = nil, aio: Bool = false) -> AddonStreamGroup {
        let named = sources.map {
            NuvioStream(url: $0.url, name: $0.name, description: nil, addonName: name,
                        bingeGroup: $0.bingeGroup, notPlayable: $0.notPlayable)
        }
        var group = AddonStreamGroup(addonId: id, displayName: name, streams: named, isLoading: loading, error: error)
        group.isAIOStreams = aio
        return group
    }

    private func addon(_ name: String, _ sources: [NuvioStream] = [], loading: Bool = false, error: String? = nil) -> AddonStreamGroup {
        group("addon:http://\(name.lowercased()).example.com", name, sources, loading: loading, error: error)
    }

    /// Every kind of group, in an order the list must not keep. The best source is in the last group.
    private var filmGroups: [AddonStreamGroup] {
        [
            group("plugin:one", "Plug", [source("plug", "Film 2160p")]),
            addon("One", [source("one-720", "Film 720p"), source("one-1080", "Film 1080p")]),
            group(StreamSourceOrder.portalGroupID, "IPTV Portal", [source("portal-720", "B 720p"), source("portal-1080", "A 1080p")]),
            group(providerA, "IPTV · A", [source("a-720", "Z 720p"), source("a-2160", "A 2160p"), source("a-1080", "M 1080p")]),
            group(providerB, "IPTV · B", [source("b-1080", "Z 1080p"), source("b-2160", "A 2160p")]),
            group("local.plex", "Plex", [source("plex", "Film 1080p")]),
            group("local.emby", "Emby", [source("emby", "Film 1080p")]),
            group("local.jellyfin", "Jellyfin", [source("jellyfin", "Film 1080p")]),
            group("local.smb", "Shares", [source("smb", "Film 1080p")]),
            group("local.downloads", "Downloads", [source("downloads", "Film 1080p")]),
            group("addon:http://two.example.com", "Two", [source("aio-1080", "Film 1080p"), source("aio-720", "Film 720p")], aio: true),
            addon("Three", [source("three-2160", "Film 2160p Remux")])
        ]
    }

    private func list(_ groups: [AddonStreamGroup], button: String? = nil, sort: StreamSortOption = .quality,
                      target: StreamEpisodeTarget? = nil, preserve: Bool = false) -> [NuvioStream] {
        StreamPickerListBuilder.displayedStreams(
            streams: groups.flatMap(\.streams), groups: groups, selectedAddonId: button, sortOption: sort,
            includeDebrid: false, preserveAddonStreams: preserve, includeUnknownCacheStatus: true,
            episodeTarget: target, ordersGroups: true
        )
    }

    /// The player's: no groups, only the stamped sources in the repository's order.
    private func playerList(_ groups: [AddonStreamGroup], sort: StreamSortOption = .quality,
                            target: StreamEpisodeTarget? = nil) -> [NuvioStream] {
        StreamPickerListBuilder.displayedStreams(
            streams: StreamSourceOrder.stamped(groups).flatMap(\.streams), groups: [], selectedAddonId: nil,
            sortOption: sort, includeDebrid: false, includeUnknownCacheStatus: true,
            episodeTarget: target, ordersGroups: true
        )
    }

    private func automatic(_ groups: [AddonStreamGroup], flat: Bool = false, sort: StreamSortOption = .quality,
                           target: StreamEpisodeTarget? = nil, tags: StreamQualityTags? = nil) -> [NuvioStream] {
        StreamPickerListBuilder.automaticStreams(
            streams: (flat ? StreamSourceOrder.stamped(groups) : groups).flatMap(\.streams), groups: flat ? [] : groups,
            sortOption: sort, includeDebrid: false, cachedOnly: false, preserveAddonStreams: false,
            episodeTarget: target, preferredTags: tags, providerCopiesLast: !flat
        )
    }

    private func keys(_ streams: [NuvioStream]) -> [String] {
        streams.map { String($0.id.dropFirst("http://one.example.com/".count)) }
    }

    private func names(_ groups: [AddonStreamGroup]) -> [String] {
        StreamSourceOrder.ordered(groups).map(\.displayName)
    }

    // MARK: The list

    func testFilmKeepsGroupsApartWithEverySort() {
        let libraries = ["downloads", "smb", "jellyfin", "emby", "plex"]
        let films = ["a-720", "a-2160", "a-1080", "b-1080", "b-2160"]
        for sort in StreamSortOption.allCases {
            let sorts = sort != .default && sort != .size && sort != .name
            let portal = sorts || sort == .name ? ["portal-1080", "portal-720"] : ["portal-720", "portal-1080"]
            let one = sorts || sort == .name ? ["one-1080", "one-720"] : ["one-720", "one-1080"]
            XCTAssertEqual(keys(list(filmGroups, sort: sort)),
                           ["aio-1080", "aio-720"] + libraries + films + portal + ["plug"] + one + ["three-2160"],
                           sort.rawValue)
        }
    }

    func testEpisodeKeepsGroupsApartAndEveryWrongEpisodeLast() {
        let groups = [
            addon("One", [source("one-wrong", "Show S01E05 2160p"), source("one-right", "Show S01E02 720p"),
                          source("one-unknown", "Show 2160p")]),
            group("local.jellyfin", "Jellyfin", [source("own", "Show S01E09 1080p")]),
            addon("Two", [source("two-wrong", "Show S01E03 2160p"), source("two-right", "Show S01E02 1080p")])
        ]
        for sort in StreamSortOption.allCases {
            XCTAssertEqual(keys(list(groups, sort: sort, target: target)),
                           ["one-right", "one-unknown", "own", "two-right", "one-wrong", "two-wrong"], sort.rawValue)
            XCTAssertEqual(playerList(groups, sort: sort, target: target), list(groups, sort: sort, target: target), sort.rawValue)
        }
        // "Preserve add-on order": right and unnamed episodes stay as the add-on sent them.
        XCTAssertEqual(keys(list(groups, sort: .default, target: target, preserve: true)),
                       ["one-right", "one-unknown", "own", "two-right", "one-wrong", "two-wrong"])
    }

    func testInfoRowStaysInItsGroup() {
        let groups = [
            addon("One", [source("one", "Film 720p")]),
            addon("Two", [source("info", "Two needs a new key", notPlayable: true), source("two", "Film 2160p")])
        ]
        for sort in StreamSortOption.allCases {
            XCTAssertEqual(keys(list(groups, sort: sort)), ["one", "info", "two"], sort.rawValue)
        }
    }

    // MARK: AIOStreams' place

    func testAIOStreamsIsKnownByIDOrNameNeverByAddress() {
        XCTAssertTrue(StreamSourceOrder.isAIOStreams(manifestID: "com.example.AIOStreams.one", manifestName: "Movies"))
        XCTAssertTrue(StreamSourceOrder.isAIOStreams(manifestID: "one", manifestName: "My aiostreams"))
        XCTAssertFalse(StreamSourceOrder.isAIOStreams(manifestID: "one", manifestName: nil))
        let address = group("addon:http://aiostreams.example.com", "One")
        XCTAssertEqual(StreamSourceOrder.kind(of: address), .addon)
    }

    func testAIOStreamsLeadsWhileStartingAndAfterFailing() {
        let one = addon("One", [source("one", "Film 1080p")])
        let downloads = group("local.downloads", "Downloads", [source("downloads", "Film 1080p")])
        for aio in [group("addon:http://x.example.com", "Movies", loading: true, aio: true),
                    group("addon:http://x.example.com", "Movies", error: "Failed", aio: true),
                    group("addon:http://x.example.com", "Movies", aio: true)] {
            XCTAssertEqual(names([one, downloads, aio]), ["Movies", "Downloads", "One"])
            XCTAssertEqual(keys(list([one, downloads, aio])), ["downloads", "one"])
        }
    }

    func testFirstAddonLeadsWithoutAIOStreamsAndAPluginNeverDoes() {
        let plugin = group("plugin:one", "Plug", [source("plug", "Film 2160p")])
        let downloads = group("local.downloads", "Downloads", [source("downloads", "Film 1080p")])
        for one in [addon("One", [source("one", "Film 1080p")]), addon("One"), addon("One", error: "Failed")] {
            let groups = [plugin, downloads, one, addon("Two", [source("two", "Film 1080p")])]
            XCTAssertEqual(names(groups), ["One", "Downloads", "Plug", "Two"])
            XCTAssertEqual(keys(list(groups)), (one.streams.isEmpty ? [] : ["one"]) + ["downloads", "plug", "two"])
        }
        XCTAssertEqual(names([plugin, downloads]), ["Downloads", "Plug"])
    }

    // MARK: Providers, buttons and the player

    func testProviderFilmsKeepTheirOrderUnderTheirButton() {
        for sort in StreamSortOption.allCases {
            XCTAssertEqual(keys(list(filmGroups, button: providerA, sort: sort)), ["a-720", "a-2160", "a-1080"], sort.rawValue)
            XCTAssertEqual(keys(list(filmGroups, button: providerB, sort: sort)), ["b-1080", "b-2160"], sort.rawValue)
        }
        XCTAssertEqual(keys(list(filmGroups, button: StreamSourceOrder.portalGroupID)), ["portal-1080", "portal-720"])
        XCTAssertEqual(keys(list(filmGroups, button: "addon:http://one.example.com")), ["one-1080", "one-720"])
    }

    func testEveryProviderCopyIsShown() {
        let copies = [group(providerA, "IPTV · A", [source("a-4k", "Film 4K"), source("a-plain", "Film"), source("a-sd", "Film 480p")])]
        for sort in StreamSortOption.allCases {
            XCTAssertEqual(keys(list(copies, sort: sort)), ["a-4k", "a-plain", "a-sd"], sort.rawValue)
            XCTAssertEqual(keys(list(copies, button: providerA, sort: sort)), ["a-4k", "a-plain", "a-sd"], sort.rawValue)
            XCTAssertEqual(keys(automatic(copies, sort: sort)), ["a-4k", "a-plain", "a-sd"], sort.rawValue)
        }
    }

    func testButtonsStandInTheOrderOfTheList() {
        var shown: [String] = []
        for name in list(filmGroups).compactMap(\.addonName) where shown.last != name { shown.append(name) }
        XCTAssertEqual(shown, names(filmGroups))
    }

    func testPlayerListEqualsDetailsList() {
        var leadIsEmpty = filmGroups.filter { !$0.isAIOStreams }
        leadIsEmpty[1].streams = []
        for groups in [filmGroups, leadIsEmpty] {
            for sort in StreamSortOption.allCases {
                XCTAssertEqual(playerList(groups, sort: sort), list(groups, sort: sort), sort.rawValue)
            }
        }
    }

    func testRowIDsResolveAndSectionsHoldTheList() {
        let stamped = StreamSourceOrder.stamped(filmGroups)
        let shown = list(stamped)
        let ids = StreamPickerListBuilder.rowFocusIDs(for: shown, inSourceOrder: stamped.flatMap(\.streams))
        XCTAssertFalse(ids.contains { $0.contains("unmatched") })
        XCTAssertEqual(Set(ids).count, shown.count)
        // A wrong episode is a part of its own, so nothing can swap it with a right one.
        let parts = StreamPickerListBuilder.displayedSections(
            streams: [], groups: [addon("One", [source("wrong", "Show S01E05 1080p"), source("right", "Show S01E02 1080p")])],
            selectedAddonId: nil, sortOption: .quality, includeDebrid: false, episodeTarget: target
        )
        XCTAssertEqual(parts.map(keys), [["right"], ["wrong"]])
    }

    func testSwitchOffIsUnchanged() {
        let streams = filmGroups.flatMap(\.streams)
        for sort in StreamSortOption.allCases {
            let today = StreamPickerListBuilder.displayedStreams(
                streams: streams, groups: filmGroups, selectedAddonId: nil, sortOption: sort, includeDebrid: false)
            let off = StreamPickerListBuilder.displayedStreams(
                streams: streams, groups: filmGroups, selectedAddonId: nil, sortOption: sort, includeDebrid: false,
                ordersGroups: false)
            XCTAssertEqual(off, today)
            XCTAssertTrue(today.allSatisfy { $0.origin == nil })
            // Sorted over all groups, in the order the groups came in.
            XCTAssertEqual(today, StreamPickerListBuilder.sorted(streams, by: sort))
            let automatic = StreamPickerListBuilder.automaticStreams(
                streams: streams, groups: filmGroups, sortOption: sort, includeDebrid: false, cachedOnly: false,
                preserveAddonStreams: false)
            XCTAssertEqual(automatic, today)
        }
    }

    // MARK: Automatic play

    private var copyBesideAddon: [AddonStreamGroup] {
        [
            group(providerA, "IPTV · A", [source("a-1080", "Film 1080p", group: "best"), source("a-2160", "Film 2160p", group: "best")]),
            group(StreamSourceOrder.portalGroupID, "IPTV Portal", [source("portal-720", "Film 720p"), source("portal-2160", "Film 2160p")]),
            addon("One", [source("one-720", "Film 720p"), source("one-1080", "Film 1080p")])
        ]
    }

    func testAutomaticTakesProviderCopiesLast() {
        let expected = ["one-1080", "one-720", "a-1080", "a-2160", "portal-2160", "portal-720"]
        var tags = StreamQualityTags()
        tags.bingeGroup = "best"
        for flat in [false, true] {
            XCTAssertEqual(keys(automatic(copyBesideAddon, flat: flat)), expected)
            // The release group played last lifts no provider copy over another source.
            XCTAssertEqual(keys(automatic(copyBesideAddon, flat: flat, tags: tags)), expected)
            XCTAssertEqual(keys(UsenetEngineManager.usenetFirst(automatic(copyBesideAddon, flat: flat))), expected)
        }
    }

    func testAutomaticStillLiftsTheLastReleaseGroupAmongOtherSources() {
        var groups = copyBesideAddon
        groups[2] = addon("One", [source("lifted-720", "Film 720p", group: "best"), source("one-1080", "Film 1080p")])
        var tags = StreamQualityTags()
        tags.bingeGroup = "best"
        XCTAssertEqual(keys(automatic(groups, tags: tags)).prefix(3), ["lifted-720", "one-1080", "a-1080"])
    }

    func testAutomaticKeepsAWeakSourceAheadOfAGoodCopy() {
        let groups = [copyBesideAddon[0], addon("One", [source("one-480", "Film 480p")])]
        for flat in [false, true] {
            XCTAssertEqual(keys(automatic(groups, flat: flat)), ["one-480", "a-1080", "a-2160"])
        }
    }

    func testAutomaticTakesProviderCopiesWhenNothingElseIsThere() {
        for flat in [false, true] {
            XCTAssertEqual(keys(automatic([copyBesideAddon[0], addon("One")], flat: flat)), ["a-1080", "a-2160"])
            XCTAssertEqual(keys(automatic([group(providerA, "IPTV · A", [source("a", "Film")])], flat: flat)), ["a"])
        }
    }

    func testProviderCopyNeverEndsTheWaitForAddons() {
        func matches(_ stream: NuvioStream) -> Bool {
            ContentView.streamMatchesPreferredBingeGroup(
                stream, preferredBingeGroup: "best", episodeTarget: nil, includeDebridOrTorrent: false, cachedOnly: false)
        }
        let copy = StreamSourceOrder.stamped(copyBesideAddon)[0].streams[0]
        XCTAssertTrue(copy.isProviderCopy)
        XCTAssertFalse(matches(copy))
        XCTAssertTrue(matches(source("one", "Film 1080p", group: "best")))
    }
}
