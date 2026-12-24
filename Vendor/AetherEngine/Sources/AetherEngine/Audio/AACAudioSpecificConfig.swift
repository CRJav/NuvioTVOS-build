import AetherLibavcodec

/// Reads the `channelConfiguration` and the SBR signalling of an AAC `AudioSpecificConfig`
/// (ISO 14496-3 1.6.2.1). SBR: `leavesSBRUnsignalled`.
///
/// AE#1047: a record with `channelConfiguration` 0 carries its channel layout in a Program Config
/// Element. FFmpeg's AAC encoder writes that form for any layout without a standard number (a 6.0
/// track, or the CPE, SCE, SCE, CPE layout a Plex transcode produced). CoreMedia refuses it, measured
/// on macOS 26 and iOS 27 on both routes: an fMP4 `esds` fails the loopback item with `-11829` /
/// `-12848`, and an `.m4a` handed to AVPlayer as is ends at 0 s with no duration. Relabelling the
/// record with a standard number opens the item but decodes to silence, because the PCE's element
/// order no longer matches what the decoder expects. libavcodec honours the PCE, so such a track is
/// decoded there instead.
enum AACAudioSpecificConfig {
    /// The 4-bit `channelConfiguration`, or nil for a non-AAC codecpar or extradata too short to read.
    static func channelConfiguration(_ codecpar: UnsafePointer<AVCodecParameters>) -> Int? {
        guard codecpar.pointee.codec_id == AV_CODEC_ID_AAC,
              let extradata = codecpar.pointee.extradata,
              codecpar.pointee.extradata_size > 0 else { return nil }
        return channelConfiguration(UnsafeBufferPointer(start: extradata, count: Int(codecpar.pointee.extradata_size)))
    }

    static func channelConfiguration<C: Collection>(_ bytes: C) -> Int? where C.Element == UInt8 {
        var reader = BitReader(Array(bytes.prefix(8)))
        // audioObjectType 31 escapes to 32 + a 6-bit extension.
        guard let objectType = reader.read(5) else { return nil }
        if objectType == 31, reader.read(6) == nil { return nil }
        // samplingFrequencyIndex 15 is followed by an explicit 24-bit rate.
        guard let frequencyIndex = reader.read(4) else { return nil }
        if frequencyIndex == 15, reader.read(24) == nil { return nil }
        return reader.read(4)
    }

    /// Whether CoreMedia refuses this record: its layout lives in a PCE. False when there is no
    /// record to read, so an ADTS stream without one keeps whatever route it had.
    static func coreMediaRejects(_ codecpar: UnsafePointer<AVCodecParameters>) -> Bool {
        channelConfiguration(codecpar) == 0
    }

    /// Whether the record says that its frames carry SBR: audioObjectType 5 (SBR) or 29 (PS, which
    /// implies SBR), or the backward compatible sync extension 0x2b7 behind an AAC-LC record with its
    /// sbrPresentFlag set (ISO 14496-3 1.6.5.2). The scan for the sync word is libavcodec's
    /// (`mpeg4audio.c`), which does not parse what stands between. Nil when the record is too short.
    static func signalsSBR<C: Collection>(_ bytes: C) -> Bool? where C.Element == UInt8 {
        var reader = BitReader(Array(bytes.prefix(64)))
        guard let objectType = reader.readObjectType() else { return nil }
        guard let frequencyIndex = reader.read(4) else { return nil }
        if frequencyIndex == 15, reader.read(24) == nil { return nil }
        guard reader.read(4) != nil else { return nil }
        if objectType == 5 || objectType == 29 { return true }
        let end = reader.bytes.count * 8
        for start in reader.position..<max(reader.position, end - 16) {
            var scan = reader
            scan.position = start
            guard scan.read(11) == 0x2b7 else { continue }
            return scan.readObjectType() == 5 && scan.read(1) == 1
        }
        return false
    }

    /// The record's own samplingFrequency, the core rate when SBR doubles it. Nil when unreadable.
    static func coreSampleRate<C: Collection>(_ bytes: C) -> Int? where C.Element == UInt8 {
        var reader = BitReader(Array(bytes.prefix(16)))
        guard reader.readObjectType() != nil, let index = reader.read(4) else { return nil }
        if index == 15 { return reader.read(24) }
        let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        return index < rates.count ? rates[index] : nil
    }

    /// HE-AAC whose record does not say so: the frames carry SBR, the record reads as AAC-LC at the core
    /// rate. Every record made from ADTS looks like that (`aac_adtstoasc`; an ADTS header has no field
    /// for SBR), so a transport stream remuxed to MKV or MP4 has it. A decoder that finds the SBR in the
    /// frames plays it, but Apple's HLS authoring specification forbids it in fMP4 (2.24: "HE-AAC in fMP4
    /// files MUST use explicit signaling of SBR data"), and that is what a stream copy would serve.
    ///
    /// libavformat's probe decodes a frame, so `profile` and `frame_size` name what the frames hold. The
    /// doubled sample rate says the same when the probe filled in only the container's output rate.
    static func leavesSBRUnsignalled(_ codecpar: UnsafePointer<AVCodecParameters>) -> Bool {
        let par = codecpar.pointee
        guard par.codec_id == AV_CODEC_ID_AAC, let extradata = par.extradata, par.extradata_size > 0 else { return false }
        let record = Array(UnsafeBufferPointer(start: extradata, count: Int(par.extradata_size)))
        guard signalsSBR(record) == false else { return false }
        return par.profile == 4         // FF_PROFILE_AAC_HE
            || par.profile == 28        // FF_PROFILE_AAC_HE_V2
            || par.frame_size == 2048   // SBR doubles the LC frame
            || coreSampleRate(record).map { $0 * 2 == Int(par.sample_rate) } == true
    }

    private struct BitReader {
        let bytes: [UInt8]
        var position = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        /// audioObjectType: 5 bits, 31 escapes to 32 + 6 bits.
        mutating func readObjectType() -> Int? {
            guard let short = read(5) else { return nil }
            guard short == 31 else { return short }
            return read(6).map { 32 + $0 }
        }

        mutating func read(_ count: Int) -> Int? {
            guard position + count <= bytes.count * 8 else { return nil }
            var value = 0
            for _ in 0..<count {
                let bit = (bytes[position >> 3] >> (7 - UInt8(position & 7))) & 1
                value = (value << 1) | Int(bit)
                position += 1
            }
            return value
        }
    }
}
