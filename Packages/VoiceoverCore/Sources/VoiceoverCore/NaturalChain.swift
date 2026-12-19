import Foundation

/// The "Natural" style: filters only, nothing that can change a word.
///
/// In order: high-pass, de-plosive, de-boom (static cut plus a dynamic
/// low-mid band), gentle compression, split-band de-ess, optional presence
/// lift, then loudness to the target with a true-peak limit.
///
/// Thresholds are set relative to the speech itself: the take is first
/// brought to a working level of −23 LUFS, and each dynamic stage measures
/// its own band over the parts where someone is speaking.
public enum NaturalChain {
    public struct Settings: Sendable, Equatable, Codable {
        public var highPassHz: Double = 80
        public var deplosive = true
        /// Static cut at `boomHz`, in dB (positive numbers cut).
        public var boomCutDB: Double = 3
        public var boomHz: Double = 200
        /// Most the dynamic low-mid band may cut, in dB. 0 turns it off.
        public var dynamicBoomMaxDB: Double = 4
        public var compressionRatio: Double = 2.5
        /// Most the de-esser may cut, in dB. 0 turns it off.
        public var deEssMaxDB: Double = 6
        /// Lift near 2.5 kHz, in dB. 0 turns it off.
        public var presenceDB: Double = 0
        public var targetLUFS: Double = -16
        public var truePeakCeilingDB: Double = -1
        /// Never raise the take by more than this, so a near-silent take
        /// doesn't turn into loud hiss.
        public var maxGainDB: Double = 30
        /// Most the final limiter may take off the loudest peaks, in dB.
        public var maxLimitingDB: Double = 6

        public init() {}
    }

    public struct Report: Sendable, Equatable {
        public var inputLUFS: Double
        public var outputLUFS: Double
        public var outputTruePeakDB: Double
        /// Total gain applied, in dB.
        public var gainDB: Double
        /// Most the final limiter took off a peak, in dB.
        public var limitedDB: Double
        /// False if the target couldn't be reached within `maxGainDB` and
        /// `maxLimitingDB` (a very quiet or very peaky take).
        public var reachedTarget: Bool
    }

    /// Working level for the dynamics stages.
    static let workingLUFS = -23.0

