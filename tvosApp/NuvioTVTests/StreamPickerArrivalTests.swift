import XCTest
@testable import NuvioTV

/// What the source list shows as add-ons answer one after another, and where its highlight goes (2.5 T21).
final class StreamPickerArrivalTests: XCTestCase {
    /// The picker without its view: keeps what is shown and where the highlight is between arrivals.
    private struct Picker {
        var sort = StreamSortOption.quality
        var ordersGroups = false
        var viewerMoved = false
        var lastPlayed: String?
        var incomplete: Set<String> = []
        var verdicts: [String: StreamSpeedVerdict] = [:]
        /// A focus id, nil for "All".
        var highlight: String?
        var hadHighlight = false
        private(set) var shown: [StreamPickerArrival.Row] = []
        private var names: [String: String] = [:]

        init(sort: StreamSortOption = .quality, ordersGroups: Bool = false) {
            self.sort = sort
            self.ordersGroups = ordersGroups
        }

        /// The last part of each source's address, cards as "overall" or their resolution.
        var list: [String] { shown.map { names[$0.id] ?? $0.id } }
        var highlighted: String? { highlight.map { names[$0] ?? $0 } }
        var highlightedSource: String? {
            shown.first { $0.id == highlight }.map { String($0.sourceID.split(separator: "/").last ?? "") }
        }

        mutating func moveDown(_ steps: Int = 1) {
            viewerMoved = true
            highlight = shown[(shown.firstIndex { $0.id == highlight } ?? -1) + steps].id
        }

        @discardableResult
        mutating func arrive(_ groups: [AddonStreamGroup], background: Bool = true, flush: Bool = false) -> StreamPickerArrival {
            let stamped = ordersGroups ? StreamSourceOrder.stamped(groups) : groups
            let flat = groups.flatMap(\.streams)
            func usenetOrder(_ streams: [NuvioStream]) -> [NuvioStream] {
                UsenetAvailabilityChecker.ordered(streams, ranks: streams.map {
                    incomplete.contains($0.id) ? UsenetAvailabilityChecker.incompleteRank : UsenetAvailabilityChecker.normalRank
                })
            }
            let ranked = usenetOrder(StreamPickerListBuilder.displayedStreams(
                streams: flat, groups: stamped, selectedAddonId: nil, sortOption: sort, includeDebrid: true,
                includeUnknownCacheStatus: true
            ))
            let streams = !ordersGroups ? ranked : StreamPickerListBuilder.displayedSections(
                streams: flat, groups: stamped, selectedAddonId: nil, sortOption: sort, includeDebrid: true,
                includeUnknownCacheStatus: true
            ).flatMap(usenetOrder)
            let rowIDs = StreamPickerListBuilder.rowFocusIDs(
                for: streams,
                inSourceOrder: StreamPickerListBuilder.sourceStreams(streams: flat, groups: stamped, selectedAddonId: nil)
            )
            let last = lastPlayed.flatMap { StreamPickerListBuilder.firstPlayableIndex(for: $0, in: streams) }
            let layout = StreamPickerArrival.layout(
                streams: StreamPickerListBuilder.promotingPlayableSource(at: last, in: streams),
                rowIDs: StreamPickerListBuilder.promotingRowFocusIDs(at: last, in: rowIDs),
                cards: sort != .recommended ? nil : StreamRecommendationCards(
                    ranked: ranked, verdicts: verdicts, lastPlayedID: last.map { streams[$0].id }
                ),
                lastPlayedRowID: last.map { rowIDs[$0] },
                isIncomplete: { incomplete.contains($0.id) }
            )
            for row in layout {
                names[row.id] = row.isCard ? row.id.replacingOccurrences(of: StreamRecommendationCards.focusPrefix, with: "")
                    : String(row.sourceID.split(separator: "/").last ?? "")
            }
            let arrival = StreamPickerArrival.decide(
                shown: shown, candidate: layout, highlight: highlight, viewerMoved: viewerMoved,
                awaitsFirstHighlight: !hadHighlight && highlight == nil, isBackground: background, allowHold: !flush,
                addonIsLoading: groups.contains(where: \.isLoading)
            )
            shown = arrival.rows
            switch arrival.highlight {
            case .stay: break
            case .all: highlight = nil
            case .row(let id): highlight = id; hadHighlight = true
            }
            return arrival
        }
    }

    // MARK: Fixtures

