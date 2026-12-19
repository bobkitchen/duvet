import Foundation

/// Finding quiet and voiced stretches by level alone, for imported files
/// (which have no recorded room tone) and for trimming silence.
public enum Silence {
    /// RMS level in dB of consecutive `frameLength`-sample blocks.
    static func blockLevels(_ samples: [Float], from: Int = 0, to: Int? = nil, frameLength: Int) -> [Double] {
        let end = min(to ?? samples.count, samples.count)
        guard frameLength > 0, end - from >= frameLength else { return [] }
        var levels: [Double] = []
        levels.reserveCapacity((end - from) / frameLength)
        var i = from
        while i + frameLength <= end {
            var sum = 0.0
            for j in i..<(i + frameLength) { sum += Double(samples[j]) * Double(samples[j]) }
            levels.append(10 * log10(max(sum / Double(frameLength), 1e-20)))
            i += frameLength
        }
        return levels
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return -200 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))]
    }

    /// The quietest stretch of at least `minSeconds` (grown to at most
    /// `maxSeconds` while it stays as quiet), to stand in for room tone in a
    /// file that wasn't recorded with any. Nil if no stretch is clearly
    /// quieter than the voice (by `marginDB`), as in music or constant talk.
    public static func quietestStretch(
        _ samples: [Float], sampleRate: Double,
        minSeconds: Double = 0.5, maxSeconds: Double = 3, marginDB: Double = 15
    ) -> RoomTone? {
        let block = max(1, Int(sampleRate * 0.05))
        let levels = blockLevels(samples, frameLength: block)
        let need = max(1, Int((minSeconds / 0.05).rounded(.up)))
        guard levels.count >= need else { return nil }

        // Lowest mean level over `need` blocks.
        var sum = levels[0..<need].reduce(0, +)
        var best = sum, bestStart = 0
        for i in need..<levels.count {
            sum += levels[i] - levels[i - need]
            if sum < best { best = sum; bestStart = i - need + 1 }
        }
        let quiet = best / Double(need)
        let loud = percentile(levels, 0.9)
        guard loud - quiet >= marginDB else { return nil }

        // Grow either side while the blocks stay within 3 dB of it.
        var lower = bestStart, upper = bestStart + need
        let limit = Int(maxSeconds / 0.05)
        while upper - lower < limit {
            if upper < levels.count, levels[upper] <= quiet + 3 { upper += 1; continue }
            if lower > 0, levels[lower - 1] <= quiet + 3 { lower -= 1; continue }
            break
        }
        return RoomTone(startFrame: Int64(lower * block), frameCount: Int64((upper - lower) * block), sampleRate: sampleRate)
    }

    /// From just before the first sound to just after the last within
    /// `from..<to`, with `handleSeconds` to spare at each end. A sound is at
    /// least 60 ms clearly above the quiet parts. Nil if nothing stands out.
    public static func voicedBounds(
        _ samples: [Float], sampleRate: Double, from: Int = 0, to: Int? = nil, handleSeconds: Double = 0.3
    ) -> TakeTrim? {
        let end = min(to ?? samples.count, samples.count)
        let block = max(1, Int(sampleRate * 0.02))
        let levels = blockLevels(samples, from: from, to: end, frameLength: block)
        guard levels.count >= 3 else { return nil }
        let floor = percentile(levels, 0.1)
        let loud = percentile(levels, 0.95)
        guard loud - floor >= 10 else { return nil }
        let threshold = floor + max(8, (loud - floor) * 0.3)

        let run = 3
        func isSound(_ i: Int) -> Bool {
            guard i + run <= levels.count else { return false }
            return levels[i..<(i + run)].allSatisfy { $0 >= threshold }
        }
        guard let first = levels.indices.first(where: isSound),
              let last = levels.indices.last(where: isSound) else { return nil }
        let handle = Int(handleSeconds * sampleRate)
        let start = max(from, from + first * block - handle)
        let stop = min(end, from + (last + run) * block + handle)
        return TakeTrim(startFrame: Int64(start), endFrame: Int64(stop), sampleRate: sampleRate)
    }

    /// One channel from several. A channel far quieter than the loudest
    /// (by `silentDB`, e.g. a mic plugged into one side of a stereo
    /// interface) is left out; the others are averaged.
    public static func foldToMono(_ channels: [[Float]], silentDB: Double = 30) -> [Float] {
        guard let first = channels.first else { return [] }
        guard channels.count > 1 else { return first }
        let count = channels.map(\.count).min() ?? 0
        let levels = channels.map { ch -> Double in
            var sum = 0.0
            for i in 0..<count { sum += Double(ch[i]) * Double(ch[i]) }
            return 10 * log10(max(sum / Double(max(count, 1)), 1e-20))
        }
        let loudest = levels.max() ?? 0
        let kept = channels.indices.filter { levels[$0] > loudest - silentDB }
        var out = [Float](repeating: 0, count: count)
        let scale = 1 / Float(kept.count)
        for c in kept {
            let ch = channels[c]
            for i in 0..<count { out[i] += ch[i] * scale }
        }
        return out
    }
}
