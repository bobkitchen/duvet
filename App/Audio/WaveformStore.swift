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

    private(set) var overviews: [URL: [Float]] = [:]
    @ObservationIgnored private var loading: Set<URL> = []

    func overview(for url: URL) -> [Float]? { overviews[url] }

    /// Reads the file once, off the main actor.
    func load(_ url: URL) async {
        guard overviews[url] == nil, !loading.contains(url) else { return }
        loading.insert(url)
        defer { loading.remove(url) }
        let bars = await Task.detached(priority: .utility) { Self.read(url) }.value
        if let bars { overviews[url] = bars }
    }

    /// Forgets a file, e.g. after it was renamed or trashed.
    func forget(_ url: URL) { overviews[url] = nil }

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
