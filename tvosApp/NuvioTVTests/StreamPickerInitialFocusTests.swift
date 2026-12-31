import XCTest
@testable import NuvioTV

final class StreamPickerInitialFocusTests: XCTestCase {
    // MARK: - Anchor stability & click guard

    func testAnchorChangeAppliesImmediatelyWithoutAnchorOrWhenRemoved() {
        XCTAssertEqual(
            StreamPickerListBuilder.anchorChange(from: ["a", "b"], to: ["x", "a", "b"], anchorID: nil),
            .applyImmediately
        )
        XCTAssertEqual(
            StreamPickerListBuilder.anchorChange(from: ["a", "b"], to: ["x", "a", "b"], anchorID: "missing"),
            .applyImmediately
        )
        XCTAssertEqual(
            StreamPickerListBuilder.anchorChange(from: ["a", "b"], to: ["a", "c"], anchorID: "b"),
            .applyImmediately
        )
    }

    func testAnchorChangeAllowsUpdatesStrictlyBelowAnchor() {
        XCTAssertEqual(
            StreamPickerListBuilder.anchorChange(from: ["a", "b", "c"], to: ["a", "b", "d", "c", "e"], anchorID: "b"),
            .changedBelowAnchorOnly
        )
        XCTAssertEqual(
            StreamPickerListBuilder.anchorChange(from: ["a", "b"], to: ["a", "b"], anchorID: "b"),
            .changedBelowAnchorOnly
        )
    }

    func testAnchorChangeDetectsLateInsertionsAboveAnchor() {
        XCTAssertEqual(
            StreamPickerListBuilder.anchorChange(from: ["b1", "b2", "b3"], to: ["a1", "a2", "b1", "b2", "b3"], anchorID: "b2"),
            .changedAboveAnchor(newRowsAboveCount: 2)
        )
    }

    func testAnchorChangeDetectsPromotedLastPlayedRowAboveAnchor() {
        XCTAssertEqual(
            StreamPickerListBuilder.anchorChange(from: ["a", "b", "c"], to: ["r", "a", "b", "c"], anchorID: "b"),
            .changedAboveAnchor(newRowsAboveCount: 1)
        )
    }

    func testAnchorChangeDetectsRemovalOrReorderAboveAnchor() {
        XCTAssertEqual(
            StreamPickerListBuilder.anchorChange(from: ["a", "b", "c"], to: ["b", "c", "a"], anchorID: "b"),
            .changedAboveAnchor(newRowsAboveCount: 0)
        )
        XCTAssertEqual(
            StreamPickerListBuilder.anchorChange(from: ["a", "b"], to: ["x", "b"], anchorID: "b"),
            .changedAboveAnchor(newRowsAboveCount: 1)
        )
    }

    func testIsBackgroundListUpdateMatchesOnlyRevisionAndUsenetOrderChanges() {
        let base = StreamPickerListCacheKey(
            revision: 1,
            selectedAddonId: nil,
            sortOption: .default,
            includeDebrid: true,
            cachedOnly: false,
            preserveAddonStreams: true,
            episodeTarget: nil,
            preferAV1Sources: false,
            usenetOrder: 0,
            usenetPlayedFirst: false
        )
        XCTAssertFalse(StreamPickerListBuilder.isBackgroundListUpdate(from: nil, to: base))
        XCTAssertFalse(StreamPickerListBuilder.isBackgroundListUpdate(from: base, to: base))

        let nextRevision = StreamPickerListCacheKey(
            revision: 2, selectedAddonId: nil, sortOption: .default, includeDebrid: true,
            cachedOnly: false, preserveAddonStreams: true, episodeTarget: nil,
            preferAV1Sources: false, usenetOrder: 0, usenetPlayedFirst: false
        )
        XCTAssertTrue(StreamPickerListBuilder.isBackgroundListUpdate(from: base, to: nextRevision))

        let nextUsenet = StreamPickerListCacheKey(
            revision: 1, selectedAddonId: nil, sortOption: .default, includeDebrid: true,
            cachedOnly: false, preserveAddonStreams: true, episodeTarget: nil,
            preferAV1Sources: false, usenetOrder: 3, usenetPlayedFirst: false
        )
        XCTAssertTrue(StreamPickerListBuilder.isBackgroundListUpdate(from: base, to: nextUsenet))

        let changedFilter = StreamPickerListCacheKey(
            revision: 2, selectedAddonId: "addonA", sortOption: .default, includeDebrid: true,
            cachedOnly: false, preserveAddonStreams: true, episodeTarget: nil,
            preferAV1Sources: false, usenetOrder: 0, usenetPlayedFirst: false
        )
        XCTAssertFalse(StreamPickerListBuilder.isBackgroundListUpdate(from: base, to: changedFilter))

        let changedSort = StreamPickerListCacheKey(
            revision: 2, selectedAddonId: nil, sortOption: .quality, includeDebrid: true,
            cachedOnly: false, preserveAddonStreams: true, episodeTarget: nil,
            preferAV1Sources: false, usenetOrder: 0, usenetPlayedFirst: false
        )
        XCTAssertFalse(StreamPickerListBuilder.isBackgroundListUpdate(from: base, to: changedSort))
    }

    func testSelectionClickGuardWindow() {
        let duration = StreamPickerListBuilder.listMovedClickGuardDuration
        XCTAssertGreaterThan(duration, 0)
        XCTAssertLessThanOrEqual(duration, 1.0)
        XCTAssertFalse(StreamPickerListBuilder.shouldIgnoreSelection(now: 10.0, guardedUntil: nil))
        XCTAssertTrue(StreamPickerListBuilder.shouldIgnoreSelection(now: 10.2, guardedUntil: 10.0 + duration))
        XCTAssertFalse(StreamPickerListBuilder.shouldIgnoreSelection(now: 10.0 + duration, guardedUntil: 10.0 + duration))
        XCTAssertFalse(StreamPickerListBuilder.shouldIgnoreSelection(now: 11.0, guardedUntil: 10.0 + duration))
    }
}
