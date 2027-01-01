import Foundation
import Testing
@testable import DuvetCore

@Suite struct CleanOptionsTests {
    @Test func theDefaultsAreTheChainDefaults() {
        #expect(CleanOptions().chainSettings == NaturalChain.Settings())
    }

    @Test func eachControlMovesItsSettings() {
        var o = CleanOptions()
        o.strength = .strong
        #expect(o.chainSettings.compressionRatio > NaturalChain.Settings().compressionRatio)
        let strong = o.chainSettings.compressionRatio
        o.strength = .light
        #expect(o.chainSettings.compressionRatio > 1 && o.chainSettings.compressionRatio < strong)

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
        let boom = [CleanOptions.BoomCut.off, .low, .medium, .high].map { a -> Double in
            var o = CleanOptions(); o.reduceBoom = a; return o.chainSettings.dynamicBoomMaxDB
        }
        let noise = CleanOptions.Amount.allCases.map { a -> Double in
            var o = CleanOptions(); o.reduceNoise = a; return o.chainSettings.noiseReductionDB
        }
        #expect(boom == boom.sorted() && Set(boom).count == 4)
        #expect(noise == noise.sorted() && Set(noise).count == 4)
    }

    @Test func moreSofteningCutsEssesHarder() {
        let amounts = [0, 0.25, 0.5, 0.75, 1].map { a -> (Double, Double) in
            var o = CleanOptions(); o.esses = a
            return (o.chainSettings.deEssMaxDB, o.chainSettings.deEssOffsetDB)
        }
        #expect(amounts.map(\.0) == amounts.map(\.0).sorted() && amounts[0].0 == 0 && amounts[4].0 == 12)
        #expect(amounts.map(\.1) == amounts.map(\.1).sorted(by: >))
        var o = CleanOptions(); o.esses = 3
        #expect(o.esses == 1)
        o.tameEsses = false
        #expect(o.esses == 0)
        o.tameEsses = true
        #expect(o.esses == 0.5)
    }

    /// What DaVinci Resolve's Voice Isolation does: nothing but the noise
    /// removal, the rumble filter and the level touch the voice.
    @Test func theVoiceKeepsItsOwnToneUnlessAsked() {
        let s = CleanOptions().chainSettings
        #expect(!s.automaticBoom && s.boomCutDB == 0 && s.dynamicBoomMaxDB == 0)
        #expect(s.compressionRatio == 1 && s.deEssMaxDB == 0)
        #expect(s.harshMaxDB == 0 && s.softerDB == 0 && s.presenceDB == 0)
    }

    /// The tone was set against a sound that took a lot out of the voice, so
    /// it starts again; everything else was a choice that still holds.
    @Test func settingsFromBeforeTheVoiceKeptItsToneStartItAgain() throws {
        let json = #"{"style":"clean","strength":"strong","boom":"automatic","reduceBoom":"medium","esses":0.68,"tameEsses":true,"softenTone":true,"tone":-0.73,"harshness":0.87,"clarity":0,"essesAreSeparate":false,"echoIsSeparate":false,"loudness":"broadcast","removeClicks":true,"softenBreaths":false,"mix":{"noise":{"levelDB":-60,"muted":false,"solo":false},"echo":{"levelDB":-60,"muted":false,"solo":false},"voice":{"levelDB":0,"muted":false,"solo":false},"linked":false}}"#
        let old = try JSONDecoder().decode(CleanOptions.self, from: Data(json.utf8))
        var expected = CleanOptions().with(style: .clean)
        expected.loudness = .broadcast; expected.removeClicks = true; expected.softenBreaths = false; expected.backgroundDB = -60
        #expect(old == expected)
        // Only once: what's chosen from now on is kept.
        var new = old
        new.setTone(-0.73); new.strength = .light; new.reduceBoom = .automatic; new.softenTone = true
        #expect(try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(new)) == new)
    }