    private func source(_ key: String, _ name: String, _ addon: String, notPlayable: Bool? = nil) -> NuvioStream {
        NuvioStream(url: "http://one.example.com/\(key)", name: name, description: nil, addonName: addon, notPlayable: notPlayable)
    }

    private func group(_ id: String, _ name: String, _ sources: [(String, String)] = [], loading: Bool = false,
                       error: String? = nil) -> AddonStreamGroup {
        var group = AddonStreamGroup(addonId: id, displayName: name, streams: sources.map { source($0.0, $0.1, name) },
                                     isLoading: loading, error: error)
        group.isAIOStreams = name == "AIOStreams"
        return group
    }

    private func jellyfin(_ sources: [(String, String)] = [("jelly", "Film 1080p")]) -> AddonStreamGroup {
        group("local.jellyfin", "Jellyfin", sources)
    }

    private var portal: AddonStreamGroup {
        group(StreamSourceOrder.portalGroupID, "IPTV Portal", [("tv-1080", "Film 1080p"), ("tv-720", "Film 720p")])
    }

    private func aio(_ sources: [(String, String)] = [], loading: Bool = false, error: String? = nil) -> AddonStreamGroup {
        group("addon:http://aio.example.com", "AIOStreams", sources, loading: loading, error: error)
    }

    private func infoRow(_ addon: String = "AIOStreams") -> NuvioStream {
        source("info", "Results 2160p", addon, notPlayable: true)
    }

    private let best = [("aio-2160", "Film 2160p HDR"), ("aio-2160b", "Film 2160p")]

    private func arrivals(_ last: AddonStreamGroup) -> [AddonStreamGroup] { [last, jellyfin(), portal] }

    // MARK: Arrivals

    func testUntouchedEverythingShowsAndTheFirstPlayableSourceHasTheHighlight() {
        for ordersGroups in [false, true] {
            var picker = Picker(ordersGroups: ordersGroups)
            XCTAssertEqual(picker.arrive([aio(loading: true)]).highlight, .all)
            picker.arrive(arrivals(aio(loading: true)))
            XCTAssertEqual(picker.list, ["jelly", "tv-1080", "tv-720"])
            XCTAssertEqual(picker.highlighted, "jelly")
            let arrival = picker.arrive(arrivals(aio(best)))
            XCTAssertEqual(picker.list, ["aio-2160", "aio-2160b", "jelly", "tv-1080", "tv-720"])
            XCTAssertEqual(picker.highlighted, "aio-2160")
            XCTAssertTrue(arrival.guardsSelect)
            XCTAssertFalse(arrival.holds)
            XCTAssertFalse(picker.arrive(arrivals(aio(best))).guardsSelect)
        }
    }

    func testAfterAMoveTheHeadStaysAndRowsBelowStillCome() {
        for ordersGroups in [false, true] {
            var picker = Picker(ordersGroups: ordersGroups)
            picker.arrive(arrivals(aio(loading: true)))
            picker.moveDown()
            var arrival = picker.arrive(arrivals(aio(best)))
            XCTAssertEqual(picker.list, ["jelly", "tv-1080", "tv-720"])
            XCTAssertEqual(arrival.waitingAbove, 2)
            XCTAssertTrue(arrival.holds)
            XCTAssertFalse(arrival.guardsSelect)
            XCTAssertEqual(arrival.highlight, .stay)

            let later = arrivals(aio(best)) + [group("plugin:one", "Plug", [("plug", "Film 480p")])]
            arrival = picker.arrive(later)
            // The filter hides sources under 720p, so a list of its own (switch on) shows it and the shared one does not.
            XCTAssertEqual(picker.list, ["jelly", "tv-1080", "tv-720"] + (ordersGroups ? ["plug"] : []))
            XCTAssertEqual(arrival.waitingAbove, 2)
            XCTAssertTrue(arrival.holds)

            picker.highlight = nil // On a button.
            arrival = picker.arrive(later, flush: true)
            XCTAssertEqual(Array(picker.list.prefix(5)), ["aio-2160", "aio-2160b", "jelly", "tv-1080", "tv-720"])
            XCTAssertFalse(arrival.holds)
            XCTAssertFalse(arrival.guardsSelect)
        }
    }

