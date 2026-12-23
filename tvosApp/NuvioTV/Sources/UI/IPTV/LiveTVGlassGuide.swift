import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The glass Live TV guide grid (generation 2), Android LiveTvGlassGuide.kt and livetv-core GuideLayout.kt:
/// guide tokens, the layout maths, the shared time cursor, the time bar, channel rows with programme
/// blocks, filler blocks and the cursor cell, the channel column and "⋯" button style (2.2), and the held
/// Up/Down detector. Used by LiveTVGlassScreen.swift.

// MARK: - Guide tokens (Android dp x 2)

extension LiveTVGlassTokens {
    static let guideOptionsColumnWidth: CGFloat = 72  // Android LiveTvGlassTokens.kt:51 36dp ("⋯" column)
    /// The "⋯" text: Android Type.kt:95-101 titleMedium 16sp medium (LiveTvGlassGuide.kt:673).
    static let guideOptionsFont = Font.system(size: 32, weight: .medium)
    static let guideNowMarkerWidth: CGFloat = 4       // Android LiveTvGlassTokens.kt:64 2dp, colour error red
    /// Narrowest cell that draws text (livetv-core LiveTvGlassLayout.kt:144-147 LIVE_TV_GLASS_MIN_TITLE_CELL_DP 40dp).
    static let guideMinTextCellWidth: CGFloat = 80
    static let guideBlockCornerRadius: CGFloat = 12   // Android LiveTvGlassGuide.kt:695 RoundedCornerShape(6.dp)
    static let guideHairline: CGFloat = 2             // Android SpacingTokens.kt:60 hairline 1dp (LiveTvGlassGuide.kt:694)
    static let guideMinuteWidthFallback: CGFloat = 9.2 // Android LiveTvGlassTokens.kt:93 4.6dp
    static let guideWindowMinutes = 150               // Android LiveTvGlassLayout.kt:159 LIVE_TV_GLASS_WINDOW_MINUTES
    static let guideCursorStepMinutes = 30            // Android LiveTvViewModel.kt:296 GUIDE_CURSOR_STEP_MINUTES
    static let guideFillerStepMinutes = 60            // Android GuideLayout.kt:130 GUIDE_FILLER_STEP_MINUTES
    /// Quiet block fill on a panel: GlassDefaults.kt:77-88 containerColor(onPanel) = GlassTokens.kt:79 cellFill.
    static let guideCellFill = Color.white.opacity(0.10)
    /// GlassDefaults.kt:164-185 over `accent` (white): `copy(alpha =)` replaces the alpha, so these are the
    /// accent colour at GlassTokens.kt:83-85 accentFillTopAlpha 0.42, accentFillBottomAlpha 0.28, accentBorderAlpha 0.50.
    static let guideAccentFillTop = Color.white.opacity(0.42)
    static let guideAccentFillBottom = Color.white.opacity(0.28)
    static let guideAccentBorder = Color.white.opacity(0.50)

