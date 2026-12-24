import AVFoundation
import Synchronization
import DuvetCore

/// Renders cleaned copies of a take with the cleaning chain (noise removal
/// included): a 48 kHz, 32-bit float WAV
/// and an AAC .m4a for sending. The take itself is never touched.
///
/// Runs off the main actor; everything it takes and returns is Sendable.
enum CleanRenderer {
    enum RenderError: LocalizedError {
        case unreadable
        case empty
        case modelMissing

        var errorDescription: String? {
            switch self {
            case .unreadable: "The recording's file couldn't be opened."
            case .empty: "There's nothing to clean: once the quiet start and the trimmed-off parts are left out, nothing is left."
            case .modelMissing: Self.modelMissingMessage
            }
        }

        static let modelMissingMessage =
            "Taking out room echo needs a one-time download. Get it under Sound. Until then, recordings get the quicker cleaning."
    }

    static let sampleRate = AudioRecorder.fileSampleRate

    /// A take read and prepared for the noise removers: all of it, whatever
    /// its trim, so neither a trim nor a slider makes them run again.
    struct Prepared: Sendable {
        let source: URL
        let takeID: UUID
        /// The whole take after its room tone.
        let region: TakeRegion
        let totalFrames: Int
        let chain: NaturalChain.Prepared

        /// True if the take is split, or can be in a moment.
        var isSplit: Bool { chain.samples.map { VoiceSplitter.shared.isReady(for: $0, owner: takeID) } ?? true }

        /// Splits it for Best quality: a minute or more the first time.
        func split() throws {
            if let samples = chain.samples { _ = try VoiceSplitter.shared.analysis(for: samples, owner: takeID) }
        }
    }

    static func prepare(source: URL, take: Take) throws -> Prepared {
        let samples = try readMono(source)
        var whole = take
        whole.trim = nil
        let region = whole.region(totalFrames: samples.count)
        guard region.voiceFrames > 0 else { throw RenderError.empty }
        let chain = NaturalChain.prepare(region.chainInput(samples), sampleRate: sampleRate, startFrame: region.roomToneFrames)
        return Prepared(source: source, takeID: take.id, region: region, totalFrames: samples.count, chain: chain)
    }

    /// Cleans the take and writes `<baseName>.wav` in `folder`, with the
    /// settings that made it beside it, replacing earlier versions.
    static func render(
        _ prepared: Prepared,
        take: Take,
        to folder: URL,
        baseName: String,
        options: CleanOptions
    ) throws -> CleanedInfo {
        let outcomes = SoundOutcomes()
        let (cleaned, report) = try process(prepared, take: take, options: options, soundOutcomes: outcomes)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try write(cleaned, to: folder.appendingPathComponent(baseName + ".wav"), settings: wavSettings)
        var info = CleanedInfo(options: options, report: report, trim: take.trim)
        info.cuts = take.cuts
        info.madeByVersion = NaturalChain.version
        let removed = take.soundsToRemove
        info.removedSounds = removed.map(\.id)
        info.soundOutcomes = outcomes.value
        // Listen again: a removed sound the classifier still hears is flagged.
        if !removed.isEmpty {
            let start = take.region(totalFrames: prepared.totalFrames).start
            let map = Cuts.Map(origin: Double(start) / sampleRate, cuts: (take.cuts ?? []).map(\.seconds))
            info.stillAudible = (try? SoundDetector.stillAudible(removed, cleaned: cleaned, map: map, sampleRate: sampleRate)) ?? []
        }
        try info.encoded().write(to: folder.appendingPathComponent(baseName + ".json"), options: .atomic)
        return info
    }

