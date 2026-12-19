import Foundation
import Testing
@testable import VoiceoverCore

@Suite struct SidonTests {
    /// The SeamlessM4T feature extractor (transformers 4.46.3) on a fixed
    /// signal: three tones with a slow tremolo, one second at 16 kHz.
    @Test func featuresMatchTheReferenceExtractor() {
        let x: [Float] = (0..<16_000).map { i in
            let n = Double(i)
            let tones = 0.3 * sin(2 * .pi * 440 * n / 16_000) + 0.1 * sin(2 * .pi * 3_000 * n / 16_000)
                + 0.05 * sin(2 * .pi * 7_000 * n / 16_000)
            return Float(tones * (1 + 0.5 * sin(2 * .pi * 3 * n / 16_000)))
        }
        let (values, frames) = Sidon.features(x)
        #expect(frames == 49)
        let expected: [((Int, Int), Float)] = [
            ((0, 0), 1.349865), ((0, 79), 0.488572), ((0, 80), 1.025849), ((10, 5), -1.067213),
            ((25, 40), -0.311229), ((30, 120), -0.480409), ((48, 80), 0.091943), ((48, 159), -0.237681),
        ]
        for ((row, column), value) in expected {
            #expect(abs(values[row * Sidon.featureSize + column] - value) < 1e-4, "(\(row), \(column))")
        }
    }

    @Test func anOddFrameCountEndsWithAZeroFrame() {
        // 400 + 160 × 2 samples make 3 frames, so 2 rows with the last half empty.
        let x = (0..<720).map { Float(sin(Double($0) * 0.3)) }
        let (values, frames) = Sidon.features(x)
        #expect(frames == 2)
        #expect(values[(Sidon.featureSize + 80)...].allSatisfy { $0 == 0 })
    }

    /// torchaudio's `resample(48000 → 16000)` (2.2.2) on three tones.
    @Test func downsamplingMatchesTorchaudio() {
        let y: [Float] = (0..<4_800).map { i in
            let n = Double(i)
            return Float(0.5 * sin(2 * .pi * 1_000 * n / 48_000) + 0.3 * sin(2 * .pi * 7_800 * n / 48_000)
                + 0.2 * sin(2 * .pi * 9_000 * n / 48_000))
        }
        let z = Sidon.downsampleBy3(y)
        #expect(z.count == 1_600)
        for (i, value) in [(0, 0.2599348), (1, 0.1175552), (100, 0.3649897), (1_599, -0.1175552)] as [(Int, Float)] {
            #expect(abs(z[i] - value) < 1e-5, "sample \(i)")
        }
    }

    @Test func runsOverlapAndTheLastEndsWithTheTake() {
        #expect(Sidon.runStarts(frames: 100) == [0])
        #expect(Sidon.runStarts(frames: 499) == [0])
        #expect(Sidon.runStarts(frames: 600) == [0, 101])
        let starts = Sidon.runStarts(frames: 2_000)
        #expect(starts.first == 0 && starts.last == 2_000 - 499)
        for (a, b) in zip(starts, starts.dropFirst()) { #expect(b - a <= 499 - Sidon.overlapFrames) }
    }

    @Test func shortTakesArePaddedWithTheirOwnFramesMirrored() {
        // Five frames whose first feature is the frame number.
        var values = [Float](repeating: 0, count: 5 * Sidon.featureSize)
        for t in 0..<5 { values[t * Sidon.featureSize] = Float(t) }
        let input = Sidon.runInput(values, frames: 5, start: 0)
        let firstColumn = (0..<13).map { input[$0 * Sidon.featureSize] }
        #expect(firstColumn == [0, 1, 2, 3, 4, 3, 2, 1, 0, 1, 2, 3, 4])
    }

    @Test func seamsGoAtTheQuietestPointOfTheOverlap() {
        var energy = [Double](repeating: 1, count: 600)
        energy[300] = 0; energy[301] = 0
        let cuts = Sidon.seams(starts: [0, 101], frames: 600, energy: energy)
        #expect(cuts.count == 1)
        #expect(abs(cuts[0] - 301) <= 1)
    }

    /// A stand-in network that writes each frame's first feature over that
    /// frame's 20 ms: the output must line up with the input frame by frame,
    /// across seams, after the delay correction.
    @Test func restoredAudioLinesUpAcrossRuns() throws {
        let model: Sidon.Model = { features in
            var out = [Float](repeating: 0, count: Sidon.outputPerRun)
            for i in out.indices {
                let t = min((i) / Sidon.samplesPerFrame, Sidon.framesPerRun - 1)
                out[i] = features[t * Sidon.featureSize] + 10 // keep it away from 0
            }
            return out
        }
        // 25 s of speech-like noise bursts, so features vary frame to frame.
        var rng = SplitMix(seed: 7)
        let n = 25 * 48_000
        let x: [Float] = (0..<n).map { i in
            let burst = (i / 4_800) % 3 == 0 ? Float(0.05) : Float(0.4)
            return burst * Float(rng.nextGaussian())
        }
        let y = try Sidon.restore(x, model: model)
        #expect(y.count == n)

        // Expected: frame-wise first feature of the whole take (+10), at the
        // same level correction restore applied.
        let peak = x.reduce(Float(0)) { max($0, abs($1)) }
        var x16 = Sidon.downsampleBy3(x.map { $0 * 0.9 / peak })
        x16 = [Float](repeating: 0, count: 160) + x16 + [Float](repeating: 0, count: 160)
        let (values, frames) = Sidon.features(x16)
        var raw = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = min((i + Sidon.outputDelay) / Sidon.samplesPerFrame, frames - 1)
            raw[i] = values[t * Sidon.featureSize] + 10
        }
        let gain = Sidon.rms(x) / Sidon.rms(raw)
        var worst: Float = 0
        // Skip the crossfades (80 ms around each seam) and the last frame.
        let cuts = Sidon.seams(starts: Sidon.runStarts(frames: frames), frames: frames, energy: Sidon.frameEnergy(x, frames: frames))
        for i in 0..<(n - Sidon.samplesPerFrame) {
            let frame = (i + Sidon.outputDelay) / Sidon.samplesPerFrame
            if cuts.contains(where: { abs($0 - frame) <= Sidon.crossfadeFrames }) { continue }
            worst = max(worst, abs(y[i] - raw[i] * gain))
        }
        #expect(worst < 1e-4)
    }