    func testAnAddonThatBelongsBelowComesWhileOthersWait() {
        for ordersGroups in [false, true] {
            var picker = Picker(ordersGroups: ordersGroups)
            picker.arrive(arrivals(aio(loading: true)))
            picker.moveDown()
            picker.arrive(arrivals(aio(best)))
            let arrival = picker.arrive(arrivals(aio(best)) + [group("plugin:one", "Plug", [("plug", "Film 720p")])])
            XCTAssertEqual(picker.list, ["jelly", "tv-1080", "tv-720", "plug"])
            XCTAssertEqual(picker.highlighted, "tv-1080")
            XCTAssertEqual(arrival.waitingAbove, 2)
            XCTAssertFalse(arrival.guardsSelect)
        }
    }

    func testRowsOnlyBelowDoNotGuard() {
        var picker = Picker()
        picker.arrive([aio(best), jellyfin()])
        for moved in [false, true] {
            if moved { picker.moveDown() }
            let more = (0...(moved ? 1 : 0)).map { ("low-\($0)", "Film 720p") }
            let arrival = picker.arrive([aio(best), jellyfin(), group("plugin:one", "Plug", more)])
            XCTAssertEqual(picker.list.count, 3 + more.count)
            XCTAssertFalse(arrival.holds)
            XCTAssertFalse(arrival.guardsSelect)
        }
    }

    func testASeenRowThatNowBelongsAboveDoesNotVanish() {
        var picker = Picker(sort: .default)
        let one = group("plugin:one", "One", [("a", "Film 1080p"), ("b", "Film 1080p"), ("c", "Film 1080p")])
        picker.arrive([one])
        picker.moveDown()
        let turned = group("plugin:one", "One", [("c", "Film 1080p"), ("a", "Film 1080p"), ("b", "Film 1080p"), ("d", "Film 1080p")])
        XCTAssertEqual(picker.arrive([turned]).waitingAbove, 1)
        XCTAssertEqual(picker.list, ["a", "b", "c", "d"])
    }

    func testAChosenFilterOrSortIsNeverHeld() {
        var picker = Picker()
        picker.arrive(arrivals(aio(loading: true)))
        picker.moveDown()
        let arrival = picker.arrive(arrivals(aio(best)), background: false)
        XCTAssertFalse(arrival.holds)
        XCTAssertEqual(arrival.highlight, .stay)
        XCTAssertEqual(picker.list.first, "aio-2160")
    }

    func testAnAddonThatFailsChangesNothing() {
        for ordersGroups in [false, true] {
            var picker = Picker(ordersGroups: ordersGroups)
            picker.arrive(arrivals(aio(loading: true)))
            let arrival = picker.arrive(arrivals(aio(error: "No answer")))
            XCTAssertEqual(picker.highlighted, "jelly")
            XCTAssertFalse(arrival.guardsSelect)
        }
    }

    func testDefaultSortKeepsTheAddonOrder() {
        for ordersGroups in [false, true] {
            var picker = Picker(sort: .default, ordersGroups: ordersGroups)
            picker.arrive(arrivals(aio(loading: true)))
            XCTAssertEqual(picker.highlighted, "jelly")
            var moved = picker
            XCTAssertTrue(picker.arrive(arrivals(aio(best))).guardsSelect)
            XCTAssertEqual(picker.highlighted, "aio-2160")
            moved.moveDown()
            XCTAssertEqual(moved.arrive(arrivals(aio(best))).waitingAbove, 2)
            XCTAssertEqual(moved.highlighted, "tv-1080")
        }
    }

    // MARK: Info rows

    func testAnInfoRowDoesNotGetTheHighlightWhileAnotherRowCan() {
        for ordersGroups in [false, true] {
            var info = aio(loading: true)
            info.streams = [infoRow()]
            var picker = Picker(sort: .default, ordersGroups: ordersGroups)
            XCTAssertEqual(picker.arrive([info]).highlight, .all)
            info.streams += [source("aio-1080", "Film 1080p", "AIOStreams")]
            info.isLoading = false
            picker.arrive([info])
            XCTAssertEqual(picker.list, ["info", "aio-1080"])
            XCTAssertEqual(picker.highlighted, "aio-1080")

            info.streams = [infoRow()]
            var alone = Picker(sort: .default, ordersGroups: ordersGroups)
            alone.arrive([info])
            XCTAssertEqual(alone.highlighted, "info")
        }
    }

