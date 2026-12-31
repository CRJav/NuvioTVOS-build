import Foundation

/// What the source list shows when add-ons answer one after another, and where its highlight goes (2.5 T21). Until the
/// viewer moves, everything is shown and the first playable row has the highlight. After that nothing down to his row
/// changes: rows that belong below come in, the others wait.
struct StreamPickerArrival: Equatable {
    /// One focusable place of the list, in screen order.
    struct Row: Equatable {
        /// Its focus id.
        let id: String
        /// The id of the source it plays; a recommendation card keeps its focus id when its source changes.
        let sourceID: String
        let isPlayable: Bool
        /// A Usenet release known incomplete when the list was last built for it.
        let isIncomplete: Bool

        var isCard: Bool { id.hasPrefix(StreamRecommendationCards.focusPrefix) }

        func isSame(as other: Row) -> Bool { id == other.id && sourceID == other.sourceID }
    }

    enum Highlight: Equatable {
        case stay
        case all
        case row(String)
    }

    let rows: [Row]
    /// Something waits above the viewer's row.
    let holds: Bool
    let waitingAbove: Int
    let highlight: Highlight
    /// Another source, or another place, is under the highlight now: Select waits a moment.
    let guardsSelect: Bool

    var rowIDs: [String] { rows.map(\.id) }

    /// `highlight`: the focus id that has the highlight or is about to get it. `awaitsFirstHighlight`: no row ever had it
    /// and it is still on "All" or nowhere, so a key pressed too early does not leave it there.
    static func decide(
        shown: [Row],
        candidate: [Row],
        highlight: String?,
        viewerMoved: Bool,
        awaitsFirstHighlight: Bool,
        isBackground: Bool,
        allowHold: Bool,
        addonIsLoading: Bool
    ) -> StreamPickerArrival {
        func result(_ rows: [Row], waiting: Int? = nil, _ target: Highlight = .stay) -> StreamPickerArrival {
            let after: String?
            switch target {
            case .stay: after = highlight
            case .all: after = nil
            case .row(let id): after = id
            }
            return StreamPickerArrival(
                rows: rows,
                holds: waiting != nil,
                waitingAbove: waiting ?? 0,
                highlight: target,
                guardsSelect: !isSamePlace(highlight, in: shown, as: after, in: rows)
            )
        }

        guard viewerMoved, !awaitsFirstHighlight else {
            return result(candidate, firstHighlight(in: candidate, addonIsLoading: addonIsLoading))
        }
        guard isBackground, allowHold, let highlight,
              let place = shown.firstIndex(where: { $0.id == highlight }),
              let newPlace = candidate.firstIndex(where: { $0.id == highlight }) else { return result(candidate) }

        let sameAbove = shown[..<place].elementsEqual(candidate.prefix(place)) { $0.isSame(as: $1) }
        if sameAbove, newPlace == place, shown[place].isSame(as: candidate[place]) { return result(candidate) }

        let candidateIDs = candidate.map(\.id)
        var head = shown
        var anchorID = highlight
        var target = Highlight.stay
        // A Usenet release found incomplete under him: the row that passes it takes the highlight. One already known
        // incomplete when he went to it, or that keeps its place among the rows he sees, is a row like any other.
        let isFoundIncomplete = candidate[newPlace].isIncomplete && !shown[place].isIncomplete
        if !shown[place].isCard, let replacement = StreamPickerListBuilder.rowTakingPlace(
            of: highlight, wasAt: place, in: candidateIDs, isIncomplete: { _ in isFoundIncomplete }
        ) {
            if sameAbove { return result(candidate, .row(replacement)) }
            let passing = Set(candidateIDs[..<newPlace])
            if let next = shown[(place + 1)...].first(where: { passing.contains($0.id) }) {
                head.remove(at: place)
                anchorID = next.id
                target = .row(next.id)
            }
        }

        guard let anchor = head.firstIndex(where: { $0.id == anchorID }),
              let newAnchor = candidateIDs.firstIndex(of: anchorID) else { return result(candidate) }
        // The last-played row and the cards come from one ranking, so they stay together.
        let end = max(anchor, head.lastIndex(where: \.isCard) ?? 0)
        var rows = Array(head[...end])
        var used = Set(rows.map(\.id))
        let above = Set(candidateIDs[..<newAnchor])
        rows += shown.filter { above.contains($0.id) && used.insert($0.id).inserted }
        rows += candidate[(newAnchor + 1)...].filter { !$0.isCard && used.insert($0.id).inserted }
        // What is known of a row by now is remembered also where the row stays; the cards stay as shown.
        let newRows = Dictionary(candidate.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rows = rows.map { row in
            guard !row.isCard, let new = newRows[row.id], new.isSame(as: row) else { return row }
            return new
        }

        // A new card repeats a source of the list, so it is not counted as a new one.
        let shownIDs = Set(shown.map(\.id))
        var waiting = 0
        if case .changedAboveAnchor(let count) = StreamPickerListBuilder.anchorChange(
            from: head.map(\.id),
            to: candidate.filter { !$0.isCard || shownIDs.contains($0.id) }.map(\.id),
            anchorID: anchorID
        ) { waiting = count }
        return result(rows, waiting: waiting, target)
    }

    /// The first playable row. Without one: "All" while an add-on is loading or nothing is listed, else the first row.
    static func firstHighlight(in rows: [Row], addonIsLoading: Bool) -> Highlight {
        if let row = rows.first(where: \.isPlayable) { return .row(row.id) }
        guard !addonIsLoading, let first = rows.first else { return .all }
        return .row(first.id)
    }

    /// Whether the highlight going from `held` to `new` is the viewer's doing: not while a claim is open (a refused claim
    /// falls back to the old row), and not when the held row left the screen.
    static func isViewerMove(from held: String?, to new: String, claimed: String?, heldIsOnScreen: Bool) -> Bool {
        guard claimed == nil, let held, held != new else { return false }
        return heldIsOnScreen
    }

    /// The list in screen order. `streams` and `rowIDs` have the last-played row on top; `cards` only with Nuvio
    /// Recommended, which draws them between that row and the others.
    static func layout(
        streams: [NuvioStream],
        rowIDs: [String],
        cards: StreamRecommendationCards?,
        lastPlayedRowID: String?,
        isIncomplete: (NuvioStream) -> Bool
    ) -> [Row] {
        func row(_ stream: NuvioStream, id: String) -> Row {
            Row(
                id: id,
                sourceID: stream.id,
                isPlayable: StreamRecommendationCards.isPlayable(stream),
                isIncomplete: isIncomplete(stream)
            )
        }
        let rows = zip(streams, rowIDs).map { row($0, id: $1) }
        guard let cards else { return rows }
        return rows.filter { $0.id == lastPlayedRowID }
            + cards.shown.map { row($0.stream, id: $0.focusID) }
            + rows.filter { $0.id != lastPlayedRowID }
    }

    private static func isSamePlace(_ old: String?, in oldRows: [Row], as new: String?, in newRows: [Row]) -> Bool {
        let before = oldRows.firstIndex { $0.id == old }
        let after = newRows.firstIndex { $0.id == new }
        guard let before, let after else { return before == nil && after == nil }
        return before == after && oldRows[before].sourceID == newRows[after].sourceID
    }
}

/// The cards of Nuvio Recommended: the overall pick, then the best of each resolution. A source that has the overall card
/// or the last-played row gets no second one.
struct StreamRecommendationCards {
    static let focusPrefix = "recommended::"
    static let speedCheckCandidateCount = 3

