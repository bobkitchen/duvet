import Foundation

/// Brings a voice to a loudness, with its peaks kept under a ceiling. The
/// chain's last step, and how an export gets a loudness of its own.
///
/// Limiting lowers loudness, so the gain is corrected over a few rounds,
/// always starting again from the unlimited signal. Past `maxLimitingDB` the
/// limiter would squash the voice and add low-frequency distortion, so the
/// take stays quieter than the target instead.
public struct LoudnessStep: Sendable {
    public var targetLUFS: Double
    public var ceilingDB: Double
    /// The most gain it may still add.
    public var maxGainDB: Double
    public var maxLimitingDB: Double

    public init(targetLUFS: Double, ceilingDB: Double, maxGainDB: Double, maxLimitingDB: Double) {
        self.targetLUFS = targetLUFS
        self.ceilingDB = ceilingDB
        self.maxGainDB = maxGainDB
        self.maxLimitingDB = maxLimitingDB
    }

    public struct Result: Sendable, Equatable {
        public var gainDB = 0.0
        /// Most the limiter took off a peak, in dB.
        public var limitedDB = 0.0
        public var reachedTarget = true
    }

    /// Silence is left as it is.
    public func process(_ x: inout [Float], sampleRate: Double) -> Result {
        var result = Result()
        let limiter = TruePeakLimiter(ceilingDB: ceilingDB - 0.1)
        let unlimited = x
        let unlimitedLUFS = Loudness.integratedLUFS(unlimited, sampleRate: sampleRate)
        guard unlimitedLUFS.isFinite else { return result }
        result.gainDB = targetLUFS - unlimitedLUFS
        if result.gainDB > maxGainDB {
            result.gainDB = maxGainDB
            result.reachedTarget = false
        }
        for round in 0..<8 {
            x = unlimited
            NaturalChain.scale(&x, byDB: result.gainDB)
            result.limitedDB = limiter.process(&x, sampleRate: sampleRate)
            if result.limitedDB > maxLimitingDB {
                // Back off by the excess and stop here.
                result.gainDB -= result.limitedDB - maxLimitingDB
                x = unlimited
                NaturalChain.scale(&x, byDB: result.gainDB)
                result.limitedDB = limiter.process(&x, sampleRate: sampleRate)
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
