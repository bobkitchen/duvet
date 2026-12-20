import AVFoundation
import Observation
import VoiceoverCore

/// Plays a take and its cleaned copy side by side, in sync, at matched
/// loudness, so switching between Before and After is instant and keeps the
/// place. Output only: it never opens the microphone.
@MainActor
@Observable
final class ComparePlayer {
    struct Source: Sendable, Equatable {
        var original: URL
        /// The take as its cleaned copy was made (with that copy's trim),
        /// for the part of the original the copy covers.
        var take: Take
        var cleaned: URL
    }

    /// What `load` prepares off the main actor.
    struct Loaded: Sendable {
        var before: [Float]
        var after: [Float]
        /// Gains for each side so both play equally loud, in dB (≤ 0).
        var beforeGainDB: Double
        var afterGainDB: Double
        var beforePeaks: [(min: Float, max: Float)]
        var afterPeaks: [(min: Float, max: Float)]
    }

    enum State: Equatable {
        case loading
        case ready
        case failed(String)
    }

    private(set) var state = State.loading
    private(set) var isPlaying = false
    /// Showing (and hearing) the original instead of the cleaned copy.
    var showsBefore = false {
        didSet { applyVolumes() }
    }
    /// Playback position in seconds, from the end of the room tone.
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var beforePeaks: [(min: Float, max: Float)] = []
    private(set) var afterPeaks: [(min: Float, max: Float)] = []
    /// How much louder the cleaned copy is than the original, in dB.
    private(set) var matchDB: Double = 0

    nonisolated static let peakCount = 600
    private let sampleRate = CleanRenderer.sampleRate

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private let beforeNode = AVAudioPlayerNode()
    @ObservationIgnored private let afterNode = AVAudioPlayerNode()
    @ObservationIgnored private var beforeBuffer: AVAudioPCMBuffer?
    @ObservationIgnored private var afterBuffer: AVAudioPCMBuffer?
    @ObservationIgnored private var beforeVolume: Float = 1
    @ObservationIgnored private var afterVolume: Float = 1
    /// Frame where the current run started, and a counter that tells stale
    /// completion callbacks apart from current ones.
    @ObservationIgnored private var startFrame = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var ticker: Task<Void, Never>?

    func load(_ source: Source) async {
        state = .loading
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try Self.prepare(source)
            }.value
            try configure(loaded)
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    nonisolated static func prepare(_ source: Source) throws -> Loaded {
        let original = try CleanRenderer.readMono(source.original)
        let region = source.take.region(totalFrames: original.count)
        let before = CleanRenderer.applyCuts(region.voice(original), take: source.take, region: region)
        let after = try CleanRenderer.readMono(source.cleaned)
        let rate = CleanRenderer.sampleRate
        // Turn down whichever side is louder, so nothing is boosted into clipping.
        let match = Loudness.matchingGainDB(original: before, reference: after, sampleRate: rate)
        let beforeGain = min(0, match), afterGain = min(0, -match)
        let scale = Float(pow(10, beforeGain / 20))
        let length = max(before.count, after.count)
        return Loaded(
            before: before,
            after: after,
            beforeGainDB: beforeGain,
            afterGainDB: afterGain,
            beforePeaks: Waveform.peaks(before.map { $0 * scale } + Array(repeating: 0, count: length - before.count), buckets: peakCount),
            afterPeaks: Waveform.peaks(after.map { $0 * Float(pow(10, afterGain / 20)) } + Array(repeating: 0, count: length - after.count), buckets: peakCount)
        )
    }