    func testAnUnavailableSourceCountsAsAnInfoRow() {
        var locked = aio([("locked", "Film 2160p\n🔒 Locked"), ("aio-1080", "Film 1080p")], loading: true)
        XCTAssertNotNil(locked.streams[0].unavailabilityReason)
        var picker = Picker(sort: .default)
        picker.arrive([locked])
        XCTAssertEqual(picker.list, ["locked", "aio-1080"])
        XCTAssertEqual(picker.highlighted, "aio-1080")
        locked.streams.removeLast()
        var alone = Picker(sort: .default)
        XCTAssertEqual(alone.arrive([locked]).highlight, .all)
    }

    // MARK: Nuvio Recommended

    func testABetterOverallPickUnderTheSameCardGuards() {
        for ordersGroups in [false, true] {
            var picker = Picker(sort: .recommended, ordersGroups: ordersGroups)
            picker.arrive(arrivals(aio(loading: true)))
            XCTAssertEqual(picker.highlighted, "overall")
            XCTAssertEqual(picker.highlightedSource, "jelly")
            let arrival = picker.arrive(arrivals(aio(best)))
            XCTAssertEqual(picker.highlighted, "overall")
            XCTAssertEqual(picker.highlightedSource, "aio-2160")
            XCTAssertTrue(arrival.guardsSelect)
        }
    }

    func testTheCardsStayAsShownWhileSomethingWaits() {
        for ordersGroups in [false, true] {
            // On the overall card, then on the first ordinary row (overall, 720p, rows).
            for steps in [0, 2] {
                var picker = Picker(sort: .recommended, ordersGroups: ordersGroups)
                picker.arrive(arrivals(aio(loading: true)))
                XCTAssertEqual(picker.list, ["overall", "720", "jelly", "tv-1080", "tv-720"])
                let cards = Array(picker.shown.prefix(2))
                picker.moveDown(steps)
                let more = arrivals(aio(best)) + [group("plugin:one", "Plug", [("plug", "Film 720p")])]
                let arrival = picker.arrive(more)
                XCTAssertTrue(arrival.holds)
                XCTAssertFalse(arrival.guardsSelect)
                XCTAssertEqual(Array(picker.shown.prefix(2)), cards)
                XCTAssertTrue(picker.list.contains("plug"))
                XCTAssertFalse(picker.list.contains("2160"))
                // On the row, the two new sources wait; the new 1080p card is no new source.
                XCTAssertEqual(arrival.waitingAbove, steps == 0 ? 0 : 2)
                picker.highlight = nil
                picker.arrive(more, flush: true)
                XCTAssertEqual(Array(picker.list.prefix(3)), ["overall", "1080", "720"])
            }
        }
    }

    func testASlowTopSourceGivesTheOverallCardAway() {
        let ranked = [source("a", "Film 2160p", "One"), source("b", "Film 1080p", "One"), infoRow("One")]
        let cards = StreamRecommendationCards(ranked: ranked, verdicts: [ranked[0].id: .slow, ranked[1].id: .ok], lastPlayedID: nil)
        XCTAssertEqual(cards.shown.map(\.focusID), ["recommended::overall", "recommended::2160"])
        XCTAssertEqual(cards.overall?.id, ranked[1].id)
        let played = StreamRecommendationCards(ranked: ranked, verdicts: [:], lastPlayedID: ranked[0].id)
        XCTAssertEqual(played.pick?.id, ranked[0].id)
        XCTAssertEqual(played.shown.map(\.focusID), ["recommended::1080"])
    }

    // MARK: The highlight's start

    func testAKeyTooEarlyDoesNotLeaveTheHighlightOnAll() {
        var picker = Picker()
        picker.arrive([aio(loading: true)])
        picker.viewerMoved = true
        let arrival = picker.arrive(arrivals(aio(loading: true)))
        XCTAssertEqual(picker.highlighted, "jelly")
        XCTAssertTrue(arrival.guardsSelect)
        // He moved, so from here on nothing above him changes.
        XCTAssertTrue(picker.arrive(arrivals(aio(best))).holds)
        XCTAssertEqual(picker.highlighted, "jelly")
    }

    func testRefreshStartsAsANewOpening() {
        var picker = Picker()
        picker.arrive(arrivals(aio(loading: true)))
        picker.moveDown()
        picker.arrive(arrivals(aio(best)))
        // As `performRefresh`: the highlight is on the button, nothing had it yet.
        picker.viewerMoved = false
        picker.hadHighlight = false
        picker.highlight = "filter::refresh"
        XCTAssertEqual(picker.arrive([aio(loading: true)]).highlight, .all)
        picker.highlight = "filter::refresh"
        picker.arrive(arrivals(aio(loading: true)))
        XCTAssertEqual(picker.highlighted, "jelly")
        XCTAssertFalse(picker.arrive(arrivals(aio(best))).holds)
        XCTAssertEqual(picker.highlighted, "aio-2160")
    }

