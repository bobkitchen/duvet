import Foundation
import Testing
@testable import DuvetCore

@Suite("Voice, echo and noise split")
struct VoiceSplitTests {
    let rate = 48_000.0

    /// A vowel-like voice: a 150 Hz buzz with harmonics, switching on and off.
    func voice(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * rate)).map { i in
            let t = Double(i) / rate
            let on = Int(t * 2) % 2 == 0 ? 1.0 : 0.0
            let buzz = (1...8).reduce(0.0) { $0 + sin(2 * .pi * 150 * Double($1) * t) / Double($1) }
            return Float(0.2 * on * buzz)
        }
    }

    func noise(_ count: Int, level: Float) -> [Float] {
        var g = SystemRandomNumberGenerator()
        return (0..<count).map { _ in Float.random(in: -level...level, using: &g) }
    }

    /// A late, quieter copy, as a room would add.
    func echo(of x: [Float], delay: Int = 2_400, gain: Float = 0.3) -> [Float] {
        x.indices.map { $0 >= delay ? x[$0 - delay] * gain : 0 }
    }

    /// The take, and stand-ins for what each denoiser would leave.
    func recording(_ seconds: Double = 2) -> (original: [Float], noiseRemoved: [Float], voiceOnly: [Float]) {
        let v = voice(seconds)
        let e = echo(of: v)
        let n = noise(v.count, level: 0.02)
        let original = v.indices.map { v[$0] + e[$0] + n[$0] }
        return (original, v.indices.map { v[$0] + e[$0] }, v)
    }

    func peakDB(_ x: [Float]) -> Double {
        20 * log10(Double(x.map(abs).max() ?? 0) + 1e-30)
    }

    func difference(_ a: [Float], _ b: [Float]) -> [Float] {
        zip(a, b).map { $0 - $1 }
    }

    // MARK: The split

    @Test func thePartsSumBackToTheOriginal() {
        let r = recording()
        let split = VoiceSplit.analyze(original: r.original, noiseRemoved: r.noiseRemoved, voiceOnly: r.voiceOnly)
        let parts = VoiceSplit.Part.allCases.map { VoiceSplit.part($0, of: split) }
        for part in parts { #expect(part.count == r.original.count) }
        let sum = r.original.indices.map { parts[0][$0] + parts[1][$0] + parts[2][$0] }
        let errorDB = peakDB(difference(sum, r.original)) - peakDB(r.original)
        #expect(errorDB < -90)
        let unity = VoiceSplit.mix(split, gains: .unity)
        #expect(peakDB(difference(unity, r.original)) - peakDB(r.original) < -90)
    }

    /// Worked out in stretches and kept in 16 bits, against the plain way:
    /// the whole spectrum of each, and full-size masks.
    @Test func splittingInStretchesSoundsTheSame() {
        // Long enough for several stretches.
        var original: [Float] = [], noiseRemoved = original, voiceOnly = original
        let r = recording()
        while original.count < Int(16 * rate) { original += r.original; noiseRemoved += r.noiseRemoved; voiceOnly += r.voiceOnly }
        let x = VoiceSplit.spectrum(original), d = VoiceSplit.spectrum(noiseRemoved), v = VoiceSplit.spectrum(voiceOnly)
        func size(_ s: DeepFilterNet.Spectrogram, _ i: Int) -> Float { (s.re[i] * s.re[i] + s.im[i] * s.im[i]).squareRoot() }
        var voice = [Float](repeating: 1, count: x.re.count), echo = [Float](repeating: 0, count: x.re.count)
        for i in voice.indices where size(x, i) > 1e-12 {
            voice[i] = min(1, size(v, i) / size(x, i))
            echo[i] = max(0, min(1, size(d, i) / size(x, i)) - voice[i])
        }
        voice = VoiceSplit.smooth(voice, frames: x.frames)
        echo = VoiceSplit.smooth(echo, frames: x.frames)
        var mixed = x
        for i in voice.indices {
            let g = voice[i] + 0.1 * echo[i] + 0.05 * max(0, 1 - voice[i] - echo[i])
            mixed.re[i] *= g
            mixed.im[i] *= g
        }
        let plain = VoiceSplit.synthesis(mixed, count: original.count)
        let split = VoiceSplit.analyze(original: original, noiseRemoved: noiseRemoved, voiceOnly: voiceOnly)
        let out = VoiceSplit.mix(split, gains: VoiceSplit.Gains(voice: 1, echo: 0.1, noise: 0.05))
        let errorDB = peakDB(difference(out, plain)) - peakDB(plain)
        #expect(errorDB < -80, "\(errorDB)")
        #expect(split.byteCount < original.count * 4 * 4)
    }

    @Test func masksStayWithinZeroAndOne() {
        let r = recording()
        let masks = VoiceSplit.analyze(original: r.original, noiseRemoved: r.noiseRemoved, voiceOnly: r.voiceOnly).masks
        let voice = masks.voice, echo = masks.echo
        for i in voice.indices {
            let v = voice[i], e = echo[i], n = masks.noise(i)
            #expect((0...1).contains(v) && (0...1).contains(e) && (0...1).contains(n))
            #expect(abs(v + e + n - 1) < 1e-5)
        }
    }

    @Test func eachPartHoldsWhatItShould() {
        let r = recording()
        let split = VoiceSplit.analyze(original: r.original, noiseRemoved: r.noiseRemoved, voiceOnly: r.voiceOnly)
        let voice = VoiceSplit.part(.voice, of: split)
        let noise = VoiceSplit.part(.noise, of: split)
        // In the gaps between "words" there's only echo tail and noise:
        // the voice part is far quieter there than the noise part.
        let gap = Int(0.6 * rate)..<Int(0.9 * rate)
        let voiceInGap = Loudness.levelDB(Array(voice[gap]), blockStarts: [0], blockLength: gap.count)
        let noiseInGap = Loudness.levelDB(Array(noise[gap]), blockStarts: [0], blockLength: gap.count)
        #expect(voiceInGap < noiseInGap - 10)
        // While the voice sounds, the voice part is close to it.
        let word = Int(0.1 * rate)..<Int(0.4 * rate)
        let target = self.voice(2)
        let err = difference(Array(voice[word]), Array(target[word]))
        #expect(peakDB(err) < peakDB(Array(target[word])) - 6)
    }

    @Test func turningPartsDownLowersOnlyThem() {
        let r = recording()
        let split = VoiceSplit.analyze(original: r.original, noiseRemoved: r.noiseRemoved, voiceOnly: r.voiceOnly)
        let quiet = VoiceSplit.mix(split, gains: VoiceSplit.Gains(voice: 1, echo: 0, noise: 0))
        let gap = Int(0.6 * rate)..<Int(0.9 * rate)
        func level(_ x: [Float]) -> Double { Loudness.levelDB(Array(x[gap]), blockStarts: [0], blockLength: gap.count) }
        #expect(level(quiet) < level(r.original) - 10)
    }

    @Test func masksApplyToTheTakeBeforeTheChain() {
        let r = recording()
        let split = VoiceSplit.analyze(original: r.original, noiseRemoved: r.noiseRemoved, voiceOnly: r.voiceOnly)
        let raw = r.original.map { $0 * 0.1 }
        let parts = VoiceSplit.parts(of: raw, masks: split.masks)
        let sum = raw.indices.map { parts.voice[$0] + parts.echo[$0] + parts.noise[$0] }
        #expect(peakDB(difference(sum, raw)) - peakDB(raw) < -90)
        // Sample-aligned: the voice part lines up with the voice at lag 0.
        let v = voice(2).map { $0 * 0.1 }
        func correlation(_ lag: Int) -> Double {
            var s = 0.0
            for i in 5_000..<50_000 { s += Double(parts.voice[i]) * Double(v[i + lag]) }
            return s
        }
        #expect(correlation(0) > correlation(1))
        #expect(correlation(0) > correlation(-1))
    }

    @Test func remixingAMinuteIsQuick() {
        let x = noise(Int(60 * rate), level: 0.1)
        let n = VoiceSplit.frames(for: x.count) * DeepFilterNet.freqBins
        let split = VoiceSplit.Analysis(
            samples: x,
            masks: VoiceSplit.Masks(voice: [Float](repeating: 0.5, count: n), echo: [Float](repeating: 0.2, count: n))
        )
        let start = Date()
        _ = VoiceSplit.mix(split, gains: VoiceSplit.Gains(voice: 1, echo: 0.1, noise: 0.05))
        let seconds = Date().timeIntervalSince(start)
        #if DEBUG
        #expect(seconds < 60)
        #else
        #expect(seconds < 0.5)
        #endif
    }

    // MARK: Faders

    @Test func faderGainsFollowMuteAndSolo() {
        var mix = CleanOptions.Mix()
        #expect(mix.gain(.voice) == 1)
        #expect(abs(mix.gain(.echo) - Float(pow(10, -24.0 / 20))) < 1e-6)
        mix.noise.muted = true
        #expect(mix.gain(.noise) == 0)
        mix.echo.solo = true
        #expect(mix.gain(.voice) == 0 && mix.gain(.echo) > 0 && mix.gain(.noise) == 0)
        mix.echo.solo = false
        mix.setLevel(-80, for: .voice)
        #expect(mix.voice.levelDB == CleanOptions.Mix.offDB && mix.gain(.voice) == 0)
        #expect(!CleanOptions.Mix().isUnity)
        #expect(CleanOptions.Mix(reduction: .off).isUnity)
    }

    @Test func linkMovesEchoAndNoiseTogether() {
        var mix = CleanOptions.Mix()
        mix.linked = true
        mix.setLevel(-12, for: .echo)
        #expect(mix.echo.levelDB == -12 && mix.noise.levelDB == -12)
        mix.linked = false
        mix.setLevel(-40, for: .echo)
        #expect(mix.echo.levelDB == -40 && mix.noise.levelDB == -12)
        mix.linked = true
        mix.setLevel(-6, for: .noise)
        #expect(mix.echo.levelDB == -34 && mix.noise.levelDB == -6)
        mix.setLevel(-3, for: .voice)
        #expect(mix.echo.levelDB == -34 && mix.voice.levelDB == -3)
        mix.setLevel(5, for: .noise)
        #expect(mix.noise.levelDB == 0 && mix.echo.levelDB == -28)
        mix.setLevel(-100, for: .echo)
        #expect(mix.echo.levelDB == CleanOptions.Mix.offDB && mix.noise.levelDB == -32)
    }

    @Test func faderSettingsAreSavedWithDefaultsForOlderFiles() throws {
        var o = CleanOptions()
        o.style = .clean
        o.mix.setLevel(-18, for: .echo)
        let back = try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(o))
        #expect(back == o)

        // A Clean copy made before the faders keeps its noise setting.
        let old = #"{"style":"clean","strength":"medium","reduceBoom":"medium","reduceNoise":"low","tameEsses":true,"loudness":"standard"}"#
        let decoded = try JSONDecoder().decode(CleanOptions.self, from: Data(old.utf8))
        #expect(decoded.mix.echo.levelDB == -12 && decoded.mix.noise.levelDB == -12 && decoded.mix.voice.levelDB == 0)
        let natural = #"{"style":"natural","reduceNoise":"low"}"#
        // Both styles share the noise slider now; Natural never
        // used room echo, so it goes along with the noise.
        let shared = try JSONDecoder().decode(CleanOptions.self, from: Data(natural.utf8))
        #expect(shared.mix.noise.levelDB == -12 && shared.mix.echo.levelDB == -12 && !shared.echoIsSeparate)
        #expect(shared.chainSettings.noiseReductionDB == NaturalChain.NoiseReduction.low)
        // Natural went by its steps even when Deep's sliders were saved too.
        let both = #"{"style":"natural","reduceNoise":"high","mix":{"noise":{"levelDB":-6}}}"#
        #expect(try JSONDecoder().decode(CleanOptions.self, from: Data(both.utf8)).mix.noise.levelDB == CleanOptions.Mix.offDB)
        let partial = #"{"voice":{"levelDB":-3},"echo":{"levelDB":-200,"muted":true}}"#
        let mix = try JSONDecoder().decode(CleanOptions.Mix.self, from: Data(partial.utf8))
        // An old muted part reads as off, unmuted.
        #expect(mix.voice.levelDB == -3 && mix.echo.levelDB == CleanOptions.Mix.offDB && !mix.echo.muted)
        #expect(mix.noise == CleanOptions.Mix().noise && !mix.linked)
    }

    @Test func cleanStyleRunsTheSplitUnlessEveryFaderIsFull() {
        var o = CleanOptions()
        o.style = .clean
        #expect(o.chainSettings.noiseReductionDB > 0)
        o.mix = CleanOptions.Mix(reduction: .off)
        #expect(o.chainSettings.noiseReductionDB == 0)
        o.mix.noise.muted = true
        #expect(o.chainSettings.noiseReductionDB > 0)
        #expect(o.summary.contains("voice 0 dB, echo 0 dB, noise muted"))
        #expect(o.summary.unicodeScalars.allSatisfy { $0.isASCII })
    }

    @Test func theDenoiserInputIsWhatTheDenoiserGets() throws {
        let r = recording(1)
        let input = r.original.map { $0 * 0.05 }
        final class Box: @unchecked Sendable { var seen: [Float] = [] }
        let box = Box()
        let settings = NaturalChain.Settings()
        _ = try NaturalChain.render(input, sampleRate: rate, startFrame: 4_800, settings: settings, denoiser: { x, _ in
            box.seen = x
            return x
        })
        let expected = try #require(NaturalChain.denoiserInput(input, sampleRate: rate, startFrame: 4_800, settings: settings))
        #expect(expected == box.seen)
        #expect(NaturalChain.denoiserInput([Float](repeating: 0, count: 48_000), sampleRate: rate) == nil)
    }

    /// A trim is taken after the denoiser, which always gets the whole take.
    @Test func keepingPartOfATakeStillDenoisesAllOfIt() throws {
        let rate = 48_000.0
        let input = (0..<Int(rate * 4)).map { Float(0.2 * sin(2 * .pi * 220 * Double($0) / rate)) }
        let prepared = NaturalChain.prepare(input, sampleRate: rate, startFrame: Int(rate))
        final class Seen: @unchecked Sendable { var count = 0 }
        let seen = Seen()
        let keep = Int(rate / 2)..<Int(rate * 2)
        let (part, _) = try NaturalChain.render(prepared, keep: keep) { samples, _ in
            seen.count = samples.count
            return samples
        }
        #expect(seen.count == input.count)
        #expect(part.count == keep.count)
        let (all, _) = try NaturalChain.render(prepared, keep: 0..<Int(rate * 100)) { samples, _ in samples }
        #expect(all.count == Int(rate * 3))
    }
}
