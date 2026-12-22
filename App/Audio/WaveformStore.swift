import AVFoundation
import Observation

/// Small waveform overviews of the takes, for the takes list.
///
/// Each bar is the loudest sample in a quarter of a second, so short takes are
/// drawn to true length; takes past 30 seconds get longer bars so no overview
/// passes 120 bars.
@MainActor
@Observable
final class WaveformStore {
    nonisolated static let secondsPerBar = 0.25
    nonisolated static let maxBars = 120

    /// Buckets per second in a detailed waveform: 2.5 ms each, finer than a
    /// screen pixel for any take longer than a second or two.
    nonisolated static let detailRate = 400.0

    private(set) var overviews: [URL: [Float]] = [:]
    private(set) var details: [URL: DetailedWaveform] = [:]
    @ObservationIgnored private var loading: Set<URL> = []
    @ObservationIgnored private var loadingDetail: Set<URL> = []

    func overview(for url: URL) -> [Float]? { overviews[url] }
    func detail(for url: URL) -> DetailedWaveform? { details[url] }

    /// Reads the file's lowest and highest sample in every 2.5 ms, off the main actor.
    func loadDetail(_ url: URL) async {
        guard details[url] == nil, !loadingDetail.contains(url) else { return }
        loadingDetail.insert(url)
        defer { loadingDetail.remove(url) }
        let detail = await Task.detached(priority: .userInitiated) { DetailedWaveform.read(url) }.value
        if let detail { details[url] = detail }
    }

    /// Reads the file once, off the main actor.
    func load(_ url: URL) async {
        guard overviews[url] == nil, !loading.contains(url) else { return }
        loading.insert(url)
        defer { loading.remove(url) }
        let bars = await Task.detached(priority: .utility) { Self.read(url) }.value
        if let bars { overviews[url] = bars }
    }

    /// Forgets a file, e.g. after it was renamed or trashed.
    func forget(_ url: URL) {
        overviews[url] = nil
        details[url] = nil
    }

    nonisolated private static func read(_ url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let frames = file.length
        guard frames > 0 else { return [] }
        let duration = Double(frames) / format.sampleRate
        let seconds = max(secondsPerBar, duration / Double(maxBars))
        let framesPerBar = AVAudioFrameCount(max(1, (seconds * format.sampleRate).rounded()))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: framesPerBar) else { return nil }

        var bars: [Float] = []
        while file.framePosition < frames {
            do { try file.read(into: buffer, frameCount: framesPerBar) } catch { break }
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            var peak: Float = 0
            for channel in 0..<Int(format.channelCount) {
                let samples = channels[channel]
                for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(samples[i])) }
            }
            bars.append(peak)
        }
        // Scale to the take's own loudest moment, so quiet takes still show shape.
        let top = bars.max() ?? 0
        return top > 0 ? bars.map { $0 / top } : bars
    }
}

/// The signed lowest and highest sample in every bucket of a file, scaled so
/// the loudest sample is 1. Drawn column by column, it follows the real wave.
struct DetailedWaveform: Sendable {
    let lows: [Float]
    let highs: [Float]
    let secondsPerBucket: Double
    /// The loudest sample before scaling.
    let peak: Float

    var count: Int { highs.count }

    /// The lowest and highest sample between two times.
    func range(from start: Double, to end: Double) -> (low: Float, high: Float)? {
        guard count > 0 else { return nil }
        let first = max(0, min(count - 1, Int(start / secondsPerBucket)))
        let last = max(first, min(count - 1, Int((end / secondsPerBucket).rounded(.up)) - 1))
        var low: Float = 0, high: Float = 0
        for i in first...last {
            low = min(low, lows[i])
            high = max(high, highs[i])
        }
        return (low, high)
    }

    nonisolated static func read(_ url: URL) -> DetailedWaveform? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let frames = file.length
        let perBucket = max(1, Int((format.sampleRate / WaveformStore.detailRate).rounded()))
        let chunk = AVAudioFrameCount(perBucket * 1024)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return nil }
        var lows: [Float] = [], highs: [Float] = []
        lows.reserveCapacity(Int(frames) / perBucket + 1)
        highs.reserveCapacity(Int(frames) / perBucket + 1)
        while file.framePosition < frames {
            do { try file.read(into: buffer, frameCount: chunk) } catch { break }
            let length = Int(buffer.frameLength)
            guard length > 0, let channels = buffer.floatChannelData else { break }
            var start = 0
            while start < length {
                let end = min(start + perBucket, length)
                var low: Float = 0, high: Float = 0
                for channel in 0..<Int(format.channelCount) {
                    let samples = channels[channel]
                    for i in start..<end {
                        low = min(low, samples[i])
                        high = max(high, samples[i])
                    }
                }
                lows.append(low)
                highs.append(high)
                start = end
            }
        }
        let top = max(highs.max() ?? 0, -(lows.min() ?? 0))
        if top > 0 {
            lows = lows.map { $0 / top }
            highs = highs.map { $0 / top }
        }
        return DetailedWaveform(lows: lows, highs: highs, secondsPerBucket: Double(perBucket) / format.sampleRate, peak: top)
    }

    /// From samples already in memory.
    init(samples: [Float], sampleRate: Double) {
        let perBucket = max(1, Int((sampleRate / WaveformStore.detailRate).rounded()))
        var lows: [Float] = [], highs: [Float] = []
        lows.reserveCapacity(samples.count / perBucket + 1)
        highs.reserveCapacity(samples.count / perBucket + 1)
        for start in stride(from: 0, to: samples.count, by: perBucket) {
            var low: Float = 0, high: Float = 0
            for i in start..<min(start + perBucket, samples.count) {
                low = min(low, samples[i])
                high = max(high, samples[i])
            }
            lows.append(low)
            highs.append(high)
        }
        let top = max(highs.max() ?? 0, -(lows.min() ?? 0))
        let scale = top > 0 ? 1 / top : 1
        self.init(lows: lows.map { $0 * scale }, highs: highs.map { $0 * scale },
                  secondsPerBucket: Double(perBucket) / sampleRate, peak: top)
    }

    init(lows: [Float], highs: [Float], secondsPerBucket: Double, peak: Float = 1) {
        self.lows = lows
        self.highs = highs
        self.secondsPerBucket = secondsPerBucket
        self.peak = peak
    }
}