    private func configure(_ loaded: Loaded) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw CleanRenderer.RenderError.unreadable
        }
        beforeBuffer = try Self.buffer(loaded.before, format: format)
        afterBuffer = try Self.buffer(loaded.after, format: format)
        beforePeaks = loaded.beforePeaks
        afterPeaks = loaded.afterPeaks
        beforeVolume = Float(pow(10, loaded.beforeGainDB / 20))
        afterVolume = Float(pow(10, loaded.afterGainDB / 20))
        matchDB = loaded.beforeGainDB - loaded.afterGainDB
        duration = Double(max(loaded.before.count, loaded.after.count)) / sampleRate

        let engine = AVAudioEngine()
        if let outputDeviceID { Self.route(engine, to: outputDeviceID) }
        engine.attach(beforeNode)
        engine.attach(afterNode)
        engine.connect(beforeNode, to: engine.mainMixerNode, format: format)
        engine.connect(afterNode, to: engine.mainMixerNode, format: format)
        engine.prepare()
        self.engine = engine
        applyVolumes()
    }

    /// The output device's ID, or nil for the system default. Set before
    /// `load`; a change while open moves playback to the new device.
    var outputDeviceID: AudioDeviceID? {
        didSet {
            guard outputDeviceID != oldValue, let engine else { return }
            let wasPlaying = isPlaying
            if wasPlaying { pause() }
            engine.stop()
            Self.route(engine, to: outputDeviceID)
            engine.prepare()
            if wasPlaying { play() }
        }
    }

    /// Points the engine's output unit at a device; nil leaves the system default.
    static func route(_ engine: AVAudioEngine, to deviceID: AudioDeviceID?) {
        guard var id = deviceID ?? AudioDevices.defaultOutputDeviceID(),
              let unit = engine.outputNode.audioUnit else { return }
        AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &id,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
    }

    private static func buffer(_ samples: [Float], format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(samples.count, 1))) else {
            throw CleanRenderer.RenderError.unreadable
        }
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }

    private func applyVolumes() {
        beforeNode.volume = showsBefore ? beforeVolume : 0
        afterNode.volume = showsBefore ? 0 : afterVolume
    }

    // MARK: Transport

    func togglePlayback() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard state == .ready, let engine else { return }
        if position >= duration - 0.05 { position = 0 }
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        startFrame = Int(position * sampleRate)
        generation += 1
        let run = generation
        schedule(beforeNode, beforeBuffer, from: startFrame, run: run)
        schedule(afterNode, afterBuffer, from: startFrame, run: run)
        // Start both on the same tick so they stay sample-aligned.
        let when = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05))
        beforeNode.play(at: when)
        afterNode.play(at: when)
        isPlaying = true
        startTicker()
    }

    func pause() {
        guard isPlaying else { return }
        position = currentPosition()
        stopNodes()
    }

    /// Moves the playhead to `fraction` of the way through (0…1).
    func seek(toFraction fraction: Double) {
        let wasPlaying = isPlaying
        stopNodes()
        position = min(max(fraction, 0), 1) * duration
        if wasPlaying { play() }
    }

    func skip(seconds: Double) {
        guard duration > 0 else { return }
        let now = isPlaying ? currentPosition() : position
        seek(toFraction: (now + seconds) / duration)
    }

    func close() {
        stopNodes()
        engine?.stop()
        engine = nil
    }

    private func stopNodes() {
        generation += 1
        ticker?.cancel()
        ticker = nil
        beforeNode.stop()
        afterNode.stop()
        isPlaying = false
    }

    private func schedule(_ node: AVAudioPlayerNode, _ buffer: AVAudioPCMBuffer?, from frame: Int, run: Int) {
        guard let buffer, frame < Int(buffer.frameLength) else { return }
        // A view into the loaded audio from `frame` on, without copying it.
        // The full buffers live as long as this player, and the nodes are
        // stopped before they're released, so the view never dangles.
        let count = Int(buffer.frameLength) - frame
        var list = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(
                mNumberChannels: 1,
                mDataByteSize: UInt32(count * MemoryLayout<Float>.size),
                mData: UnsafeMutableRawPointer(buffer.floatChannelData![0] + frame)
            )
        )
        guard let rest = AVAudioPCMBuffer(pcmFormat: buffer.format, bufferListNoCopy: &list, deallocator: nil) else { return }
        node.scheduleBuffer(rest, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.finished(run: run) }
        }
    }

    /// Called when either side runs out; the run ends when the longer one does.
    private func finished(run: Int) {
        guard run == generation, isPlaying else { return }
        if currentPosition() >= duration - 0.05 {
            stopNodes()
            position = duration
        }
    }

    private func currentPosition() -> Double {
        guard let nodeTime = afterNode.lastRenderTime ?? beforeNode.lastRenderTime,
              let playerTime = afterNode.playerTime(forNodeTime: nodeTime)
        else { return position }
        return min(Double(startFrame + Int(max(0, playerTime.sampleTime))) / sampleRate, duration)
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
                guard let self, self.isPlaying else { return }
                self.position = self.currentPosition()
            }
        }
    }
}
