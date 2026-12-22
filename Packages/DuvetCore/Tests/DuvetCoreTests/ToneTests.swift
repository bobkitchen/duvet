import Foundation
import Testing
@testable import DuvetCore

@Suite("The Background and Tone sliders")
struct ToneTests {
    @Test func theMiddleIsTheStandardSound() {
        var options = CleanOptions()
        #expect(!options.toneIsAdjusted && !options.echoIsSeparate && !options.essesAreSeparate)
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

    @Test func sSoundsFollowToneUntilSetByThemselves() {
        var options = CleanOptions()
        options.setTone(-0.5)
        #expect(options.esses == options.essesForTone && !options.essesAreSeparate)
        options.esses = 0.6
        // Tone passes right over the same amount, and still leaves it be.
        for step in stride(from: -0.5, through: 1, by: 0.05) { options.setTone(step) }
        #expect(options.esses == 0.6 && options.essesAreSeparate && !options.toneIsAdjusted)
        options.esses = options.essesForTone
        options.setTone(-1)
        #expect(options.esses == options.essesForTone && !options.essesAreSeparate)
    }

    @Test func theHarshVoiceSwitchWorksAtAnyTone() {
        for tone in [-1.0, 0, 1] {
            var options = CleanOptions()
            options.setTone(tone)
            let on = options.chainSettings
            options.softenTone = false
            #expect(on.harshMaxDB > 0 && options.chainSettings.harshMaxDB == 0)
            #expect(options.chainSettings.softerDB == on.softerDB && options.chainSettings.presenceDB == on.presenceDB)
            options.setTone(0.2)
            #expect(!options.softenTone)
        }
    }

    @Test func settingsFromTheOldSlidersKeepTheirSound() throws {
        // Harshness off, less than usual, and clarity by itself.
        func read(_ json: String) throws -> CleanOptions { try JSONDecoder().decode(CleanOptions.self, from: Data(json.utf8)) }
        let off = try read(#"{"tone":0,"harshness":0,"softenTone":false,"clarity":0,"esses":0.5}"#).chainSettings
        #expect(off.harshMaxDB == 0 && off.softerDB == 0)
        var less = try read(#"{"tone":0,"harshness":0.25,"softenTone":true,"clarity":0.6,"esses":0.5}"#)
        #expect(less.chainSettings.harshMaxDB == CleanOptions().chainSettings.harshMaxDB / 2 && less.chainSettings.presenceDB > 0)
        #expect(less.toneIsAdjusted)
        less.setTone(0)
        #expect(less == CleanOptions())
        // Fast never heard echo, so it isn't left behind when Best comes in.
        let fast = try read(#"{"style":"natural","mix":{"noise":{"levelDB":-40,"muted":false,"solo":false},"echo":{"levelDB":-24,"muted":false,"solo":false},"voice":{"levelDB":0,"muted":false,"solo":false},"linked":false}}"#)
        #expect(fast.backgroundDB == -40 && fast.roomEchoDB == -40 && !fast.echoIsSeparate)
    }

    @Test func backgroundMovesNoiseAndEchoTogether() {
        var options = CleanOptions().with(style: .clean)
        options.backgroundDB = -40
        #expect(options.mix.noise.levelDB == -40 && options.mix.echo.levelDB == -40 && !options.echoIsSeparate)
        options.roomEchoDB = -6
        for level in stride(from: -40.0, through: 0, by: 1) { options.backgroundDB = level }
        options.backgroundDB = -30
        #expect(options.roomEchoDB == -6 && options.echoIsSeparate && options.backgroundDB == -30)
        options.roomEchoDB = -30
        options.backgroundDB = -20
        #expect(options.roomEchoDB == -20 && !options.echoIsSeparate)
    }

    @Test func settingsFromBeforeKeepTheirSound() throws {
        let off = try JSONDecoder().decode(CleanOptions.self, from: Data(#"{"softenTone":false,"esses":0.3}"#.utf8))
        #expect(off.chainSettings.harshMaxDB == 0 && off.esses == 0.3 && off.essesAreSeparate && !off.toneIsAdjusted)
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
