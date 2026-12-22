import DuvetCore
import Foundation

/// The waveform of what Play plays (the result, or only the noise taken out),
/// laid along the recording's own time so the edits stay where they are.
struct HeardWaveform: Sendable {
    var hears: RecorderModel.Hearing
    var wave: DetailedWaveform
    /// How much taller than its real level it's drawn, so quiet noise shows.
    var enlarged: Float = 1
    /// Nothing at all to hear in it.
    var isSilent = false

    /// The cleaned copy. What it leaves out (cuts, trimmed ends) is drawn from
    /// the recording, so there's still something to see and put back.
    static func result(_ cleaned: DetailedWaveform, map: Cuts.Map, over original: DetailedWaveform) -> HeardWaveform {
        HeardWaveform(hears: .result, wave: cleaned.placed(by: map, over: original, keepsRest: true))
    }

    /// The noise, at its level in the cleaned copy unless that's too quiet to see.
    static func noise(_ noise: DetailedWaveform, resultPeak: Float, map: Cuts.Map, over original: DetailedWaveform) -> HeardWaveform {
        let level = noise.peak / max(resultPeak, 0.001)
        guard level > 0.0001 else {
            return HeardWaveform(hears: .removed, wave: noise.placed(by: map, over: original, keepsRest: false, gain: 0), isSilent: true)
        }
        let enlarged = min(10, max(1, 0.4 / level))
        return HeardWaveform(hears: .removed,
                             wave: noise.placed(by: map, over: original, keepsRest: false, gain: min(1, level * enlarged)),
                             enlarged: enlarged)
    }
}

extension DetailedWaveform {
    /// This copy's waveform along the time of the recording it was made from.
    /// Parts of the recording the copy leaves out keep the recording's own
    /// waveform, or are empty.
    func placed(by map: Cuts.Map, over original: DetailedWaveform, keepsRest: Bool, gain: Float = 1) -> DetailedWaveform {
        let bucket = original.secondsPerBucket
        let length = Double(count) * secondsPerBucket
        var lows: [Float] = [], highs: [Float] = []
        lows.reserveCapacity(original.count)
        highs.reserveCapacity(original.count)
        for i in 0..<original.count {
            let time = (Double(i) + 0.5) * bucket
            let start = map.edited(fromTake: time) - bucket / 2
            if time >= map.origin, start < length, !map.cuts.contains(where: { $0.contains(time) }),
               let (low, high) = range(from: max(0, start), to: max(0, start) + bucket) {
                lows.append(low * gain)
                highs.append(high * gain)
            } else {
                lows.append(keepsRest ? original.lows[i] : 0)
                highs.append(keepsRest ? original.highs[i] : 0)
            }
        }
        return DetailedWaveform(lows: lows, highs: highs, secondsPerBucket: bucket)
    }
}
