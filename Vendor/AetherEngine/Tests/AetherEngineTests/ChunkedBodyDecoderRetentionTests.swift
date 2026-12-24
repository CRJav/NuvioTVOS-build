import Foundation
import Testing
@testable import AetherEngine

/// A held live connection keeps one chunked decoder for the whole session. The decoder dropped consumed
/// bytes with `Data.removeFirst`, which only moves the slice's start, so its storage grew by every byte
/// fetched while `count` stayed small. `retainedBytes` counts that hidden prefix; `count` would pass on both.
@Suite("Chunked decoder retention")
struct ChunkedBodyDecoderRetentionTests {

    /// The pull loop of `HeldSourceConnection.nextWireBytes`: take until nil, then feed one read of at
    /// most `limit` wire bytes.
    @Test("a long chunked body leaves the decoder holding about one read, not everything fed",
          arguments: [1_000, 100_000, 4 * 1024 * 1024])
    func retainedStorageStaysBounded(chunkBytes: Int) throws {
        let limit = 64 * 1024
        let totalWire = 16 * 1024 * 1024
        // One read, plus at most an unfinished line left over from the read before.
        let bound = limit + ChunkedBodyDecoder.maxLineBytes + 2

        let payload = Data((0..<chunkBytes).map { UInt8(truncatingIfNeeded: $0 % 251) })
        let frame = Data("\(String(chunkBytes, radix: 16))\r\n".utf8) + payload + Data("\r\n".utf8)

        // Tiled, so a read starts anywhere in a frame and cuts size lines and terminators like a socket does.
        func tiled(_ unit: Data) -> Data {
            var out = unit
            while out.count < unit.count + limit { out.append(unit) }
            return out
        }
        let wire = tiled(frame)
        let expectedBody = tiled(payload)

        let decoder = ChunkedBodyDecoder()
        var fed = 0
        var bodyBytes = 0
        var bodyIntact = true
        var peakRetained = 0
        while fed < totalWire {
            let from = fed % frame.count
            decoder.feed(wire.subdata(in: from..<(from + limit)))
            fed += limit
            peakRetained = max(peakRetained, decoder.retainedBytes)
            while let out = try decoder.take(upTo: limit) {
                let start = bodyBytes % chunkBytes
                bodyIntact = bodyIntact && out == expectedBody.subdata(in: start..<(start + out.count))
                bodyBytes += out.count
                peakRetained = max(peakRetained, decoder.retainedBytes)
            }
        }

        #expect(fed > 100 * bound, "the body has to grow far past the bound")
        #expect(peakRetained <= bound, "retained \(peakRetained) of \(fed) bytes fed, bound \(bound)")
        #expect(bodyIntact)
        #expect(bodyBytes > totalWire / 2)
        #expect(!decoder.isComplete)
    }
}