    @Test func aHarderDeEsserTakesMoreOffTheEsses() throws {
        // The fixture voice with bursts of 7 kHz hiss now and then, like "s" sounds.
        var take = fixtureTake()
        let start = Int(3 * rate)
        for n in start..<take.count {
            let t = Double(n - start) / rate
            if Int(t * 5) % 3 == 2 { take[n] += Float(0.04 * sin(2 * .pi * 7_000 * t + 3 * sin(2 * .pi * 230 * t))) }
        }
        /// The share of the cleaned take's energy in the "s" band.
        func esses(_ amount: Double) throws -> Double {
            var o = CleanOptions(); o.esses = amount
            let (out, _) = try NaturalChain.render(take, sampleRate: rate, startFrame: start, settings: o.chainSettings)
            var band = Biquad.bandPass(frequency: 7_000, q: 2, sampleRate: rate)
            var high = out
            band.process(&high)
            let energy = { (x: [Float]) in x.reduce(0.0) { $0 + Double($1) * Double($1) } }
            return energy(high) / energy(out)
        }
        let off = try esses(0), half = try esses(0.5), most = try esses(1)
        #expect(half < off * 0.85)
        #expect(most < half * 0.85)
    }

    @Test func boomIsLeftUnlessAskedFor() throws {
        #expect(CleanOptions().reduceBoom == .off)
        for choice in CleanOptions.BoomCut.allCases {
            var o = CleanOptions(); o.reduceBoom = choice
            #expect(o.chainSettings.automaticBoom == (choice == .automatic))
            #expect(try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(o)) == o)
        }
    }

    @Test func whatIsSetByHandIsNamedAndCanGoBackToAutomatic() {
        var o = CleanOptions().with(style: .clean)
        o.setTone(-0.4); o.backgroundDB = -40; o.removeClicks = true
        #expect(o.setByHand.isEmpty && o.automatic == o)
        // Clicks belong to the recording, not to the next one.
        #expect(!o.startingPoint.removeClicks && o.startingPoint.tone == -0.4 && o.startingPoint.roomEchoDB == -40)
        let sliders = o
        o.reduceBoom = .low; o.esses = 0.9; o.roomEchoDB = -10; o.softenTone = true; o.loudness = .loud
        #expect(o.setByHand == ["room echo", "boom", "\u{201C}s\u{201D} sounds", "harshness", "loudness"])
        #expect(o.automatic == sliders)
        #expect(CleanOptions().setByHand == ["fast cleaning"])
    }

    @Test func savedChoicesRoundTrip() throws {
        var o = CleanOptions()
        o.strength = .strong; o.reduceBoom = .low; o.reduceNoise = .off; o.esses = 0.8; o.loudness = .loud
        let back = try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(o))
        #expect(back == o)
    }

    @Test func cleanIsNaturalWithItsOwnLabel() throws {
        var clean = CleanOptions(); clean.style = .clean
        // The same chain, except that the faders set how much is removed.
        var expected = CleanOptions().chainSettings
        expected.noiseReductionDB = NaturalChain.NoiseReduction.high
        #expect(clean.chainSettings == expected)
        #expect(clean.style.fileLabel == "Deep")
        let back = try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(clean))
        #expect(back.style == .clean)
    }

    @Test func savedStudioChoicesUseDeep() throws {
        let json = #"{"style":"studio","strength":"strong","reduceNoise":"high","loudness":"loud"}"#
        let o = try JSONDecoder().decode(CleanOptions.self, from: Data(json.utf8))
        #expect(o.style == .clean)
        #expect(o.loudness == .loud)
        // No faders were saved with Studio: they follow its noise setting.
        #expect(o.mix == CleanOptions.Mix(reduction: .high))
    }

    @Test func oldOrDamagedSavesKeepWhatTheyCan() throws {
        let json = Data(#"{"loudness":"loud","reduceNoise":"extreme"}"#.utf8)
        let o = try JSONDecoder().decode(CleanOptions.self, from: json)
        #expect(o.reduceNoise == .medium)
        #expect(o.loudness == .loud)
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
