/// The held OK that opened a game's channels. Its release must not press what stands under the highlight by then. Whether tvOS
/// reports the release is not certain once a window covers the page, so the hold also ends with the next OK, and after it kept
/// one action back: a press is released only once. So at most one press is ever lost.
final class SportsHeldPress {
    private var isHeld = false

    func began() { isHeld = true }

    /// It was released, OK went down anew, or the page is back.
    func ended() { isHeld = false }

    /// Asked by every action that the release could set off. False: it is the held press, do nothing.
    func allowsAction() -> Bool {
        defer { isHeld = false }
        return !isHeld
    }
}
