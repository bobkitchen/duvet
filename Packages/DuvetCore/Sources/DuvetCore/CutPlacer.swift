import Foundation

/// Finds where a cut between words should start and end so the join can't be
/// heard. Word times can be a tenth of a second out, enough to leave the
/// first scrap of a word behind or clip the one before it.
///
/// - When the same words are said again after the cut, the two attempts are
///   lined up by their sound and the join falls at the same instant of both.
/// - A word with a gap before it is cut just before its sound starts, so
///   the pause before it stays as it was.
/// - Otherwise the join goes where the two sides sound most alike and are
///   quietest.
struct CutPlacer {
    /// One side of a cut: where it is, and the earliest it may go without
    /// reaching into the word before.
    struct Edge {
        var seconds: Double
        var earliest: Double
    }

    struct Placement: Equatable {
        var start: Double
        var end: Double
        /// False when the join may still be heard.
        var clean: Bool
    }

    /// Room tone goes in `silence` (dB of a frame) and speech in `speech`.
    let silence: Double
    let speech: Double
    private let samples: [Float]
    private let sampleRate: Double
    private let within: ClosedRange<Double>

    private static let hopSeconds = 0.005
    private static let bandEdges: [Double] = [80, 250, 450, 700, 1_100, 1_700, 2_600, 4_000, 6_000, 9_000]
    /// How far from the word times an edge may move, in frames.
    private static let reach = 32
    /// How much sound after the join is compared, in frames.
    private static let compared = 60
    /// The most two attempts at the same words may differ, in dB per band.
    static let sameWords = 9.5

    init(_ samples: [Float], sampleRate: Double, within: ClosedRange<Double>, silence: Double, speech: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.within = within
        self.silence = silence
        self.speech = speech
    }

    /// Places for the cut, the most promising first; empty if there's no
    /// room for one. `repeated`: the first word cut is said again right
    /// after the cut.
    ///
    /// The sound alone can't always tell two attempts apart when the word
    /// times are well out, so there are several, to be checked by listening
    /// (`JoinCheck`).
    func places(start: Edge, end: Edge, repeated: Bool, most: Int = 6) -> [Placement] {
        let bank = Bank(size: 1_024, sampleRate: sampleRate, edges: Self.bandEdges)
        guard let from = Stretch(self, around: start.seconds, bank: bank),
              let to = Stretch(self, around: end.seconds, bank: bank) else { return [] }
        let quiet = silence + 0.4 * (speech - silence)
        let a0 = from.index(start.seconds), b0 = to.index(end.seconds)
        let lowestA = max(from.index(max(start.earliest, within.lowerBound)), a0 - Self.reach, 6)
        let lowestB = max(to.index(end.earliest), b0 - Self.reach, 6)
        let highestA = a0 + Self.reach, highestB = min(to.index(within.upperBound), b0 + Self.reach)
        guard lowestA <= highestA, lowestB <= highestB else { return [] }

        func alike(_ a: Int, _ b: Int) -> Double { from.distance(at: a, to: to, at: b, frames: 0..<Self.compared, shapeOnly: true) }
        func joinCost(_ a: Int, _ b: Int) -> Double {
            from.distance(at: a, to: to, at: b, frames: -5..<6, shapeOnly: false)
                + 3 * ((from.level[a] + to.level[b]) / 2 - silence) / (speech - silence)
        }
        func away(_ i: Int, _ centre: Int) -> Double { pow(Double(i - centre) / Double(Self.reach), 2) }

        var found: [(a: Int, b: Int, clean: Bool)] = []
        func add(_ a: Int, _ b: Int, clean: Bool) {
            guard to.seconds(b) - from.seconds(a) > 0.03,
                  !found.contains(where: { abs(($0.b - $0.a) - (b - a)) <= 6 && abs($0.a - a) <= 16 }) else { return }
            found.append((a, b, clean))
        }

        // The two attempts lined up.
        if repeated {
            let dipsA = (0...highestA).map(from.dip(after:)), dipsB = (0...highestB).map(to.dip(after:))
            var pairs: [(cost: Double, alike: Double, a: Int, b: Int)] = []
            for a in lowestA...highestA {
                for b in lowestB...highestB {
                    let same = alike(a, b)
                    guard same < Self.sameWords else { continue }
                    pairs.append((same + 0.5 * joinCost(a, b) + 3 * (away(a, a0) + away(b, b0))
                        + 0.4 * max(0, dipsB[b] - dipsA[a] - 2), same, a, b))
                }
            }
            for pair in pairs.sorted(by: { $0.cost < $1.cost }) where found.count < most - 2 { add(pair.a, pair.b, clean: true) }
        }
        // Before the sound of each word starts.
        let onsetA = from.onset(near: a0, in: lowestA...highestA, quiet: quiet)
        let onsetB = to.onset(near: b0, in: lowestB...highestB, quiet: quiet)
        if let onsetA, let onsetB { add(onsetA, onsetB, clean: true) }
        // The smoothest join close by.
        var best: (cost: Double, a: Int, b: Int)?
        for a in onsetA.map({ $0...$0 }) ?? max(lowestA, a0 - 16)...max(lowestA, min(highestA, a0 + 16)) {
            for b in onsetB.map({ $0...$0 }) ?? max(lowestB, b0 - 16)...max(lowestB, min(highestB, b0 + 16)) {
                let cost = joinCost(a, b) + 6 * (away(a, a0) + away(b, b0))
                if cost < best?.cost ?? .infinity { best = (cost, a, b) }
            }
        }
        if let best { add(best.a, best.b, clean: from.level[best.a] < quiet && to.level[best.b] < quiet) }
        return found.map { Placement(start: from.seconds($0.a), end: to.seconds($0.b), clean: $0.clean) }
    }

