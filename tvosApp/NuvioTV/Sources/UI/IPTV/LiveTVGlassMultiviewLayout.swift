// 2.4 T2: the glass Multiview's pure layout and state rules. A line-for-line port of Android
// `livetv-core/.../MultiviewLayout.kt` (whole file) plus the state rules of `MultiviewController.kt`.
// Stdlib only (no Foundation, no CGFloat), so it runs in the C0007 interpreter; the controller converts.

/// Android `MultiviewLayout.kt:8` `MULTIVIEW_MAX_TILES`: up to this many tiles, 1 to 6 each with its own geometry.
enum LiveTVGlassMultiviewLayout {
    static let maxTiles = 6

    /// Android `MultiviewLayout.kt:30-36` `availableMultiviewLayoutKinds`: the layouts "Resize grid" cycles through.
    static func availableKinds(tileCount: Int) -> [LiveTVGlassMultiviewLayoutKind] {
        switch tileCount {
        case 0, 1: return [.equal]
        case 2: return [.equal, .oneLarge]
        // Build 18 item 12: 3 tiles offer large-left (the 2- and 4-tile shape) instead of large-in-the-centre.
        case 3: return [.oneLarge, .equal]
        default: return [.grid, .oneLarge]
        }
    }

    /// Android `MultiviewLayout.kt:43-47` `nextMultiviewLayoutKind`: the next offered kind after `current`, or the
    /// first offered one when `current` isn't offered for this count.
    static func nextKind(tileCount: Int, current: LiveTVGlassMultiviewLayoutKind) -> LiveTVGlassMultiviewLayoutKind {
        let available = availableKinds(tileCount: tileCount)
        guard let index = available.firstIndex(of: current) else { return available[0] }
        return available[(index + 1) % available.count]
    }

    /// Android `MultiviewLayout.kt:57-81` `multiviewTileRects`: tile rectangles as fractions of the screen, by list
    /// position. `largeIndex` is clamped; EQUAL and GRID ignore it.
    static func tileRects(
        tileCount: Int,
        kind: LiveTVGlassMultiviewLayoutKind,
        largeIndex: Int = 0
    ) -> [LiveTVGlassMultiviewTileRect] {
        if tileCount <= 0 { return [] }
        if tileCount == 1 { return [LiveTVGlassMultiviewTileRect(left: 0, top: 0, width: 1, height: 1)] }
        let clampedLargeIndex = min(max(largeIndex, 0), tileCount - 1)
        switch kind {
        case .equal:
            return tileCount == 3 ? threeEqualRects() : equalColumnRects(tileCount)
        case .grid:
            switch tileCount {
            case 4: return gridRects()
            case 5: return fiveGridRects()
            case 6: return sixGridRects()
            default: return equalColumnRects(tileCount)
            }
        // Build 18 item 12: 5 tiles take the 6-tile shape with the bottom-right cell empty.
        case .oneLarge:
            if tileCount >= 5 { return sixOneLargeRects(tileCount, clampedLargeIndex) }
            return oneLargeRects(tileCount, clampedLargeIndex)
        case .centreLarge:
            return centreLargeRects(tileCount, clampedLargeIndex)
        }
    }

    /// Android `MultiviewLayout.kt:83-86`.
    private static func equalColumnRects(_ count: Int) -> [LiveTVGlassMultiviewTileRect] {
        let width = 1.0 / Double(count)
        return (0..<count).map { i in
            LiveTVGlassMultiviewTileRect(left: Double(i) * width, top: 0, width: width, height: 1)
        }
    }

    /// Android `MultiviewLayout.kt:88-93`: 3 tiles, equal: two 16:9 cells on top, one centred below.
    private static func threeEqualRects() -> [LiveTVGlassMultiviewTileRect] {
        [
            LiveTVGlassMultiviewTileRect(left: 0, top: 0, width: 0.5, height: 0.5),
            LiveTVGlassMultiviewTileRect(left: 0.5, top: 0, width: 0.5, height: 0.5),
            LiveTVGlassMultiviewTileRect(left: 0.25, top: 0.5, width: 0.5, height: 0.5)
        ]
    }

    /// Android `MultiviewLayout.kt:95-100`.
    private static func gridRects() -> [LiveTVGlassMultiviewTileRect] {
        [
            LiveTVGlassMultiviewTileRect(left: 0, top: 0, width: 0.5, height: 0.5),
            LiveTVGlassMultiviewTileRect(left: 0.5, top: 0, width: 0.5, height: 0.5),
            LiveTVGlassMultiviewTileRect(left: 0, top: 0.5, width: 0.5, height: 0.5),
            LiveTVGlassMultiviewTileRect(left: 0.5, top: 0.5, width: 0.5, height: 0.5)
        ]
    }

