import Foundation

/// Which scores may be seen: all of them (the setting), or only those of games the viewer asked for.
public struct SportsScoreVisibility: Hashable, Sendable {
    public var showsAllScores: Bool
    /// `SportsGame.id` of finished games whose score the viewer chose to see.
    public var shownGameIDs: Set<String>

    public init(showsAllScores: Bool, shownGameIDs: Set<String> = []) {
        self.showsAllScores = showsAllScores
        self.shownGameIDs = shownGameIDs
    }

    /// The one place that decides whether anything about a game's result may be shown.
    /// A single game can only be named once it is over: a live one stays hidden.
    public func showsScore(of game: SportsGame) -> Bool {
        switch game.state {
        case .scheduled, .postponed, .cancelled: false
        case .live: showsAllScores
        case .finished: showsAllScores || shownGameIDs.contains(game.id)
        }
    }
}

/// The score and clock of a game whose score may be seen.
public struct SportsGameResult: Hashable, Sendable {
    public struct Side: Hashable, Sendable {
        public let teamID: String
        public let score: String?
        /// Only true once the game is over.
        public let isWinner: Bool
    }

    /// ESPN's short status ("2:07 - 3rd", "Final/OT").
    public let statusText: String?
    public let period: Int?
    public let clockSeconds: Int?
    public let displayClock: String?
    /// In the order of `SportsGame.competitors`.
    public let sides: [Side]
}

/// What the status line says.
public enum SportsGameStatus: Hashable, Sendable {
    /// Not started. `confirmed` is false while only the day is known.
    case startTime(confirmed: Bool)
    case live
    case ended
    case postponed
    case cancelled
    /// ESPN's own text, only when the score may be seen.
    case detail(String)
}

extension SportsGame {
    /// The score and clock; nil when `visibility` hides them or the game has not started.
    public func result(_ visibility: SportsScoreVisibility) -> SportsGameResult? {
        guard visibility.showsScore(of: self) else { return nil }
        return SportsGameResult(
            statusText: statusDetail,
            period: period,
            clockSeconds: clockSeconds,
            displayClock: displayClock,
            sides: competitors.map { side in
                SportsGameResult.Side(
                    teamID: side.teamID,
                    score: side.score,
                    isWinner: state == .finished && side.winner == true
                )
            }
        )
    }

    public func status(_ visibility: SportsScoreVisibility) -> SportsGameStatus {
        if let text = result(visibility)?.statusText { return .detail(text) }
        switch state {
        case .scheduled: return .startTime(confirmed: isTimeConfirmed)
        case .live: return .live
        case .finished: return .ended
        case .postponed: return .postponed
        case .cancelled: return .cancelled
        }
    }

    /// "Colorado 17 – Cincinnati 24", away first; nil unless the game is over, may be seen and has both scores.
    public func finalScoreText(_ visibility: SportsScoreVisibility) -> String? {
        guard state == .finished, competitors.count == 2, let sides = result(visibility)?.sides,
              let away = sides[0].score, let home = sides[1].score else { return nil }
        return "\(competitors[0].shortName) \(away) – \(competitors[1].shortName) \(home)"
    }
}

/// What the channel chooser of a game shows. A finished game never lists live channels.
public struct SportsChooserContent<Option> {
    /// Empty for a finished game.
    public let options: [Option]
    public let hasEnded: Bool
    /// Only for a finished game whose score may be seen.
    public let finalScore: String?

    public init(game: SportsGame, options: [Option], visibility: SportsScoreVisibility) {
        hasEnded = game.state == .finished
        self.options = hasEnded ? [] : options
        finalScore = game.finalScoreText(visibility)
    }
}

extension SportsChooserContent: Equatable where Option: Equatable {}
extension SportsChooserContent: Hashable where Option: Hashable {}
extension SportsChooserContent: Sendable where Option: Sendable {}
