import Accelerate
import AVFoundation
import AudioToolbox
import CoreAudio

/// One meter reading from the input tap.
struct LevelSample: Sendable {
    /// Linear peak and RMS of the buffer (input channel 1).
    let peak: Float
    let rms: Float
    /// Length of the buffer in seconds.
    let seconds: Double
    /// Frames written to the current take so far, at the file rate.
    let framesWritten: Int64
    /// True once the take can't be written any more, e.g. on a full disk.
    let writeFailed: Bool
}

/// What a finished take holds. `error` is set when writing stopped early;
/// the frames before it are safe in the file.
struct WrittenTake: Sendable {
    var frames: Int64
    var error: (any Error)?
}

enum RecorderError: LocalizedError {
    case noInputAvailable
    case couldNotSelectDevice(OSStatus)
    case notRunning

    var errorDescription: String? {
        switch self {
        case .noInputAvailable:
            "No audio input is available. Check that a microphone is connected and that Duvet may use it."
        case .couldNotSelectDevice(let status):
            "The selected microphone could not be used (Core Audio error \(status))."
        case .notRunning:
            "The recorder is not running."
        }
    }
}

/// Runs AVAudioEngine's input and writes takes.
///
/// - Captures at the device's native rate with Apple's voice processing off,
///   so nothing changes the gain or colour of the voice.
/// - Records input channel 1 as mono. Most voice mics on an interface sit on
///   input 1; mixing in an unused second input would only add noise.
/// - Writes 48 kHz, 32-bit float WAV, resampling if the device runs at
///   another rate.
///
/// The engine is controlled on the main actor. Audio arrives on the tap's own
/// thread and goes to `TapProcessor`, which never touches the main actor.
@MainActor
final class AudioRecorder {
    nonisolated static let fileSampleRate: Double = 48_000

    private var engine: AVAudioEngine?
    private var processor: TapProcessor?
    private var configurationObserver: NSObjectProtocol?

    /// Called if the input device changes under a running engine (unplugged,
    /// sample rate changed). The engine has already stopped.
    var onConfigurationChange: (() -> Void)?

    var isRunning: Bool { engine?.isRunning ?? false }
    var isWriting: Bool { processor?.isWriting ?? false }
    var framesWritten: Int64 { processor?.framesWritten ?? 0 }

    /// Starts the input for metering. Returns the stream of meter readings,
    /// which ends when the recorder stops.
    func start(deviceID: AudioDeviceID?) throws -> AsyncStream<LevelSample> {
        stop()

        let engine = AVAudioEngine()
        let input = engine.inputNode

        // Explicitly off: voice processing is a call-audio chain (AGC, echo
        // cancellation, noise suppression) that can't be undone afterwards.
        try input.setVoiceProcessingEnabled(false)

        if let deviceID {
            try select(deviceID, on: input)
        }

        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw RecorderError.noInputAvailable
        }

        let (stream, continuation) = AsyncStream.makeStream(
            of: LevelSample.self, bufferingPolicy: .bufferingNewest(16)
        )
        let processor = TapProcessor(inputSampleRate: format.sampleRate, levels: continuation)
        input.installTap(onBus: 0, bufferSize: 2048, format: format, block: Self.tapBlock(for: processor))

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            continuation.finish()
            throw error
        }

        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onConfigurationChange?()
            }
        }

        self.engine = engine
        self.processor = processor
        return stream
    }

    /// Starts the input again after its configuration changed under a take
    /// (a Continuity or Bluetooth mic often does this just after it starts),
    /// and carries on writing the same file.
    /// If the input can't start, the take is closed where it stopped and
    /// `finishWriting` still says how much was recorded.
    func restart(deviceID: AudioDeviceID?) throws -> AsyncStream<LevelSample> {
        let carried = processor?.detach()
        let speech = processor?.speechListener
        do {
            let stream = try start(deviceID: deviceID)
            if let processor {
                // The teleprompter goes on following the voice.
                processor.setSpeechListener(speech)
                if let carried {
                    carried.switchInput(to: processor.inputSampleRate)
                    processor.attach(carried)
                }
            }
            return stream
        } catch {
            closedEarly = carried?.finish()
            throw error
        }
    }

    /// A take `restart` had to close, until `finishWriting` collects it.
    private var closedEarly: WrittenTake?

    /// Hands every microphone buffer to `listener` (on the audio thread)
    /// until set back to nil: the teleprompter's live transcription.
    func setSpeechListener(_ listener: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        processor?.setSpeechListener(listener)
    }

    /// Starts writing a new take to `url`. The engine must be running.
    func beginWriting(to url: URL) throws {
        guard let processor, isRunning else { throw RecorderError.notRunning }
        closedEarly = nil
        let writer = try TakeWriter(
            url: url,
            inputSampleRate: processor.inputSampleRate,
            fileSampleRate: Self.fileSampleRate
        )
        processor.attach(writer)
    }

    /// Stops writing and closes the file. Says how much was written at 48 kHz.
    @discardableResult
    func finishWriting() -> WrittenTake {
        defer { closedEarly = nil }
        if let writer = processor?.detach() { return writer.finish() }
        return closedEarly ?? WrittenTake(frames: 0)
    }

    /// Stops the engine. Any take still being written is closed first so the
    /// file stays playable.
    func stop() {
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
            configurationObserver = nil
        }
        if let writer = processor?.detach() {
            _ = writer.finish()
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        processor?.finishLevels()
        processor = nil
        engine = nil
    }

    // MARK: Private

    /// Built outside the main actor so the closure is not main-actor isolated;
    /// it runs on the engine's tap thread.
    private nonisolated static func tapBlock(for processor: TapProcessor) -> AVAudioNodeTapBlock {
        { @Sendable buffer, _ in processor.process(buffer) }
    }

    /// Points the engine's input unit at a specific device.
    private func select(_ deviceID: AudioDeviceID, on input: AVAudioInputNode) throws {
        guard let unit = input.audioUnit else { throw RecorderError.noInputAvailable }
        var id = deviceID
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &id,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else { throw RecorderError.couldNotSelectDevice(status) }
    }
}

