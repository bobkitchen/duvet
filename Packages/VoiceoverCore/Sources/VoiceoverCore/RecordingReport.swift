import Foundation

/// How a recording itself came out, before cleaning: its level, any
/// clipping, the room's noise, and how it was spoken.
public struct RecordingReport: Sendable, Equatable {
    /// The voice's loudest sample, in dBFS.
    public var peakDB: Double
    public var loudnessLUFS: Double
    /// Places where the recording hit full scale (runs of clipped samples).
    public var clippedPlaces: Int
    /// The room tone's level (RMS), in dBFS; nil without room tone.
    public var roomToneDB: Double?

    /// Peaks around here leave room for a louder word without clipping.
    public static let idealPeakDB = -6.0

    public enum Advice: Equatable, Sendable {
        case clipped(places: Int)
        /// Peaks well below the ideal: raise the input gain by about this many dB.
        case quiet(raiseBy: Int)
        /// Peaks within a whisker of full scale.
        case hot
        case good
    }

    public var advice: Advice {
        if clippedPlaces > 0 { return .clipped(places: clippedPlaces) }
        if peakDB > -1 { return .hot }
        if peakDB < -12 { return .quiet(raiseBy: Int((Self.idealPeakDB - peakDB).rounded())) }
        return .good
    }

    public static func analyze(_ samples: [Float], sampleRate: Double, voice: Range<Int>, roomTone: Range<Int>?) -> RecordingReport {
        let voice = voice.clamped(to: 0..<samples.count)
        let part = Array(samples[voice])
        var peak: Float = 0
        var clipped = 0
        var inClip = false
        for value in part {
            let a = abs(value)
            peak = max(peak, a)
            let isClipped = a >= 0.999
            if isClipped, !inClip { clipped += 1 }
            inClip = isClipped
        }
        var tone: Double?
        if let roomTone {
            let range = roomTone.clamped(to: 0..<samples.count)
            // Skip the first half second: the button press and settling.
            let start = min(range.upperBound, range.lowerBound + Int(0.5 * sampleRate))
            if range.upperBound - start > Int(0.25 * sampleRate) {
                let slice = samples[start..<range.upperBound]
                let meanSquare = slice.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(slice.count)
                tone = meanSquare > 0 ? 10 * log10(meanSquare) : -120
            }
        }
        return RecordingReport(
            peakDB: peak > 0 ? 20 * log10(Double(peak)) : -120,
            loudnessLUFS: Loudness.integratedLUFS(part, sampleRate: sampleRate),
            clippedPlaces: clipped,
            roomToneDB: tone
        )
    }
}

/// How fast and how evenly a take was spoken, from its words.
public struct SpeechPace: Sendable, Equatable {
    public var wordsPerMinute: Double
    public var longestPause: Double
    /// Seconds into the take where the longest pause starts.
    public var longestPauseAt: Double

    public init?(words: [WordCheck.Word], within: ClosedRange<Double>? = nil) {
        let kept = words.filter { word in within.map { $0.contains((word.start + word.end) / 2) } ?? true }
        guard kept.count >= 3, let first = kept.first, let last = kept.last, last.end > first.start else { return nil }
        wordsPerMinute = Double(kept.count) / (last.end - first.start) * 60
        var longest = 0.0, at = first.end
        for (a, b) in zip(kept, kept.dropFirst()) where b.start - a.end > longest {
            longest = b.start - a.end
            at = a.end
        }
        longestPause = longest
        longestPauseAt = at
    }
}
