import Foundation

/// How samples are stored in an exported PCM file.
public enum PCMEncoding: String, Codable, Sendable, CaseIterable {
    case int16, int24, float32

    public var bits: Int {
        switch self {
        case .int16: 16
        case .int24: 24
        case .float32: 32
        }
    }

    public var bytesPerSample: Int { bits / 8 }
    public var isFloat: Bool { self == .float32 }
}

/// The file formats Duvet exports. There's no MP3: the encoders are
/// LGPL, and the project uses permissive licences only.
public enum ExportFormat: String, Codable, Sendable, CaseIterable {
    case wav, aiff, flac, alac, m4a

    public var fileExtension: String {
        switch self {
        case .wav: "wav"
        case .aiff: "aif"
        case .flac: "flac"
        case .alac, .m4a: "m4a"
        }
    }

    /// Sample formats the format can hold; empty for AAC, which has none.
    public var encodings: [PCMEncoding] {
        switch self {
        case .wav: [.int16, .int24, .float32]
        case .aiff, .alac: [.int16, .int24]
        // macOS's FLAC encoder writes 24-bit only.
        case .flac: [.int24]
        case .m4a: []
        }
    }

    /// The nearest encoding this format can hold.
    public func supported(_ encoding: PCMEncoding) -> PCMEncoding? {
        if encodings.isEmpty { return nil }
        return encodings.contains(encoding) ? encoding : .int24
    }
}

/// The files one take can be exported as.
public enum ExportPart: String, Codable, Sendable, CaseIterable {
    /// The cleaned copy, as made in the app.
    case cleaned
    /// The recording as it was made, room tone included.
    case original
    /// Cleaned without compression, de-essing or the loudness step, for an
    /// editor to finish.
    case unmastered
    /// The take split into voice, echo and noise, with the original they
    /// sum back to: four sample-aligned 48 kHz 24-bit WAVs.
    case stems

    /// The part of the file name after the take's name. The result has only
    /// the take's name: it's the take.
    public var label: String? {
        switch self {
        case .cleaned: nil
        case .original: "Original"
        case .unmastered: "Before Loudness"
        case .stems: "Stems"
        }
    }
}

/// The four files of the stems export.
public enum ExportStem: String, Codable, Sendable, CaseIterable {
    case original, voice, echo, noise

    public var label: String {
        switch self {
        case .original: "Stem 1 Original"
        case .voice: "Stem 2 Voice"
        case .echo: "Stem 3 Echo"
        case .noise: "Stem 4 Noise"
        }
    }

    /// Stems are always WAV at this sample format, whatever else is chosen.
    public static let encoding = PCMEncoding.int24
}

/// The choices in the Export sheet: where the take is going, which decides
/// everything else, and the options for each place, for those who want to
/// change them. Saved as JSON, so new fields need defaults.
public struct ExportSettings: Codable, Sendable, Equatable {
    public enum Preset: String, Codable, Sendable, CaseIterable {
        /// An M4A to send by mail or message.
        case send
        /// A Broadcast WAV, 48 kHz, 24-bit, for an editor.
        case editor
    }

    public struct Choices: Codable, Sendable, Equatable {
        public var format: ExportFormat
        /// Only counts where the format holds PCM.
        public var encoding: PCMEncoding = .int24
        public var parts: Set<ExportPart> = [.cleaned]
        /// A `.json` with the sound settings beside each result file.
        public var settingsFile = false
        /// The result's loudness. Nil for as it plays in the app.
        public var loudness: CleanOptions.Loudness?

        /// What suits the place it's going, before anything is changed.
        public init(for preset: Preset) {
            switch preset {
            case .send:
                format = .m4a
            case .editor:
                format = .wav
                // Editors mix the voice with music and set the final level.
                loudness = .broadcast
            }
        }
    }

    public var preset: Preset = .send
    private var send = Choices(for: .send)
    private var editor = Choices(for: .editor)

    public init() {}

    private enum LegacyKeys: String, CodingKey {
        case preset, format, encoding, parts, settingsFile
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = (try? c.decode(Preset.self, forKey: .preset)) ?? .send
        if c.contains(.send) || c.contains(.editor) {
            send = (try? c.decode(Choices.self, forKey: .send)) ?? send
            editor = (try? c.decode(Choices.self, forKey: .editor)) ?? editor
            return
        }
        // Saved when there was a Custom preset, and one set of choices.
        let old = try decoder.container(keyedBy: LegacyKeys.self)
        editor.parts = (try? old.decode(Set<ExportPart>.self, forKey: .parts)) ?? editor.parts
        guard (try? old.decode(String.self, forKey: .preset)) == "custom" else { return }
        preset = .editor
        editor.format = (try? old.decode(ExportFormat.self, forKey: .format)) ?? editor.format
        editor.encoding = (try? old.decode(PCMEncoding.self, forKey: .encoding)) ?? editor.encoding
        editor.settingsFile = (try? old.decode(Bool.self, forKey: .settingsFile)) ?? editor.settingsFile
        editor.loudness = nil
    }