    /// Android `MultiviewLayout.kt:102-117`: a row of 3 (one third high) over a row of 2 (half high), every cell
    /// 16:9, the rows packed and centred top to bottom (1/12 empty above and below).
    private static func fiveGridRects() -> [LiveTVGlassMultiviewTileRect] {
        let third = 1.0 / 3.0
        let top = 1.0 / 12.0
        return [
            LiveTVGlassMultiviewTileRect(left: 0, top: top, width: third, height: third),
            LiveTVGlassMultiviewTileRect(left: third, top: top, width: third, height: third),
            LiveTVGlassMultiviewTileRect(left: 2 * third, top: top, width: third, height: third),
            LiveTVGlassMultiviewTileRect(left: 0, top: top + third, width: 0.5, height: 0.5),
            LiveTVGlassMultiviewTileRect(left: 0.5, top: top + third, width: 0.5, height: 0.5)
        ]
    }

    /// Android `MultiviewLayout.kt:119-128`: 3 columns by 2 rows, every cell one third square in fractions, the rows
    /// centred top to bottom (1/6 empty above and below).
    private static func sixGridRects() -> [LiveTVGlassMultiviewTileRect] {
        let third = 1.0 / 3.0
        return (0..<6).map { i in
            LiveTVGlassMultiviewTileRect(
                left: Double(i % 3) * third,
                top: 1.0 / 6.0 + Double(i / 3) * third,
                width: third,
                height: third
            )
        }
    }

    /// Android `MultiviewLayout.kt:130-148`: on a 3x3 grid the large tile covers the top-left 2x2; the small ones
    /// take the right column's top two cells and the bottom row. 5 tiles leave the bottom-right cell empty.
    private static func sixOneLargeRects(_ count: Int, _ largeIndex: Int) -> [LiveTVGlassMultiviewTileRect] {
        let third = 1.0 / 3.0
        let bigSlot = LiveTVGlassMultiviewTileRect(left: 0, top: 0, width: 2 * third, height: 2 * third)
        let smallSlots = [
            LiveTVGlassMultiviewTileRect(left: 2 * third, top: 0, width: third, height: third),
            LiveTVGlassMultiviewTileRect(left: 2 * third, top: third, width: third, height: third),
            LiveTVGlassMultiviewTileRect(left: 0, top: 2 * third, width: third, height: third),
            LiveTVGlassMultiviewTileRect(left: third, top: 2 * third, width: third, height: third),
            LiveTVGlassMultiviewTileRect(left: 2 * third, top: 2 * third, width: third, height: third)
        ]
        return assignSlots(count, largeIndex, bigSlot, Array(smallSlots.prefix(count - 1)))
    }

    /// Android `MultiviewLayout.kt:150-159`: large tile on the left (68% wide, full height), the rest stacked in the
    /// right column.
    private static func oneLargeRects(_ count: Int, _ largeIndex: Int) -> [LiveTVGlassMultiviewTileRect] {
        let bigSlot = LiveTVGlassMultiviewTileRect(left: 0, top: 0, width: 0.68, height: 1)
        let smallCount = count - 1
        let smallHeight = 1.0 / Double(smallCount)
        let smallSlots = (0..<smallCount).map { i in
            LiveTVGlassMultiviewTileRect(left: 0.68, top: Double(i) * smallHeight, width: 0.32, height: smallHeight)
        }
        return assignSlots(count, largeIndex, bigSlot, smallSlots)
    }

    /// Android `MultiviewLayout.kt:161-178`: large tile centred (50% wide, full height), the rest split between the
    /// left and right 25% columns (left gets the odd one).
    private static func centreLargeRects(_ count: Int, _ largeIndex: Int) -> [LiveTVGlassMultiviewTileRect] {
        let bigSlot = LiveTVGlassMultiviewTileRect(left: 0.25, top: 0, width: 0.5, height: 1)
        let smallCount = count - 1
        let leftCount = (smallCount + 1) / 2
        let rightCount = smallCount - leftCount
        var smallSlots: [LiveTVGlassMultiviewTileRect] = []
        if leftCount > 0 {
            let height = 1.0 / Double(leftCount)
            for i in 0..<leftCount {
                smallSlots.append(LiveTVGlassMultiviewTileRect(left: 0, top: Double(i) * height, width: 0.25, height: height))
            }
        }
        if rightCount > 0 {
            let height = 1.0 / Double(rightCount)
            for i in 0..<rightCount {
                smallSlots.append(LiveTVGlassMultiviewTileRect(left: 0.75, top: Double(i) * height, width: 0.25, height: height))
            }
        }
        return assignSlots(count, largeIndex, bigSlot, smallSlots)
    }

