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
        #expect(crisper.clarity == 1 && crisper.esses == 0)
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
            let off = options.chainSettings
            options.softenTone = true
            #expect(off.harshMaxDB == 0 && options.chainSettings.harshMaxDB == 8)
            #expect(options.chainSettings.softerDB == off.softerDB && options.chainSettings.presenceDB == off.presenceDB)
            options.setTone(0.2)
            #expect(options.softenTone)
        }
    }

    @Test func fastNeverHeardEcho() throws {
        func read(_ json: String) throws -> CleanOptions { try JSONDecoder().decode(CleanOptions.self, from: Data(json.utf8)) }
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

    @Test func thePlaceOnTheSliderIsSaved() throws {
        var new = CleanOptions()
        new.setTone(-0.35)
        #expect(try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(new)) == new)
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
