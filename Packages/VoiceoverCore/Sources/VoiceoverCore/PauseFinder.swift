import Foundation

/// The level of a take in 20 ms frames, with what silence and speech sound
/// like in it, for finding pauses and sounds by listening rather than by the
/// words.
struct LevelTrack {
    let sampleRate: Double
    /// Samples per frame.
    let hop: Int
    /// The first frame's index in the whole take.
    let first: Int
    /// Level of each frame of the range, in dB.
    let levels: [Double]
    let silence: Double
    let speech: Double

    /// `roomTone` (frames) sets what silence sounds like; without it the
    /// quietest tenth of the range does. Nil when the range is too short or
    /// the voice barely stands out from the silence.
    init?(_ samples: [Float], sampleRate: Double, within: ClosedRange<Double>, roomTone: Range<Int>?) {
        let hop = max(1, Int(0.02 * sampleRate))
        // A take whose length isn't known yet has an open-ended range.
        let duration = Double(samples.count) / sampleRate
        let from = within.lowerBound.isFinite ? min(max(0, within.lowerBound), duration) : 0
        let to = within.upperBound.isFinite ? min(max(0, within.upperBound), duration) : duration
        let first = Int(from * sampleRate) / hop
        let last = min(samples.count, Int(to * sampleRate)) / hop
        guard last - first > 10 else { return nil }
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
            let lower = tone.lowerBound / hop + 25, upper = tone.upperBound / hop
            if upper > lower {
                let frames = (lower..<upper).map(level).sorted()
                if frames.count > 10 { silence = frames[frames.count / 2] }
            }
        }
        let speech = sorted[sorted.count * 9 / 10]
        guard speech - silence > 6 else { return nil }
        self.sampleRate = sampleRate
        self.hop = hop
        self.first = first
        self.levels = levels
        self.silence = silence
        self.speech = speech
    }

    /// A level `fraction` of the way from silence to speech.
    func threshold(_ fraction: Double) -> Double { silence + fraction * (speech - silence) }

    /// The take time (seconds) at the start of frame `index` of the range.
    func seconds(_ index: Int) -> Double { Double((first + index) * hop) / sampleRate }

    /// The frame of the range at `seconds`, clamped to the range.
    func index(at seconds: Double) -> Int {
        min(max(0, Int(seconds * sampleRate) / hop - first), levels.count - 1)
    }

    /// Runs of frames on one side of `threshold` (below it, or with `above`
    /// at or above it), bridging blips of up to `bridge` frames on the other
    /// side. Each run is `start..<end` in frames of the range.
    func runs(below threshold: Double, above: Bool = false, bridge: Int = 3) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var start: Int?
        var other = 0
        for (i, value) in levels.enumerated() {
            if (value < threshold) != above {
                if start == nil { start = i }
                other = 0
            } else if let s = start {
                other += 1
                if other > bridge {
                    runs.append(s..<(i - other + 1))
                    start = nil
                    other = 0
                }
            }
        }
        if let s = start { runs.append(s..<(levels.count - other)) }
        return runs
    }
}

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
        guard let track = LevelTrack(samples, sampleRate: sampleRate, within: within, roomTone: roomTone) else { return [] }
        return find(in: track, longerThan: longerThan, words: words) { _ in keep }
    }

    /// Pauses in `track` longer than `longerThan`; `keep` says how much of a
    /// pause to leave, given the word before it (nil at the start).
    static func find(in track: LevelTrack, longerThan: Double, words: [WordCheck.Word],
                     keep: (WordCheck.Word?) -> Double) -> [EditSuggestions.Suggestion] {
        // Quiet runs, bridging blips shorter than 60 ms (a breath click).
        track.runs(below: track.threshold(0.35)).flatMap { run -> [EditSuggestions.Suggestion] in
            let runStart = track.seconds(run.lowerBound), runEnd = track.seconds(run.upperBound)
            let runAtStart = run.lowerBound == 0, runAtEnd = run.upperBound >= track.levels.count
            // A word said softly ("and", a last word trailing off) can be as
            // quiet as the room: the pause stops at any word heard in it.
            var gaps: [(Double, Double)] = []
            var from = runStart
            for word in words where word.end > runStart + 0.05 && word.start < runEnd - 0.05 {
                gaps.append((from, max(from, word.start - 0.04)))
                from = max(from, word.end + 0.04)
            }
            gaps.append((from, runEnd))
            return gaps.compactMap { a, b in
                guard b - a > longerThan else { return nil }
                let atStart = runAtStart && a == runStart, atEnd = runAtEnd && b == runEnd
                let kept = keep(words.last { $0.end <= a + 0.15 })
                let cutStart = atStart ? a : a + kept / 2
                let cutEnd = atEnd ? b : b - kept / 2
                guard cutEnd - cutStart > 0.05 else { return nil }
                let next = words.first { $0.start >= b - 0.15 }?.text ?? ""
                return EditSuggestions.Suggestion(kind: .pause, start: cutStart, end: cutEnd, removed: "", kept: next, span: b - a)
            }
        }
    }
}