    /// The best source of all, also when it is the last-played one, which has no card.
    let pick: NuvioStream?
    let overall: NuvioStream?
    let byResolution: [(resolution: Int, stream: NuvioStream)]

    /// `ranked`: best first. `verdicts`: speed checks by stream id; a slow top pick gives way to the best one that keeps
    /// up with its resolution.
    init(ranked: [NuvioStream], verdicts: [String: StreamSpeedVerdict], lastPlayedID: String?) {
        let pick = StreamSpeedRanking.overallPick(ranked: Self.speedCandidates(in: ranked), verdicts: verdicts)
        self.pick = pick
        overall = pick?.id == lastPlayedID ? nil : pick
        byResolution = StreamPickerListBuilder.recommendedByResolution(from: ranked)
            .filter { $0.stream.id != pick?.id && $0.stream.id != lastPlayedID }
    }

    /// In screen order.
    var shown: [(focusID: String, stream: NuvioStream)] {
        let best = overall.map { [(focusID: Self.focusPrefix + "overall", stream: $0)] } ?? []
        return best + byResolution.map { (focusID: Self.focusPrefix + "\($0.resolution)", stream: $0.stream) }
    }

    /// The top sources, which get a speed verdict from what they report (never by opening them).
    static func speedCandidates(in ranked: [NuvioStream]) -> [NuvioStream] {
        Array(ranked.lazy.filter {
            isPlayable($0) && StreamPickerListBuilder.resolution(for: $0) > 0
        }.prefix(speedCheckCandidateCount))
    }

    static func isPlayable(_ stream: NuvioStream) -> Bool {
        !stream.isNotPlayable && stream.unavailabilityReason == nil
    }
}