    /// Android `MultiviewLayout.kt:180-197`: `largeIndex` gets `bigSlot`; every other tile the next small slot, in order.
    private static func assignSlots(
        _ count: Int,
        _ largeIndex: Int,
        _ bigSlot: LiveTVGlassMultiviewTileRect,
        _ smallSlots: [LiveTVGlassMultiviewTileRect]
    ) -> [LiveTVGlassMultiviewTileRect] {
        var result: [LiveTVGlassMultiviewTileRect] = []
        result.reserveCapacity(count)
        var nextSmallSlot = 0
        for i in 0..<count {
            if i == largeIndex {
                result.append(bigSlot)
                continue
            }
            result.append(smallSlots[nextSmallSlot])
            nextSmallSlot += 1
        }
        return result
    }

    /// Android `MultiviewLayout.kt:202-215` `multiviewPictureSize`: the largest `aspect` (width / height) rectangle
    /// that fits a `cellWidth` x `cellHeight` cell; zero or negative sizes give 0 x 0.
    static func pictureSize(
        cellWidth: Double,
        cellHeight: Double,
        aspect: Double = 16.0 / 9.0
    ) -> LiveTVGlassMultiviewPictureSize {
        if cellWidth <= 0 || cellHeight <= 0 || aspect <= 0 {
            return LiveTVGlassMultiviewPictureSize(width: 0, height: 0)
        }
        if cellWidth / cellHeight > aspect {
            return LiveTVGlassMultiviewPictureSize(width: cellHeight * aspect, height: cellHeight)
        }
        return LiveTVGlassMultiviewPictureSize(width: cellWidth, height: cellWidth / aspect)
    }

    /// Android `MultiviewLayout.kt:220-256` `multiviewNavigate`: among the tiles whose centre lies in `direction`
    /// from `currentIndex`'s centre, the nearest one; `currentIndex` unchanged when none or out of range.
    static func navigate(
        rects: [LiveTVGlassMultiviewTileRect],
        currentIndex: Int,
        direction: LiveTVGlassMultiviewDirection
    ) -> Int {
        guard rects.indices.contains(currentIndex) else { return currentIndex }
        let current = rects[currentIndex]
        var bestIndex: Int?
        var bestDistanceSq = Double.greatestFiniteMagnitude
        for i in rects.indices {
            if i == currentIndex { continue }
            let candidate = rects[i]
            let dx = candidate.centerX - current.centerX
            let dy = candidate.centerY - current.centerY
            let isInDirection: Bool
            switch direction {
            case .up: isInDirection = dy < -0.001
            case .down: isInDirection = dy > 0.001
            case .left: isInDirection = dx < -0.001
            case .right: isInDirection = dx > 0.001
            }
            if !isInDirection { continue }
            let distanceSq = dx * dx + dy * dy
            if distanceSq < bestDistanceSq {
                bestDistanceSq = distanceSq
                bestIndex = i
            }
        }
        return bestIndex ?? currentIndex
    }

    /// 2.4 T75: Left or Right in the controls row ("Add channel", then the layout icons): the next item's index, left
    /// to right, one step a press. nil = no move (the row's end, Up or Down, or `currentIndex` out of range).
    static func controlsStep(
        itemCount: Int,
        currentIndex: Int,
        direction: LiveTVGlassMultiviewDirection
    ) -> Int? {
        guard (0..<max(itemCount, 0)).contains(currentIndex) else { return nil }
        let next: Int
        switch direction {
        case .left: next = currentIndex - 1
        case .right: next = currentIndex + 1
        case .up, .down: return nil
        }
        return (0..<itemCount).contains(next) ? next : nil
    }
}

/// Android `MultiviewLayout.kt:10-19` `MultiviewTileRect`: fractions (0...1) of the Multiview screen on each axis.
struct LiveTVGlassMultiviewTileRect: Equatable {
    let left: Double
    let top: Double
    let width: Double
    let height: Double

    var centerX: Double { left + width / 2 }
    var centerY: Double { top + height / 2 }
}

/// Android `MultiviewLayout.kt:27` `MultiviewLayoutKind`.
enum LiveTVGlassMultiviewLayoutKind: Equatable {
    case equal
    case oneLarge
    case centreLarge
    case grid
}

/// Android `MultiviewLayout.kt:200` `MultiviewPictureSize`, in the caller's unit (points).
struct LiveTVGlassMultiviewPictureSize: Equatable {
    let width: Double
    let height: Double
}

/// Android `MultiviewLayout.kt:218` `MultiviewDirection`.
enum LiveTVGlassMultiviewDirection: Equatable {
    case up
    case down
    case left
    case right
}

