import Foundation
import Testing
@testable import DuvetCore

@Suite("The Background and Tone sliders")
struct ToneTests {
    @Test func theMiddleIsTheStandardSound() {
        var options = CleanOptions()
        #expect(!options.toneIsAdjusted && !options.backgroundIsAdjusted)
        options.setTone(0.7)
        #expect(options != CleanOptions())
        options.setTone(0)
        #expect(options == CleanOptions())
    }

    @Test func toneMovesTheDetailsBothWays() {
        var softer = CleanOptions(), crisper = CleanOptions()
        softer.setTone(-1)
        crisper.setTone(1)
        #expect(softer.harshness == 1 && softer.esses > 0.5 && softer.clarity == 0)
        #expect(crisper.clarity == 1 && crisper.esses < 0.5)
        // Crisper still softens a voice that's harsh.
        #expect(crisper.chainSettings.harshMaxDB == CleanOptions().chainSettings.harshMaxDB)
        #expect(softer.chainSettings.softerDB > 0 && crisper.chainSettings.presenceDB > 0)
    }

    @Test func changingADetailIsNoticedAndMovingToneTakesItBack() {
        var options = CleanOptions()
        options.setTone(-0.5)
        options.esses = 0.1
        #expect(options.toneIsAdjusted)
        options.setTone(options.tone)
        #expect(!options.toneIsAdjusted)
    }

    @Test func backgroundMovesNoiseAndEchoTogether() {
        var options = CleanOptions().with(style: .clean)
        options.mix.setLevel(-6, for: .echo)
        #expect(options.backgroundIsAdjusted && options.backgroundDB == -6)
        // Fast can't hear echo.
        #expect(!options.with(style: .natural).backgroundIsAdjusted)
        options.backgroundDB = -40
        #expect(options.mix.noise.levelDB == -40 && options.mix.echo.levelDB == -40 && !options.backgroundIsAdjusted)
    }

    @Test func settingsFromBeforeKeepTheirSound() throws {
        let off = try JSONDecoder().decode(CleanOptions.self, from: Data(#"{"softenTone":false,"esses":0.3}"#.utf8))
        #expect(off.harshness == 0 && off.esses == 0.3 && off.clarity == 0 && off.toneIsAdjusted)
        let on = try JSONDecoder().decode(CleanOptions.self, from: Data(#"{"softenTone":true}"#.utf8))
        #expect(on == CleanOptions())
        var new = CleanOptions()
        new.setTone(-0.35)
        #expect(try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(new)) == new)
    }

    @Test func aSavedSoundMatchesWhateverTheQuality() {
        var library = SoundLibrary()
        var options = CleanOptions().with(style: .clean)
        options.setTone(-1)
        library.save(options, as: "Soft")
        #expect(library.sound(matching: options.with(style: .natural))?.name == "Soft")
        #expect(library.sound(matching: CleanOptions().with(style: .natural))?.name == "Standard")
    }

    @Test func changedSettingsAreNamedAfterTheNearestSound() {
        var library = SoundLibrary()
        var podcast = CleanOptions()
        podcast.setTone(-1)
        podcast.loudness = .loud
        library.save(podcast, as: "Podcast")
        podcast.reduceBoom = .high
        #expect(library.closest(to: podcast).name == "Podcast")
        var plain = CleanOptions()
        plain.reduceBoom = .high
        #expect(library.closest(to: plain).name == "Standard")
    }

    @Test func softerDarkensEvenASoftVoiceAndCrisperBringsItForward() throws {
        let x = fixtureTake()
        func brightness(_ tone: Double) throws -> Double {
            var options = CleanOptions()
            options.setTone(tone)
            let out = try NaturalChain.render(x, sampleRate: rate, startFrame: Int(3 * rate), settings: options.chainSettings).samples
            return HarshToneTests.excess(out)
        }
        let soft = try brightness(-1), middle = try brightness(0), crisp = try brightness(1)
        #expect(soft < middle - 3 && crisp > middle + 0.5, "\(soft) \(middle) \(crisp)")
    }
}
