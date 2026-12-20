import Foundation
import Testing
@testable import VoiceoverCore

@Suite struct CleanOptionsTests {
    @Test func theDefaultsAreTheChainDefaults() {
        #expect(CleanOptions().chainSettings == NaturalChain.Settings())
    }

    @Test func eachControlMovesItsSettings() {
        var o = CleanOptions()
        o.strength = .strong
        #expect(o.chainSettings.compressionRatio > NaturalChain.Settings().compressionRatio)
        #expect(o.chainSettings.deEssMaxDB > NaturalChain.Settings().deEssMaxDB)
        o.strength = .light
        #expect(o.chainSettings.compressionRatio < NaturalChain.Settings().compressionRatio)

        o = CleanOptions(); o.tameEsses = false
        #expect(o.chainSettings.deEssMaxDB == 0)

        o = CleanOptions(); o.reduceBoom = .off
        #expect(o.chainSettings.boomCutDB == 0 && o.chainSettings.dynamicBoomMaxDB == 0)
        o.reduceBoom = .high
        #expect(o.chainSettings.boomCutDB > 3 && o.chainSettings.dynamicBoomMaxDB > 4)

        o = CleanOptions(); o.reduceNoise = .off
        #expect(o.chainSettings.noiseReductionDB == 0)
        o.reduceNoise = .high
        #expect(o.chainSettings.noiseReductionDB == NaturalChain.NoiseReduction.high)

        o = CleanOptions(); o.loudness = .loud
        #expect(o.chainSettings.targetLUFS == -14)
    }

    @Test func amountsGrowInOrder() {
        let boom = CleanOptions.Amount.allCases.map { a -> Double in
            var o = CleanOptions(); o.reduceBoom = a; return o.chainSettings.dynamicBoomMaxDB
        }
        let noise = CleanOptions.Amount.allCases.map { a -> Double in
            var o = CleanOptions(); o.reduceNoise = a; return o.chainSettings.noiseReductionDB
        }
        #expect(boom == boom.sorted() && Set(boom).count == 4)
        #expect(noise == noise.sorted() && Set(noise).count == 4)
    }

    @Test func savedChoicesRoundTrip() throws {
        var o = CleanOptions()
        o.strength = .strong; o.reduceBoom = .low; o.reduceNoise = .off; o.tameEsses = false; o.loudness = .loud
        let back = try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(o))
        #expect(back == o)
    }

    @Test func cleanIsNaturalWithItsOwnLabel() throws {
        var clean = CleanOptions(); clean.style = .clean
        // The same chain, except that the faders set how much is removed.
        var expected = CleanOptions().chainSettings
        expected.noiseReductionDB = NaturalChain.NoiseReduction.high
        #expect(clean.chainSettings == expected)
        #expect(clean.chainSettings.restoreMix == 0)
        #expect(clean.style.fileLabel == "Clean")
        let back = try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(clean))
        #expect(back.style == .clean)
    }

    @Test func oldOrDamagedSavesKeepWhatTheyCan() throws {
        let json = Data(#"{"strength":"strong","reduceNoise":"extreme"}"#.utf8)
        let o = try JSONDecoder().decode(CleanOptions.self, from: json)
        #expect(o.strength == .strong)
        #expect(o.reduceNoise == .medium)
        #expect(o.loudness == .standard)
    }
}

@Suite struct WaveformTests {
    @Test func peaksCoverEveryBucket() {
        let x: [Float] = [0, 1, -1, 0.5, -0.25, 0.25, 0, 0]
        let p = Waveform.peaks(x, buckets: 4)
        #expect(p.count == 4)
        #expect(p[0].min == 0 && p[0].max == 1)
        #expect(p[1].min == -1 && p[1].max == 0.5)
        #expect(p[2].min == -0.25 && p[2].max == 0.25)
        #expect(p[3].min == 0 && p[3].max == 0)
    }

    @Test func moreBucketsThanSamplesStillWorks() {
        let p = Waveform.peaks([0.5, -0.5], buckets: 5)
        #expect(p.count == 5)
        #expect(p.allSatisfy { $0.min.isFinite && $0.max.isFinite })
        #expect(Waveform.peaks([], buckets: 3).count == 3)
    }

    @Test func matchingGainBringsTheOriginalToTheReference() {
        let tone: [Float] = (0..<96_000).map { Float(0.05 * sin(Double($0) * 0.13)) }
        let louder = tone.map { $0 * 4 }  // +12 dB
        let gain = Loudness.matchingGainDB(original: tone, reference: louder, sampleRate: 48_000)
        #expect(abs(gain - 20 * log10(4.0)) < 0.01)
        #expect(Loudness.matchingGainDB(original: [Float](repeating: 0, count: 48_000), reference: louder, sampleRate: 48_000) == 0)
    }
}

@Suite struct RenderGainsTests {
    @Test func soloNeverSilencesTheCleanedCopy() {
        var mix = CleanOptions.Mix()
        mix.echo.levelDB = CleanOptions.Mix.offDB
        mix.noise.levelDB = CleanOptions.Mix.offDB
        mix.echo.solo = true
        mix.noise.solo = true
        // Listening: only the soloed parts, both off, so silence.
        #expect(mix.gains == VoiceSplit.Gains(voice: 0, echo: 0, noise: 0))
        // The file: solo ignored, so the voice is there.
        #expect(mix.renderGains == VoiceSplit.Gains(voice: 1, echo: 0, noise: 0))
    }

    @Test func muteStillCountsInTheCleanedCopy() {
        var mix = CleanOptions.Mix()
        mix.voice.muted = true
        #expect(mix.renderGains.voice == 0)
    }
}

@Suite struct SimpleMixTests {
    @Test func oldSoloMuteAndLinkAreFoldedIntoLevels() throws {
        let saved = #"{"voice":{"levelDB":0},"echo":{"levelDB":-24,"solo":true},"noise":{"levelDB":-10,"muted":true},"linked":true}"#
        let mix = try JSONDecoder().decode(CleanOptions.Mix.self, from: Data(saved.utf8))
        #expect(!mix.linked)
        #expect(!mix.echo.solo && mix.echo.levelDB == -24)
        #expect(!mix.noise.muted && mix.noise.levelDB == CleanOptions.Mix.offDB)
        #expect(mix.gains.voice == 1)
    }

    @Test func slidersMoveOnlyThemselves() {
        var mix = CleanOptions.Mix()
        mix.setLevel(-40, for: .echo)
        #expect(mix.echo.levelDB == -40 && mix.noise.levelDB == CleanOptions.Mix.defaultReductionDB)
    }

    @Test func removedIsWhatIsNotKept() {
        var mix = CleanOptions.Mix()
        mix.setLevel(CleanOptions.Mix.offDB, for: .noise)
        mix.setLevel(0, for: .echo)
        let removed = mix.removedGains
        #expect(removed.voice == 0 && removed.noise == 1 && removed.echo == 0)
    }
}
