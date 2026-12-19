import Foundation

/// Minimal WAV reading and writing, Foundation only. Reads 16-, 24- and
/// 32-bit integer PCM and 32-bit float (plain or extensible format), and
/// writes mono 32-bit float. Used by tests and the `voiceover-clean` tool;
/// the app itself uses AVAudioFile.
public enum WAVFile {
    public enum WAVError: Error, Equatable {
        case notWAV
        case unsupportedFormat(tag: UInt16, bits: UInt16)
        case missingChunk(String)
    }

    public struct Audio: Sendable, Equatable {
        /// The first channel only, as Voiceover records input channel 1.
        public var samples: [Float]
        public var sampleRate: Double
        public var channelCount: Int
    }

    public static func read(_ url: URL) throws -> Audio {
        try decode(Data(contentsOf: url))
    }

    public static func decode(_ data: Data) throws -> Audio {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, ascii(bytes, 0) == "RIFF", ascii(bytes, 8) == "WAVE" else { throw WAVError.notWAV }

        var tag: UInt16 = 0, channels = 0, rate = 0.0, bits: UInt16 = 0
        var dataRange: Range<Int>?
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
        return Audio(samples: samples, sampleRate: rate, channelCount: channels)
    }

    /// Mono 32-bit float WAV.
    public static func encode(_ samples: [Float], sampleRate: Double) -> Data {
        let dataSize = samples.count * 4
        var out = Data(capacity: 58 + dataSize)
        out.append(contentsOf: Array("RIFF".utf8)); out.appendLE32(UInt32(50 + dataSize))
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8)); out.appendLE32(18)
        out.appendLE16(3)                                  // IEEE float
        out.appendLE16(1)                                  // mono
        out.appendLE32(UInt32(sampleRate))
        out.appendLE32(UInt32(sampleRate) * 4)             // bytes per second
        out.appendLE16(4)                                  // block align
        out.appendLE16(32)                                 // bits
        out.appendLE16(0)                                  // extension size
        out.append(contentsOf: Array("fact".utf8)); out.appendLE32(4); out.appendLE32(UInt32(samples.count))
        out.append(contentsOf: Array("data".utf8)); out.appendLE32(UInt32(dataSize))
        for s in samples { out.appendLE32(s.bitPattern) }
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

private extension Data {
    mutating func appendLE16(_ v: UInt16) { append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8)]) }
    mutating func appendLE32(_ v: UInt32) {
        append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)])
    }
}
