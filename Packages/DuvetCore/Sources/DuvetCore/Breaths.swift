import Foundation

/// Finds every breath between phrases by its sound, and turns it down.
///
/// The classifier (`SoundFinder`) hears only a few of them: a breath is short,
/// soft and right beside a word. Once the room is quiet they're the loudest
/// thing left between words, and compression brings them up further.
///
/// A breath is quieter than the speech around it, has no pitch, has less
/// highs than an "s" and less lows than the soft parts of words, and swells
/// and fades on its own rather than running into a word. In doubt it's left:
/// a breath that stays is better than a word that's dulled.
public enum Breaths {
    /// How far each is turned down. They stay faintly there: a voice that
    /// never breathes sounds edited.
    public static let usualCutDB = 14.0

    public struct Breath: Sendable, Equatable {
        /// Where it is, in frames.
        public var range: Range<Int>
        /// How far it stands out from the quiet either side, in dB.
        public var riseDB: Double
    }

    /// How far below the speech around it a breath is, at least and at most, in dB.
    static let below = 10.0...46.0
    /// The shortest and longest breath, in seconds.
    static let lasting = 0.13...1.5
    /// How far it must stand out from the quiet moments either side, in dB.
    /// Inside a phrase the level seldom drops that far.
    static let swell = 8.0
    /// How far the level must turn for a new sound to have started, in dB.
    static let turn = 4.0
    /// Speech within this many seconds either side sets how loud the voice is.
    static let around = 3.0

    /// Where the breaths are in `x`, a voice at any level.
    public static func find(in x: [Float], sampleRate: Double) -> [Breath] {
        let hop = max(1, Int(0.01 * sampleRate))
        guard x.count / hop > 50 else { return [] }
        // Hum is steady like a voice, and rumble hides a breath: both go.
        var y = x
        var filter = FilterCascade([
            Biquad.highPass(frequency: 250, sampleRate: sampleRate),
            Biquad.highPass(frequency: 250, sampleRate: sampleRate),
        ])
        filter.process(&y)
        let level = smoothed(SoundFinder.levels(y, 0..<y.count, block: hop))
        let speech = speechLevel(level, reach: Int(around * sampleRate) / hop)

        var found: [Breath] = []
        for gap in BreathPlacer.runs(of: true, in: level.indices.map { level[$0] < speech[$0] - below.lowerBound }) {
            guard gap.lowerBound > 0, gap.upperBound < level.count else { continue }
            for (run, rise) in swells(in: gap, level: level) {
                let seconds = Double(run.count * hop) / sampleRate
                guard lasting.contains(seconds) else { continue }
                let peak = level[run].max() ?? -200
                guard peak > speech[run.lowerBound] - below.upperBound else { continue }
                let frames = (run.lowerBound * hop)..<min(x.count, run.upperBound * hop)
                // Softer and longer than any "s", so it may hiss like one.
                let sigh = seconds > 0.3 && peak < speech[run.lowerBound] - 18
                guard isAir(y, frames, mostHighsDB: sigh ? 8 : 0, hop: hop, sampleRate: sampleRate) else { continue }
                found.append(Breath(range: frames, riseDB: rise))
            }
        }
        return found
    }

    /// Turns each of `breaths` down by `cutDB`, but not under the quiet
    /// around it: where some noise is left, that would sound like a hole.
    /// Eases in and out over its own edges, so the words beside it aren't
    /// touched.
    public static func soften(_ x: inout [Float], _ breaths: [Breath], by cutDB: Double = usualCutDB, sampleRate: Double) {
        guard cutDB > 0 else { return }
        for breath in breaths {
            let range = breath.range.clamped(to: 0..<x.count), cut = min(cutDB, breath.riseDB)
            let ease = min(Int(0.03 * sampleRate), range.count / 2)
            guard ease > 0 else { continue }
            for i in range {
                let edge = min(i - range.lowerBound, range.upperBound - 1 - i)
                let share = edge >= ease ? 1 : 0.5 - 0.5 * cos(.pi * Double(edge) / Double(ease))
                x[i] *= Float(pow(10, -cut * share / 20))
            }
        }
    }