    /// Splits a frame into bands.
    private final class Bank {
        let fft: FFT
        let window: [Double]
        let bands: [Range<Int>]

        init(size: Int, sampleRate: Double, edges: [Double]) {
            fft = FFT(count: size)
            window = (0..<size).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(size)) }
            bands = zip(edges, edges.dropFirst()).map { low, high in
                let a = min(size / 2 - 1, max(1, Int((low / sampleRate * Double(size)).rounded(.up))))
                return a..<min(size / 2, max(a + 1, Int((high / sampleRate * Double(size)).rounded(.up))))
            }
        }
    }

    /// The sound around one side of the cut, in 5 ms frames.
    private struct Stretch {
        let first: Double
        /// Each frame's level, in dB.
        let level: [Double]
        /// Each frame's bands, in dB, and the mean of each frame's.
        let bands: [[Double]]

        init?(_ placer: CutPlacer, around seconds: Double, bank: Bank) {
            let rate = placer.sampleRate, hop = CutPlacer.hopSeconds
            guard seconds.isFinite else { return nil }
            first = ((seconds - 0.3) / hop).rounded() * hop
            let count = Int(0.9 / hop), size = bank.window.count, half = Int(0.005 * rate)
            let samples = placer.samples
            func sample(_ i: Int) -> Float { samples.indices.contains(i) ? samples[i] : 0 }
            let floor = placer.silence - 12
            var level: [Double] = [], bands: [[Double]] = []
            for frame in 0..<count {
                let centre = Int((first + Double(frame) * hop) * rate)
                var sum = 0.0
                for i in (centre - half)..<(centre + half) { sum += Double(sample(i)) * Double(sample(i)) }
                level.append(10 * log10(sum / Double(max(1, 2 * half)) + 1e-12))
                var re = (0..<size).map { Double(sample(centre - size / 2 + $0)) * bank.window[$0] }
                var im = [Double](repeating: 0, count: size)
                bank.fft.transform(re: &re, im: &im)
                bands.append(bank.bands.map { band in
                    var power = 0.0
                    for i in band { power += re[i] * re[i] + im[i] * im[i] }
                    // As a level: a frame's power is spread over the window.
                    return max(floor, 10 * log10(power / Double(size) / Double(size) * 5.33 + 1e-14))
                })
            }
            self.level = level
            self.bands = bands
        }

        func index(_ seconds: Double) -> Int { min(max(0, Int(((seconds - first) / CutPlacer.hopSeconds).rounded())), level.count - 1) }
        func seconds(_ index: Int) -> Double { first + Double(index) * CutPlacer.hopSeconds }

        /// The last quiet instant before sound starts after a gap of at
        /// least 40 ms; the one nearest `centre`.
        func onset(near centre: Int, in range: ClosedRange<Int>, quiet: Double) -> Int? {
            var best: Int?
            var run = 0
            for i in level.indices {
                if level[i] < quiet { run += 1; continue }
                let after = level[i..<min(level.count, i + 8)]
                if run >= 8, range.contains(i - 3), after.reduce(0, +) / Double(after.count) > quiet,
                   abs(i - centre) < abs((best ?? .max / 2) - centre) { best = i }
                run = 0
            }
            return best.map { $0 - 3 }
        }

        /// How far the sound drops, in dB, before coming back within the
        /// next 120 ms: a scrap of the word before, left ahead of this one,
        /// unless the other attempt does the same.
        func dip(after index: Int) -> Double {
            let end = min(level.count - 1, index + 36)
            guard index + 2 < end else { return 0 }
            let smooth = (index...end).map { i -> Double in
                let part = level[max(0, i - 1)...min(level.count - 1, i + 1)]
                return part.reduce(0, +) / Double(part.count)
            }
            var deepest = 0.0, before = smooth[0]
            for k in 1..<min(smooth.count, 25) {
                let after = smooth[k...].max() ?? smooth[k]
                deepest = max(deepest, min(before, after) - smooth[k])
                before = max(before, smooth[k])
            }
            return deepest
        }

        /// How differently two stretches sound, in dB per band.
        func distance(at a: Int, to other: Stretch, at b: Int, frames: Range<Int>, shapeOnly: Bool) -> Double {
            var x: [Double] = [], y: [Double] = []
            for k in frames where bands.indices.contains(a + k) && other.bands.indices.contains(b + k) {
                x.append(contentsOf: bands[a + k])
                y.append(contentsOf: other.bands[b + k])
            }
            guard !x.isEmpty else { return .infinity }
            let n = Double(x.count)
            let shift = shapeOnly ? (x.reduce(0, +) - y.reduce(0, +)) / n : 0
            var sum = 0.0
            for i in x.indices { sum += abs(x[i] - y[i] - shift) }
            return sum / n
        }
    }
}
