import AVFoundation
import Synchronization
import VoiceoverCore

/// Renders cleaned copies of a take with the cleaning chain (noise removal
/// included, and for Studio the restored voice): a 48 kHz, 32-bit float WAV
/// and an AAC .m4a for sending. The take itself is never touched.
///
/// Runs off the main actor; everything it takes and returns is Sendable.
enum CleanRenderer {
    struct Output: Sendable {
        let wav: URL
        let m4a: URL
        let report: NaturalChain.Report
    }

    enum RenderError: LocalizedError {
        case unreadable
        case empty
        case modelMissing(CleanOptions.Style)

        var errorDescription: String? {
            switch self {
            case .unreadable: "The recording's file couldn't be opened."
            case .empty: "There's nothing to clean: once the quiet start and the trimmed-off parts are left out, nothing is left."
            case .modelMissing(let style): Self.modelMissingMessage(style)
            }
        }

        static func modelMissingMessage(_ style: CleanOptions.Style) -> String {
            "\(style.title) cleaning needs a one-time download. Get it under Style in the Clean tab, or choose Natural, which needs no download."
        }
    }

    static let sampleRate = AudioRecorder.fileSampleRate

    /// Cleans the take at `source` (its trimmed part, after its room tone)
    /// and writes `<baseName>.wav` and `<baseName>.m4a` in `folder`,
    /// replacing earlier versions.
    static func render(
        source: URL,
        take: Take,
        to folder: URL,
        baseName: String,
        options: CleanOptions
    ) throws -> Output {
        let outcomes = SoundOutcomes()
        let (cleaned, report) = try process(source: source, take: take, options: options, soundOutcomes: outcomes)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wav = folder.appendingPathComponent(baseName + ".wav")
        let m4a = folder.appendingPathComponent(baseName + ".m4a")
        try write(cleaned, to: wav, settings: wavSettings)
        try write(cleaned, to: m4a, settings: aacSettings)
        // Which settings made these files, for "Clean Again" and comparing.
        var info = CleanedInfo(options: options, report: report, trim: take.trim)
        info.cuts = take.cuts
        let removed = take.soundsToRemove
        info.removedSounds = removed.map(\.id)
        info.soundOutcomes = outcomes.value
        // Listen again: a removed sound the classifier still hears is flagged.
        if !removed.isEmpty {
            let start = take.region(totalFrames: Int((try? AVAudioFile(forReading: source).length) ?? 0)).start
            info.stillAudible = (try? SoundDetector.stillAudible(removed, cleaned: cleaned, start: start, sampleRate: sampleRate)) ?? []
        }
        try info.encoded().write(to: folder.appendingPathComponent(baseName + ".json"), options: .atomic)
        return Output(wav: wav, m4a: m4a, report: report)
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
    /// recorded room tone in front for the stages to learn from (and left
    /// out of the result). With `mastering` off, compression,
    /// de-essing and the loudness step are skipped (the "unmastered" export).
    static func process(
        source: URL,
        take: Take,
        options: CleanOptions,
        mastering: Bool = true,
        soundOutcomes: SoundOutcomes? = nil
    ) throws -> (samples: [Float], report: NaturalChain.Report) {
        var settings = options.chainSettings
        settings.mastering = mastering
        let samples = try readMono(source)
        let region = take.region(totalFrames: samples.count)
        guard region.voiceFrames > 0 else { throw RenderError.empty }
        var restorer: NaturalChain.Restorer?
        if settings.restoreMix > 0 {
            guard StudioModel.isInstalled else { throw RenderError.modelMissing(.studio) }
            let model = try Restorer.makeModel(predictorURL: StudioModel.predictorURL, vocoderURL: StudioModel.vocoderURL)
            restorer = { try Sidon.restore($0, model: model) }
        }
        let denoiser: NaturalChain.Denoiser?
        if options.style == .clean {
            guard CleanModel.isInstalled else { throw RenderError.modelMissing(.clean) }
            denoiser = VoiceSplitter.shared.denoiser(mix: options.mix)
        } else {
            denoiser = NoiseRemover.makeDenoiser()
        }
        var (cleaned, report) = try NaturalChain.render(
            region.chainInput(samples), sampleRate: sampleRate, startFrame: region.roomToneFrames, settings: settings,
            denoiser: denoiser, restorer: restorer,
            editor: soundEditor(take: take, region: region, style: options.style, outcomes: soundOutcomes)
        )
        if take.cuts != nil {
            cleaned = applyCuts(cleaned, take: take, region: region)
            report.outputLUFS = Loudness.integratedLUFS(cleaned, sampleRate: sampleRate)
            report.outputTruePeakDB = Loudness.truePeakDB(cleaned)
        }
        return (cleaned, report)
    }

    /// Takes the take's cuts out of `voice`, audio that starts at
    /// `region.start` in the file.
    static func applyCuts(_ voice: [Float], take: Take, region: TakeRegion) -> [Float] {
        guard let cuts = take.cuts, !cuts.isEmpty else { return voice }
        let ranges = cuts.map { (Int($0.startFrame) - region.start)..<(Int($0.endFrame) - region.start) }
        return Cuts.apply(voice, removing: ranges, sampleRate: sampleRate)
    }

    /// Takes out the take's sounds set to Remove, if any (see `SoundRemoval`).
    static func soundEditor(take: Take, region: TakeRegion, style: CleanOptions.Style, outcomes: SoundOutcomes?) -> NaturalChain.Editor? {
        // Sound places are in frames of the file; the chain's input is the
        // room tone, then the file from `region.start`.
        let targets = take.soundsToRemove.compactMap { event -> SoundRemoval.Target? in
            let lower = max(Int(event.startFrame), region.start), upper = min(Int(event.endFrame), region.end)
            guard upper > lower else { return nil }
            let shift = region.roomToneFrames - region.start
            return SoundRemoval.Target(id: event.id, range: (lower + shift)..<(upper + shift))
        }
        guard !targets.isEmpty else { return nil }
        // The Clean style has the voice split at hand (cached); the others
        // judge the voice by what noise removal kept.
        let useSplit = style == .clean && CleanModel.isInstalled
        return { denoised, original, voiceStart in
            let masks = useSplit ? try VoiceSplitter.shared.analysis(for: original).masks : nil
            let result = SoundRemoval.apply(
                denoised, original: original, targets: targets, voiceStart: voiceStart, voiceMask: masks, sampleRate: sampleRate
            )
            outcomes?.value = result.outcomes
            return result.samples
        }
    }

    /// A take split and prepared for the Clean style's live preview, so a
    /// fader move only re-mixes and runs the filters after the denoiser.
    struct Preview: Sendable {
        let source: URL
        let trim: TakeTrim?
        let prepared: NaturalChain.Prepared
        let analysis: VoiceSplit.Analysis?

        func matches(source: URL, take: Take, options: CleanOptions) -> Bool {
            self.source == source && trim == take.trim && prepared.matches(options.chainSettings)
        }
    }

    /// Reads, prepares and splits the take (a few seconds the first time,
    /// instant once split).
    static func preparePreview(source: URL, take: Take, options: CleanOptions) throws -> Preview {
        let samples = try readMono(source)
        let region = take.region(totalFrames: samples.count)
        guard region.voiceFrames > 0 else { throw RenderError.empty }
        guard CleanModel.isInstalled else { throw RenderError.modelMissing(.clean) }
        let prepared = NaturalChain.prepare(
            region.chainInput(samples), sampleRate: sampleRate, startFrame: region.roomToneFrames, settings: options.chainSettings
        )
        let analysis = try prepared.samples.map { try VoiceSplitter.shared.analysis(for: $0) }
        return Preview(source: source, trim: take.trim, prepared: prepared, analysis: analysis)
    }

    /// Only what the faders take away (the echo and noise not kept), at the
    /// level it would have in the cleaned copy.
    static func renderRemoved(_ preview: Preview, options: CleanOptions) -> [Float]? {
        guard let analysis = preview.analysis, let prepared = preview.prepared.samples,
              analysis.count == prepared.count else { return nil }
        var removed = VoiceSplit.mix(analysis, gains: options.mix.removedGains)
        let workingLUFS = preview.prepared.inputLUFS + preview.prepared.gainDB
        let gain = Float(pow(10, (options.loudness.lufs - workingLUFS) / 20))
        for i in removed.indices { removed[i] = max(-1, min(1, removed[i] * gain)) }
        return removed
    }

    /// The take cleaned with `options`, as `process` would make it.
    static func renderPreview(_ preview: Preview, options: CleanOptions) throws -> [Float] {
        let gains = options.mix.gains
        let analysis = preview.analysis
        let denoiser: NaturalChain.Denoiser = { samples, _ in
            guard let analysis, analysis.count == samples.count else { return samples }
            return VoiceSplit.mix(analysis, gains: gains)
        }
        return try NaturalChain.render(preview.prepared, settings: options.chainSettings, denoiser: denoiser).samples
    }

    /// The take's voice, echo and noise (see `VoiceSplit`), and the
    /// original they sum back to: its trimmed part, without room tone,
    /// before any processing. All four are the same length and
    /// sample-aligned.
    static func stems(source: URL, take: Take, options: CleanOptions) throws -> Stems {
        let samples = try readMono(source)
        let region = take.region(totalFrames: samples.count)
        guard region.voiceFrames > 0 else { throw RenderError.empty }
        guard CleanModel.isInstalled else { throw RenderError.modelMissing(.clean) }
        let input = region.chainInput(samples)
        let skip = region.roomToneFrames
        guard let chainInput = NaturalChain.denoiserInput(
            input, sampleRate: sampleRate, startFrame: skip, settings: options.chainSettings
        ) else { throw RenderError.empty }
        // The masks come from the audio the denoisers see (shared with
        // Clean-style renders); applied to the untouched take, its parts
        // add back up to it exactly.
        let masks = try VoiceSplitter.shared.analysis(for: chainInput).masks
        let parts = VoiceSplit.parts(of: input, masks: masks)
        func voiceOnly(_ x: [Float]) -> [Float] { applyCuts(Array(x[skip...]), take: take, region: region) }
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
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { throw RenderError.unreadable }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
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

/// What's saved beside a cleaned copy: the choices that made it and the
/// render report.
struct CleanedInfo: Codable, Sendable, Equatable {
    var options: CleanOptions
    var report: NaturalChain.Report
    /// The word check, if it has run (automatically for Studio).
    var wordCheck: WordCheck.Result? = nil
    /// The trim the copy was made with; nil if untrimmed (or made before
    /// takes could be trimmed).
    var trim: TakeTrim? = nil
    /// The cuts the copy was made with; nil if none.
    var cuts: [TakeCut]? = nil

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
        return try d.decode(CleanedInfo.self, from: data)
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
