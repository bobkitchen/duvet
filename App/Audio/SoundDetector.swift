import AVFoundation
import Foundation
import Synchronization
import SoundAnalysis
import DuvetCore

/// Finds one-off sounds with Apple's built-in sound classifier
/// (SoundAnalysis, version 1: on the device, nothing to download).
enum SoundDetector {
    /// Each window is a second long, starting every quarter second.
    static let windowSeconds = 1.0
    static let overlap = 0.75

    /// The classifier's view of `samples`, window by window, keeping only
    /// the classes the sound catalogue uses.
    static func windows(_ samples: [Float], sampleRate: Double) throws -> [ClassifierWindow] {
        guard samples.count >= Int(0.6 * sampleRate) else { return [] }
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: windowSeconds, preferredTimescale: 48_000)
        request.overlapFactor = overlap
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let analyzer = SNAudioStreamAnalyzer(format: format)
        let observer = Observer(wanted: SoundCatalog.allClasses)
        try analyzer.add(request, withObserver: observer)
        let chunk = 16_384
        var position = 0
        while position < samples.count {
            let count = min(chunk, samples.count - position)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
            buffer.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { source in
                buffer.floatChannelData![0].update(from: source.baseAddress! + position, count: count)
            }
            analyzer.analyze(buffer, atAudioFramePosition: AVAudioFramePosition(position))
            position += count
        }
        analyzer.completeAnalysis()
        if let error = observer.error { throw error }
        return observer.windows.sorted { $0.start < $1.start }
    }

    /// The one-off sounds in a take: after a recorded take's room tone, to
    /// the end of the file (not just the trimmed part, so a later trim
    /// still has its sounds).
    static func find(in url: URL, take: Take) throws -> [SoundEvent] {
        let samples = try CleanRenderer.readMono(url)
        let rate = CleanRenderer.sampleRate
        let start = min(take.contentStartFrame, samples.count)
        let voice = Array(samples[start...])
        let found = try windows(voice, sampleRate: rate)
        let offset = Double(start) / rate
        let shifted = found.map { ClassifierWindow(start: $0.start + offset, duration: $0.duration, confidences: $0.confidences) }
        return SoundFinder.events(windows: shifted, samples: samples, sampleRate: rate, within: start..<samples.count)
    }

    /// The removed sounds the classifier still hears in a cleaned copy.
    /// `map` says where moments of the take are in that copy, as edits
    /// before a sound move it.
    static func stillAudible(_ removed: [SoundEvent], cleaned: [Float], map: Cuts.Map, sampleRate: Double) throws -> [UUID] {
        guard !removed.isEmpty else { return [] }
        let found = try windows(cleaned, sampleRate: sampleRate)
        return removed.filter { event in
            let start = map.edited(fromTake: event.startSeconds), end = map.edited(fromTake: event.endSeconds)
            // Cut out altogether.
            guard end > start else { return false }
            guard let kind = SoundCatalog.kind(key: event.kind) else { return false }
            let classes = Set(kind.classes)
            return found.contains { window in
                let from = window.start, to = from + window.duration
                // The window has to hold most of the sound to count.
                let overlap = min(to, end) - max(from, start)
                guard overlap >= min(0.5 * (end - start), 0.3) else { return false }
                return window.confidences.contains { classes.contains($0.key) && $0.value >= kind.threshold }
            }
        }.map(\.id)
    }

    private final class Observer: NSObject, SNResultsObserving, @unchecked Sendable {
        private let state = Mutex<(windows: [ClassifierWindow], error: Error?)>(([], nil))
        let wanted: Set<String>

        init(wanted: Set<String>) { self.wanted = wanted }

        var windows: [ClassifierWindow] { state.withLock { $0.windows } }
        var error: Error? { state.withLock { $0.error } }

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            var confidences: [String: Double] = [:]
            for c in result.classifications where wanted.contains(c.identifier) && c.confidence >= 0.1 {
                confidences[c.identifier] = c.confidence
            }
            let window = ClassifierWindow(
                start: result.timeRange.start.seconds, duration: result.timeRange.duration.seconds, confidences: confidences
            )
            state.withLock { $0.windows.append(window) }
        }

        func request(_ request: SNRequest, didFailWithError error: Error) {
            state.withLock { $0.error = error }
        }
    }
}