    /// 48 kHz 32-bit float mono WAV, as takes and cleaned copies are kept.
    static let wavSettings: [String: any Sendable] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]

    /// AAC at 256 kbps: plays everywhere, and is transparent for a voice.
    static let aacSettings: [String: any Sendable] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 256_000,
    ]

    /// Cleans the take at `source` in memory: its trimmed part, with its
    /// cuts taken out. With `mastering` off, compression, de-essing and the
    /// loudness step are skipped (the "unmastered" export).
    static func process(
        source: URL,
        take: Take,
        options: CleanOptions,
        mastering: Bool = true,
        soundOutcomes: SoundOutcomes? = nil
    ) throws -> (samples: [Float], report: NaturalChain.Report) {
        try process(prepare(source: source, take: take), take: take, options: options, mastering: mastering, soundOutcomes: soundOutcomes)
    }

    static func process(
        _ prepared: Prepared,
        take: Take,
        options: CleanOptions,
        mastering: Bool = true,
        soundOutcomes: SoundOutcomes? = nil
    ) throws -> (samples: [Float], report: NaturalChain.Report) {
        var settings = options.chainSettings
        settings.mastering = mastering
        let kept = take.region(totalFrames: prepared.totalFrames)
        guard kept.voiceFrames > 0 else { throw RenderError.empty }
        if options.style == .clean, !CleanModel.isInstalled, !prepared.isSplit { throw RenderError.modelMissing }
        // Cut before the loudness is set, so a loud moment taken out doesn't
        // keep the rest quiet.
        return try NaturalChain.render(
            prepared.chain, settings: settings, keep: prepared.keep(kept), cuts: cutRanges(of: take, region: kept),
            denoiser: VoiceSplitter.shared.denoiser(options: options, owner: take.id),
            editor: soundEditor(take: take, region: prepared.region, style: options.style, outcomes: soundOutcomes)
        )
    }

    /// Takes the take's cuts out of `voice`, audio that starts at
    /// `region.start` in the file.
    static func applyCuts(_ voice: [Float], take: Take, region: TakeRegion) -> [Float] {
        let ranges = cutRanges(of: take, region: region)
        return ranges.isEmpty ? voice : Cuts.apply(voice, removing: ranges, sampleRate: sampleRate)
    }

    /// The take's cuts in frames from `region.start`.
    private static func cutRanges(of take: Take, region: TakeRegion) -> [Range<Int>] {
        (take.cuts ?? []).map { (Int($0.startFrame) - region.start)..<(Int($0.endFrame) - region.start) }
    }

    /// Takes out the take's sounds set to Remove, if any (see `SoundRemoval`).
    static func soundEditor(take: Take, region: TakeRegion, style: CleanOptions.Style, outcomes: SoundOutcomes?) -> NaturalChain.Editor? {
        // Sound places are in frames of the file; the chain's input is the
        // room tone, then the file from `region.start`.
        let targets = take.soundsToRemove.compactMap { event -> SoundRemoval.Target? in
            let lower = max(Int(event.startFrame), region.start), upper = min(Int(event.endFrame), region.end)
            guard upper > lower else { return nil }
            let shift = region.roomToneFrames - region.start
            return SoundRemoval.Target(id: event.id, range: (lower + shift)..<(upper + shift), isBreath: event.kind == "breath")
        }
        guard !targets.isEmpty else { return nil }
        // The Clean style has the voice split at hand (cached); the others
        // judge the voice by what noise removal kept.
        let useSplit = style == .clean
        return { denoised, original, voiceStart in
            let masks = useSplit ? try VoiceSplitter.shared.analysis(for: original, owner: take.id).masks : nil
            let result = SoundRemoval.apply(
                denoised, original: original, targets: targets, voiceStart: voiceStart, voiceMask: masks, sampleRate: sampleRate
            )
            outcomes?.value = result.outcomes
            return result.samples
        }
    }

    /// Only what the sliders take away (noise, and room sound with Best),
    /// at about the level it has in the cleaned copy.
    static func removed(_ prepared: Prepared, take: Take, options: CleanOptions) throws -> [Float] {
        let kept = take.region(totalFrames: prepared.totalFrames)
        guard kept.voiceFrames > 0, let input = prepared.chain.samples else { throw RenderError.empty }
        let settings = options.chainSettings
        let left = settings.noiseReductionDB > 0
            ? try VoiceSplitter.shared.denoiser(options: options, owner: take.id)(input, settings.noiseReductionDB) : input
        let gain = Float(pow(10, (options.loudness.lufs - prepared.chain.inputLUFS - prepared.chain.gainDB) / 20))
        let range = prepared.keep(kept)
        let start = prepared.region.roomToneFrames
        let removed = range.map { max(-1, min(1, (input[$0 + start] - left[$0 + start]) * gain)) }
        return applyCuts(removed, take: take, region: kept)
    }

    /// The take's voice, echo and noise (see `VoiceSplit`), and the
    /// original they sum back to: its trimmed part, without room tone,
    /// before any processing. All four are the same length and
    /// sample-aligned.
    static func stems(source: URL, take: Take, options: CleanOptions) throws -> Stems {
        let samples = try readMono(source)
        let prepared = try prepare(source: source, take: take)
        let kept = take.region(totalFrames: samples.count)
        guard kept.voiceFrames > 0, let chainInput = prepared.chain.samples else { throw RenderError.empty }
        // The masks come from the audio the denoisers see (shared with
        // Best-quality renders); applied to the untouched take, its parts
        // add back up to it exactly.
        let input = prepared.region.chainInput(samples)
        let masks = try VoiceSplitter.shared.analysis(for: chainInput, owner: take.id).masks
        let parts = VoiceSplit.parts(of: input, masks: masks)
        let range = prepared.keep(kept), skip = prepared.region.roomToneFrames
        func voiceOnly(_ x: [Float]) -> [Float] {
            applyCuts(Array(x[(range.lowerBound + skip)..<(range.upperBound + skip)]), take: take, region: kept)
        }
        return Stems(original: voiceOnly(input), voice: voiceOnly(parts.voice), echo: voiceOnly(parts.echo), noise: voiceOnly(parts.noise))
    }

    struct Stems: Sendable {
        var original: [Float]
        var voice: [Float]
        var echo: [Float]
        var noise: [Float]


    }

    /// Channel 1 of the file at 48 kHz, resampling if it's at another rate
    /// (a file dropped into the takes folder by hand, say).
    static func readMono(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))
        else { throw RenderError.empty }
        var samples: [Float] = []
        samples.reserveCapacity(Int(file.length))
        // One read can stop a little short of the end, so read until there.
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(file.length - file.framePosition))
            guard buffer.frameLength > 0 else { break }
            guard let channel = buffer.floatChannelData?[0] else { throw RenderError.unreadable }
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        if format.sampleRate == sampleRate { return samples }
        return try resample(samples, from: format.sampleRate)
    }

    private static func resample(_ samples: [Float], from rate: Double) throws -> [Float] {
        guard let inFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let outFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let converter = AVAudioConverter(from: inFormat, to: outFormat),
              let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = AVAudioPCMBuffer(
                pcmFormat: outFormat,
                frameCapacity: AVAudioFrameCount((Double(samples.count) * sampleRate / rate).rounded(.up)) + 1024
              )
        else { throw RenderError.unreadable }
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        input.frameLength = AVAudioFrameCount(samples.count)

        nonisolated(unsafe) var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .endOfStream
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error, let channel = output.floatChannelData?[0] else { throw RenderError.unreadable }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    /// Writes through a temporary file in the same folder, then swaps it in,
    /// so a failed render never leaves half a file behind.
    static func write(_ samples: [Float], to url: URL, settings: [String: any Sendable]) throws {
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            let file = try AVAudioFile(
                forWriting: temp, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false
            )
            let chunk = 32_768
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunk))
            else { throw RenderError.unreadable }
            var offset = 0
            while offset < samples.count {
                let count = min(chunk, samples.count - offset)
                samples.withUnsafeBufferPointer { all in
                    buffer.floatChannelData![0].update(from: all.baseAddress! + offset, count: count)
                }
                buffer.frameLength = AVAudioFrameCount(count)
                try file.write(from: buffer)
                offset += count
            }
            file.close()
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
    }
}

