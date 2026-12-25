import Testing
@testable import AetherEngine

/// AE#446 follow-up (Nuvio host patch): how soon the outage watcher swaps once the source cuts again.
///
/// The field case: the item played out at 0 s, the source cut its first segment about 0.8 s later and
/// the second about 1.1 s after that, and the swap came only at the 3 s look.
@Suite("AE#446 outage resume look")
struct Issue446OutageResumeLookTests {

    /// Drives the watcher's own two decisions on a clock of its own. `ahead` is what is cut above the
    /// place held at that time, nil while the source has cut nothing.
    private func swap(until limit: Double = 60, targetDuration: Double? = 3,
                      ahead: (Double) -> Double?, producerCanSay: Bool = true)
        -> (at: Double, ahead: Double)? {
        var now = 0.0
        var fullLookFrom = 0.0
        while now < limit {
            // The floor stands for a sleep that never returns at the very same instant.
            now += max(0.001, LiveEdgePolicy.outageResumeNextLookSeconds(sinceFullLook: now - fullLookFrom))
            let since = now - fullLookFrom
            let cut = ahead(now)
            if LiveEdgePolicy.outageResumeSwaps(
                productionResumed: cut != nil, aheadSeconds: producerCanSay ? cut : nil,
                targetDuration: targetDuration, sinceFullLook: since) {
                return (now, cut ?? 0)
            }
            if since >= LiveEdgePolicy.outageResumeFullLookSeconds { fullLookFrom = now }
        }
        return nil
    }

    @Test("a source that is back swaps at its second cut, not at the 3 s look")
    func swapsAtTheSecondCut() throws {
        let result = try #require(swap(ahead: { $0 < 0.8 ? nil : ($0 < 1.9 ? 2.1 : 4.1) }))
        #expect(result.at >= 1.9)
        // A set time, not the constant: with the 3 s look alone this is 3.0.
        #expect(result.at <= 2.2)
        #expect(result.ahead == 4.1)
    }

    @Test("a look in between never swaps onto less than the fresh item needs")
    func thinWindowWaits() {
        for ahead in [0.1, 2.1, 3.0, 3.9] {
            #expect(!LiveEdgePolicy.outageResumeSwaps(
                productionResumed: true, aheadSeconds: ahead, targetDuration: 3, sinceFullLook: 0.25))
        }
        #expect(LiveEdgePolicy.outageResumeSwaps(
            productionResumed: true, aheadSeconds: 4.0, targetDuration: 3, sinceFullLook: 0.25))
        #expect(!LiveEdgePolicy.outageResumeSwaps(
            productionResumed: true, aheadSeconds: 6.0, targetDuration: 6, sinceFullLook: 0.25))
    }

    @Test("the 3 s look still swaps onto whatever is there, so nothing comes later than before")
    func fullLookIsUnchanged() throws {
        let thin = try #require(swap(ahead: { $0 < 0.8 ? nil : 2.1 }))
        #expect(abs(thin.at - 3) < 0.01)
        let mute = try #require(swap(ahead: { $0 < 4 ? nil : 8 }, producerCanSay: false))
        #expect(abs(mute.at - 6) < 0.02)
        let unsealed = try #require(swap(targetDuration: nil, ahead: { _ in 8 }))
        #expect(abs(unsealed.at - 3) < 0.01)
    }

    @Test("a source that stays down is waited for, however long")
    func longOutageWaits() {
        #expect(swap(until: 600, ahead: { _ in nil }) == nil)
        #expect(!LiveEdgePolicy.outageResumeSwaps(
            productionResumed: false, aheadSeconds: 30, targetDuration: 3, sinceFullLook: 3))
    }
}