/// The pure tile-set state of Android `MultiviewController.kt:151-177` `MultiviewState` (tiles by id, in order),
/// with its rules from `MultiviewController.kt:631-801`. The controller keeps the players and tile records.
struct LiveTVGlassMultiviewState: Equatable {
    private(set) var tileIDs: [Int] = []
    private(set) var selectedTileID: Int?
    /// nil until a tile exists; the first tile added becomes large by default.
    private(set) var largeTileID: Int?
    private(set) var layoutKind: LiveTVGlassMultiviewLayoutKind = .equal
    /// Set only by the first tile's add (the player's Multiview button); the screen opens the picker once.
    private(set) var promptForNextTile = false

    var isEmpty: Bool { tileIDs.isEmpty }

    /// The large tile's position (0 when none), the `largeIndex` of `tileRects`.
    var largeIndex: Int {
        guard let largeTileID, let index = tileIDs.firstIndex(of: largeTileID) else { return 0 }
        return index
    }

    /// The current tile rectangles, by `tileIDs` order.
    var rects: [LiveTVGlassMultiviewTileRect] {
        LiveTVGlassMultiviewLayout.tileRects(tileCount: tileIDs.count, kind: layoutKind, largeIndex: largeIndex)
    }

    /// Android `MultiviewController.kt:631-667` `addChannelInternal` (after the dedupe): false at the cap. `takeSound`
    /// selects the new tile, else the selection stays (the new tile when none). The layout is kept when still offered.
    mutating func add(id: Int, takeSound: Bool, promptForNextTile prompt: Bool) -> Bool {
        if tileIDs.count >= LiveTVGlassMultiviewLayout.maxTiles { return false }
        let wasEmpty = tileIDs.isEmpty
        tileIDs.append(id)
        selectedTileID = takeSound ? id : (selectedTileID ?? id)
        largeTileID = largeTileID ?? id
        layoutKind = Self.keptOrFirst(layoutKind, count: tileIDs.count)
        // Only the very first tile can carry this request; a later add must not re-arm it.
        promptForNextTile = wasEmpty && prompt
        return true
    }

    /// Android `MultiviewController.kt:702-728` `removeTile`: removing the last tile empties the state (the screen
    /// exits); a removed selected or large tile passes the role to the first remaining one. False when absent.
    mutating func remove(id: Int) -> Bool {
        guard tileIDs.contains(id) else { return false }
        let remaining = tileIDs.filter { $0 != id }
        if remaining.isEmpty {
            self = LiveTVGlassMultiviewState()
            return true
        }
        tileIDs = remaining
        if selectedTileID == id { selectedTileID = remaining[0] }
        if largeTileID == id { largeTileID = remaining[0] }
        layoutKind = Self.keptOrFirst(layoutKind, count: remaining.count)
        return true
    }

    /// Android `MultiviewController.kt:731-735` `selectTile`: only the selected tile plays sound. False when absent.
    mutating func select(id: Int) -> Bool {
        guard tileIDs.contains(id) else { return false }
        selectedTileID = id
        return true
    }

    /// Android `MultiviewController.kt:744-757` `makeLarge`: also switches EQUAL/GRID to the offered large layout.
    mutating func makeLarge(id: Int) {
        guard tileIDs.contains(id) else { return }
        if layoutKind != .oneLarge && layoutKind != .centreLarge {
            let offered = LiveTVGlassMultiviewLayout.availableKinds(tileCount: tileIDs.count)
            layoutKind = offered.first { $0 == .oneLarge || $0 == .centreLarge } ?? layoutKind
        }
        largeTileID = id
    }

    /// Android `MultiviewController.kt:760-764` `consumePromptForNextTile`.
    mutating func consumePromptForNextTile() {
        promptForNextTile = false
    }

    /// Android `MultiviewController.kt:791-794` `cycleLayout`.
    mutating func cycleLayout() {
        layoutKind = LiveTVGlassMultiviewLayout.nextKind(tileCount: tileIDs.count, current: layoutKind)
    }

    /// Android `MultiviewController.kt:797-801` `selectLayout`: a no-op for a kind not offered for this count.
    mutating func selectLayout(_ kind: LiveTVGlassMultiviewLayoutKind) {
        guard LiveTVGlassMultiviewLayout.availableKinds(tileCount: tileIDs.count).contains(kind) else { return }
        layoutKind = kind
    }

    private static func keptOrFirst(_ kind: LiveTVGlassMultiviewLayoutKind, count: Int) -> LiveTVGlassMultiviewLayoutKind {
        let offered = LiveTVGlassMultiviewLayout.availableKinds(tileCount: count)
        return offered.contains(kind) ? kind : offered[0]
    }
}
