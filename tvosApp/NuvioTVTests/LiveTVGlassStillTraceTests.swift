import XCTest
@testable import NuvioTV

/// 2.4 T95 (device check 6, new fault A): what the live trace keeps about a picture that stands still. The engine lines are
/// the ones of the check's exports r5 and c6b.
final class LiveTVGlassStillTraceTests: XCTestCase {
    private typealias Detail = LiveTVGlassTraceDetail

    private func stored(_ event: String, _ index: Int = 0) -> String { "14:52:13.\(100 + index % 900) p13935 \(event)" }

    private func slowRead(_ ms: Int) -> String {
        "[AVIOReader] slow read: \(ms)ms at offset=19701514 detour=0(0ms,0fetch) stallWaits=1(\(ms)ms,1signaled) tailWaits=0(0ms) "
            + "reconnects=0 backoff=0ms lockWait=0ms connect=0ms staleGenDropped=0b iters=2 unaccounted=0ms gen=1->1 "
            + "origin=1inflight/6peak limit=1"
    }

    func testWhichEngineLinesAreKept() {
        XCTAssertEqual(
            Detail.event(engineLine: slowRead(19_794)),
            "eng-slow slow read: 19794ms at offset=19701514 stallWaits=1(19794ms,1signaled) reconnects=0 connect=0ms unaccounted=0ms gen=1->1"
        )
        XCTAssertNotNil(Detail.event(engineLine: slowRead(7_000)))
        XCTAssertNil(Detail.event(engineLine: slowRead(6_999)))
        XCTAssertEqual(
            Detail.event(engineLine: "[VideoSegmentProvider] #446 the source is cutting again; the window is live once more for the next item"),
            "eng-446 #446 the source is cutting again; the window is live once more for the next item"
        )
        XCTAssertNil(Detail.event(engineLine: "[AetherEngine] #446 placement audit: item clock 29.84s in item range 0.00..52.49s"))
        XCTAssertEqual(
            Detail.event(engineLine: "[AetherEngine] #65 nudge did not revive the consumer; reloading item at 31.28s"),
            "eng-65 #65 nudge did not revive the consumer; reloading item at 31.28s"
        )
        XCTAssertNil(Detail.event(engineLine: "[HLSSegmentProducer] #65 ledger seg-2 base=0 itemAxis=7.925s"))
        XCTAssertEqual(Detail.event(engineLine: "[NativeAVPlayerHost] #42 didPlayToEndTime"), "eng-end #42 didPlayToEndTime")
        let step = "[HLSSegmentProducer] live seg-16 finalized: start=31.481s dur=2.002s sound=31.415..33.299s"
        XCTAssertEqual(
            Detail.event(engineLine: step + " [DISCONTINUITY]"),
            "eng-step live seg-16 finalized: start=31.481s dur=2.002s sound=31.415..33.299s [DISCONTINUITY]"
        )
        XCTAssertNil(Detail.event(engineLine: step))
        // 2.4 T104: whole, or the export could not show what the player held.
        let stand = "standstill: resume after 1.0s item=1234 at=12345.6s held=2.1s cut=12.2s td=3 waiting=1 fetched=12"
        XCTAssertEqual(Detail.event(engineLine: "[AetherEngine] " + stand), "eng-stand " + stand)
        XCTAssertNotNil(Detail.event(
            engineLine: "[AetherEngine] live playlist timing changed; replacing item at 153.40s, the place it held (new playlist URL)"))
        XCTAssertNil(Detail.event(engineLine: "[AetherEngine] memprobe t=30s physFP=540MB"))
    }

    func testNoAddressAndNoEndlessLine() throws {
        let line = "[AetherEngine] #446 lost http://my.host:8000/live/one/two.ts at 192.168.1.100 " + String(repeating: "x", count: 500)
        let event = try XCTUnwrap(Detail.event(engineLine: line))
        XCTAssertTrue(event.hasPrefix("eng-446 #446 lost [url] at [address] x"))
        XCTAssertLessThanOrEqual(event.count, Detail.maximumEngineTextLength + 8)
    }