/// Receives tap buffers on the audio thread: measures levels and, while a
/// take is being written, passes audio to the writer.
///
/// No main-actor hops and no allocation on the steady path. The lock is held
/// only for the write and is contended only when a take starts or stops.
/// `@unchecked Sendable` because the mutable state is guarded by `lock`.
final class TapProcessor: @unchecked Sendable {
    let inputSampleRate: Double
    private let levels: AsyncStream<LevelSample>.Continuation
    private let lock = NSLock()
    private var writer: TakeWriter?        // guarded by lock
    private var writtenFrames: Int64 = 0   // guarded by lock
    private var speech: (@Sendable (AVAudioPCMBuffer) -> Void)?  // guarded by lock

    func setSpeechListener(_ listener: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        speech = listener
    }

    var speechListener: (@Sendable (AVAudioPCMBuffer) -> Void)? {
        lock.lock(); defer { lock.unlock() }
        return speech
    }

    init(inputSampleRate: Double, levels: AsyncStream<LevelSample>.Continuation) {
        self.inputSampleRate = inputSampleRate
        self.levels = levels
    }

    var isWriting: Bool {
        lock.lock(); defer { lock.unlock() }
        return writer != nil
    }

    var framesWritten: Int64 {
        lock.lock(); defer { lock.unlock() }
        return writtenFrames
    }

    func attach(_ writer: TakeWriter) {
        lock.lock(); defer { lock.unlock() }
        self.writer = writer
        writtenFrames = writer.framesWritten
    }

    func detach() -> TakeWriter? {
        lock.lock(); defer { lock.unlock() }
        let detached = writer
        writer = nil
        return detached
    }

    func finishLevels() {
        levels.finish()
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength)
        let samples = UnsafeBufferPointer(start: channels[0], count: count)

        var peak: Float = 0
        var rms: Float = 0
        vDSP_maxmgv(channels[0], 1, &peak, vDSP_Length(count))
        vDSP_rmsqv(channels[0], 1, &rms, vDSP_Length(count))

        lock.lock()
        if let writer {
            writer.write(samples)
            writtenFrames = writer.framesWritten
        }
        let frames = writtenFrames
        let failed = writer?.writeError != nil
        let speech = self.speech
        lock.unlock()
        speech?(buffer)

        levels.yield(LevelSample(
            peak: peak,
            rms: rms,
            seconds: Double(count) / buffer.format.sampleRate,
            framesWritten: frames,
            writeFailed: failed
        ))
    }
}

/// Writes mono audio to a 48 kHz, 32-bit float WAV, resampling if needed.
/// Used only from one thread at a time (the tap thread, then the main actor
/// once detached).
final class TakeWriter {
    let url: URL
    private(set) var framesWritten: Int64 = 0
    /// The first write error, reported when the take finishes.
    private(set) var writeError: Error?

    private let file: AVAudioFile
    private var inputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private let feed = ConverterFeed()
    private var monoInput: AVAudioPCMBuffer
    private var converted: AVAudioPCMBuffer?