    func testTheLastPlayedSourceArrivingLate() {
        for sort in [StreamSortOption.quality, .recommended] {
            for ordersGroups in [false, true] {
                var picker = Picker(sort: sort, ordersGroups: ordersGroups)
                picker.lastPlayed = "http://one.example.com/aio-2160b"
                picker.arrive(arrivals(aio(loading: true)))
                var moved = picker
                XCTAssertTrue(picker.arrive(arrivals(aio(best))).guardsSelect)
                XCTAssertEqual(picker.highlighted, "aio-2160b")
                XCTAssertEqual(picker.list.first, "aio-2160b")
                moved.moveDown()
                let highlighted = moved.highlighted
                let head = moved.list.prefix(2)
                XCTAssertTrue(moved.arrive(arrivals(aio(best))).holds)
                XCTAssertEqual(moved.list.prefix(2), head)
                XCTAssertEqual(moved.highlighted, highlighted)
                XCTAssertFalse(moved.list.contains("aio-2160b"))
            }
        }
    }

    // MARK: A release found incomplete

    private let releases = [("a", "Film 1080p"), ("b", "Film 1080p"), ("c", "Film 1080p"), ("d", "Film 1080p")]

    func testAnIncompleteReleaseUntouched() {
        var picker = Picker()
        picker.arrive([aio(releases)])
        picker.incomplete = ["http://one.example.com/a"]
        XCTAssertTrue(picker.arrive([aio(releases)]).guardsSelect)
        XCTAssertEqual(picker.list, ["b", "c", "d", "a"])
        XCTAssertEqual(picker.highlighted, "b")
    }

    func testAnIncompleteReleaseUnderTheViewerGivesItsPlaceAway() {
        var picker = Picker()
        picker.arrive([aio(releases)])
        picker.moveDown()
        picker.incomplete = ["http://one.example.com/b"]
        let arrival = picker.arrive([aio(releases)])
        XCTAssertEqual(picker.list, ["a", "c", "d", "b"])
        XCTAssertEqual(picker.highlighted, "c")
        XCTAssertTrue(arrival.guardsSelect)
        XCTAssertFalse(arrival.holds)
    }

    func testAnIncompleteReleaseUnderTheViewerWhileSomethingWaitsAbove() {
        var picker = Picker()
        picker.arrive([aio(releases)])
        picker.moveDown()
        picker.incomplete = ["http://one.example.com/b"]
        let arrival = picker.arrive([aio(releases + best)])
        XCTAssertEqual(picker.list, ["a", "c", "d", "b"])
        XCTAssertEqual(picker.highlighted, "c")
        XCTAssertTrue(arrival.guardsSelect)
        XCTAssertTrue(arrival.holds)
        XCTAssertEqual(arrival.waitingAbove, 2)
    }

    func testAReleaseKnownIncompleteIsHeldLikeAnyOtherRow() {
        let another = [aio(releases), group("plugin:one", "Plug", [("plug", "Film 2160p")])]
        for more in [another, [aio(releases + [("e", "Film 1080p")])]] {
            var picker = Picker()
            picker.incomplete = ["http://one.example.com/d"]
            picker.arrive([aio(releases)])
            picker.moveDown(3)
            XCTAssertEqual(picker.highlighted, "d")
            for _ in 0..<2 {
                let arrival = picker.arrive(more)
                XCTAssertEqual(picker.list, ["a", "b", "c", "d"])
                XCTAssertEqual(arrival.highlight, .stay)
                XCTAssertEqual(arrival.waitingAbove, 1)
                XCTAssertTrue(arrival.holds)
                XCTAssertFalse(arrival.guardsSelect)
            }
        }
    }

    func testAReleaseFoundIncompleteAtTheEndStaysAndIsKnownFromThenOn() {
        var picker = Picker()
        picker.arrive([aio(releases)])
        picker.moveDown(3)
        picker.incomplete = ["http://one.example.com/d"]
        var arrival = picker.arrive([aio(releases)])
        XCTAssertEqual(arrival.highlight, .stay)
        XCTAssertFalse(arrival.holds)
        XCTAssertFalse(arrival.guardsSelect)
        arrival = picker.arrive([aio(releases), group("plugin:one", "Plug", [("plug", "Film 2160p")])])
        XCTAssertEqual(picker.list, ["a", "b", "c", "d"])
        XCTAssertEqual(arrival.highlight, .stay)
        XCTAssertEqual(arrival.waitingAbove, 1)
        XCTAssertFalse(arrival.guardsSelect)
    }