    /// However often the fault comes back, an open and a stop stay where they were.
    func testAFloodOfTheseLinesCostsNoOpenAndNoStop() {
        let opens = (0..<200).map { stored($0 % 2 == 0 ? "open site=zap ch=My TV u=80728\($0 % 10)" : "stop reason=zap pending=1", $0) }
        var ring: [String] = []
        for open in opens {
            ring.append(open)
            for kind in Detail.allCases { for index in 0..<20 { ring.append(stored("\(kind.rawValue) \(index)", index)) } }
        }
        let kept = Detail.pruned(ring) { $0 }
        XCTAssertEqual(kept.filter { Detail.of(traceLine: $0) == nil }, opens)
        for kind in Detail.allCases {
            XCTAssertEqual(kept.filter { Detail.of(traceLine: $0) == kind }.count, kind.maximumKept)
        }
        XCTAssertEqual(kept.count - opens.count, 76) // was 66 before 2.4 T109; 2.5 T3's `eng-gap` took its 4 from two others
        XCTAssertEqual(kept.last, ring.last)
    }

    // MARK: - Where the item ended (2.4 T109)

    /// A full trace drops the oldest other line first; the ends and the catch-up readings go only when nothing else is left.
    func testItemEndsAndCatchUpReadingsLeaveLast() {
        let end = stored("eng-end item at=1.00s"), start = stored("catch-edge start at=1.00s")
        let opens = (0..<10).map { stored("open site=zap \($0)", $0) }
        let ring = [end, start] + opens
        XCTAssertEqual(Detail.newest(ring, maximum: 12) { $0 }, ring)
        XCTAssertEqual(Detail.newest(ring, maximum: 4) { $0 }, [end, start] + opens.suffix(2))
        XCTAssertEqual(Detail.newest(ring, maximum: 1) { $0 }, [start])
        XCTAssertEqual(Detail.newest(ring, maximum: 0) { $0 }, [])
        // The ring drops one line at a time (2.4 T111) and ends up the same.
        var one = ring
        while let index = Detail.firstToDrop(one, text: { $0 }) {
            one.remove(at: index)
            XCTAssertEqual(one, Detail.newest(ring, maximum: one.count) { $0 }, "\(one.count)")
        }
        XCTAssertEqual(one, [])
        XCTAssertEqual(Detail.newest([stored("eng-65 a"), opens[0]], maximum: 1) { $0 }, [opens[0]])
    }

