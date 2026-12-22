import AVFoundation
import Speech

/// Transcribes the microphone live, on this Mac (Apple's SpeechAnalyzer),
/// for the teleprompter. Words arrive as finished (won't change) and
/// tentative (the latest guess for what's being said now).
final class LiveTranscriber: @unchecked Sendable {
    typealias Update = @Sendable @MainActor (_ finished: [String], _ tentative: [String]) -> Void

    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let analyzer: SpeechAnalyzer
    private let results: Task<Void, Never>
    // Used only on the audio thread, under `lock`.
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let outputFormat: AVAudioFormat

    /// The speech model for this Mac's language, downloading it if needed.
    static func prepare() async throws -> SpeechTranscriber {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            throw WordChecker.CheckError.unsupportedLanguage
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        return transcriber
    }

    /// True if the model for this Mac's language is already on the Mac.
    static func isModelInstalled() async -> Bool {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else { return false }
        let installed = await SpeechTranscriber.installedLocales
        return installed.contains { $0.identifier(.bcp47) == locale.identifier(.bcp47) }
    }

    static func start(update: @escaping Update) async throws -> LiveTranscriber {
        let transcriber = try await prepare()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw WordChecker.CheckError.unsupportedLanguage
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingNewest(256))
        let results = Task {
            var finished: [String] = []
            do {
                for try await result in transcriber.results {
                    let words = String(result.text.characters).split(whereSeparator: \.isWhitespace).map(String.init)
                    if result.isFinal {
                        finished += words
                        let snapshot = finished
                        await update(snapshot, [])
                    } else {
                        let snapshot = finished
                        await update(snapshot, words)
                    }
                }
            } catch {}
        }
        try await analyzer.start(inputSequence: stream)
        return LiveTranscriber(input: continuation, analyzer: analyzer, results: results, format: format)
    }

    private init(input: AsyncStream<AnalyzerInput>.Continuation, analyzer: SpeechAnalyzer, results: Task<Void, Never>, format: AVAudioFormat) {
        self.input = input
        self.analyzer = analyzer
        self.results = results
        self.outputFormat = format
    }

    /// Takes one microphone buffer (its first channel), on the audio thread.
    func feed(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        let rate = buffer.format.sampleRate
        if inputFormat?.sampleRate != rate {
            inputFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)
            converter = inputFormat.flatMap { AVAudioConverter(from: $0, to: outputFormat) }
        }
        guard let inputFormat, let converter,
              let mono = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: buffer.frameLength) else { return }
        mono.frameLength = buffer.frameLength
        mono.floatChannelData![0].update(from: data[0], count: Int(buffer.frameLength))
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * outputFormat.sampleRate / rate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
        nonisolated(unsafe) var supplied = false
        nonisolated(unsafe) let source = mono
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return source
        }
        let converted: AVAudioPCMBuffer? = error == nil && out.frameLength > 0 ? out : nil
        if let converted { input.yield(AnalyzerInput(buffer: converted)) }
    }

    /// Ends the input and waits for the last words.
    func finish() async {
        input.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        await results.value
    }

    func cancel() async {
        input.finish()
        await analyzer.cancelAndFinishNow()
        results.cancel()
    }
}
