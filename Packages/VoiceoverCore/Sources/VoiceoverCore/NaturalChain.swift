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
        /// How far above the voice's usual "s" level the de-esser starts
        /// working; lower catches more.
        public var deEssOffsetDB: Double = 5
        /// Lift near 2.5 kHz, in dB. 0 turns it off.
        public var presenceDB: Double = 0
        public var targetLUFS: Double = -16
        public var truePeakCeilingDB: Double = -1
        /// Never raise the take by more than this, so a near-silent take
        /// doesn't turn into loud hiss.
        public var maxGainDB: Double = 30
        /// Most noise removal may take away, in dB (0 turns it off). See
        /// `NoiseReduction` for the usual values.
        public var noiseReductionDB: Double = NoiseReduction.medium
        /// Most the final limiter may take off the loudest peaks, in dB.
        /// Past about 3 dB a speaking voice starts to sound crunchy, so a
        /// quiet take lands a little under the target instead.
        public var maxLimitingDB: Double = 3
        /// How much of the restored (Sidon) voice to use, 0–1. 0 turns
        /// restoration off; it also needs a restorer.
        public var restoreMix: Double = 0
        /// Compression, de-essing and the loudness step. Off gives an
        /// "unmastered" clean for an editor: noise, boom and plosives are
        /// still removed, but dynamics and level are left to them. The take
        /// stays near the working level (−23 LUFS), lowered only if its
        /// peaks would pass the true-peak ceiling.
        public var mastering = true
        /// Softens mouth clicks after noise removal (see `Declick`).
        public var declick = false

        public init() {}

        public init(from decoder: any Decoder) throws {
            // Older saved settings have no restoreMix.
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Settings()
            highPassHz = try c.decodeIfPresent(Double.self, forKey: .highPassHz) ?? d.highPassHz
            deplosive = try c.decodeIfPresent(Bool.self, forKey: .deplosive) ?? d.deplosive
            boomCutDB = try c.decodeIfPresent(Double.self, forKey: .boomCutDB) ?? d.boomCutDB
            boomHz = try c.decodeIfPresent(Double.self, forKey: .boomHz) ?? d.boomHz
            dynamicBoomMaxDB = try c.decodeIfPresent(Double.self, forKey: .dynamicBoomMaxDB) ?? d.dynamicBoomMaxDB
            compressionRatio = try c.decodeIfPresent(Double.self, forKey: .compressionRatio) ?? d.compressionRatio
            deEssMaxDB = try c.decodeIfPresent(Double.self, forKey: .deEssMaxDB) ?? d.deEssMaxDB
            deEssOffsetDB = try c.decodeIfPresent(Double.self, forKey: .deEssOffsetDB) ?? d.deEssOffsetDB
            presenceDB = try c.decodeIfPresent(Double.self, forKey: .presenceDB) ?? d.presenceDB
            targetLUFS = try c.decodeIfPresent(Double.self, forKey: .targetLUFS) ?? d.targetLUFS
            truePeakCeilingDB = try c.decodeIfPresent(Double.self, forKey: .truePeakCeilingDB) ?? d.truePeakCeilingDB
            maxGainDB = try c.decodeIfPresent(Double.self, forKey: .maxGainDB) ?? d.maxGainDB
            noiseReductionDB = try c.decodeIfPresent(Double.self, forKey: .noiseReductionDB) ?? d.noiseReductionDB
            maxLimitingDB = try c.decodeIfPresent(Double.self, forKey: .maxLimitingDB) ?? d.maxLimitingDB
            restoreMix = try c.decodeIfPresent(Double.self, forKey: .restoreMix) ?? d.restoreMix
            mastering = try c.decodeIfPresent(Bool.self, forKey: .mastering) ?? d.mastering
            declick = try c.decodeIfPresent(Bool.self, forKey: .declick) ?? d.declick
        }
    }

    public struct Report: Sendable, Codable, Equatable {
        public var inputLUFS: Double
        public var outputLUFS: Double
        public var outputTruePeakDB: Double
        /// Total gain applied, in dB.
        public var gainDB: Double
        /// Most the final limiter took off a peak, in dB.
        public var limitedDB: Double
        /// True if noise removal ran.
        public var denoised: Bool = false
        /// True if the voice was restored (Studio).
        public var restored: Bool = false
        /// The room tone's level in the result's terms (dBFS at the final
        /// gain), before and after noise removal. Nil without noise removal
        /// or without at least a second of room tone.
        public var roomToneBeforeDB: Double?
        public var roomToneAfterDB: Double?
        /// False if the target couldn't be reached within `maxGainDB` and
        /// `maxLimitingDB` (a very quiet or very peaky take).
        public var reachedTarget: Bool
    }

    /// Attenuation limits for noise removal, in dB.
    public enum NoiseReduction {
        public static let off = 0.0
        public static let low = 12.0
        public static let medium = 24.0
        /// As much as the network removes.
        public static let high = 100.0
    }

    /// RMS level of the room tone in `x[0..<end]`, leaving out its first and
    /// last quarter second (the recording starting, the speaker drawing breath).
    static func roomToneLevel(_ x: [Float], end: Int, sampleRate: Double) -> Double? {
        let margin = Int(0.25 * sampleRate)
        guard end - 2 * margin >= Int(0.5 * sampleRate) else { return nil }
        var sum = 0.0
        for i in margin..<(end - margin) { sum += Double(x[i]) * Double(x[i]) }
        return 10 * log10(max(sum / Double(end - 2 * margin), 1e-20))
    }

    /// Working level for the dynamics stages.
    static let workingLUFS = -23.0

    /// Removes noise from 48 kHz audio, keeping at most `attenuationLimitDB`
    /// of reduction. The result must be the same length and time-aligned.
    public typealias Denoiser = @Sendable (_ samples: [Float], _ attenuationLimitDB: Double) throws -> [Float]

    /// Re-creates the voice in 48 kHz audio (Studio). The result must be the
    /// same length, time-aligned and at the same level; `Sidon.restore` is
    /// one.
    public typealias Restorer = @Sendable (_ samples: [Float]) throws -> [Float]

    /// Edits the audio after noise removal (one-off sounds, see
    /// `SoundRemoval`): gets it with its room tone first, the audio before
    /// noise removal, and where the voice starts. Must keep the length.
    public typealias Editor = @Sendable (_ denoised: [Float], _ original: [Float], _ voiceStart: Int) throws -> [Float]

    /// Cleans `input` from `startFrame` on (the room tone before it is left
    /// out of the result). The input is not modified.
    ///
    /// Noise removal runs only when `denoiser` is given, the sample rate is
    /// 48 kHz and `settings.noiseReductionDB` is above zero. It runs on the
    /// whole take, room tone included, so the room tone shows how much noise
    /// is left.
    ///
    /// Restoration runs only when `restorer` is given, the sample rate is
    /// 48 kHz and `settings.restoreMix` is above zero. It runs on the speech
    /// after noise removal, and its result is blended with the denoised voice
    /// (see `Sidon.blend`) before the filters and dynamics.
    public static func render(
        _ input: [Float],
        sampleRate: Double,
        startFrame: Int = 0,
        settings: Settings = Settings(),
        denoiser: Denoiser? = nil,
        restorer: Restorer? = nil,
        editor: Editor? = nil
    ) throws -> (samples: [Float], report: Report) {
        let prepared = prepare(input, sampleRate: sampleRate, startFrame: startFrame, settings: settings)
        return try render(prepared, settings: settings, denoiser: denoiser, restorer: restorer, editor: editor)
    }

    /// The input brought to the working level and high-passed, ready for
    /// the denoiser. Depends only on the input, its start and the
    /// high-pass and gain-limit settings, so it can be kept while other
    /// settings change.
    public struct Prepared: Sendable {
        public let sampleRate: Double
        public let start: Int
        public let inputLUFS: Double
        public let gainDB: Double
        /// Nil when the speech is silent: the chain then leaves it alone.
        public let samples: [Float]?
        let rest: [Float]
        let highPassHz: Double
        let maxGainDB: Double

        /// True if `settings` would prepare the input the same way.
        public func matches(_ settings: Settings) -> Bool {
            settings.highPassHz == highPassHz && settings.maxGainDB == maxGainDB
        }
    }

    public static func prepare(_ input: [Float], sampleRate: Double, startFrame: Int = 0, settings: Settings = Settings()) -> Prepared {
        let start = min(max(0, startFrame), input.count)
        let rest = Array(input[start...])
        let inputLUFS = Loudness.integratedLUFS(rest, sampleRate: sampleRate)
        guard inputLUFS.isFinite else {
            return Prepared(sampleRate: sampleRate, start: start, inputLUFS: inputLUFS, gainDB: 0, samples: nil, rest: rest,
                            highPassHz: settings.highPassHz, maxGainDB: settings.maxGainDB)
        }
        let gainDB = min(workingLUFS - inputLUFS, settings.maxGainDB)
        var x = input
        prepare(&x, gainDB: gainDB, sampleRate: sampleRate, settings: settings)
        return Prepared(sampleRate: sampleRate, start: start, inputLUFS: inputLUFS, gainDB: gainDB, samples: x, rest: [],
                        highPassHz: settings.highPassHz, maxGainDB: settings.maxGainDB)
    }

    /// Cleans prepared input: everything after the high-pass.
    public static func render(
        _ prepared: Prepared,
        settings: Settings = Settings(),
        denoiser: Denoiser? = nil,
        restorer: Restorer? = nil,
        editor: Editor? = nil
    ) throws -> (samples: [Float], report: Report) {
        precondition(prepared.matches(settings), "prepared with other high-pass or gain settings")
        let sampleRate = prepared.sampleRate, start = prepared.start, inputLUFS = prepared.inputLUFS
        guard var x = prepared.samples else {
            let rest = prepared.rest
            let report = Report(inputLUFS: inputLUFS, outputLUFS: inputLUFS, outputTruePeakDB: Loudness.truePeakDB(rest), gainDB: 0, limitedDB: 0, reachedTarget: false)
            return (rest, report)
        }
        let inputCount = x.count
        var totalGainDB = prepared.gainDB

        var roomToneBeforeDB: Double?
        var roomToneAfterDB: Double?
        var denoised = false
        if let denoiser, settings.noiseReductionDB > 0, sampleRate == DeepFilterNet.sampleRate {
            roomToneBeforeDB = roomToneLevel(x, end: start, sampleRate: sampleRate)
            x = try denoiser(x, settings.noiseReductionDB)
            precondition(x.count == inputCount, "the denoiser must keep the length")
            roomToneAfterDB = roomToneLevel(x, end: start, sampleRate: sampleRate)
            denoised = true
        }
        if let editor {
            x = try editor(x, prepared.samples ?? x, start)
            precondition(x.count == inputCount, "the editor must keep the length")
        }
        if settings.declick { Declick.process(&x, from: start, sampleRate: sampleRate) }
        x.removeFirst(start)

        var restored = false
        if let restorer, settings.restoreMix > 0, sampleRate == Sidon.outputRate, !x.isEmpty {
            let wet = try restorer(x)
            precondition(wet.count == x.count, "the restorer must keep the length")
            x = Sidon.blend(dry: x, wet: wet, mix: settings.restoreMix)
            restored = true
        }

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

        if settings.mastering, settings.compressionRatio > 1 {
            let level = Loudness.levelDB(x, blockStarts: speech.activeBlockStarts, blockLength: speech.blockLength)
            Compressor(thresholdDB: level + 2, ratio: settings.compressionRatio)
                .process(&x, sampleRate: sampleRate)
        }

        if settings.mastering, settings.deEssMaxDB > 0 {
            let sibilance = Biquad.bandPass(frequency: 6_800, q: 0.9, sampleRate: sampleRate)
            var stage = DynamicBand(
                band: sibilance, thresholdDB: relativeThreshold(sibilance, offsetDB: settings.deEssOffsetDB),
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
        if !settings.mastering {
            // No loudness target: only keep the peaks under the ceiling.
            let peak = Loudness.truePeakDB(x)
            if peak.isFinite, peak > settings.truePeakCeilingDB {
                stepDB = settings.truePeakCeilingDB - peak
                scale(&x, byDB: stepDB)
            }
        } else if unlimitedLUFS.isFinite {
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
            denoised: denoised,
            restored: restored,
            roomToneBeforeDB: roomToneBeforeDB.map { $0 + stepDB },
            roomToneAfterDB: roomToneAfterDB.map { $0 + stepDB },
            reachedTarget: reachedTarget
        )
        return (x, report)
    }

    /// The audio as the denoiser gets it: `input` brought to the working
    /// level and high-passed. Nil if the speech after `startFrame` is
    /// silent (the chain then leaves it alone).
    public static func denoiserInput(
        _ input: [Float], sampleRate: Double, startFrame: Int = 0, settings: Settings = Settings()
    ) -> [Float]? {
        prepare(input, sampleRate: sampleRate, startFrame: startFrame, settings: settings).samples
    }

    static func prepare(_ x: inout [Float], gainDB: Double, sampleRate: Double, settings: Settings) {
        scale(&x, byDB: gainDB)
        var highPass = FilterCascade.butterworthHighPass4(frequency: settings.highPassHz, sampleRate: sampleRate)
        highPass.process(&x)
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

extension NaturalChain.Report {
    public init(from decoder: any Decoder) throws {
        // Reports saved before a field existed decode with its default.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            inputLUFS: try c.decode(Double.self, forKey: .inputLUFS),
            outputLUFS: try c.decode(Double.self, forKey: .outputLUFS),
            outputTruePeakDB: try c.decode(Double.self, forKey: .outputTruePeakDB),
            gainDB: try c.decode(Double.self, forKey: .gainDB),
            limitedDB: try c.decode(Double.self, forKey: .limitedDB),
            denoised: try c.decodeIfPresent(Bool.self, forKey: .denoised) ?? false,
            restored: try c.decodeIfPresent(Bool.self, forKey: .restored) ?? false,
            roomToneBeforeDB: try c.decodeIfPresent(Double.self, forKey: .roomToneBeforeDB),
            roomToneAfterDB: try c.decodeIfPresent(Double.self, forKey: .roomToneAfterDB),
            reachedTarget: try c.decode(Bool.self, forKey: .reachedTarget)
        )
    }
}