    /// The export's own cut keeps them too, although they are the oldest lines of the trace.
    func testTheExportKeepsAnOldItemEnd() throws {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let old = [stored("catch-edge start at=1.00s"), stored("eng-end item at=2.00s"), stored("catch-edge end at=2.00s")]
        let opens = (0..<590).map { stored("open site=player-zap \($0) " + String(repeating: "y", count: 200)) }
        let report = PlaybackDiagnosticsExportReport(
            exportedAt: at, appVersion: "1", build: "1", osVersion: "1", playback: nil, audioSession: nil, httpErrors: [], recentLogs: [],
            timeline: nil, liveTrace: (old + opens).map { .init(timestamp: at, source: "LiveTVGlassTrace", message: $0) }
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let trace = try XCTUnwrap(
            decoder.decode(PlaybackDiagnosticsExportReport.self, from: XCTUnwrap(report.encoded())).liveTrace
        ).map(\.message)
        XCTAssertLessThan(trace.count, old.count + opens.count)
        XCTAssertEqual(Array(trace.prefix(3)), old)
        XCTAssertEqual(trace.last, opens.last)
    }

    /// 2.4.1 T3: beside a live trace the release's sound lines go first, so they never cost a trace line.
    func testSoundLinesGoBeforeTheTrace() throws {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let opens = (0..<20).map { stored("open site=player-zap \($0)") }
        func report(sound: Int) -> PlaybackDiagnosticsExportReport {
            PlaybackDiagnosticsExportReport(
                exportedAt: at, appVersion: "1", build: "1", osVersion: "1", playback: nil, audioSession: nil, httpErrors: [],
                bitstreamLogs: sound == 0 ? nil : (0..<sound).map { _ in
                    .init(timestamp: at, source: "AetherEngine", message: "output ready " + String(repeating: "z", count: 100))
                },
                recentLogs: [], timeline: nil,
                liveTrace: opens.map { .init(timestamp: at, source: "LiveTVGlassTrace", message: $0) }
            )
        }
        let room = try XCTUnwrap(report(sound: 0).encoded()).count
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let kept = try decoder.decode(
            PlaybackDiagnosticsExportReport.self, from: XCTUnwrap(report(sound: 80).encoded(maxBytes: room))
        )
        XCTAssertEqual(kept.liveTrace?.map(\.message), opens)
        XCTAssertNil(kept.bitstreamLogs)
    }

    func testTheEdgeReading() {
        typealias Reading = LiveTVGlassEdgeReading
        XCTAssertEqual(
            Reading(
                positionSec: 18.37, liveEdgeSec: 14.47, targetDurationSec: 2,
                lastRateChange: .init(reason: "playheadReachedLiveEdge", rate: 1, atMs: 1_000)
            ).text(nowMs: 3_500),
            "at=18.37s edge=14.47s left=-3.90s td=2.00s lastRate=playheadReachedLiveEdge to=1.00 ago=2.50s"
        )
        XCTAssertEqual(
            Reading(positionSec: 5, liveEdgeSec: nil, targetDurationSec: nil, lastRateChange: nil).text(nowMs: 0),
            "at=5.00s edge=- left=- td=- lastRate=-"
        )
        XCTAssertEqual(Reading.shortReason("AVPlayerRateDidChangeReasonSetRateCalled"), "SetRateCalled")
        XCTAssertEqual(Reading.shortReason("http://192.168.1.100/a b"), "http1921681100ab")
    }

    /// The export cuts the trace to its share; the kept details may not cost a third of the other lines.
    func testTheExportKeepsTheNewestOpensBesideAFullSetOfDetails() throws {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let details = Detail.allCases.flatMap { kind in
            (0..<kind.maximumKept).map { stored("\(kind.rawValue) " + String(repeating: "x", count: 160), $0) }
        }
        let opens = (0..<542).map { stored("open site=player-zap ch=My TV number \(1_000 + $0) u=807281 " + String(repeating: "y", count: 20)) }
        let report = PlaybackDiagnosticsExportReport(
            exportedAt: at, appVersion: "1", build: "1", osVersion: "1", playback: nil, audioSession: nil, httpErrors: [],
            recentLogs: (0..<120).map { _ in .init(timestamp: at, source: "AetherEngine", message: String(repeating: "z", count: 500)) },
            timeline: nil,
            liveTrace: (opens + details).map { .init(timestamp: at, source: "LiveTVGlassTrace", message: $0) }
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let trace = try XCTUnwrap(
            decoder.decode(PlaybackDiagnosticsExportReport.self, from: XCTUnwrap(report.encoded())).liveTrace
        ).map(\.message)
        XCTAssertEqual(Array(trace.suffix(details.count)), details)
        let keptOpens = trace.count - details.count
        XCTAssertGreaterThan(keptOpens, 250)
        XCTAssertEqual(Array(trace.prefix(keptOpens)), Array(opens.suffix(keptOpens)))
    }

    // MARK: - The still picture

    private func run(
        _ watch: inout LiveTVGlassStillWatch, seconds: Int, moving: Bool, from start: Double = 0, bytes: Int64? = 0,
        watched: Bool = true, generation: UInt64 = 1
    ) -> [LiveTVGlassStillWatch.Due] {
        (0..<seconds).compactMap {
            watch.sample(
                loadGeneration: generation, positionSec: moving ? start + Double($0) : start, bytes: bytes, watched: watched
            )
        }
    }

    func testOneLineASecondAndFifteenForOneStop() {
        var watch = LiveTVGlassStillWatch()
        XCTAssertTrue(run(&watch, seconds: 30, moving: true).isEmpty)
        XCTAssertEqual(run(&watch, seconds: 40, moving: false, from: 29).map(\.number), Array(1...15))
        // A fresh item puts the clock a little elsewhere: still the same stop.
        XCTAssertTrue(run(&watch, seconds: 5, moving: false, from: 29.5).isEmpty)
        XCTAssertTrue(run(&watch, seconds: 5, moving: true, from: 30).isEmpty)
        XCTAssertEqual(run(&watch, seconds: 3, moving: false, from: 34).map(\.number), [1, 2, 3])
    }

    func testNothingWhileTheViewerPausedOrTheChannelChanges() {
        var watch = LiveTVGlassStillWatch()
        XCTAssertTrue(run(&watch, seconds: 5, moving: true).isEmpty)
        XCTAssertTrue(run(&watch, seconds: 10, moving: false, from: 4, watched: false).isEmpty)
        // The first second of another load has nothing to compare with.
        XCTAssertEqual(run(&watch, seconds: 2, moving: false, from: 4, generation: 2).map(\.number), [1])
    }

    func testTheFirstLineCarriesTheBytesOfTheSecondsBefore() throws {
        var watch = LiveTVGlassStillWatch()
        var bytes: Int64 = 0
        for second in 0..<30 {
            if second < 25 { bytes += 1_000_000 }
            XCTAssertNil(watch.sample(loadGeneration: 1, positionSec: Double(second), bytes: bytes, watched: true))
        }
        let first = try XCTUnwrap(watch.sample(loadGeneration: 1, positionSec: 29, bytes: bytes, watched: true))
        XCTAssertEqual(first.history?.count, LiveTVGlassStillWatch.historySeconds)
        XCTAssertEqual(first.history?.suffix(7), [1_000_000, 0, 0, 0, 0, 0, 0])
        let second = try XCTUnwrap(watch.sample(loadGeneration: 1, positionSec: 29, bytes: bytes + 5_000, watched: true))
        XCTAssertEqual(second, .init(number: 2, gained: 5_000, history: nil))
        XCTAssertNil(watch.sample(loadGeneration: 1, positionSec: 30, bytes: 1, watched: true))
        XCTAssertNil(try XCTUnwrap(watch.sample(loadGeneration: 1, positionSec: 30, bytes: nil, watched: true)).gained)
    }

    func testTheLine() {
        XCTAssertEqual(
            LiveTVGlassStillWatch.event(
                .init(number: 1, gained: 0, history: [nil, 812_345, 0]), positionSec: 31.28, bytes: 24_670_000,
                unreadBytes: 188, readingAgeMs: 420, cutAheadSec: 0, sinceCutSec: 14, enginePaused: false
            ),
            "still 1/15 at=31.3s read=24670000 gained=0 unread=188 cutAhead=0.0s lastCut=14s age=0.4s engine=playing beforeKB=-,812,0"
        )
        XCTAssertEqual(
            LiveTVGlassStillWatch.event(
                .init(number: 2, gained: nil, history: nil), positionSec: 31.28, bytes: nil, unreadBytes: nil,
                readingAgeMs: nil, cutAheadSec: nil, sinceCutSec: nil, enginePaused: true
            ),
            "still 2/15 at=31.3s read=- gained=- unread=- cutAhead=- lastCut=- age=- engine=paused"
        )
    }

    /// Export r5: piece 30 ended at 61.511 s on the cutter's clock while the engine itself said it holds up to 62.93 s.
    func testSecondsCutAhead() throws {
        let edge = LiveTVGlassCutEdge()
        XCTAssertNil(edge.ahead(positionSec: 1, nowMs: 0).sinceCutSec)
        edge.note(engineLine: "[AetherEngine] VOD shift published: 1.417s (prev 0.000s, delta 1.417s, changed=YES) seamAt=0.000s seams=1 foldShift=1.417s", nowMs: 0)
        edge.note(engineLine: "[HLSSegmentProducer] live seg-30 finalized: start=59.509s dur=2.002s sound=59.468..61.279s", nowMs: 1_000)
        // A later shift moves only the source's clock.
        edge.note(engineLine: "[AetherEngine] VOD shift published: 9.000s (prev 1.417s, delta 7.583s, changed=YES) seamAt=70.000s seams=2 foldShift=1.417s", nowMs: 2_000)
        let ahead = edge.ahead(positionSec: 31.28, nowMs: 4_500)
        XCTAssertEqual(try XCTUnwrap(ahead.cutAheadSec), 31.65, accuracy: 0.01)
        XCTAssertEqual(ahead.sinceCutSec, 3)
        XCTAssertEqual(edge.ahead(positionSec: 80, nowMs: 4_500).cutAheadSec, 0)
    }
}