private extension CleanRenderer.Prepared {
    /// `kept` in frames after the start of the whole take's voice.
    func keep(_ kept: TakeRegion) -> Range<Int> {
        let lower = min(max(0, kept.start - region.start), region.voiceFrames)
        return lower..<min(max(lower, kept.end - region.start), region.voiceFrames)
    }
}

/// What's saved beside a cleaned copy: the choices that made it and the
/// render report.
struct CleanedInfo: Codable, Sendable, Equatable {
    var options: CleanOptions
    var report: NaturalChain.Report
    /// The word check, if it has run.
    var wordCheck: WordCheck.Result? = nil
    /// The trim the copy was made with; nil if untrimmed (or made before
    /// takes could be trimmed).
    var trim: TakeTrim? = nil
    /// The cuts the copy was made with; nil if none.
    var cuts: [TakeCut]? = nil
    /// `NaturalChain.version` when the copy was made; nil before it had one.
    var madeByVersion: Int? = nil

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Silence measures −∞ LUFS, which plain JSON can't hold.
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return e
    }()

    /// The sounds that were set to Remove when this copy was made.
    var removedSounds: [UUID]? = nil
    /// How each was taken out.
    var soundOutcomes: [SoundRemoval.Outcome]? = nil
    /// Removed sounds the classifier still heard in the cleaned copy.
    var stillAudible: [UUID]? = nil

    func encoded() throws -> Data { try Self.encoder.encode(self) }

    static func decode(_ data: Data) throws -> CleanedInfo {
        let d = JSONDecoder()
        d.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        var info = try d.decode(CleanedInfo.self, from: data)
        // Copies made before the harsh tone was softened weren't, whatever
        // new settings start with.
        if let saved = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["options"] as? [String: Any],
           saved["softenTone"] == nil { info.options.softenTone = false }
        return info
    }
}

extension ExportStem {
    func samples(in stems: CleanRenderer.Stems) -> [Float] {
        switch self {
        case .original: stems.original
        case .voice: stems.voice
        case .echo: stems.echo
        case .noise: stems.noise
        }
    }
}


/// What the sound editor did, handed back from the cleaning thread.
final class SoundOutcomes: Sendable {
    private let state = Mutex<[SoundRemoval.Outcome]>([])
    var value: [SoundRemoval.Outcome] {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}