    /// Cleans `input` from `startFrame` on (the room tone before it is left
    /// out of the result). The input is not modified.
    public static func render(
        _ input: [Float],
        sampleRate: Double,
        startFrame: Int = 0,
        settings: Settings = Settings()
    ) -> (samples: [Float], report: Report) {
        let start = min(max(0, startFrame), input.count)
        var x = Array(input[start...])
        let inputLUFS = Loudness.integratedLUFS(x, sampleRate: sampleRate)
        guard inputLUFS.isFinite else {
            let report = Report(inputLUFS: inputLUFS, outputLUFS: inputLUFS, outputTruePeakDB: Loudness.truePeakDB(x), gainDB: 0, limitedDB: 0, reachedTarget: false)
            return (x, report)
        }

        var totalGainDB = min(workingLUFS - inputLUFS, settings.maxGainDB)
        scale(&x, byDB: totalGainDB)

        var highPass = FilterCascade.butterworthHighPass4(frequency: settings.highPassHz, sampleRate: sampleRate)
        highPass.process(&x)

        let speech = Loudness.measure(x, sampleRate: sampleRate)

        func relativeThreshold(_ filter: Biquad, offsetDB: Double) -> Double {
            var band = x
            var f = filter
            f.process(&band)
            return Loudness.levelDB(band, blockStarts: speech.activeBlockStarts, blockLength: speech.blockLength) + offsetDB
        }

        if settings.deplosive {
            let lows = Biquad.lowPass(frequency: 150, sampleRate: sampleRate)
            var stage = DynamicBand(
                band: lows, thresholdDB: relativeThreshold(lows, offsetDB: 8),
                ratio: 4, maxReductionDB: 12, attack: 0.0005, release: 0.06
            )
            stage.process(&x, sampleRate: sampleRate)
        }

        if settings.boomCutDB > 0 {
            var cut = Biquad.peaking(frequency: settings.boomHz, q: 1, gainDB: -settings.boomCutDB, sampleRate: sampleRate)
            cut.process(&x)
        }

        if settings.dynamicBoomMaxDB > 0 {
            let lowMids = Biquad.bandPass(frequency: 212, q: 1.4, sampleRate: sampleRate)
            var stage = DynamicBand(
                band: lowMids, thresholdDB: relativeThreshold(lowMids, offsetDB: 3),
                ratio: 3, maxReductionDB: settings.dynamicBoomMaxDB, attack: 0.005, release: 0.08
            )
            stage.process(&x, sampleRate: sampleRate)
        }

        if settings.compressionRatio > 1 {
            let level = Loudness.levelDB(x, blockStarts: speech.activeBlockStarts, blockLength: speech.blockLength)
            Compressor(thresholdDB: level + 2, ratio: settings.compressionRatio)
                .process(&x, sampleRate: sampleRate)
        }

        if settings.deEssMaxDB > 0 {
            let sibilance = Biquad.bandPass(frequency: 6_800, q: 0.9, sampleRate: sampleRate)
            var stage = DynamicBand(
                band: sibilance, thresholdDB: relativeThreshold(sibilance, offsetDB: 5),
                ratio: 4, maxReductionDB: settings.deEssMaxDB, attack: 0.0005, release: 0.05
            )
            stage.process(&x, sampleRate: sampleRate)
        }

        if settings.presenceDB != 0 {
            var lift = Biquad.peaking(frequency: 2_500, q: 0.8, gainDB: settings.presenceDB, sampleRate: sampleRate)
            lift.process(&x)
        }

        // Loudness, then the limiter. Limiting lowers loudness, so the gain is
        // corrected over a few rounds, always starting again from the
        // unlimited signal. Past `maxLimitingDB` the limiter would squash the
        // voice and add low-frequency distortion, so the take stays quieter
        // than the target instead.
        let limiter = TruePeakLimiter(ceilingDB: settings.truePeakCeilingDB - 0.1)
        let unlimited = x
        let available = settings.maxGainDB - totalGainDB
        var reachedTarget = true
        var limitedDB = 0.0
        var stepDB = 0.0
        let unlimitedLUFS = Loudness.integratedLUFS(unlimited, sampleRate: sampleRate)
        if unlimitedLUFS.isFinite {
            stepDB = settings.targetLUFS - unlimitedLUFS
            if stepDB > available { stepDB = available; reachedTarget = false }
            for round in 0..<8 {
                x = unlimited
                scale(&x, byDB: stepDB)
                limitedDB = limiter.process(&x, sampleRate: sampleRate)
                if limitedDB > settings.maxLimitingDB {
                    // Back off by the excess and stop here.
                    stepDB -= limitedDB - settings.maxLimitingDB
                    x = unlimited
                    scale(&x, byDB: stepDB)
                    limitedDB = limiter.process(&x, sampleRate: sampleRate)
                    reachedTarget = false
                    break
                }
                let short = settings.targetLUFS - Loudness.integratedLUFS(x, sampleRate: sampleRate)
                if abs(short) < 0.1 || !reachedTarget || round == 7 { break }
                stepDB = min(stepDB + short, available)
            }
        }
        totalGainDB += stepDB

        fade(&x, seconds: 0.01, sampleRate: sampleRate)

        let report = Report(
            inputLUFS: inputLUFS,
            outputLUFS: Loudness.integratedLUFS(x, sampleRate: sampleRate),
            outputTruePeakDB: Loudness.truePeakDB(x),
            gainDB: totalGainDB,
            limitedDB: limitedDB,
            reachedTarget: reachedTarget
        )
        return (x, report)
    }

    static func scale(_ x: inout [Float], byDB db: Double) {
        let g = Float(linear(db))
        for i in x.indices { x[i] *= g }
    }

    /// Short fades so the cut after the room tone, and the end, don't click.
    static func fade(_ x: inout [Float], seconds: Double, sampleRate: Double) {
        let length = min(Int(seconds * sampleRate), x.count / 2)
        guard length > 0 else { return }
        for i in 0..<length {
            let g = Float(i) / Float(length)
            x[i] *= g
            x[x.count - 1 - i] *= g
        }
    }
}