    init(url: URL, inputSampleRate: Double, fileSampleRate: Double) throws {
        self.url = url

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: fileSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        // The .wav extension makes this a WAVE file.
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false
        )
        self.file = file

        guard let inputFormat = AVAudioFormat(standardFormatWithSampleRate: inputSampleRate, channels: 1),
              let monoInput = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 8192)
        else { throw RecorderError.noInputAvailable }
        self.inputFormat = inputFormat
        self.monoInput = monoInput

        if inputSampleRate == fileSampleRate {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: inputFormat, to: file.processingFormat) else {
                throw RecorderError.noInputAvailable
            }
            converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            self.converter = converter
            self.converted = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat,
                frameCapacity: Self.outputCapacity(for: 8192, from: inputSampleRate, to: fileSampleRate)
            )
        }
    }

    /// Appends samples (input channel 1, at the input rate).
    func write(_ samples: UnsafeBufferPointer<Float>) {
        guard writeError == nil, let base = samples.baseAddress, !samples.isEmpty else { return }
        do {
            let count = AVAudioFrameCount(samples.count)
            if count > monoInput.frameCapacity {
                // Only if the device delivers an unusually large buffer.
                guard let bigger = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: count) else { return }
                monoInput = bigger
            }
            monoInput.floatChannelData![0].update(from: base, count: samples.count)
            monoInput.frameLength = count

            if let converter {
                try convert(with: converter, endOfStream: false)
            } else {
                try file.write(from: monoInput)
                framesWritten += Int64(count)
            }
        } catch {
            writeError = error
        }
    }

    /// Takes input at a new rate from now on, e.g. after the device was
    /// restarted at a different rate. Flushes what the old rate left.
    func switchInput(to inputSampleRate: Double) {
        guard inputSampleRate != inputFormat.sampleRate, inputSampleRate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: inputSampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)
        else { return }
        if writeError == nil, let converter {
            do { try convert(with: converter, endOfStream: true) } catch { writeError = error }
        }
        inputFormat = format
        monoInput = buffer
        if inputSampleRate == file.processingFormat.sampleRate {
            converter = nil
        } else if let new = AVAudioConverter(from: format, to: file.processingFormat) {
            new.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
            new.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            converter = new
        } else {
            writeError = RecorderError.noInputAvailable
        }
    }

    /// Flushes the resampler and closes the file.
    func finish() -> WrittenTake {
        if writeError == nil, let converter {
            do { try convert(with: converter, endOfStream: true) } catch { writeError = error }
        }
        file.close()
        var frames = framesWritten
        // The last of what was handed over may not have reached a full disk.
        if writeError != nil { frames = min(frames, (try? AVAudioFile(forReading: url).length) ?? 0) }
        return WrittenTake(frames: frames, error: writeError)
    }

    // MARK: Private

    private func convert(with converter: AVAudioConverter, endOfStream: Bool) throws {
        let needed = Self.outputCapacity(
            for: endOfStream ? 0 : monoInput.frameLength,
            from: inputFormat.sampleRate,
            to: file.processingFormat.sampleRate
        )
        if converted == nil || converted!.frameCapacity < needed {
            converted = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: needed)
        }
        guard let converted else { return }

        if endOfStream { feed.endOfStream() } else { feed.load(monoInput) }
        let feed = self.feed

        // Loop until the converter has nothing more to give for this input.
        while true {
            converted.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, outStatus in
                feed.next(outStatus)
            }
            if status == .error {
                throw error ?? RecorderError.noInputAvailable
            }
            if converted.frameLength > 0 {
                try file.write(from: converted)
                framesWritten += Int64(converted.frameLength)
            }
            if status != .haveData { break }
        }
    }

    private static func outputCapacity(
        for inputFrames: AVAudioFrameCount, from inputRate: Double, to outputRate: Double
    ) -> AVAudioFrameCount {
        AVAudioFrameCount((Double(inputFrames) * outputRate / inputRate).rounded(.up)) + 1024
    }
}

/// Hands one buffer to AVAudioConverter, then reports "no data now" (or end
/// of stream when finishing). Reused for every write to avoid allocating.
private final class ConverterFeed: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    private var ended = false

    func load(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
        ended = false
    }

    func endOfStream() {
        buffer = nil
        ended = true
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if let buffer {
            self.buffer = nil
            status.pointee = .haveData
            return buffer
        }
        status.pointee = ended ? .endOfStream : .noDataNow
        return nil
    }
}