    static var guideAccentFill: LinearGradient {
        LinearGradient(colors: [guideAccentFillTop, guideAccentFillBottom], startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - Layout maths (livetv-core GuideLayout.kt)

/// A block's place inside the window, in minutes from its left edge, clipped to it (GuideLayout.kt:12-15).
struct LiveTVGlassGuideBlockLayout: Equatable {
    let offsetMinutes: Double
    let durationMinutes: Double
}

/// Pure copies of Android GuideLayout.kt and the guide's window paging (LiveTvViewModel.kt:2036-2070).
/// The window is `start..<end`; epoch milliseconds become `Date`.
enum LiveTVGlassGuideLayout {
    typealias Span = (start: Date, end: Date)

    private static var windowSpan: TimeInterval { TimeInterval(LiveTVGlassTokens.guideWindowMinutes) * 60 }

    static func spans(_ programmes: [IPTVProgramme]) -> [Span] {
        programmes.map { (start: $0.start, end: $0.end) }
    }

    /// GuideLayout.kt:34-45 guideBlockLayout: nil when the programme does not overlap the window.
    static func blockLayout(window: Range<Date>, start: Date, end: Date) -> LiveTVGlassGuideBlockLayout? {
        let clippedStart = max(start, window.lowerBound)
        let clippedEnd = min(end, window.upperBound)
        if clippedEnd <= clippedStart { return nil }
        return LiveTVGlassGuideBlockLayout(
            offsetMinutes: clippedStart.timeIntervalSince(window.lowerBound) / 60,
            durationMinutes: clippedEnd.timeIntervalSince(clippedStart) / 60
        )
    }

    /// GuideLayout.kt:52-57 guideNowMarkerFraction: nil when now is outside the window.
    static func nowMarkerFraction(window: Range<Date>, now: Date) -> Double? {
        if now < window.lowerBound || now > window.upperBound { return nil }
        let span = window.upperBound.timeIntervalSince(window.lowerBound)
        if span <= 0 { return nil }
        return min(max(now.timeIntervalSince(window.lowerBound) / span, 0), 1)
    }

    /// GuideLayout.kt:122-127 guideHalfHourTicks: the window start rounded up to :00/:30, then every 30 min.
    static func halfHourTicks(window: Range<Date>) -> [Date] {
        let halfHour: TimeInterval = 30 * 60
        let first = (window.lowerBound.timeIntervalSince1970 / halfHour).rounded(.up) * halfHour
        let end = window.upperBound.timeIntervalSince1970
        var ticks: [Date] = []
        var tick = first
        while tick < end {
            ticks.append(Date(timeIntervalSince1970: tick))
            tick += halfHour
        }
        return ticks
    }

    /// GuideLayout.kt:144-150 nextClockBoundaryEpochMs: the next multiple of `stepMinutes` on the local wall clock.
    private static func nextClockBoundary(_ date: Date, stepMinutes: Int, calendar: Calendar) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        let minutesSinceMidnight = Int(floor(date.timeIntervalSince(startOfDay) / 60))
        let nextBoundaryMinutes = ((minutesSinceMidnight + stepMinutes - 1) / stepMinutes) * stepMinutes
        return startOfDay.addingTimeInterval(TimeInterval(nextBoundaryMinutes) * 60)
    }

    /// GuideLayout.kt:170-184 guideFillerSlotRanges: slots tiling the window, cut at local clock hours.
    static func fillerSlotRanges(
        window: Range<Date>,
        stepMinutes: Int = LiveTVGlassTokens.guideFillerStepMinutes,
        calendar: Calendar = .current
    ) -> [Span] {
        let step = TimeInterval(stepMinutes) * 60
        guard step > 0 else { return [] }
        var boundaries: [Date] = [window.lowerBound]
        var boundary = nextClockBoundary(window.lowerBound, stepMinutes: stepMinutes, calendar: calendar)
        while boundary < window.upperBound {
            if boundary > window.lowerBound { boundaries.append(boundary) }
            boundary = boundary.addingTimeInterval(step)
        }
        boundaries.append(window.upperBound)
        var distinct: [Date] = []
        for date in boundaries where !distinct.contains(date) {
            distinct.append(date)
        }
        return zip(distinct, distinct.dropFirst()).map { (start: $0.0, end: $0.1) }
    }

    /// GuideLayout.kt:195-201 snapToFillerSlotStart.
    static func snapToFillerSlotStart(window: Range<Date>, _ date: Date) -> Date {
        fillerSlotRanges(window: window).first(where: { date >= $0.start && date < $0.end })?.start ?? date
    }

    /// GuideLayout.kt:212-213 hasAnyProgrammeInWindow.
    static func hasAnyProgrammeInWindow(_ programmes: [IPTVProgramme], window: Range<Date>) -> Bool {
        programmes.contains { $0.start < window.upperBound && $0.end > window.lowerBound }
    }

    /// GuideLayout.kt:82-89 nextProgrammeStartEpochMs: nil when no span contains the cursor.
    static func nextProgrammeStart(_ spans: [Span], cursor: Date) -> Date? {
        guard let current = spans.first(where: { cursor >= $0.start && cursor < $0.end }) else { return nil }
        return spans.filter { $0.start >= current.end }.map { $0.start }.min() ?? current.end
    }

    /// GuideLayout.kt:97-103 previousProgrammeStartEpochMs.
    static func previousProgrammeStart(_ spans: [Span], cursor: Date) -> Date? {
        guard let current = spans.first(where: { cursor >= $0.start && cursor < $0.end }) else { return nil }
        return spans.filter { $0.end <= current.start }.map { $0.start }.max()
    }

    /// GuideLayout.kt:231-241 guideFastScrollTargetIndex.
    static func fastScrollTargetIndex(_ currentIndex: Int, _ directionSign: Int, pageSize: Int, rowCount: Int) -> Int {
        if rowCount <= 0 { return currentIndex }
        let step = max(pageSize, 1)
        let target = directionSign < 0 ? currentIndex - step : currentIndex + step
        return min(max(target, 0), rowCount - 1)
    }

    private static func shift(_ window: Range<Date>, by interval: TimeInterval) -> Range<Date> {
        window.lowerBound.addingTimeInterval(interval)..<window.upperBound.addingTimeInterval(interval)
    }

    /// LiveTvViewModel.kt:2036-2044 pageGuideWindowForward (page = the 150-minute window).
    static func pageForward(_ window: Range<Date>, target: Date) -> Range<Date> {
        var result = window
        while target >= result.upperBound {
            let shifted = shift(result, by: windowSpan)
            if shifted.upperBound <= result.upperBound { break }
            result = shifted
        }
        return result
    }

    /// LiveTvViewModel.kt:2051-2070 pageGuideWindowBackward: the start never passes `earliest`.
    static func pageBackward(_ window: Range<Date>, target: Date, earliest: Date) -> Range<Date> {
        var result = window
        while target < result.lowerBound && result.lowerBound > earliest {
            let naive = shift(result, by: -windowSpan)
            let shifted: Range<Date>
            if naive.lowerBound < earliest {
                let span = result.upperBound.timeIntervalSince(result.lowerBound)
                shifted = earliest..<earliest.addingTimeInterval(span)
            } else {
                shifted = naive
            }
            if shifted.lowerBound >= result.lowerBound { break }
            result = shifted
        }
        return result
    }
}

// MARK: - Shared cursor (Android LiveTvGuideState's cursor, window and detail)

/// The guide's one time cursor shared by every row, its window and the future programme's detail.
struct LiveTVGlassGuideCursor: Equatable {
    /// Android selectedProgrammeDetail + selectedProgrammeChannel.
    struct Detail: Equatable {
        let channelID: String
        let programme: IPTVProgramme
    }

    private typealias L = LiveTVGlassGuideLayout

    var openedAt: Date
    var windowStart: Date
    var cursor: Date
    var detail: Detail?

    var window: Range<Date> {
        windowStart..<windowStart.addingTimeInterval(TimeInterval(LiveTVGlassTokens.guideWindowMinutes) * 60)
    }

    /// Android resetGlassGuideToNow / liveTvGlassNowWindow (LiveTvGlassLayout.kt:182).
    static func atNow(_ now: Date) -> LiveTVGlassGuideCursor {
        LiveTVGlassGuideCursor(openedAt: now, windowStart: now, cursor: now, detail: nil)
    }

    /// LiveTvViewModel.kt:2099-2118 moveCursorRight.
    mutating func moveRight(programmes: [IPTVProgramme], fillerRanges: [LiveTVGlassGuideLayout.Span]) {
        let step = TimeInterval(LiveTVGlassTokens.guideCursorStepMinutes) * 60
        let nextCursor = L.nextProgrammeStart(L.spans(programmes), cursor: cursor)
            ?? L.nextProgrammeStart(fillerRanges, cursor: cursor)
            ?? cursor.addingTimeInterval(step)
        let current = window
        let newWindow = nextCursor >= current.upperBound ? L.pageForward(current, target: nextCursor) : current
        cursor = fillerRanges.isEmpty ? nextCursor : L.snapToFillerSlotStart(window: newWindow, nextCursor)
        windowStart = newWindow.lowerBound
        detail = nil
    }

    /// LiveTvViewModel.kt:2148-2168 moveCursorLeft; `earliest` is the folder's earliest archived start
    /// (`LiveTVGlassModel.earliestGuideCursor`; `openedAt` when no channel has catch-up).
    /// False when the cursor is already at the earliest time (nothing moves).
    mutating func moveLeft(programmes: [IPTVProgramme], fillerRanges: [LiveTVGlassGuideLayout.Span], earliest: Date) -> Bool {
        if cursor <= earliest { return false }
        let step = TimeInterval(LiveTVGlassTokens.guideCursorStepMinutes) * 60
        let rawNextCursor = L.previousProgrammeStart(L.spans(programmes), cursor: cursor)
            ?? L.previousProgrammeStart(fillerRanges, cursor: cursor)
            ?? fillerRanges.map({ $0.start }).min().map { $0.addingTimeInterval(-0.001) }
            ?? cursor.addingTimeInterval(-step)
        let nextCursor = max(rawNextCursor, earliest)
        let current = window
        let newWindow = nextCursor <= current.lowerBound
            ? L.pageBackward(current, target: nextCursor, earliest: earliest)
            : current
        cursor = fillerRanges.isEmpty ? nextCursor : L.snapToFillerSlotStart(window: newWindow, nextCursor)
        windowStart = newWindow.lowerBound
        detail = nil
        return true
    }
}

// MARK: - Time bar (Android LiveTvGlassGuide.kt:450-487)

/// Half-hour labels over the grid and the red now marker; a spacer covers the channel and options columns.
struct LiveTVGlassGuideTimeBar: View {
    let window: Range<Date>
    let now: Date
    let minuteWidth: CGFloat
    let gridWidth: CGFloat

    private typealias T = LiveTVGlassTokens

    /// Android DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT), as LiveTVGlassProgrammeBox.shortTime.
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = AppLocaleManager.shared.locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    static func shortTime(_ date: Date) -> String {
        formatter.string(from: date)
    }

    var body: some View {
        let spanMinutes = window.upperBound.timeIntervalSince(window.lowerBound) / 60
        return HStack(spacing: 0) {
            Color.clear
                .frame(width: T.guideChannelColumnWidth + T.guideOptionsColumnWidth, height: 1)
            ZStack(alignment: .leading) {
                Color.clear
                ForEach(LiveTVGlassGuideLayout.halfHourTicks(window: window), id: \.self) { tick in
                    Text(Self.shortTime(tick))
                        .font(T.labelSmall)
                        .foregroundColor(T.mutedContent)
                        .lineLimit(1)
                        .fixedSize()
                        .offset(x: minuteWidth * CGFloat(tick.timeIntervalSince(window.lowerBound) / 60))
                }
                if let fraction = LiveTVGlassGuideLayout.nowMarkerFraction(window: window, now: now) {
                    Rectangle()
                        .fill(T.error)
                        .frame(width: T.guideNowMarkerWidth)
                        .offset(x: minuteWidth * CGFloat(spanMinutes * fraction))
                }
            }
            .frame(width: max(gridWidth, 0), height: T.guideTimeBarHeight, alignment: .leading)
        }
        .frame(height: T.guideTimeBarHeight)
    }
}

// MARK: - Channel row (Android LiveTvGlassGuide.kt:497-600)

/// One channel row's clipped programme grid with its blocks or fillers and the cursor cell: the row's
/// focusable cell. The screen lays the row out (2.2): `LiveTVGlassGuideChannelColumn`, the "⋯" button
/// (`LiveTVGlassGuideOptionsButtonStyle`) in the options column, then this grid as the cell Button's label.
/// The focus look is the cursor cell's (`isFocused`).
struct LiveTVGlassGuideRow: View {
    let channel: IPTVBaseChannel
    /// The channel's name as shown (`LiveTVGlassModel.displayName`, 2.2.1 T6).
    let displayName: String
    /// The channel's full schedule (`LiveTVGlassModel.programmes(for:)`).
    let schedule: [IPTVProgramme]
    let guide: LiveTVGlassGuideCursor
    /// Android noGuideDataInWindow (LiveTvGlassGuide.kt:551): draw fillers instead of programmes.
    let noGuideDataInWindow: Bool
    /// The window's filler slots, computed once per window by the guide (LiveTvGlassGuide.kt:276-282).
    let fillerSlots: [LiveTVGlassGuideLayout.Span]
    let now: Date
    let minuteWidth: CGFloat
    let gridWidth: CGFloat
    let isFocused: Bool

    private typealias T = LiveTVGlassTokens
    private typealias L = LiveTVGlassGuideLayout

    private struct Block: Identifiable {
        let id: Int
        let layout: LiveTVGlassGuideBlockLayout
        let title: String
        let secondLine: String?
        let isLive: Bool
        let dimmed: Bool
    }

    private struct GridContent {
        var blocks: [Block] = []
        var cursorProgramme: IPTVProgramme?
        var cursorLayout: LiveTVGlassGuideBlockLayout?
    }

    var body: some View {
        grid
    }

    private var noEventText: String {
        L10n.string("livetv_guide_no_event_scheduled", fallback: "No event scheduled")
    }

    /// Android LiveTvGlassGuide.kt:555-584: fillers or programme blocks; the one under the cursor is the cursor cell.
    private func gridContent(window: Range<Date>) -> GridContent {
        var content = GridContent()
        let cursor = guide.cursor
        if noGuideDataInWindow {
            for (index, slot) in fillerSlots.enumerated() {
                guard let layout = L.blockLayout(window: window, start: slot.start, end: slot.end) else { continue }
                if cursor >= slot.start && cursor < slot.end {
                    content.cursorLayout = layout
                } else {
                    content.blocks.append(Block(
                        id: index, layout: layout, title: displayName, secondLine: noEventText, isLive: false, dimmed: true
                    ))
                }
            }
        } else {
            for (index, programme) in schedule.enumerated() {
                guard let layout = L.blockLayout(window: window, start: programme.start, end: programme.end) else { continue }
                if cursor >= programme.start && cursor < programme.end {
                    content.cursorProgramme = programme
                    content.cursorLayout = layout
                } else {
                    // 2.2 T9: a past block is dimmed unless it is in its channel's archive (LiveTvCatchup.kt:92-93).
                    content.blocks.append(Block(
                        id: index,
                        layout: layout,
                        title: programme.title,
                        secondLine: nil,
                        isLive: programme.start <= now && now < programme.end,
                        dimmed: programme.end <= now
                            && !LiveTVGlassCatchup.isInArchive(programme, channel: channel, now: now)
                    ))
                }
            }
        }
        return content
    }

    private var grid: some View {
        let window = guide.window
        let content = gridContent(window: window)
        return ZStack(alignment: .leading) {
            Color.clear
            ForEach(content.blocks) { block in
                blockView(block)
                    .offset(x: minuteWidth * CGFloat(block.layout.offsetMinutes))
            }
            cursorCell(programme: content.cursorProgramme, layout: content.cursorLayout, window: window)
        }
        .frame(width: max(gridWidth, 0), height: T.guideRowHeight, alignment: .leading)
        .clipped()
    }

    /// Android LiveTvGlassGuide.kt:680-720 GlassGuideBlock.
    private func blockView(_ block: Block) -> some View {
        LiveTVGlassGuideCell(
            title: block.title,
            secondLine: block.secondLine,
            width: minuteWidth * CGFloat(block.layout.durationMinutes),
            fill: block.isLive ? AnyShapeStyle(T.guideAccentFill) : AnyShapeStyle(T.guideCellFill),
            border: block.isLive ? T.guideAccentBorder : T.border,
            borderWidth: T.borderWidth,
            titleColor: block.dimmed ? T.mutedContent : T.content,
            secondLineColor: T.mutedContent,
            bold: false
        )
    }

    /// Android LiveTvGlassGuide.kt:729-885 GlassGuideCursorCell.
    private func cursorCell(
        programme: IPTVProgramme?,
        layout: LiveTVGlassGuideBlockLayout?,
        window: Range<Date>
    ) -> some View {
        let offset = max(layout?.offsetMinutes ?? guide.cursor.timeIntervalSince(window.lowerBound) / 60, 0)
        let duration = layout?.durationMinutes ?? Double(T.guideCursorStepMinutes)
        let isLive = programme.map { $0.start <= now && now < $0.end } ?? false
        let title: String
        if let programme {
            title = programme.title
        } else if noGuideDataInWindow {
            title = displayName
        } else {
            title = L10n.string("livetv_guide_no_programme", fallback: "No programme")
        }
        let fill: AnyShapeStyle
        let border: Color
        let borderWidth: CGFloat
        if isFocused {
            fill = AnyShapeStyle(T.focusedFill)
            border = Color.white
            borderWidth = T.focusRingWidth
        } else if isLive {
            fill = AnyShapeStyle(T.guideAccentFill)
            border = T.guideAccentBorder
            borderWidth = T.borderWidth
        } else {
            fill = AnyShapeStyle(T.guideCellFill)
            border = T.border
            borderWidth = T.borderWidth
        }
        let contentColor: Color
        if isFocused {
            contentColor = T.focusedContent
        } else if noGuideDataInWindow {
            contentColor = T.mutedContent
        } else {
            contentColor = T.content
        }
        return LiveTVGlassGuideCell(
            title: title,
            secondLine: noGuideDataInWindow ? noEventText : nil,
            width: minuteWidth * CGFloat(duration),
            fill: fill,
            border: border,
            borderWidth: borderWidth,
            titleColor: contentColor,
            secondLineColor: contentColor,
            bold: isFocused
        )
        .offset(x: minuteWidth * CGFloat(offset))
    }
}

/// A block or the cursor cell: inset xxs / hairline, corners 6dp, border, text only when wide enough
/// (LiveTvGlassGuide.kt:690-718, :791-884).
private struct LiveTVGlassGuideCell: View {
    let title: String
    let secondLine: String?
    let width: CGFloat
    let fill: AnyShapeStyle
    let border: Color
    let borderWidth: CGFloat
    let titleColor: Color
    let secondLineColor: Color
    let bold: Bool

    private typealias T = LiveTVGlassTokens

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.guideBlockCornerRadius, style: .continuous)
        return ZStack(alignment: .leading) {
            shape.fill(fill)
            shape.strokeBorder(border, lineWidth: borderWidth)
            if width >= T.guideMinTextCellWidth {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(bold ? T.bodySmall.bold() : T.bodySmall)
                        .foregroundColor(titleColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let secondLine {
                        Text(secondLine)
                            .font(T.bodySmall)
                            .foregroundColor(secondLineColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.horizontal, T.spacingXS)
            }
        }
        .padding(.vertical, T.spacingXXS)
        .padding(.horizontal, T.guideHairline)
        .frame(width: max(width, 0), height: T.guideRowHeight)
    }
}

// MARK: - Channel column and "⋯" (Android LiveTvGlassGuide.kt:520-553, :621-676)

/// Android LiveTvGlassGuide.kt:520-545: logo, name on one line (no quality line in 2.1). Not focusable.
struct LiveTVGlassGuideChannelColumn: View {
    let channel: IPTVBaseChannel
    /// The channel's name as shown (`LiveTVGlassModel.displayName`, 2.2.1 T6).
    let displayName: String
    /// The stream quality line under the name (2.2 T7; Android LiveTvGlassGuide.kt:533-543).
    var quality: LiveTVGlassStreamQuality?

    private typealias T = LiveTVGlassTokens

    var body: some View {
        HStack(spacing: T.spacingXS) {
            IPTVChannelBadgeView(channel: channel, size: CGSize(width: T.guideLogoSize, height: T.guideLogoSize))
            VStack(alignment: .leading, spacing: T.spacingXXS) {
                Text(displayName)
                    .font(T.bodySmall)
                    .foregroundColor(T.content)
                    .lineLimit(1)
                    .truncationMode(.tail)
                LiveTVGlassQualityLine(sample: quality)
            }
            Spacer(minLength: 0)
        }
        .padding(.trailing, T.spacingXS)
        .frame(width: T.guideChannelColumnWidth, alignment: .leading)
    }
}

/// Android GlassGuideOptionsButton (LiveTvGlassGuide.kt:621-676): the options column's "⋯", full row
/// height, padding xxs; cell fill and hairline, focused = focus fill and ring; text titleMedium, muted
/// unless focused.
struct LiveTVGlassGuideOptionsButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LiveTVGlassGuideOptionsBody(label: configuration.label)
    }
}