    @Test func restoredAudioKeepsTheInputLevel() throws {
        let model: Sidon.Model = { _ in (0..<Sidon.outputPerRun).map { Float(sin(Double($0) * 0.05)) } }
        let x: [Float] = (0..<(3 * 48_000)).map { Float(0.02 * sin(Double($0) * 0.01)) }
        let y = try Sidon.restore(x, model: model)
        #expect(abs(Sidon.rms(y) / Sidon.rms(x) - 1) < 1e-3)
    }

    @Test func blendingEndsAreDryAndWet() {
        var rng = SplitMix(seed: 1)
        let dry = (0..<20_000).map { _ in Float(rng.nextGaussian()) * 0.1 }
        let wet = (0..<20_000).map { _ in Float(rng.nextGaussian()) * 0.1 }
        #expect(Sidon.blend(dry: dry, wet: wet, mix: 0) == dry)
        #expect(Sidon.blend(dry: dry, wet: wet, mix: 1) == wet)
    }

    @Test func blendingASignalWithItselfGivesItBack() {
        var rng = SplitMix(seed: 2)
        let x = (0..<30_000).map { _ in Float(rng.nextGaussian()) * 0.1 }
        let y = Sidon.blend(dry: x, wet: x, mix: 0.6)
        var err = 0.0, sig = 0.0
        for i in x.indices { err += Double((y[i] - x[i]) * (y[i] - x[i])); sig += Double(x[i] * x[i]) }
        #expect(10 * log10(err / sig) < -60)
    }

    @Test func blendingKeepsOneVoiceAtTheMixedLevel() {
        // Wet at twice dry's level: a half mix should land halfway in dB.
        let dry = (0..<48_000).map { Float(0.1 * sin(Double($0) * 2 * .pi * 300 / 48_000)) }
        let wet = dry.map { $0 * 2 }
        let y = Sidon.blend(dry: dry, wet: wet, mix: 0.5)
        let ratio = Double(Sidon.rms(y) / Sidon.rms(dry))
        #expect(abs(20 * log10(ratio) - 3.01) < 0.1)
    }

    @Test func theChainRunsTheRestorerOnlyForStudio() throws {
        let x: [Float] = (0..<(4 * 48_000)).map { i in
            Float(0.1 * sin(Double(i) * 2 * .pi * 220 / 48_000) * (i % 24_000 < 16_000 ? 1 : 0.05))
        }
        let identity: NaturalChain.Restorer = { $0 }
        var studio = CleanOptions(); studio.style = .studio
        let a = try NaturalChain.render(x, sampleRate: 48_000, settings: CleanOptions().chainSettings, restorer: identity)
        let b = try NaturalChain.render(x, sampleRate: 48_000, settings: studio.chainSettings, restorer: identity)
        #expect(!a.report.restored)
        #expect(b.report.restored)
        // Restoring with an identity "network" changes nothing audible.
        #expect(abs(a.report.outputLUFS - b.report.outputLUFS) < 0.05)
    }

    @Test func studioMixesGrowWithStrengthButNeverReachAll() {
        var o = CleanOptions()
        #expect(o.chainSettings.restoreMix == 0)
        o.style = .studio
        var last = 0.0
        for s in CleanOptions.Strength.allCases {
            o.strength = s
            #expect(o.chainSettings.restoreMix > last && o.chainSettings.restoreMix < 1)
            last = o.chainSettings.restoreMix
        }
    }

    @Test func oldReportsWithoutRestoredStillDecode() throws {
        let json = """
        {"inputLUFS":-30,"outputLUFS":-16,"outputTruePeakDB":-1.2,"gainDB":14,"limitedDB":0.5,"denoised":true,"reachedTarget":true}
        """
        let r = try JSONDecoder().decode(NaturalChain.Report.self, from: Data(json.utf8))
        #expect(r.denoised && !r.restored && r.reachedTarget)
    }
}

/// A small deterministic random source for tests.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextUniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func nextGaussian() -> Double {
        let u = max(nextUniform(), 1e-12), v = nextUniform()
        return (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
}
