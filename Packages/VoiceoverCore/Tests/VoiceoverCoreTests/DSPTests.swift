import Foundation
import Testing
@testable import VoiceoverCore

let rate = 48_000.0

func sine(_ frequency: Double, amplitude: Double = 1, seconds: Double, phase: Double = 0) -> [Float] {
    (0..<Int(seconds * rate)).map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / rate + phase)) }
}

func rmsDB(_ x: some Collection<Float>) -> Double {
    let sum = x.reduce(0.0) { $0 + Double($1) * Double($1) }
    return 10 * log10(max(sum / Double(max(x.count, 1)), 1e-20))
}

/// Level of `x` in one band, measured with a band-pass, ignoring the first
/// half second while the filter settles.
func bandDB(_ x: [Float], at frequency: Double, q: Double = 4) -> Double {
    var band = x
    var filter = Biquad.bandPass(frequency: frequency, q: q, sampleRate: rate)
    filter.process(&band)
    return rmsDB(band.dropFirst(Int(rate / 2)))
}

@Suite("Filters")
struct FilterTests {
    @Test func highPassIsFourthOrderButterworth() {
        let hp = FilterCascade.butterworthHighPass4(frequency: 80, sampleRate: rate)
        #expect(abs(hp.magnitudeDB(at: 80, sampleRate: rate) - -3.01) < 0.05)
        // |H|² = 1 / (1 + (fc/f)^8): an octave below is about −24 dB.
        #expect(abs(hp.magnitudeDB(at: 40, sampleRate: rate) - -24.1) < 0.2)
        #expect(abs(hp.magnitudeDB(at: 1_000, sampleRate: rate)) < 0.01)
    }

    @Test func peakingCutsByItsGainAtTheCentre() {
        let cut = Biquad.peaking(frequency: 200, q: 1, gainDB: -3, sampleRate: rate)
        #expect(abs(cut.magnitudeDB(at: 200, sampleRate: rate) - -3) < 0.01)
        #expect(abs(cut.magnitudeDB(at: 4_000, sampleRate: rate)) < 0.1)
    }

    @Test func bandPassPassesItsCentre() {
        let bp = Biquad.bandPass(frequency: 6_800, q: 0.9, sampleRate: rate)
        #expect(abs(bp.magnitudeDB(at: 6_800, sampleRate: rate)) < 0.01)
        #expect(bp.magnitudeDB(at: 300, sampleRate: rate) < -20)
    }

    @Test func runningMatchesTheResponse() {
        var x = sine(40, seconds: 2)
        var hp = FilterCascade.butterworthHighPass4(frequency: 80, sampleRate: rate)
        hp.process(&x)
        let measured = rmsDB(x.dropFirst(Int(rate))) - rmsDB(sine(40, seconds: 1))
        #expect(abs(measured - -24.1) < 0.3)
    }
}

@Suite("Loudness")
struct LoudnessTests {
    @Test func kWeightingMatchesThePublished48kCoefficients() {
        let k = Loudness.kWeighting(sampleRate: 48_000)
        let shelf = k.stages[0], hp = k.stages[1]
        #expect(abs(shelf.b0 - 1.535_124_859_586_97) < 1e-9)
        #expect(abs(shelf.b1 - -2.691_696_189_406_38) < 1e-9)
        #expect(abs(shelf.b2 - 1.198_392_810_852_85) < 1e-9)
        #expect(abs(shelf.a1 - -1.690_659_293_182_41) < 1e-9)
        #expect(abs(shelf.a2 - 0.732_480_774_215_85) < 1e-9)
        #expect(abs(hp.a1 - -1.990_047_454_833_98) < 1e-9)
        #expect(abs(hp.a2 - 0.990_072_250_366_21) < 1e-9)
    }

    @Test(arguments: [1.0, 0.5, 0.1])
    func sineReadsItsLevelMinusThreeDB(amplitude: Double) {
        // A 997 Hz sine at full scale reads −3.01 LUFS (mono).
        let lufs = Loudness.integratedLUFS(sine(997, amplitude: amplitude, seconds: 3), sampleRate: rate)
        #expect(abs(lufs - (20 * log10(amplitude) - 3.01)) < 0.05)
    }