    func testAReleaseFoundIncompleteAtTheEndWhileSomethingWaitsAboveStays() {
        // The last row of the list, and the last of its add-on with another add-on's rows below.
        for below in [[], [group("plugin:one", "Plug", [("low", "Film 480p")])]] {
            var picker = Picker()
            picker.arrive([aio(releases)] + below)
            picker.moveDown(3)
            XCTAssertEqual(picker.highlighted, "d")
            let more = [aio(releases + best)] + below
            picker.arrive(more)
            let list = picker.list
            picker.incomplete = ["http://one.example.com/d"]
            let arrival = picker.arrive(more)
            XCTAssertEqual(picker.list, list)
            XCTAssertEqual(picker.highlighted, "d")
            XCTAssertTrue(arrival.holds)
            XCTAssertEqual(arrival.waitingAbove, 2)
            XCTAssertFalse(arrival.guardsSelect)
        }
    }

    func testAReleaseFoundIncompleteInTheHeldPartIsKnownWhenTheViewerGetsThere() {
        var picker = Picker()
        picker.arrive([aio(releases)])
        picker.moveDown(3)
        let more = [aio(releases + best)]
        picker.arrive(more)
        picker.incomplete = ["http://one.example.com/b"]
        picker.arrive(more)
        XCTAssertEqual(picker.list, ["a", "b", "c", "d"])
        picker.highlight = picker.shown[1].id
        let arrival = picker.arrive(more)
        XCTAssertEqual(arrival.highlight, .stay)
        XCTAssertEqual(picker.list.prefix(2), ["a", "b"])
        XCTAssertTrue(arrival.holds)
    }

    // MARK: Whose move it is

    func testOnlyAMoveFromAnItemOnScreenIsTheViewers() {
        func moves(from held: String?, to new: String, claimed: String? = nil, onScreen: Bool = true) -> Bool {
            StreamPickerArrival.isViewerMove(from: held, to: new, claimed: claimed, heldIsOnScreen: onScreen)
        }
        XCTAssertTrue(moves(from: "a", to: "b"))
        XCTAssertFalse(moves(from: "a", to: "a"))
        XCTAssertFalse(moves(from: "b", to: "a", claimed: "b"))
        XCTAssertFalse(moves(from: "a", to: "b", onScreen: false))
        XCTAssertFalse(moves(from: nil, to: "a"))
    }

    @MainActor
    func testMenuIsNoMove() {
        let count = LiveTVGlassEntryKeys.count
        let moves = LiveTVGlassEntryKeys.moves
        LiveTVGlassEntryKeys.noteKeyDown([.menu])
        XCTAssertEqual(LiveTVGlassEntryKeys.count, count + 1)
        XCTAssertEqual(LiveTVGlassEntryKeys.moves, moves)
        LiveTVGlassEntryKeys.noteKeyDown([.downArrow])
        LiveTVGlassEntryKeys.noteKeyDown([.pageUp])
        XCTAssertEqual(LiveTVGlassEntryKeys.count, count + 3)
        XCTAssertEqual(LiveTVGlassEntryKeys.moves, moves + 2)
    }

    // MARK: Automatic play

    func testAutomaticPlayKeepsItsOrder() {
        func order(_ sort: StreamSortOption, copiesLast: Bool) -> [String] {
            StreamPickerListBuilder.automaticStreams(
                streams: arrivals(aio(best)).flatMap(\.streams), groups: arrivals(aio(best)), sortOption: sort,
                includeDebrid: false, cachedOnly: false, preserveAddonStreams: false, providerCopiesLast: copiesLast
            ).map { String($0.id.split(separator: "/").last ?? "") }
        }
        for copiesLast in [false, true] {
            XCTAssertEqual(order(.quality, copiesLast: copiesLast), ["aio-2160", "aio-2160b", "jelly", "tv-1080", "tv-720"])
            XCTAssertEqual(order(.default, copiesLast: copiesLast), ["aio-2160", "aio-2160b", "jelly", "tv-1080", "tv-720"])
        }
    }
}
