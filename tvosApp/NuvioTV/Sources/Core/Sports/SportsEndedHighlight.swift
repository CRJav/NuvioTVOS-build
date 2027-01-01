/// What can be highlighted in the window of a finished game, from top to bottom.
enum SportsEndedRow: Hashable, Sendable {
    case finalScore, recording, replay, playFromStart, done
}

/// Where the highlight goes in the window of a finished game. It starts on Done, never on the score.
struct SportsEndedHighlight: Equatable {
    static let start = SportsEndedRow.done

    /// Until the first row is found or the viewer moves.
    private var waitsForFirst = true

    /// The highlight is on `row` now; nil, as under another screen, is no move of the viewer.
    mutating func noteFocus(_ row: SportsEndedRow?) {
        if let row, row != Self.start { waitsForFirst = false }
    }

    /// The found rows changed. Returns the row that takes the highlight, or nil if it stays.
    mutating func found(_ choices: [SportsEndedChoice]) -> SportsEndedRow? {
        guard waitsForFirst, let first = choices.first else { return nil }
        waitsForFirst = false
        return first.row
    }

    /// "Show final score" was pressed and goes away. Returns the row that takes the highlight.
    mutating func finalScoreShown(_ choices: [SportsEndedChoice]) -> SportsEndedRow {
        waitsForFirst = false
        return choices.first?.row ?? .done
    }
}