    @Test func silenceIsGatedOut() {
        // Long enough that the few blocks straddling the edges, which are
        // partly silent but still pass the gates, barely matter.
        let tone = sine(997, amplitude: 0.5, seconds: 10)
        let withPauses = [Float](repeating: 0, count: Int(rate) * 3) + tone + [Float](repeating: 0, count: Int(rate) * 3)
        let a = Loudness.integratedLUFS(tone, sampleRate: rate)
        let b = Loudness.integratedLUFS(withPauses, sampleRate: rate)
        #expect(abs(a - b) < 0.2)
    }

    @Test func pureSilenceHasNoLoudness() {
        #expect(Loudness.integratedLUFS([Float](repeating: 0, count: 48_000), sampleRate: rate) == -.infinity)
        #expect(Loudness.integratedLUFS([], sampleRate: rate) == -.infinity)
    }

    @Test func truePeakFindsPeaksBetweenSamples() {
        // A quarter-rate sine sampled at 45°: every sample is ±0.707, but the
        // wave itself reaches 1.0 between samples.
        let x = sine(rate / 4, seconds: 0.1, phase: .pi / 4)
        let samplePeak = 20 * log10(Double(x.map { abs($0) }.max()!))
        #expect(abs(samplePeak - -3.01) < 0.01)
        #expect(abs(Loudness.truePeakDB(x)) < 0.2)
    }
}

@Suite("Dynamics")
struct DynamicsTests {
    @Test func compressorCurve() {
        let c = Compressor(thresholdDB: -20, ratio: 2, kneeDB: 0)
        #expect(c.reduction(atLevel: -30) == 0)
        #expect(abs(c.reduction(atLevel: -10) - 5) < 1e-9)
        let soft = Compressor(thresholdDB: -20, ratio: 2, kneeDB: 8)
        #expect(soft.reduction(atLevel: -25) == 0)
        #expect(soft.reduction(atLevel: -20) > 0)
        #expect(abs(soft.reduction(atLevel: -10) - 5) < 1e-9)
    }

    @Test func slidingMinimumMatchesBruteForce() {
        let values: [Float] = (0..<200).map { _ in Float.random(in: 0...1) }
        let fast = TruePeakLimiter.slidingMinimum(values, radius: 7)
        for i in values.indices {
            let window = values[max(0, i - 7)...min(values.count - 1, i + 7)]
            #expect(fast[i] == window.min())
        }
    }

    @Test func limiterHoldsTheCeiling() {
        // Quiet speech-level tone with loud bursts.
        var x = sine(440, amplitude: 0.2, seconds: 1)
        for i in 20_000..<20_400 { x[i] *= 6 }
        for i in 30_000..<30_050 { x[i] *= 8 }
        TruePeakLimiter(ceilingDB: -1).process(&x, sampleRate: rate)
        #expect(Loudness.truePeakDB(x) <= -1 + 0.05)
        // Away from the bursts the level is untouched.
        #expect(abs(rmsDB(x[0..<10_000]) - rmsDB(sine(440, amplitude: 0.2, seconds: 1)[0..<10_000])) < 0.01)
    }

    @Test func dynamicBandOnlyCutsItsBandWhenLoud() {
        // Loud 6.8 kHz "s" over a steady 500 Hz tone.
        let low = sine(500, amplitude: 0.3, seconds: 1)
        let ess = sine(6_800, amplitude: 0.3, seconds: 1)
        var x = zip(low, ess).map { $0 + $1 }
        var stage = DynamicBand(
            band: .bandPass(frequency: 6_800, q: 0.9, sampleRate: rate),
            thresholdDB: -30, ratio: 4, maxReductionDB: 6, attack: 0.0005, release: 0.05
        )
        let cut = stage.process(&x, sampleRate: rate)
        #expect(abs(cut - 6) < 0.01)
        #expect(abs(bandDB(x, at: 6_800) - bandDB(ess, at: 6_800) - -6) < 0.5)
        #expect(abs(bandDB(x, at: 500) - bandDB(low, at: 500)) < 0.5)
    }
}
