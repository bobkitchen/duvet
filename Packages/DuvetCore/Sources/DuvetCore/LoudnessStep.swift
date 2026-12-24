import Foundation

/// Brings a voice to a loudness, with its peaks kept under a ceiling. The
/// chain's last step, and how an export gets a loudness of its own.
///
/// Limiting lowers loudness, so the gain is corrected over a few rounds,
/// always starting again from the unlimited signal. Past `maxLimitingDB` the
/// limiter would squash the voice, so what sticks out further is taken off
/// first, by a limiter that lets go again within a few hundredths of a
/// second. Otherwise a handful of spikes would keep a whole take quiet. Only
/// past `maxSpikeDB` does the take stay quieter than the target instead.
public struct LoudnessStep: Sendable {
    public var targetLUFS: Double
    public var ceilingDB: Double
    /// The most gain it may still add.
    public var maxGainDB: Double
    public var maxLimitingDB: Double
    /// The most taken off a spike before the limiter, in dB.
    public var maxSpikeDB: Double

    public init(targetLUFS: Double, ceilingDB: Double, maxGainDB: Double, maxLimitingDB: Double, maxSpikeDB: Double) {
        self.targetLUFS = targetLUFS
        self.ceilingDB = ceilingDB
        self.maxGainDB = maxGainDB
        self.maxLimitingDB = maxLimitingDB
        self.maxSpikeDB = maxSpikeDB
    }

    public struct Result: Sendable, Equatable {
        public var gainDB = 0.0
        /// Most taken off a peak, in dB.
        public var limitedDB = 0.0
        public var reachedTarget = true
    }

    /// How far the highest peak stands above all but the peakiest tenth of
    /// the voice, in dB: near zero for a voice that's peaky throughout, which
    /// taking spikes off would squash.
    static func spikeHeightDB(_ x: [Float], sampleRate: Double) -> Double {
        let length = max(1, Int(0.01 * sampleRate))
        let peaks = stride(from: 0, to: x.count, by: length).map { start in
            x[start..<min(start + length, x.count)].reduce(Float(0)) { max($0, abs($1)) }
        }
        guard let top = peaks.max(), top > 0, top.isFinite else { return 0 }
        // Pauses don't count: 40 dB under the highest peak is one, or, when
        // one bang towers over the voice, 30 dB under all but the loudest
        // twentieth.
        let most = peaks.sorted()[(peaks.count - 1) * 19 / 20]
        let voiced = peaks.filter { $0 > min(top * 0.01, most * 0.03) }.sorted()
        guard !voiced.isEmpty else { return 0 }
        return decibels(Double(top / voiced[(voiced.count - 1) * 9 / 10]))
    }

    /// Silence is left as it is.
    public func process(_ x: inout [Float], sampleRate: Double) -> Result {
        var result = Result()
        let limiter = TruePeakLimiter(ceilingDB: ceilingDB - 0.1)
        let spikes = TruePeakLimiter(ceilingDB: ceilingDB - 0.1 + maxLimitingDB, release: 0.04)
        let unlimited = x
        let most = maxLimitingDB + min(maxSpikeDB, Self.spikeHeightDB(unlimited, sampleRate: sampleRate))
        let unlimitedLUFS = Loudness.integratedLUFS(unlimited, sampleRate: sampleRate)
        guard unlimitedLUFS.isFinite else { return result }
        result.gainDB = targetLUFS - unlimitedLUFS
        if result.gainDB > maxGainDB {
            result.gainDB = maxGainDB
            result.reachedTarget = false
        }
        func limited(byDB gainDB: Double) -> (samples: [Float], limitedDB: Double) {
            var y = unlimited
            NaturalChain.scale(&y, byDB: gainDB)
            let over = max(0, Loudness.truePeakDB(y) - (ceilingDB - 0.1))
            if maxSpikeDB > 0 { spikes.process(&y, sampleRate: sampleRate) }
            limiter.process(&y, sampleRate: sampleRate)
            return (y, over)
        }
        for round in 0..<8 {
            (x, result.limitedDB) = limited(byDB: result.gainDB)
            if result.limitedDB > most {
                // Back off by the excess and stop here.
                result.gainDB -= result.limitedDB - most
                (x, result.limitedDB) = limited(byDB: result.gainDB)
                result.reachedTarget = false
                break
            }
            let short = targetLUFS - Loudness.integratedLUFS(x, sampleRate: sampleRate)
            if abs(short) < 0.1 || !result.reachedTarget || round == 7 { break }
            result.gainDB = min(result.gainDB + short, maxGainDB)
        }
        return result
    }
}