    /// The options for the chosen place.
    public var choices: Choices {
        get { preset == .send ? send : editor }
        set { if preset == .send { send = newValue } else { editor = newValue } }
    }

    /// Whether any option for the chosen place was changed.
    public var isCustomised: Bool { choices != Choices(for: preset) }

    public mutating func resetChoices() { choices = Choices(for: preset) }

    public var format: ExportFormat { choices.format }

    /// Nil for AAC.
    public var encoding: PCMEncoding? { choices.format.supported(choices.encoding) }

    public var parts: [ExportPart] { ExportPart.allCases.filter(choices.parts.contains) }

    /// Broadcast WAV metadata goes into every WAV.
    public var broadcastMetadata: Bool { format == .wav }
}

/// File names for exports.
public enum ExportNaming {
    /// "Take 3.wav" or "Take 3 – Original.wav". Characters Finder or other systems
    /// reject in names are replaced.
    public static func fileName(takeName: String, part: ExportPart, fileExtension: String) -> String {
        let safe = takeName
            .map { "/:\\".contains($0) ? "-" : $0 }
            .reduce(into: "") { $0.append($1) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = safe.isEmpty ? "Recording" : safe
        return "\(name)\(part.label.map { " – \($0)" } ?? "").\(fileExtension)"
    }

    /// "Take 3 – Stem 2 Voice.wav".
    public static func stemFileName(takeName: String, stem: ExportStem) -> String {
        fileName(takeName: takeName, part: .stems, fileExtension: "wav")
            .replacingOccurrences(of: "– Stems.wav", with: "– \(stem.label).wav")
    }

    /// `name`, or "name 2", "name 3"… if a name in `existing` is taken
    /// (compared without regard to case, as macOS does).
    public static func unique(_ name: String, existing: Set<String>) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        let ns = name as NSString
        let base = ns.deletingPathExtension, ext = ns.pathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if !taken.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }
}

/// The `bext` chunk of a Broadcast WAV (EBU Tech 3285, version 1): who made
/// the file, when, and how it was processed. Editing programs show it.
public struct BroadcastInfo: Sendable, Equatable {
    /// At most 256 ASCII characters.
    public var description: String
    /// At most 32.
    public var originator: String
    /// At most 32.
    public var originatorReference: String
    /// "yyyy-MM-dd".
    public var originationDate: String
    /// "HH:mm:ss".
    public var originationTime: String
    /// Samples since midnight of the first sample; 0 when it doesn't matter.
    public var timeReference: UInt64
    /// One or more lines, each ending in CR LF, such as
    /// "A=PCM,F=48000,W=24,M=mono,T=Duvet\r\n".
    public var codingHistory: String

    public init(
        description: String, originator: String = "Duvet", originatorReference: String = "",
        originationDate: String, originationTime: String, timeReference: UInt64 = 0, codingHistory: String = ""
    ) {
        self.description = description
        self.originator = originator
        self.originatorReference = originatorReference
        self.originationDate = originationDate
        self.originationTime = originationTime
        self.timeReference = timeReference
        self.codingHistory = codingHistory
    }

    /// Date and time fields from `date` in `timeZone`.
    public init(
        description: String, originatorReference: String = "", date: Date, timeZone: TimeZone = .current,
        codingHistory: String = ""
    ) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ v: Int?) -> String { v.map { $0 < 10 ? "0\($0)" : "\($0)" } ?? "00" }
        self.init(
            description: description, originatorReference: originatorReference,
            originationDate: "\(c.year ?? 1970)-\(two(c.month))-\(two(c.day))",
            originationTime: "\(two(c.hour)):\(two(c.minute)):\(two(c.second))",
            codingHistory: codingHistory
        )
    }

    /// Size of the fixed part of the chunk, before the coding history.
    public static let fixedSize = 602

    /// The chunk's body (without its id and size).
    public func encoded() -> Data {
        var out = Data()
        out.append(Self.ascii(description, length: 256))
        out.append(Self.ascii(originator, length: 32))
        out.append(Self.ascii(originatorReference, length: 32))
        out.append(Self.ascii(originationDate, length: 10))
        out.append(Self.ascii(originationTime, length: 8))
        out.appendLE32(UInt32(truncatingIfNeeded: timeReference))
        out.appendLE32(UInt32(truncatingIfNeeded: timeReference >> 32))
        out.appendLE16(1)                                        // version
        out.append(Data(count: 64))                              // UMID: none
        out.append(Data(count: 190))                             // reserved
        out.append(Self.ascii(codingHistory, length: nil))
        return out
    }

    /// Reads a chunk body written by `encoded()` or another program.
    public static func decode(_ body: Data) -> BroadcastInfo? {
        let b = [UInt8](body)
        guard b.count >= fixedSize else { return nil }
        func text(_ start: Int, _ length: Int) -> String {
            let slice = b[start..<(start + length)]
            let end = slice.firstIndex(of: 0) ?? slice.endIndex
            return String(decoding: b[start..<end], as: UTF8.self)
        }
        var low: UInt64 = 0, high: UInt64 = 0
        for i in 0..<4 {
            low |= UInt64(b[338 + i]) << (8 * UInt64(i))
            high |= UInt64(b[342 + i]) << (8 * UInt64(i))
        }
        let history = b[fixedSize...]
        let historyEnd = history.firstIndex(of: 0) ?? history.endIndex
        return BroadcastInfo(
            description: text(0, 256), originator: text(256, 32), originatorReference: text(288, 32),
            originationDate: text(320, 10), originationTime: text(330, 8),
            timeReference: low | high << 32,
            codingHistory: String(decoding: b[fixedSize..<historyEnd], as: UTF8.self)
        )
    }

    /// ASCII bytes, accents dropped and anything else replaced by "_",
    /// cut or padded with zeros to `length` (if given).
    static func ascii(_ s: String, length: Int?) -> Data {
        let folded = s.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        var bytes = folded.unicodeScalars.map { $0.isASCII && $0.value >= 0x20 || $0 == "\r" || $0 == "\n" ? UInt8($0.value) : UInt8(ascii: "_") }
        if let length {
            bytes = Array(bytes.prefix(length))
            bytes += [UInt8](repeating: 0, count: length - bytes.count)
        }
        return Data(bytes)
    }
}

