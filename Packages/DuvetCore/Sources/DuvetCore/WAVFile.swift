import Foundation

/// Minimal WAV reading and writing, Foundation only. Reads 16-, 24- and
/// 32-bit integer PCM and 32-bit float (plain or extensible format), and
/// writes mono 16- or 24-bit PCM or 32-bit float, optionally as a Broadcast
/// WAV. Used by tests, the `duvet-clean` tool and the app's WAV export;
/// the app otherwise uses AVAudioFile.
public enum WAVFile {
    public enum WAVError: Error, Equatable {
        case notWAV
        case unsupportedFormat(tag: UInt16, bits: UInt16)
        case missingChunk(String)
    }

    public struct Audio: Sendable, Equatable {
        /// The first channel only, as Duvet records input channel 1.
        public var samples: [Float]
        public var sampleRate: Double
        public var channelCount: Int
        /// The `bext` chunk, if the file is a Broadcast WAV.
        public var broadcast: BroadcastInfo? = nil
    }

    public static func read(_ url: URL) throws -> Audio {
        try decode(Data(contentsOf: url))
    }

    public static func decode(_ data: Data) throws -> Audio {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, ascii(bytes, 0) == "RIFF", ascii(bytes, 8) == "WAVE" else { throw WAVError.notWAV }

        var tag: UInt16 = 0, channels = 0, rate = 0.0, bits: UInt16 = 0
        var dataRange: Range<Int>?
        var broadcast: BroadcastInfo?
        var offset = 12
        while offset + 8 <= bytes.count {
            let id = ascii(bytes, offset)
            let size = Int(le32(bytes, offset + 4))
            let body = offset + 8
            let end = min(body + size, bytes.count)
            switch id {
            case "fmt ":
                tag = le16(bytes, body)
                channels = Int(le16(bytes, body + 2))
                rate = Double(le32(bytes, body + 4))
                bits = le16(bytes, body + 14)
                if tag == 0xFFFE, size >= 26 { tag = le16(bytes, body + 24) }   // sub-format GUID
            case "data":
                dataRange = body..<end
            case "bext":
                broadcast = BroadcastInfo.decode(Data(bytes[body..<end]))
            default:
                break
            }
            offset = body + size + (size & 1)
        }
        guard channels > 0, rate > 0 else { throw WAVError.missingChunk("fmt ") }
        guard let range = dataRange else { throw WAVError.missingChunk("data") }

        let width = Int(bits) / 8
        let frameSize = width * channels
        guard frameSize > 0 else { throw WAVError.unsupportedFormat(tag: tag, bits: bits) }
        let frames = range.count / frameSize
        var samples = [Float](repeating: 0, count: frames)
        for f in 0..<frames {
            let p = range.lowerBound + f * frameSize
            switch (tag, bits) {
            case (1, 16): samples[f] = Float(Int16(bitPattern: le16(bytes, p))) / 32_768
            case (1, 24):
                let v = Int32(bitPattern: UInt32(bytes[p]) << 8 | UInt32(bytes[p + 1]) << 16 | UInt32(bytes[p + 2]) << 24) >> 8
                samples[f] = Float(v) / 8_388_608
            case (1, 32): samples[f] = Float(Int32(bitPattern: le32(bytes, p))) / 2_147_483_648
            case (3, 32): samples[f] = Float(bitPattern: le32(bytes, p))
            default: throw WAVError.unsupportedFormat(tag: tag, bits: bits)
            }
        }
        return Audio(samples: samples, sampleRate: rate, channelCount: channels, broadcast: broadcast)
    }

    /// Mono 32-bit float WAV.
    public static func encode(_ samples: [Float], sampleRate: Double) -> Data {
        encode(samples, sampleRate: sampleRate, encoding: .float32)
    }

    /// Mono WAV in `encoding`, with a `bext` chunk if `broadcast` is given.
    /// Integer samples are clipped to full scale; 16-bit gets triangular
    /// dither (from a fixed seed, so the same input gives the same file).
    public static func encode(_ samples: [Float], sampleRate: Double, encoding: PCMEncoding, broadcast: BroadcastInfo? = nil) -> Data {
        let width = encoding.bytesPerSample
        let dataSize = samples.count * width
        let rate = UInt32(sampleRate)
        var chunks = Data()

        // fmt: 16 bytes for integer PCM; 18 (with an empty extension) and a
        // fact chunk for float, as the format requires.
        chunks.append(contentsOf: Array("fmt ".utf8)); chunks.appendLE32(encoding.isFloat ? 18 : 16)
        chunks.appendLE16(encoding.isFloat ? 3 : 1)          // IEEE float or PCM
        chunks.appendLE16(1)                                  // mono
        chunks.appendLE32(rate)
        chunks.appendLE32(rate * UInt32(width))               // bytes per second
        chunks.appendLE16(UInt16(width))                      // block align
        chunks.appendLE16(UInt16(encoding.bits))
        if encoding.isFloat { chunks.appendLE16(0) }

        if let broadcast {
            var body = broadcast.encoded()
            let size = body.count
            if size & 1 == 1 { body.append(0) }
            chunks.append(contentsOf: Array("bext".utf8)); chunks.appendLE32(UInt32(size))
            chunks.append(body)
        }
        if encoding.isFloat {
            chunks.append(contentsOf: Array("fact".utf8)); chunks.appendLE32(4); chunks.appendLE32(UInt32(samples.count))
        }

        var out = Data(capacity: 12 + chunks.count + 8 + dataSize)
        out.append(contentsOf: Array("RIFF".utf8)); out.appendLE32(UInt32(4 + chunks.count + 8 + dataSize))
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(chunks)
        out.append(contentsOf: Array("data".utf8)); out.appendLE32(UInt32(dataSize))

        switch encoding {
        case .float32:
            // In one go: every Mac is little-endian, as WAV is.
            samples.withUnsafeBytes { out.append(contentsOf: $0) }
        case .int24:
            var bytes = [UInt8](repeating: 0, count: dataSize)
            for (i, v) in PCMQuantizer.int24(samples).enumerated() {
                let u = UInt32(bitPattern: v)
                bytes[i * 3] = UInt8(u & 0xFF); bytes[i * 3 + 1] = UInt8(u >> 8 & 0xFF); bytes[i * 3 + 2] = UInt8(u >> 16 & 0xFF)
            }
            out.append(contentsOf: bytes)
        case .int16:
            var bytes = [UInt8](repeating: 0, count: dataSize)
            for (i, v) in PCMQuantizer.int16(samples).enumerated() {
                let u = UInt16(bitPattern: v)
                bytes[i * 2] = UInt8(u & 0xFF); bytes[i * 2 + 1] = UInt8(u >> 8)
            }
            out.append(contentsOf: bytes)
        }
        return out
    }

    public static func write(_ samples: [Float], sampleRate: Double, to url: URL) throws {
        try encode(samples, sampleRate: sampleRate).write(to: url, options: .atomic)
    }

    private static func ascii(_ b: [UInt8], _ i: Int) -> String {
        guard i + 4 <= b.count else { return "" }
        return String(decoding: b[i..<(i + 4)], as: UTF8.self)
    }

    private static func le16(_ b: [UInt8], _ i: Int) -> UInt16 {
        guard i + 2 <= b.count else { return 0 }
        return UInt16(b[i]) | UInt16(b[i + 1]) << 8
    }

    private static func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
        guard i + 4 <= b.count else { return 0 }
        return UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}
