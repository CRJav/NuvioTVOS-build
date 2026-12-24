import XCTest
@testable import NuvioTV

/// Device check 5 new fault 6: Left and Right in the Multiview controls row reach every item and stop at its ends.
/// The key itself and the focus move need the TV.
final class LiveTVGlassMultiviewControlsTests: XCTestCase {
    private func walk(_ itemCount: Int, from start: Int, _ direction: LiveTVGlassMultiviewDirection) -> [Int] {
        var visited = [start]
        while visited.count <= itemCount, let next = LiveTVGlassMultiviewLayout.controlsStep(
            itemCount: itemCount, currentIndex: visited[visited.count - 1], direction: direction
        ) {
            visited.append(next)
        }
        return visited
    }

    func testLeftAndRightVisitEveryItemInOrderAndStopAtTheEnds() {
        for tiles in 1...LiveTVGlassMultiviewLayout.maxTiles {
            let icons = LiveTVGlassMultiviewLayout.availableKinds(tileCount: tiles).count
            // "Add channel" is in the row below the cap; at the cap a line of text that takes no focus.
            let items = icons + (tiles < LiveTVGlassMultiviewLayout.maxTiles ? 1 : 0)
            XCTAssertEqual(walk(items, from: 0, .right), Array(0..<items), "\(tiles) tiles")
            XCTAssertEqual(walk(items, from: items - 1, .left), Array((0..<items).reversed()), "\(tiles) tiles")
        }
    }

    func testUpDownAndUnknownItemsDoNotStep() {
        XCTAssertNil(LiveTVGlassMultiviewLayout.controlsStep(itemCount: 3, currentIndex: 1, direction: .up))
        XCTAssertNil(LiveTVGlassMultiviewLayout.controlsStep(itemCount: 3, currentIndex: 1, direction: .down))
        XCTAssertNil(LiveTVGlassMultiviewLayout.controlsStep(itemCount: 3, currentIndex: 3, direction: .left))
        XCTAssertNil(LiveTVGlassMultiviewLayout.controlsStep(itemCount: 3, currentIndex: -1, direction: .right))
        XCTAssertNil(LiveTVGlassMultiviewLayout.controlsStep(itemCount: 0, currentIndex: 0, direction: .right))
    }

    /// What Select on the other icon does: one large goes back to equal tiles (2) or the grid (6).
    func testOneLargeGoesBackToTheOtherOfferedLayout() {
        for (tiles, other) in [(2, LiveTVGlassMultiviewLayoutKind.equal), (6, .grid)] {
            var state = LiveTVGlassMultiviewState()
            for id in 1...tiles {
                XCTAssertTrue(state.add(id: id, takeSound: true, promptForNextTile: false))
            }
            state.makeLarge(id: 1)
            XCTAssertEqual(state.layoutKind, .oneLarge)
            state.selectLayout(other)
            XCTAssertEqual(state.layoutKind, other)
        }
    }
}
