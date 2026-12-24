import Foundation

/// Finds exactly where a breath is, near where the classifier heard one.
///
/// A breath is softer than the speech beside it, so looking for the sharpest
/// start, as for a knock or a bark, lands on the next word instead.
enum BreathPlacer {
    /// Shortest stretch of air that counts: an "s" or an "f" is shorter.
    static let shortest = 0.13

    /// The longest stretch of air touching `rough`: above the room, below the
    /// speech, and without the steady pitch of a voice. Nil if there is none.
    static func place(_ x: [Float], rough: Range<Int>, sampleRate: Double, bounds: Range<Int>) -> Range<Int>? {
        let step = max(1, Int(0.01 * sampleRate))
        // Some speech either side, to know how loud it is.
        let around = Int(0.5 * sampleRate)
        let span = max(bounds.lowerBound, rough.lowerBound - around)..<min(bounds.upperBound, rough.upperBound + around)
        // Hum is steady like a voice, and rumble hides a breath: both go.
        var y = Array(x[span])
        var filter = FilterCascade([
            Biquad.highPass(frequency: 250, sampleRate: sampleRate),
            Biquad.highPass(frequency: 250, sampleRate: sampleRate),
        ])
        filter.process(&y)
        let level = SoundFinder.levels(y, 0..<y.count, block: step)
        guard level.count > 30 else { return nil }
        let sorted = level.sorted()
        let speech = sorted[level.count * 9 / 10]
        let room = max(sorted[level.count / 20], speech - 40)
        guard speech - room > 12 else { return nil }

        var air = level.indices.map { i in
            level[i] > room + 5 && level[i] < speech - 6
                && voicing(y, at: i * step + step / 2, sampleRate: sampleRate) < 0.55
        }
        // A frame or two that wavers doesn't end it.
        for gap in runs(of: false, in: air) where gap.count <= 2 && gap.lowerBound > 0 && gap.upperBound < air.count {
            if level[gap].allSatisfy({ $0 < speech - 6 }) { for i in gap { air[i] = true } }
        }
        let stretches = runs(of: true, in: air)
            .map { (span.lowerBound + $0.lowerBound * step)..<min(span.upperBound, span.lowerBound + $0.upperBound * step) }
            .filter { $0.overlaps(rough) }
        guard let longest = stretches.max(by: { $0.count < $1.count }),
              Double(longest.count) >= shortest * sampleRate else { return nil }
        return longest
    }

    /// The breath in a stretch marked as one, or nil if the mark is mostly on
    /// something else, such as a word.
    static func air(in x: [Float], _ marked: Range<Int>, sampleRate: Double) -> Range<Int>? {
        guard !marked.isEmpty, marked.upperBound <= x.count,
              let found = place(x, rough: marked, sampleRate: sampleRate, bounds: 0..<x.count) else { return nil }
        let air = found.clamped(to: marked)
        return Double(air.count) > 0.7 * Double(marked.count) ? air : nil
    }

    static func runs(of value: Bool, in flags: [Bool]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start: Int?
        for i in 0...flags.count {
            if i < flags.count, flags[i] == value {
                if start == nil { start = i }
            } else if let from = start {
                out.append(from..<i)
                start = nil
            }
        }
        return out
    }

    /// How steadily the sound repeats at the pitch of a voice (75 to 400 Hz):
    /// near 1 for a vowel, low for air.
    static func voicing(_ x: [Float], at centre: Int, sampleRate: Double) -> Double {
        let skip = max(1, Int(sampleRate / 12_000))     // plenty for a pitch
        let length = Int(0.04 * sampleRate)
        let longest = Int(sampleRate / 75), shortest = Int(sampleRate / 400)
        let from = centre - (length + longest) / 2
        guard from >= 0, from + length + longest <= x.count else { return 0 }
        var best = 0.0
        for lag in stride(from: shortest, through: longest, by: skip) {
            var both = 0.0, a = 0.0, b = 0.0
            for n in stride(from: from, to: from + length, by: skip) {
                let p = Double(x[n]), q = Double(x[n + lag])
                both += p * q; a += p * p; b += q * q
            }
            if a > 0, b > 0 { best = max(best, both / (a * b).squareRoot()) }
        }
        return best
    }
}