/// Float samples to integers for 16- and 24-bit files.
enum PCMQuantizer {
    /// Clipped to full scale and rounded; 24 bits needs no dither.
    static func int24(_ samples: [Float]) -> [Int32] {
        samples.map { Int32(max(-8_388_608, min(8_388_607, (Double($0) * 8_388_608).rounded()))) }
    }

    /// Clipped and rounded with triangular dither of ±1 step, from a fixed
    /// seed so the same input always gives the same file.
    static func int16(_ samples: [Float]) -> [Int16] {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func uniform() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(1 << 53)
        }
        return samples.map { s in
            let dither = uniform() - uniform()
            return Int16(max(-32_768, min(32_767, (Double(s) * 32_768 + dither).rounded())))
        }
    }
}

/// Plain AIFF (not AIFF-C), mono, 16- or 24-bit, as Logic and older
/// editing programs expect. macOS's own writer makes AIFF-C.
public enum AIFFFile {
    public enum AIFFError: Error, Equatable {
        case unsupportedEncoding
    }

    public static func encode(_ samples: [Float], sampleRate: Double, encoding: PCMEncoding) throws -> Data {
        guard !encoding.isFloat else { throw AIFFError.unsupportedEncoding }
        let width = encoding.bytesPerSample
        let dataSize = samples.count * width
        var out = Data(capacity: 54 + dataSize)
        out.append(contentsOf: Array("FORM".utf8)); out.appendBE32(UInt32(4 + 26 + 16 + dataSize + (dataSize & 1)))
        out.append(contentsOf: Array("AIFF".utf8))
        out.append(contentsOf: Array("COMM".utf8)); out.appendBE32(18)
        out.appendBE16(1)                                        // mono
        out.appendBE32(UInt32(samples.count))
        out.appendBE16(UInt16(encoding.bits))
        out.append(extended80(sampleRate))
        out.append(contentsOf: Array("SSND".utf8)); out.appendBE32(UInt32(8 + dataSize))
        out.appendBE32(0); out.appendBE32(0)                     // offset, block size
        if encoding == .int24 {
            for v in PCMQuantizer.int24(samples) {
                let u = UInt32(bitPattern: v)
                out.append(contentsOf: [UInt8(u >> 16 & 0xFF), UInt8(u >> 8 & 0xFF), UInt8(u & 0xFF)])
            }
        } else {
            for v in PCMQuantizer.int16(samples) {
                let u = UInt16(bitPattern: v)
                out.append(contentsOf: [UInt8(u >> 8), UInt8(u & 0xFF)])
            }
        }
        if dataSize & 1 == 1 { out.append(0) }
        return out
    }

    /// An 80-bit IEEE extended number, as AIFF stores its sample rate.
    /// Whole-number rates only, which covers every real one.
    static func extended80(_ value: Double) -> Data {
        let n = UInt64(max(0, value.rounded()))
        guard n > 0 else { return Data(count: 10) }
        let e = 63 - n.leadingZeroBitCount
        var out = Data()
        out.appendBE16(UInt16(16_383 + e))
        let mantissa = n << UInt64(63 - e)
        for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8(mantissa >> UInt64(shift) & 0xFF)) }
        return out
    }
}

extension Data {
    mutating func appendBE16(_ v: UInt16) { append(contentsOf: [UInt8(v >> 8), UInt8(v & 0xFF)]) }
    mutating func appendBE32(_ v: UInt32) {
        append(contentsOf: [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)])
    }
    mutating func appendLE16(_ v: UInt16) { append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8)]) }
    mutating func appendLE32(_ v: UInt32) {
        append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)])
    }
}
