import Foundation

/// Finds long pauses by listening to the audio, not the words: the
/// transcriber stretches words over silence, so gaps between words miss
/// pauses (and never see the silence after the last word).
public enum PauseFinder {
    /// Pauses (in seconds of the take) longer than `longerThan` inside
    /// `within`, each shortened to `keep`. `roomTone` (frames) sets what
    /// silence sounds like; without it the quietest tenth of the voice does.
    /// `words` only names the word after each pause.
    public static func find(_ samples: [Float], sampleRate: Double, within: ClosedRange<Double>,
                            roomTone: Range<Int>? = nil, longerThan: Double = EditSuggestions.longPause,
                            keep: Double = EditSuggestions.keptPause,
                            words: [WordCheck.Word] = []) -> [EditSuggestions.Suggestion] {
        let hop = max(1, Int(0.02 * sampleRate))
        let first = max(0, Int(within.lowerBound * sampleRate)) / hop
        let last = min(samples.count, Int(within.upperBound * sampleRate)) / hop
        guard last - first > 10 else { return [] }

        func level(_ frame: Int) -> Double {
            let a = frame * hop, b = min(samples.count, a + hop)
            guard b > a else { return -120 }
            var sum = 0.0
            for i in a..<b { sum += Double(samples[i]) * Double(samples[i]) }
            return 10 * log10(sum / Double(b - a) + 1e-12)
        }
        let levels = (first..<last).map(level)
        let sorted = levels.sorted()
        var silence = sorted[sorted.count / 10]
        if let roomTone {
            let tone = roomTone.clamped(to: 0..<samples.count)
            let frames = ((tone.lowerBound / hop + 25)..<(tone.upperBound / hop)).map(level).sorted()
            if frames.count > 10 { silence = frames[frames.count / 2] }
        }
        let speech = sorted[sorted.count * 9 / 10]
        guard speech - silence > 6 else { return [] }
        let threshold = silence + 0.35 * (speech - silence)

        // Quiet runs, bridging blips shorter than 60 ms (a breath click).
        var runs: [(Int, Int)] = []
        var start: Int?
        var loud = 0
        for (i, value) in levels.enumerated() {
            if value < threshold {
                if start == nil { start = i }
                loud = 0
            } else if let s = start {
                loud += 1
                if loud > 3 {
                    runs.append((s, i - loud + 1))
                    start = nil
                    loud = 0
                }
            }
        }
        if let s = start { runs.append((s, levels.count - loud)) }

        let seconds = { (frame: Int) in Double((first + frame) * hop) / sampleRate }
        return runs.compactMap { run in
            let a = seconds(run.0), b = seconds(run.1)
            guard b - a > longerThan else { return nil }
            let atStart = run.0 == 0, atEnd = run.1 >= levels.count
            let cutStart = atStart ? a : a + keep / 2
            let cutEnd = atEnd ? b : b - keep / 2
            guard cutEnd - cutStart > 0.05 else { return nil }
            let next = words.first { $0.start >= b - 0.15 }?.text ?? ""
            return EditSuggestions.Suggestion(kind: .pause, start: cutStart, end: cutEnd, removed: "", kept: next)
        }
    }
}
