import Foundation
import Testing
@testable import AetherEngine

/// Every wait here is on the event itself (`waitFor`), with no clock of its own. A 2 s deadline used to stand
/// on the first close; it is gone, not lengthened. It measured whether a busy cooperative pool scheduled
/// three hops (the close task, its queue task and the detached waiter) within 2 s, not the engine, and
/// `TestWaiting.swift` forbids a deadline on a step that has to happen. The time limit only catches a hang.
@Suite(.timeLimit(.minutes(3)))
struct FrameExtractorLifecycleTests {
    @Test("bounded local stills do not reopen a context after auxiliary close starts")
    func boundedLocalStillIsRejectedDuringAuxiliaryClose() async throws {
        let barrier = ContextCloseBarrier()
        // A failed wait must not leave the decode queue held; a second signal is harmless.
        defer { barrier.releaseFirstClose() }
        let extractor = FrameExtractor(
            testingReader: DataIOReader(data: try ProbeTestFixtures.hdr10Plus()),
            formatHint: "mp4",
            beforeContextClose: { barrier.holdFirstClose() }
        )

        let close = Task { await extractor.closeAuxiliaryContext() }
        try await waitFor { barrier.closeCount == 1 }

        let stillTask = Task {
            await extractor.boundedLocalStill(at: 0, refined: false, maxWidth: 64, isCancelled: { false })
        }
        try await waitFor { await extractor.boundedLocalStillCallCountForTesting == 1 }
        #expect(await extractor.boundedLocalStillCallCountForTesting == 1,
                "the still request should reach the extractor while close is held")

        barrier.releaseFirstClose()
        let still = await stillTask.value
        await close.value
        #expect(still.map { _ in true } == nil)
        #expect(!(await extractor.isContextOpenForTesting), "the stale still must not reopen the closed context")
        await extractor.shutdown()
    }

    @Test("overlapping auxiliary closes share teardown and keep admission closed")
    func overlappingAuxiliaryClosesCoalesce() async throws {
        let barrier = ContextCloseBarrier()
        // A failed wait must not leave the decode queue held; a second signal is harmless.
        defer { barrier.releaseFirstClose() }
        let extractor = FrameExtractor(
            testingReader: DataIOReader(data: Data()),
            formatHint: "mp4",
            beforeContextClose: { barrier.holdFirstClose() }
        )

        let firstClose = Task { await extractor.closeAuxiliaryContext() }
        try await waitFor { barrier.closeCount == 1 }

        let secondClose = Task { await extractor.closeAuxiliaryContext() }
        try await waitFor { await extractor.coalescedContextCloseCountForTesting == 1 }
        #expect(await extractor.coalescedContextCloseCountForTesting == 1,
                "the second caller should join the in-flight teardown")
        #expect(await extractor.isClosingContextForTesting)
        #expect(await extractor.thumbnail(at: 0) == nil)

        // Cancellation belongs to this caller; it must not cancel the shared queue close.
        firstClose.cancel()
        barrier.releaseFirstClose()
        await firstClose.value
        await secondClose.value

        #expect(!(await extractor.isClosingContextForTesting))
        #expect(barrier.closeCount == 1)

        await extractor.shutdown()
        #expect(await extractor.thumbnail(at: 0) == nil)
    }
}

private final class ContextCloseBarrier: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var count = 0

    var closeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func holdFirstClose() {
        lock.lock()
        count += 1
        let shouldHold = count == 1
        lock.unlock()
        guard shouldHold else { return }
        release.wait()
    }

    func releaseFirstClose() {
        release.signal()
    }
}