    /// Steadier levels: each is the mean power of three.
    private static func smoothed(_ level: [Double]) -> [Double] {
        let power = level.map { pow(10, $0 / 10) }
        return power.indices.map { i in
            let near = power[max(0, i - 1)...min(power.count - 1, i + 1)]
            return 10 * log10(near.reduce(0, +) / Double(near.count) + 1e-14)
        }
    }

    /// How loud the voice is around each block. Worked out every half second.
    private static func speechLevel(_ level: [Double], reach: Int) -> [Double] {
        let step = 50
        // Never far under the whole recording's voice, so a long silence
        // with a rustle in it isn't taken for a quiet voice.
        let all = level.sorted()
        let least = all[all.count * 85 / 100] - 10
        let points = stride(from: 0, to: level.count, by: step).map { i in
            let near = level[max(0, i - reach)..<min(level.count, i + reach)].sorted()
            return max(least, near[near.count * 85 / 100])
        }
        return level.indices.map { points[$0 / step] }
    }

    /// The parts of a gap that swell and fade by themselves: from the
    /// quietest moment before each peak to the quietest after.
    private static func swells(in gap: Range<Int>, level: [Double]) -> [(run: Range<Int>, riseDB: Double)] {
        var out: [(run: Range<Int>, riseDB: Double)] = []
        var from = gap.lowerBound
        while from < gap.upperBound {
            // Down to the first dip.
            var dip = from
            var i = from
            while i < gap.upperBound, level[i] < level[dip] + turn {
                if level[i] < level[dip] { dip = i }
                i += 1
            }
            guard i < gap.upperBound else { break }
            // Up to the peak, then down until it has clearly faded and
            // starts to rise again, or the gap ends.
            var peak = i, low = i
            var faded = false
            while i < gap.upperBound {
                if level[i] > level[peak], !faded { peak = i; low = i }
                if level[i] < level[low] { low = i }
                if level[low] < level[peak] - turn { faded = true }
                if faded, level[i] > level[low] + turn { break }
                i += 1
            }
            guard faded else { break }
            // Leave out the near silence at either end.
            let floor = max(level[dip], level[low], level[peak] - 20)
            var lower = dip, upper = low + 1
            while lower < peak, level[lower] < floor { lower += 1 }
            while upper > peak + 1, level[upper - 1] < floor { upper -= 1 }
            let rise = level[peak] - max(level[dip], level[low])
            if upper > lower, rise >= swell { out.append((lower..<upper, rise)) }
            from = max(low, from + 1)
        }
        return out
    }

    /// True if `range` is air: no pitch, not all highs as an "s" is
    /// (`mostHighsDB` more above 5 kHz than below), and little below 1 kHz,
    /// where the soft parts of words are.
    private static func isAir(_ y: [Float], _ range: Range<Int>, mostHighsDB: Double, hop: Int, sampleRate: Double) -> Bool {
        let voiced = stride(from: range.lowerBound + hop / 2, to: range.upperBound, by: hop)
            .map { BreathPlacer.voicing(y, at: $0, sampleRate: sampleRate) }.sorted()
        guard !voiced.isEmpty, voiced[voiced.count * 3 / 4] < 0.6 else { return false }
        func power(_ filters: Biquad...) -> Double {
            var band = Array(y[range])
            // Twice over, for steeper edges.
            var steep = FilterCascade(filters + filters)
            steep.process(&band)
            return 10 * log10(band.reduce(0.0) { $0 + Double($1) * Double($1) } + 1e-14)
        }
        let highs = power(.highPass(frequency: 5_000, sampleRate: sampleRate))
        let rest = power(.lowPass(frequency: 5_000, sampleRate: sampleRate))
        let lows = power(.lowPass(frequency: 1_000, sampleRate: sampleRate))
        let middle = power(.highPass(frequency: 1_000, sampleRate: sampleRate), .lowPass(frequency: 3_000, sampleRate: sampleRate))
        return highs < rest + mostHighsDB && lows < middle - 3
    }
}
