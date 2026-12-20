import AVFoundation
import Observation
import Synchronization
import VoiceoverCore

/// Plays a take cleaned in the Clean style while its faders move. The
/// first play splits the take (a few seconds); after that each change only
/// re-mixes and reruns the filters, and the new mix crossfades in at the
/// same place. Output only: it never opens the microphone.
@MainActor
@Observable
final class MixPreview {
    struct Job: Sendable, Equatable {
        var source: URL
        var take: Take
        var options: CleanOptions
        /// Play only what the faders take away.
        var removed = false
    }

    enum State: Equatable {
        case idle
        /// Splitting the take, or rendering the first mix.
        case preparing
        case playing
    }

    private(set) var state = State.idle
    /// The take being previewed.
    private(set) var takeID: UUID?
    /// Seconds from the start of the kept part.
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    /// How long the latest re-mix took, in seconds.
    private(set) var lastRenderSeconds: Double?
    private(set) var errorMessage: String?

    /// The output device's ID, or nil for the system default.
    var outputDeviceID: AudioDeviceID? {
        didSet {
            guard outputDeviceID != oldValue, let engine else { return }
            engine.stop()
            ComparePlayer.route(engine, to: outputDeviceID)
            try? engine.start()
        }
    }

    nonisolated static let crossfadeSeconds = 0.05
    private let sampleRate = CleanRenderer.sampleRate

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private let feed = Feed()
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var rendering = false
    /// The latest settings not yet rendered: a newer move replaces an older.
    @ObservationIgnored private var waiting: Job?
    @ObservationIgnored private var generation = 0
    /// The take as split and prepared, kept while its trim stays.
    @ObservationIgnored private var session: CleanRenderer.Preview?

    func toggle(_ job: Job) {
        if state != .idle, takeID == job.take.id { stop() } else { start(job) }
    }

    func start(_ job: Job) {
        stop()
        generation += 1
        takeID = job.take.id
        state = .preparing
        errorMessage = nil
        position = 0
        render(job)
    }

    /// Re-mixes with new settings if this take is playing. Changes that
    /// arrive while a mix renders are folded into the next one.
    func update(_ job: Job) {
        guard state != .idle, takeID == job.take.id else { return }
        if rendering { waiting = job } else { render(job) }
    }

    func stop() {
        generation += 1
        ticker?.cancel()
        ticker = nil
        engine?.stop()
        engine = nil
        feed.reset()
        session = nil
        waiting = nil
        rendering = false
        state = .idle
        takeID = nil
        position = 0
    }

    private func render(_ job: Job) {
        rendering = true
        let run = generation
        let kept = session.flatMap { $0.matches(source: job.source, take: job.take, options: job.options) ? $0 : nil }
        Task {
            let started = Date()
            let result = await Task.detached(priority: .userInitiated) {
                Result { () throws -> (CleanRenderer.Preview, [Float]) in
                    let preview = try kept ?? CleanRenderer.preparePreview(source: job.source, take: job.take, options: job.options)
                    if job.removed, let removed = CleanRenderer.renderRemoved(preview, options: job.options) {
                        return (preview, removed)
                    }
                    return (preview, try CleanRenderer.renderPreview(preview, options: job.options))
                }
            }.value
            guard run == generation else { return }
            rendering = false
            switch result {
            case .success(let (preview, samples)):
                session = preview
                lastRenderSeconds = Date().timeIntervalSince(started)
                if state == .preparing {
                    begin(samples)
                } else {
                    feed.replace(with: samples, crossfadeFrames: Int(Self.crossfadeSeconds * sampleRate))
                }
            case .failure(let error):
                let message = error.localizedDescription
                stop()
                errorMessage = message
                return
            }
            if let next = waiting {
                waiting = nil
                render(next)
            }
        }
    }

    private func begin(_ samples: [Float]) {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
        feed.load(samples)
        duration = Double(samples.count) / sampleRate
        let node = Self.sourceNode(format: format, feed: feed)
        let engine = AVAudioEngine()
        ComparePlayer.route(engine, to: outputDeviceID)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            stop()
            errorMessage = "The preview couldn't play: \(error.localizedDescription)"
            return
        }
        self.engine = engine
        state = .playing
        let run = generation
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, run == self.generation else { return }
                let (frame, finished) = self.feed.progress()
                self.position = Double(frame) / self.sampleRate
                if finished { self.stop() }
            }
        }
    }

    /// Made outside the main actor: the audio thread calls the block, and
    /// a block made on the main actor would trap there.
    private nonisolated static func sourceNode(format: AVAudioFormat, feed: Feed) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { @Sendable _, _, frameCount, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard let data = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            feed.fill(data, count: Int(frameCount))
            for extra in buffers.dropFirst() {
                if let other = extra.mData?.assumingMemoryBound(to: Float.self) {
                    other.update(from: data, count: Int(frameCount))
                }
            }
            return noErr
        }
    }

    /// The samples the audio thread plays, and the mix fading in.
    private nonisolated final class Feed: Sendable {
        private struct State {
            var current: [Float] = []
            var next: [Float]?
            var fade = 0
            var fadeLength = 1
            var position = 0
        }

        private let state = Mutex(State())

        func load(_ samples: [Float]) {
            state.withLock { $0 = State(current: samples) }
        }

        func reset() {
            state.withLock { $0 = State() }
        }

        /// Fades from what plays now to `samples`, at the same place.
        func replace(with samples: [Float], crossfadeFrames: Int) {
            state.withLock { s in
                // A fade still running finishes at once.
                if let next = s.next { s.current = next }
                s.next = samples
                s.fade = 0
                s.fadeLength = max(1, crossfadeFrames)
            }
        }

        func progress() -> (frame: Int, finished: Bool) {
            state.withLock { s in (s.position, s.position >= s.current.count) }
        }

        func fill(_ out: UnsafeMutablePointer<Float>, count: Int) {
            state.withLock { s in
                for i in 0..<count {
                    let p = s.position
                    var value: Float = p < s.current.count ? s.current[p] : 0
                    if let next = s.next {
                        let a = Float(s.fade) / Float(s.fadeLength)
                        let incoming: Float = p < next.count ? next[p] : 0
                        value = value * (1 - a) + incoming * a
                        s.fade += 1
                        if s.fade >= s.fadeLength {
                            s.current = next
                            s.next = nil
                        }
                    }
                    out[i] = value
                    if p < s.current.count { s.position = p + 1 }
                }
            }
        }
    }
}
