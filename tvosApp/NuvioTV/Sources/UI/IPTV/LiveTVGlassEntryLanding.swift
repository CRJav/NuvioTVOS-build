import Foundation

/// Whether a focus claim of the glass Live TV screen has landed (2.4 T78, device check 5 new fault 3). A claim is a
/// `@FocusState` write, which tvOS drops without a word when its row is not drawn or not enabled yet; closing the
/// folder list then left the highlight in the top bar. The screen asks `step` every `interval` after a claim and
/// claims again while focus is in the bar or nowhere. Once the claim landed the checks end, so a later move to the
/// bar is the viewer's own and is left alone.
struct LiveTVGlassEntryLanding {
    /// Where UIKit's focus is.
    enum Focus {
        case topBar, nothing, elsewhere
    }

    /// The screen's own focus field against the claim's target.
    enum Field {
        case target, other, none
    }

    enum Step: Equatable {
        case wait, claimAgain, landed, standDown
    }

    static let interval: TimeInterval = 0.1
    /// 2 s of checks.
    static let maxChecks = 20
    /// A claim gets this many checks to land before the next one.
    static let checksPerClaim = 2
    /// Landed only when seen twice in a row: the closing panel can still move focus once.
    static let landedChecksNeeded = 2

    private(set) var claimsAgain = 0
    private var checks = 0
    private var checksSinceClaim = 0
    private var landedChecks = 0

    /// `blocked`: a panel, menu or dialog is open, or the top bar holds the highlight (T51). `claimPending`: the guide
    /// has not taken the claim yet.
    mutating func step(focus: Focus, field: Field, claimPending: Bool, blocked: Bool) -> Step {
        checks += 1
        checksSinceClaim += 1
        guard !blocked, checks <= Self.maxChecks else { return .standDown }
        guard !claimPending else { return .wait }
        switch focus {
        case .elsewhere:
            switch field {
            case .target:
                landedChecks += 1
                return landedChecks >= Self.landedChecksNeeded ? .landed : .wait
            case .other:
                return .standDown // the viewer moved on inside the screen
            case .none:
                landedChecks = 0
                return .wait
            }
        case .topBar, .nothing:
            landedChecks = 0
            guard checksSinceClaim >= Self.checksPerClaim else { return .wait }
            checksSinceClaim = 0
            claimsAgain += 1
            return .claimAgain
        }
    }

    /// A guide that arrives by itself does not pull focus out of the bar when the viewer went there: the screen had
    /// focus in this visit and no claim of ours is still open.
    static func arrivalWaits(focusInTopBar: Bool, screenHadFocus: Bool, claimOpen: Bool) -> Bool {
        focusInTopBar && screenHadFocus && !claimOpen
    }
}