private struct LiveTVGlassGuideOptionsBody<Label: View>: View {
    let label: Label
    @Environment(\.isFocused) private var isFocused

    private typealias T = LiveTVGlassTokens

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous)
        return label
            .font(T.guideOptionsFont)
            .foregroundColor(isFocused ? T.focusedContent : T.mutedContent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(isFocused ? AnyShapeStyle(T.focusedFill) : AnyShapeStyle(T.guideCellFill)))
            .overlay(shape.strokeBorder(isFocused ? Color.white : T.border, lineWidth: isFocused ? T.focusRingWidth : T.borderWidth))
            .padding(T.spacingXXS)
            .frame(width: T.guideOptionsColumnWidth, height: T.guideRowHeight)
    }
}

// MARK: - Held Up/Down (Android LiveTvGlassGuide.kt:835-838, repeatCount >= 1)

/// Observes held Up/Down presses on the window: after 0.5 s, then every 0.25 s while still down, calls
/// `onHeld` (-1 up, +1 down). Never recognizes, cancels or delays anything: single presses stay the
/// focus engine's (R2.1-032: SwiftUI reports no held d-pad).
final class LiveTVGlassHeldPressRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    static let holdDelay: TimeInterval = 0.5
    static let repeatInterval: TimeInterval = 0.25

    var onHeld: ((Int) -> Void)?
    private var timer: Timer?
    private var sign = 0

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = []
        let pressTypes: [UIPress.PressType] = [.upArrow, .downArrow]
        allowedPressTypes = pressTypes.map { NSNumber(value: $0.rawValue) }
        delegate = self
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesBegan(presses, with: event)
        if presses.contains(where: { $0.type == .upArrow }) { LiveTVGlassHeldUp.upBegan() }
        guard let press = presses.first(where: { $0.type == .upArrow || $0.type == .downArrow }) else { return }
        sign = press.type == .upArrow ? -1 : 1
        schedule(after: Self.holdDelay)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesEnded(presses, with: event)
        if presses.contains(where: { $0.type == .upArrow }) { LiveTVGlassHeldUp.upEnded(cancelled: false) }
        stop()
        state = .failed
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesCancelled(presses, with: event)
        if presses.contains(where: { $0.type == .upArrow }) { LiveTVGlassHeldUp.upEnded(cancelled: true) }
        stop()
        state = .failed
    }

    override func reset() {
        super.reset()
        stop()
        // A failed recogniser sees no later Up end (a Down ended first): reset follows the last press up.
        LiveTVGlassHeldUp.upIsDown = false
    }

    private func schedule(after interval: TimeInterval) {
        timer?.invalidate()
        let next = Timer(timeInterval: interval, target: self, selector: #selector(fire), userInfo: nil, repeats: false)
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        sign = 0
    }

    @objc private func fire() {
        guard sign != 0 else { return }
        onHeld?(sign)
        schedule(after: Self.repeatInterval)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// The Up press (2.2.1 T10): held once focus moved during this press. `upIsDown` is set by
/// `LiveTVGlassHeldPressRecognizer`; moves by `LiveTVGlassGuideFocusHostingController`; main thread only. In the guide
/// the Up key itself is consumed (`LiveTVGlassUpConsumer`, 2.2.1 T24) and recognised by
/// `LiveTVGlassGuideUpPressRecognizer` (2.2.1 T32); `upIsDown` also gates the boundary's narrow veto (T32).
/// The per-press claim is cleared by `upEnded` and by the guide Up recogniser's `reset` (2.2.1 T34), not by `upBegan`.
@MainActor
enum LiveTVGlassHeldUp {
    static var upIsDown = false
    static var focusMovesThisPress = 0

    static var isHeld: Bool {
        upIsDown && focusMovesThisPress >= 1
    }

    static func upBegan() {
        upIsDown = true
        focusMovesThisPress = 0
    }

    static func upEnded(cancelled: Bool) {
        upIsDown = false
        // 2.2.1 T32: cleared at the press's end, not at the next began (recogniser order is not guaranteed);
        // a new press is a new object, so `claim` lets it act once anyway.
        LiveTVGlassUpConsumer.claimedPress = nil
    }

    // DEBUG lock 2.2.1 T22 — shared readout label; remove with the lock line
    static var debugRefresh: (() -> Void)? // DEBUG lock 2.2.1 T22 — remove in 2.3
    static var debugPromptUp = false, debugEnabled = false, debugFieldSet = false // DEBUG lock 2.2.1 T22 — remove in 2.3
    static var debugReclaims = 0 // DEBUG lock 2.2.1 T22 — remove in 2.3
    static var debugUIFocus = "nil" // DEBUG lock 2.2.1 T22 — remove in 2.3

    // DEBUG lock 2.2.1 T22 — remove in 2.3
    static var debugText: String {
        let lines = [
            "LOCK 2.2.1 debug",
            "lock en fld ui rc \(debugPromptUp ? 1 : 0) \(debugEnabled ? 1 : 0) \(debugFieldSet ? 1 : 0) \(debugUIFocus) \(debugReclaims)", // DEBUG lock 2.2.1 T22 — remove in 2.3
        ]
        return lines.joined(separator: "\n") // DEBUG lock 2.2.1 T22 — remove in 2.3
    }
}

/// Marks the focus environment that hosts the guide rows (2.2.1 T10): the boundary's Up fallback and readout read it
/// from a focus item's chain. No behaviour.
protocol LiveTVGlassGuideRowsHost: AnyObject {}

/// Hosts the guide rows inside `LiveTVGlassGuideFocusBoundary` so a focus update can tell a guide row from the top
/// row, and consumes Up in the rows (2.2.1 T24): Android consumes the Up key (LiveTvGlassGuide.kt:831-838,
/// LiveTvGlassLayout.kt:267-268), so the first press acts (`onUp`) and repeats are fastScroll (the window recogniser).
/// shouldUpdateFocus is not asked for every SwiftUI move (build 97), so no veto. 2.2.1 T32: the boundary's
/// `LiveTVGlassGuideUpPressRecognizer` usually takes the press first; this host acts only on an unclaimed press
/// (`LiveTVGlassUpConsumer.claim`) and swallows a claimed one.
/// The environment does not cross this host either: the caller re-applies `.disabled`, Back and safe area (C0012).
struct LiveTVGlassGuideRows<Content: View>: UIViewControllerRepresentable {
    private let content: Content
    private let consumesUp: () -> Bool
    private let onUp: () -> Void

    init(
        consumesUp: @escaping () -> Bool,
        onUp: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.content = content()
        self.consumesUp = consumesUp
        self.onUp = onUp
    }

    func makeUIViewController(context: Context) -> LiveTVGlassGuideRowsHostingController<Content> {
        LiveTVGlassGuideRowsHostingController(rootView: content, consumesUp: consumesUp, onUp: onUp)
    }

    func updateUIViewController(_ controller: LiveTVGlassGuideRowsHostingController<Content>, context: Context) {
        controller.consumesUp = consumesUp
        controller.onUp = onUp
        controller.rootView = content
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiViewController: LiveTVGlassGuideRowsHostingController<Content>,
        context: Context
    ) -> CGSize? {
        uiViewController.sizeThatFits(in: CGSize(
            width: proposal.width ?? UIView.layoutFittingExpandedSize.width,
            height: proposal.height ?? UIView.layoutFittingExpandedSize.height
        ))
    }
}

final class LiveTVGlassGuideRowsHostingController<Content: View>: UIHostingController<Content>, LiveTVGlassGuideRowsHost {
    var consumesUp: () -> Bool
    var onUp: () -> Void
    private let upConsumer = LiveTVGlassUpConsumer()

    init(rootView: Content, consumesUp: @escaping () -> Bool, onUp: @escaping () -> Void) {
        self.consumesUp = consumesUp
        self.onUp = onUp
        super.init(rootView: rootView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = false
    }

    /// Up is the rows' when the screen says so and the window's focused item is hosted here.
    private var shouldConsumeUp: Bool {
        guard consumesUp() else { return false }
        guard let focused = viewIfLoaded?.window?.windowScene?.focusSystem?.focusedItem else { return false }
        var environment: any UIFocusEnvironment = focused
        while true {
            if environment === self { return true }
            guard let parent = environment.parentFocusEnvironment else { return false }
            environment = parent
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = upConsumer.began(presses, consume: { shouldConsumeUp }, onUp: {
            onUp()
        })
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = upConsumer.passing(presses)
        if !rest.isEmpty { super.pressesChanged(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = upConsumer.ending(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = upConsumer.ending(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
}

/// One consumed Up press (2.2.1 T24), shared by the rows host and the boundary: at began, when `consume()`, the Up
/// press is remembered by identity and `onUp` runs once; that press never reaches `super` in any phase; it is
/// forgotten at ended/cancelled. Every other press passes unchanged. 2.2.1 T32: `onUp` runs only for the first
/// claim of that press (`claim`; the recogniser, the rows host and the boundary share it); a claimed press is still
/// swallowed.
final class LiveTVGlassUpConsumer {
    private weak var press: UIPress?
    /// The Up press that has acted (2.2.1 T32); cleared by `LiveTVGlassHeldUp.upEnded(cancelled:)` and by
    /// `LiveTVGlassGuideUpPressRecognizer.reset()` for its own press (2.2.1 T34). Main thread only.
    static weak var claimedPress: UIPress?

    static func isUpPress(_ press: UIPress) -> Bool {
        press.type == .upArrow || press.key?.keyCode == .keyboardUpArrow
    }

    /// True only for the first claim of `press` (2.2.1 T32).
    static func claim(_ press: UIPress) -> Bool {
        if claimedPress === press { return false }
        claimedPress = press
        return true
    }

    /// The presses to pass on at began.
    func began(_ presses: Set<UIPress>, consume: () -> Bool, onUp: () -> Void) -> Set<UIPress> {
        guard let up = presses.first(where: { Self.isUpPress($0) }), consume() else { return passing(presses) }
        press = up
        if Self.claim(up) { onUp() }
        return passing(presses)
    }

    /// The presses to pass on at changed.
    func passing(_ presses: Set<UIPress>) -> Set<UIPress> {
        guard let press else { return presses }
        return presses.filter { $0 !== press }
    }

    /// The presses to pass on at ended or cancelled; forgets the consumed press.
    func ending(_ presses: Set<UIPress>) -> Set<UIPress> {
        let rest = passing(presses)
        if let press, presses.contains(press) { self.press = nil }
        return rest
    }
}

/// Recognises an Up press on the guide boundary (2.2.1 T32): began on the press (`onBegan`), changed, ended or
/// cancelled with it; continuous, so the press is the guide's before the focus engine moves. Its delegate (the
/// boundary) lets it receive Up only when a guide row is focused. Other presses are ignored.
final class LiveTVGlassGuideUpPressRecognizer: UIGestureRecognizer {
    var onBegan: ((UIPress) -> Void)?
    /// Set when the delegate let this recogniser receive an Up press; cleared at reset (2.2.1 T34). The failure
    /// requirement answers from it, since `onBegan` may change the focus state the live answer reads.
    var consumeLatched = false
    private weak var press: UIPress?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedPressTypes = [NSNumber(value: UIPress.PressType.upArrow.rawValue)]
        allowedTouchTypes = []
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesBegan(presses, with: event)
        guard press == nil, let up = presses.first(where: { LiveTVGlassUpConsumer.isUpPress($0) }) else { return }
        press = up
        state = .began
        onBegan?(up)
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesChanged(presses, with: event)
        guard let press, presses.contains(press) else { return }
        state = .changed
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesEnded(presses, with: event)
        guard let press, presses.contains(press) else {
            if press == nil, state == .possible { state = .failed } // 2.2.1 T34: no press taken, do not keep others waiting
            return
        }
        state = .ended
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesCancelled(presses, with: event)
        guard let press, presses.contains(press) else {
            if press == nil, state == .possible { state = .failed } // 2.2.1 T34: no press taken, do not keep others waiting
            return
        }
        state = .cancelled
    }

    override func reset() {
        super.reset()
        // 2.2.1 T34: this recogniser always sees its press end; the window recogniser's upEnded may not run.
        if LiveTVGlassUpConsumer.claimedPress === press { LiveTVGlassUpConsumer.claimedPress = nil }
        press = nil
        consumeLatched = false // 2.2.1 T34
    }
}

/// Recognises an arrow press on the top row (2.2.2 T2), a copy of `LiveTVGlassGuideUpPressRecognizer`: Android consumes
/// every arrow key-down there (LiveTvGlassScreen.kt:755-772 at f017f4c63), so the press is the screen's at began
/// (`onBegan`), before the focus engine moves. Its delegate (the boundary) lets it receive arrows only when a top-row
/// item is focused. Other presses are ignored.
final class LiveTVGlassTopRowPressRecognizer: UIGestureRecognizer {
    var onBegan: ((UIPress) -> Void)?
    /// Set when the delegate let this recogniser receive an arrow press; cleared at reset (as 2.2.1 T34).
    var consumeLatched = false
    private weak var press: UIPress?

    /// The boundary's narrow veto reads it (2.2.2 T2).
    var isHoldingPress: Bool { press != nil }

    static let arrowTypes: [UIPress.PressType] = [.upArrow, .downArrow, .leftArrow, .rightArrow]

    static func isArrowPress(_ press: UIPress) -> Bool {
        if arrowTypes.contains(press.type) { return true }
        switch press.key?.keyCode {
        case .keyboardUpArrow?, .keyboardDownArrow?, .keyboardLeftArrow?, .keyboardRightArrow?:
            return true
        default:
            return false
        }
    }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedPressTypes = Self.arrowTypes.map { NSNumber(value: $0.rawValue) }
        allowedTouchTypes = []
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesBegan(presses, with: event)
        guard press == nil, let arrow = presses.first(where: { Self.isArrowPress($0) }) else { return }
        press = arrow
        state = .began
        onBegan?(arrow)
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesChanged(presses, with: event)
        guard let press, presses.contains(press) else { return }
        state = .changed
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesEnded(presses, with: event)
        guard let press, presses.contains(press) else {
            if press == nil, state == .possible { state = .failed } // as 2.2.1 T34: no press taken, do not keep others waiting
            return
        }
        state = .ended
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        super.pressesCancelled(presses, with: event)
        guard let press, presses.contains(press) else {
            if press == nil, state == .possible { state = .failed } // as 2.2.1 T34: no press taken, do not keep others waiting
            return
        }
        state = .cancelled
    }

    override func reset() {
        super.reset()
        press = nil
        consumeLatched = false
    }
}

// MARK: - Guide focus containment (2.2 T10; glass-only copy of NuvioTVApp.swift:19416-19686, Left only)

private final class LiveTVGlassGuideLeftPressTarget: NSObject {
    var onRecognized: ((UITapGestureRecognizer) -> Void)?

    @objc func recognized(_ recognizer: UITapGestureRecognizer) {
        onRecognized?(recognizer)
    }
}

/// Hosts the guide layers so Left in the guide never leaves it (Android LiveTvGlassGuide.kt:839-846, :650-651:
/// Left moves the cursor, at the floor focuses "⋯"; Left on "⋯" does nothing). Up in the rows is consumed by
/// `LiveTVGlassGuideRows`; an Up that reaches this controller from a guide row is consumed here too (2.2.1 T24).
/// 2.2.1 T32: `LiveTVGlassGuideUpPressRecognizer` on this view takes Up from a guide row first; each press acts once
/// (`LiveTVGlassUpConsumer.claim`), and focus may not leave the boundary Up while such a press is down.
struct LiveTVGlassGuideFocusBoundary<Content: View>: UIViewControllerRepresentable {
    private let content: Content
    private let consumesLeft: () -> Bool
    private let onLeft: () -> Void
    private let onUp: () -> Void
    /// 2.2.2 T2: the top row takes the arrow keys (Android LiveTvGlassScreen.kt:755-772 at f017f4c63).
    private let consumesTopRow: () -> Bool
    private let onTopRow: (MoveCommandDirection) -> Void

    init(
        consumesLeft: @escaping () -> Bool,
        onLeft: @escaping () -> Void,
        onUp: @escaping () -> Void,
        consumesTopRow: @escaping () -> Bool,
        onTopRow: @escaping (MoveCommandDirection) -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.content = content()
        self.consumesLeft = consumesLeft
        self.onLeft = onLeft
        self.onUp = onUp
        self.consumesTopRow = consumesTopRow
        self.onTopRow = onTopRow
    }

    func makeUIViewController(context: Context) -> LiveTVGlassGuideFocusHostingController<Content> {
        LiveTVGlassGuideFocusHostingController(
            rootView: content,
            consumesLeft: consumesLeft,
            onLeft: onLeft,
            onUp: onUp,
            consumesTopRow: consumesTopRow,
            onTopRow: onTopRow
        )
    }

    func updateUIViewController(
        _ controller: LiveTVGlassGuideFocusHostingController<Content>,
        context: Context
    ) {
        controller.update(
            rootView: content,
            consumesLeft: consumesLeft,
            onLeft: onLeft,
            onUp: onUp,
            consumesTopRow: consumesTopRow,
            onTopRow: onTopRow
        )
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiViewController: LiveTVGlassGuideFocusHostingController<Content>,
        context: Context
    ) -> CGSize? {
        uiViewController.sizeThatFits(in: CGSize(
            width: proposal.width ?? UIView.layoutFittingExpandedSize.width,
            height: proposal.height ?? UIView.layoutFittingExpandedSize.height
        ))
    }
}

final class LiveTVGlassGuideFocusHostingController<Content: View>: UIHostingController<Content>, UIGestureRecognizerDelegate {
    private var consumesLeft: () -> Bool
    private var onLeft: () -> Void
    private var onUp: () -> Void
    private var consumesTopRow: () -> Bool // 2.2.2 T2
    private var onTopRow: (MoveCommandDirection) -> Void // 2.2.2 T2
    private var consumingLeftPress = false
    private let upConsumer = LiveTVGlassUpConsumer()
    /// A swipe's `onLeft` is queued: one per focus update.
    private var swipeLeftPending = false
    private let leftPressTarget = LiveTVGlassGuideLeftPressTarget()
    private var leftPressRecognizer: UITapGestureRecognizer?
    private var upPressRecognizer: LiveTVGlassGuideUpPressRecognizer?
    private var topRowPressRecognizer: LiveTVGlassTopRowPressRecognizer? // 2.2.2 T2
    private let debugLabel = UILabel() // DEBUG lock 2.2.1 T22 — remove in 2.3
    /// One readout refresh is queued at a time (2.2.1 T31).
    private var debugRefreshPending = false // DEBUG lock 2.2.1 T22 — remove in 2.3

    init(
        rootView: Content,
        consumesLeft: @escaping () -> Bool,
        onLeft: @escaping () -> Void,
        onUp: @escaping () -> Void,
        consumesTopRow: @escaping () -> Bool,
        onTopRow: @escaping (MoveCommandDirection) -> Void
    ) {
        self.consumesLeft = consumesLeft
        self.onLeft = onLeft
        self.onUp = onUp
        self.consumesTopRow = consumesTopRow
        self.onTopRow = onTopRow
        super.init(rootView: rootView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = false

        leftPressTarget.onRecognized = { [weak self] _ in
            self?.handleRecognizedLeftPress()
        }
        let recognizer = UITapGestureRecognizer(
            target: leftPressTarget,
            action: #selector(LiveTVGlassGuideLeftPressTarget.recognized(_:))
        )
        recognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.leftArrow.rawValue)]
        recognizer.allowedTouchTypes = []
        recognizer.delaysTouchesBegan = true
        recognizer.delaysTouchesEnded = true
        recognizer.cancelsTouchesInView = true
        recognizer.delegate = self
        leftPressRecognizer = recognizer
        view.addGestureRecognizer(recognizer)

        // 2.2.1 T32: Up from a guide row is the guide's at press began.
        let upRecognizer = LiveTVGlassGuideUpPressRecognizer(target: nil, action: nil)
        upRecognizer.onBegan = { [weak self] press in
            self?.handleRecognizedUpPress(press)
        }
        upRecognizer.delegate = self
        upPressRecognizer = upRecognizer
        view.addGestureRecognizer(upRecognizer)

        // 2.2.2 T2: arrows on the top row are the screen's at press began (Android LiveTvGlassScreen.kt:755-772).
        let topRowRecognizer = LiveTVGlassTopRowPressRecognizer(target: nil, action: nil)
        topRowRecognizer.onBegan = { [weak self] press in
            self?.handleRecognizedTopRowPress(press)
        }
        topRowRecognizer.delegate = self
        topRowPressRecognizer = topRowRecognizer
        view.addGestureRecognizer(topRowRecognizer)

        debugLabel.numberOfLines = 0 // DEBUG lock 2.2.1 T22 — remove in 2.3
        debugLabel.font = UIFont.monospacedSystemFont(ofSize: 22, weight: .regular) // DEBUG lock 2.2.1 T22 — remove in 2.3
        debugLabel.textColor = .white // DEBUG lock 2.2.1 T22 — remove in 2.3
        debugLabel.backgroundColor = UIColor.black.withAlphaComponent(0.7) // DEBUG lock 2.2.1 T22 — remove in 2.3
        debugLabel.isUserInteractionEnabled = false // DEBUG lock 2.2.1 T22 — remove in 2.3
        view.addSubview(debugLabel) // DEBUG lock 2.2.1 T22 — remove in 2.3
        view.bringSubviewToFront(debugLabel) // DEBUG lock 2.2.1 T22 — remove in 2.3
        LiveTVGlassHeldUp.debugRefresh = { [weak self] in self?.refreshDebugLabel() } // DEBUG lock 2.2.1 T22 — remove in 2.3
        refreshDebugLabel() // DEBUG lock 2.2.1 T22 — remove in 2.3
    }

    // DEBUG lock 2.2.1 T22 — remove in 2.3
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutDebugLabel() // DEBUG lock 2.2.1 T22 — remove in 2.3
    }

    // DEBUG lock 2.2.1 T22 — remove in 2.3: right edge inset 60 pt, top 150 pt, 600 wide. Frame only: no view-tree
    // change, as it runs inside viewDidLayoutSubviews (2.2.1 T31).
    private func layoutDebugLabel() {
        let width: CGFloat = 600 // DEBUG lock 2.2.1 T22 — remove in 2.3
        let fitted = debugLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)) // DEBUG lock 2.2.1 T22 — remove in 2.3
        debugLabel.frame = CGRect(x: view.bounds.width - 60 - width, y: 150, width: width, height: fitted.height) // DEBUG lock 2.2.1 T22 — remove in 2.3
    }

    // DEBUG lock 2.2.1 T22 — remove in 2.3
    /// Coalesced (2.2.1 T31): callers run inside focus updates, presses and layout, which must not change the view
    /// tree; one main-queue turn later the text is set, the label laid out and brought front once.
    private func refreshDebugLabel() {
        guard !debugRefreshPending else { return } // 2.2.1 T31
        debugRefreshPending = true // 2.2.1 T31
        DispatchQueue.main.async { [weak self] in // 2.2.1 T31
            guard let self else { return } // 2.2.1 T31
            self.debugRefreshPending = false // 2.2.1 T31
            self.debugLabel.text = LiveTVGlassHeldUp.debugText // DEBUG lock 2.2.1 T22 — remove in 2.3
            guard self.isViewLoaded else { return } // 2.2.1 T31
            self.layoutDebugLabel() // DEBUG lock 2.2.1 T22 — remove in 2.3
            self.view.bringSubviewToFront(self.debugLabel) // 2.2.1 T31
        } // 2.2.1 T31
    }

    func update(
        rootView: Content,
        consumesLeft: @escaping () -> Bool,
        onLeft: @escaping () -> Void,
        onUp: @escaping () -> Void,
        consumesTopRow: @escaping () -> Bool,
        onTopRow: @escaping (MoveCommandDirection) -> Void
    ) {
        self.consumesLeft = consumesLeft
        self.onLeft = onLeft
        self.onUp = onUp
        self.consumesTopRow = consumesTopRow
        self.onTopRow = onTopRow
        self.rootView = rootView
    }

    /// Left is the guide's: the screen says so and the window's focused item is in this controller.
    private var shouldConsumeLeft: Bool {
        guard consumesLeft() else { return false }
        return isHostedFocusItem(viewIfLoaded?.window?.windowScene?.focusSystem?.focusedItem)
    }

    /// Fallback for an Up the rows host did not consume (2.2.1 T24): a guide row is focused, same gate as Left.
    private var shouldConsumeUp: Bool {
        guard consumesLeft() else { return false }
        return isGuideRowItem(viewIfLoaded?.window?.windowScene?.focusSystem?.focusedItem)
    }

    /// 2.2.2 T2: the screen says the top row takes the keys and the focused item is hosted here, not a guide row.
    private var shouldConsumeTopRow: Bool {
        guard consumesTopRow() else { return false }
        return isTopRowItem(viewIfLoaded?.window?.windowScene?.focusSystem?.focusedItem)
    }

    private func isTopRowItem(_ candidate: UIFocusItem?) -> Bool {
        isHostedFocusItem(candidate) && !isGuideRowItem(candidate)
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        let previousIsHosted = isHostedFocusItem(context.previouslyFocusedItem)
            || context.previouslyFocusedView.map { isHostedView($0) } == true
        let nextIsHosted = isHostedFocusItem(context.nextFocusedItem)
            || context.nextFocusedView.map { isHostedView($0) } == true
        let result = focusUpdateAllowed(in: context, previousIsHosted: previousIsHosted, nextIsHosted: nextIsHosted)
        return result
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if LiveTVGlassHeldUp.upIsDown { LiveTVGlassHeldUp.focusMovesThisPress += 1 }
    }

    private func focusUpdateAllowed(
        in context: UIFocusUpdateContext,
        previousIsHosted: Bool,
        nextIsHosted: Bool
    ) -> Bool {
        // Left never moves focus from the guide (cell to "⋯", "⋯" to the sidebar); a swipe runs `onLeft` once.
        if context.focusHeading.contains(.left), previousIsHosted, consumesLeft() {
            if !consumingLeftPress, !swipeLeftPending {
                swipeLeftPending = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.swipeLeftPending = false
                    self.onLeft()
                }
            }
            return false
        }
        // No held-Up veto (2.2.1 T24): Android consumes the Up key (LiveTvGlassGuide.kt:831-838,
        // LiveTvGlassLayout.kt:267-268) and so do the recogniser, the rows host and `pressesBegan` here;
        // shouldUpdateFocus is not asked for every SwiftUI move (build 97). One narrow veto (2.2.1 T32): while a press
        // the guide took (claimed) is down, refuse an Up move leaving the boundary if shouldUpdateFocus is asked about
        // it; moves to hosted targets (guideUp's) pass. Build 98: the move leaving for the sidebar often is not asked.
        let heading = context.focusHeading
        if heading.contains(.up), LiveTVGlassHeldUp.upIsDown, LiveTVGlassUpConsumer.claimedPress != nil,
           previousIsHosted, !nextIsHosted {
            return false
        }
        // 2.2.2 T2: while the top-row recogniser holds its press (Android consumes it, LiveTvGlassScreen.kt:755-772),
        // refuse a move leaving the boundary; moves to hosted targets (topRowMove's) pass.
        if topRowPressRecognizer?.isHoldingPress == true, previousIsHosted, !nextIsHosted {
            return false
        }
        return super.shouldUpdateFocus(in: context)
    }

    // Consume remote and hardware-keyboard Left before the sidebar can handle it; Up from a guide row (2.2.1 T24:
    // Android consumes the key, first press acts, repeats are fastScroll) when the rows host did not.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = upConsumer.began(presses, consume: { shouldConsumeUp }, onUp: {
            onUp()
        })
        if remaining.isEmpty { return }
        if remaining.contains(where: { isLeftPress($0) }), shouldConsumeLeft {
            consumingLeftPress = true
            let otherPresses = excludingLeft(from: remaining)
            if !otherPresses.isEmpty { super.pressesBegan(otherPresses, with: event) }
            return
        }
        super.pressesBegan(remaining, with: event)
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = upConsumer.passing(presses)
        if remaining.isEmpty { return }
        if consumingLeftPress, remaining.contains(where: { isLeftPress($0) }) {
            let otherPresses = excludingLeft(from: remaining)
            if !otherPresses.isEmpty { super.pressesChanged(otherPresses, with: event) }
            return
        }
        super.pressesChanged(remaining, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = upConsumer.ending(presses)
        if remaining.isEmpty { return }
        if consumingLeftPress, remaining.contains(where: { isLeftPress($0) }) {
            consumingLeftPress = false
            onLeft()
            let otherPresses = excludingLeft(from: remaining)
            if !otherPresses.isEmpty { super.pressesEnded(otherPresses, with: event) }
            return
        }
        super.pressesEnded(remaining, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = upConsumer.ending(presses)
        if remaining.isEmpty { return }
        if consumingLeftPress, remaining.contains(where: { isLeftPress($0) }) {
            consumingLeftPress = false
            let otherPresses = excludingLeft(from: remaining)
            if !otherPresses.isEmpty { super.pressesCancelled(otherPresses, with: event) }
            return
        }
        super.pressesCancelled(remaining, with: event)
    }

    private func isHostedView(_ candidate: UIView) -> Bool {
        guard let hostedView = viewIfLoaded else { return false }
        return candidate === hostedView || candidate.isDescendant(of: hostedView)
    }

    private func isHostedFocusItem(_ candidate: UIFocusItem?) -> Bool {
        guard let candidate else { return false }
        var environment: any UIFocusEnvironment = candidate
        while true {
            if environment === self { return true }
            guard let parent = environment.parentFocusEnvironment else { return false }
            environment = parent
        }
    }

    /// The item is inside a `LiveTVGlassGuideRowsHost` below this controller (a guide row, not the top row).
    private func isGuideRowItem(_ candidate: UIFocusItem?) -> Bool {
        guard let candidate else { return false }
        var environment: any UIFocusEnvironment = candidate
        while true {
            if environment is LiveTVGlassGuideRowsHost { return true }
            if environment === self { return false }
            guard let parent = environment.parentFocusEnvironment else { return false }
            environment = parent
        }
    }

    private func excludingLeft(from presses: Set<UIPress>) -> Set<UIPress> {
        Set(presses.filter { !isLeftPress($0) })
    }

    private func isLeftPress(_ press: UIPress) -> Bool {
        press.type == .leftArrow || press.key?.keyCode == .keyboardLeftArrow
    }

    private func isUpPress(_ press: UIPress) -> Bool {
        LiveTVGlassUpConsumer.isUpPress(press)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        if gestureRecognizer === upPressRecognizer {
            let receives = isUpPress(press) && shouldConsumeUp
            if receives { upPressRecognizer?.consumeLatched = true } // 2.2.1 T34: latch for the failure requirement
            return receives
        }
        if gestureRecognizer === topRowPressRecognizer {
            let receives = LiveTVGlassTopRowPressRecognizer.isArrowPress(press) && shouldConsumeTopRow // 2.2.2 T2
            if receives { topRowPressRecognizer?.consumeLatched = true } // latch for the failure requirement
            return receives
        }
        guard gestureRecognizer === leftPressRecognizer else { return false }
        return isLeftPress(press) && shouldConsumeLeft
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === upPressRecognizer {
            // 2.2.1 T34: never fail the window's held-press recogniser (its timer and upEnded need the press) or the
            // Left recogniser (both down would wait on each other); answer from the latch, then the live state.
            if otherGestureRecognizer === upPressRecognizer || otherGestureRecognizer === leftPressRecognizer
                || otherGestureRecognizer === topRowPressRecognizer // 2.2.2 T2
                || otherGestureRecognizer is LiveTVGlassHeldPressRecognizer { return false }
            return (upPressRecognizer?.consumeLatched ?? false) || shouldConsumeUp
        }
        if gestureRecognizer === topRowPressRecognizer {
            // 2.2.2 T2, as the Up branch: never fail itself, the Up, Left or window held-press recognisers.
            if otherGestureRecognizer === topRowPressRecognizer || otherGestureRecognizer === upPressRecognizer
                || otherGestureRecognizer === leftPressRecognizer
                || otherGestureRecognizer is LiveTVGlassHeldPressRecognizer { return false }
            return (topRowPressRecognizer?.consumeLatched ?? false) || shouldConsumeTopRow
        }
        guard gestureRecognizer === leftPressRecognizer,
              otherGestureRecognizer !== leftPressRecognizer,
              otherGestureRecognizer !== upPressRecognizer, // 2.2.1 T34: see the Up branch
              otherGestureRecognizer !== topRowPressRecognizer, // 2.2.2 T2: see the top-row branch
              shouldConsumeLeft else { return false }
        return true
    }

    private func handleRecognizedLeftPress() {
        // Recognition cancels the delayed responder press; clear its fallback so it cannot move twice.
        consumingLeftPress = false
        onLeft()
    }

    /// 2.2.1 T32: the recogniser acts once per press; the consumers then swallow it without acting.
    private func handleRecognizedUpPress(_ press: UIPress) {
        guard LiveTVGlassUpConsumer.claim(press) else { return }
        onUp()
    }

    /// 2.2.2 T2: one call per press, at began (Android acts on ACTION_DOWN, LiveTvGlassScreen.kt:755-772).
    private func handleRecognizedTopRowPress(_ press: UIPress) {
        let direction: MoveCommandDirection
        switch press.type {
        case .upArrow:
            direction = .up
        case .downArrow:
            direction = .down
        case .leftArrow:
            direction = .left
        case .rightArrow:
            direction = .right
        default:
            switch press.key?.keyCode {
            case .keyboardUpArrow?:
                direction = .up
            case .keyboardDownArrow?:
                direction = .down
            case .keyboardLeftArrow?:
                direction = .left
            case .keyboardRightArrow?:
                direction = .right
            default:
                return
            }
        }
        onTopRow(direction)
    }
}

/// Zero-size host that installs `LiveTVGlassHeldPressRecognizer` on its window while it is in the guide panel.
struct LiveTVGlassHeldKeyInstaller: UIViewRepresentable {
    let onHeld: (Int) -> Void

    func makeUIView(context: Context) -> HostView {
        let view = HostView(frame: .zero)
        view.onHeld = onHeld
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        uiView.onHeld = onHeld
    }

    static func dismantleUIView(_ uiView: HostView, coordinator: ()) {
        uiView.uninstall()
    }

    final class HostView: UIView {
        var onHeld: (Int) -> Void = { _ in }
        private let recognizer: LiveTVGlassHeldPressRecognizer
        private weak var installedWindow: UIWindow?

        override init(frame: CGRect) {
            recognizer = LiveTVGlassHeldPressRecognizer(target: nil, action: nil)
            super.init(frame: frame)
            isUserInteractionEnabled = false
            recognizer.onHeld = { [weak self] sign in
                self?.onHeld(sign)
            }
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard installedWindow !== window else { return }
            uninstall()
            if let window {
                window.addGestureRecognizer(recognizer)
                installedWindow = window
            }
        }

        func uninstall() {
            installedWindow?.removeGestureRecognizer(recognizer)
            installedWindow = nil
        }
    }
}
