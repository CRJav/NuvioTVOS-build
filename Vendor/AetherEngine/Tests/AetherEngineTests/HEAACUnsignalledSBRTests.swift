import Testing
import Foundation
import AetherLibavcodec
import AetherLibavutil
@testable import AetherEngine

/// A transport stream with HE-AAC sound remuxed to a file (a finished DVR recording): the config record is
/// made from the ADTS header, which cannot name SBR, so it reads as AAC-LC at the 24 kHz core rate while
/// the frames decode to 2048 samples at 48 kHz. fMP4 may not carry that, so the track is bridged.
@Suite("HE-AAC whose config record hides the SBR")
struct HEAACUnsignalledSBRTests {

    /// What `aac_adtstoasc` writes for a 24 kHz core: object type 2, index 6, channels, three zero bits.
    static let adtsStereo: [UInt8] = [0x13, 0x10]
    static let adtsMono: [UInt8] = [0x13, 0x08]
    /// The same core with the sync extension 0x2b7, object type 5, SBR present, 48 kHz.
    static let backwardCompatible: [UInt8] = [0x13, 0x10, 0x56, 0xE5, 0x98]
    /// Object type 5, core 24 kHz, stereo, output 48 kHz, then object type 2.
    static let hierarchical: [UInt8] = [0x2B, 0x11, 0x88, 0x00]

    private static func bridges(_ record: [UInt8], profile: Int32, frameSize: Int32, sampleRate: Int32,
                                codec: AVCodecID = AV_CODEC_ID_AAC) -> Bool? {
        guard let par = avcodec_parameters_alloc() else { return nil }
        defer {
            var p: UnsafeMutablePointer<AVCodecParameters>? = par
            avcodec_parameters_free(&p)
        }
        par.pointee.codec_type = AVMEDIA_TYPE_AUDIO
        par.pointee.codec_id = codec
        par.pointee.profile = profile
        par.pointee.frame_size = frameSize
        par.pointee.sample_rate = sampleRate
        if !record.isEmpty {
            guard let buf = av_mallocz(record.count + Int(AV_INPUT_BUFFER_PADDING_SIZE))?
                .assumingMemoryBound(to: UInt8.self) else { return nil }
            for (i, byte) in record.enumerated() { buf[i] = byte }
            par.pointee.extradata = buf
            par.pointee.extradata_size = Int32(record.count)
        }
        return HLSVideoEngine.aacRequiresBridge(UnsafePointer(par))
    }

    @Test("a record made from ADTS bridges its HE-AAC frames")
    func adtsRecordBridges() {
        #expect(Self.bridges(Self.adtsStereo, profile: 4, frameSize: 2048, sampleRate: 48000) == true)
        #expect(Self.bridges(Self.adtsMono, profile: 28, frameSize: 2048, sampleRate: 48000) == true)
    }

    @Test("each sign of SBR is enough by itself")
    func eachSignAlone() {
        #expect(Self.bridges(Self.adtsStereo, profile: 4, frameSize: 0, sampleRate: 24000) == true)
        #expect(Self.bridges(Self.adtsStereo, profile: -99, frameSize: 2048, sampleRate: 24000) == true)
        #expect(Self.bridges(Self.adtsStereo, profile: -99, frameSize: 0, sampleRate: 48000) == true)
    }

    @Test("a record that signals SBR keeps stream-copy")
    func signalledKeepsCopy() {
        #expect(Self.bridges(Self.backwardCompatible, profile: 4, frameSize: 2048, sampleRate: 48000) == false)
        #expect(Self.bridges(Self.hierarchical, profile: 4, frameSize: 2048, sampleRate: 48000) == false)
    }

    @Test("AAC-LC keeps stream-copy at every rate")
    func lowComplexityKeepsCopy() {
        #expect(Self.bridges([0x11, 0x90], profile: 1, frameSize: 1024, sampleRate: 48000) == false)
        #expect(Self.bridges([0x12, 0x10], profile: 1, frameSize: 1024, sampleRate: 44100) == false)
        #expect(Self.bridges([0x13, 0x10], profile: 1, frameSize: 1024, sampleRate: 24000) == false)
        // The LC record FFmpeg's own encoder writes: a sync extension that says "no SBR".
        #expect(Self.bridges([0x11, 0x90, 0x56, 0xE5, 0x00], profile: 1, frameSize: 1024, sampleRate: 48000) == false)
    }

    @Test("without a record the live rule stands, and another codec is left alone")
    func noRecordAndOtherCodecs() {
        #expect(Self.bridges([], profile: 4, frameSize: 2048, sampleRate: 48000) == true)
        #expect(Self.bridges([], profile: 1, frameSize: 1024, sampleRate: 48000) == false)
        #expect(Self.bridges(Self.adtsStereo, profile: 4, frameSize: 2048, sampleRate: 48000,
                             codec: AV_CODEC_ID_AC3) == false)
    }

    @Test("what the record itself says")
    func recordReading() {
        #expect(AACAudioSpecificConfig.signalsSBR(Self.adtsStereo) == false)
        #expect(AACAudioSpecificConfig.signalsSBR(Self.backwardCompatible) == true)
        #expect(AACAudioSpecificConfig.signalsSBR(Self.hierarchical) == true)
        #expect(AACAudioSpecificConfig.signalsSBR([0x13]) == nil)
        #expect(AACAudioSpecificConfig.coreSampleRate(Self.adtsStereo) == 24000)
        #expect(AACAudioSpecificConfig.coreSampleRate([0x17, 0x80, 0x5D, 0xC0, 0x10]) == 48000)
    }
}
