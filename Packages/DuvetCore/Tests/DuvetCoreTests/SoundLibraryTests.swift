import Foundation
import Testing
@testable import DuvetCore

@Suite("Saved sounds")
struct SoundLibraryTests {
    private func options(noise: Double) -> CleanOptions {
        var o = SoundLibrary.standard.options
        o.mix.setLevel(noise, for: .noise)
        return o
    }

    @Test func startsWithStandard() {
        let library = SoundLibrary()
        #expect(library.all.map(\.name) == ["Standard"])
        #expect(library.starting == SoundLibrary.standard)
        #expect(library.starting.options.style == .clean)
        #expect(library.sound(matching: SoundLibrary.standard.options)?.name == "Standard")
        #expect(library.sound(matching: options(noise: -7)) == nil)
    }

    @Test func theLastSettingsUsedBecomeMySound() {
        #expect(SoundLibrary(lastUsed: nil) == SoundLibrary())
        #expect(SoundLibrary(lastUsed: SoundLibrary.standard.options) == SoundLibrary())
        let library = SoundLibrary(lastUsed: options(noise: -40))
        #expect(library.sounds.map(\.name) == ["My sound"])
        #expect(library.starting.options == options(noise: -40))
    }

    @Test func savingUnderAUsedNameReplacesIt() throws {
        var library = SoundLibrary()
        let firstResult = library.save(options(noise: -10), as: " Kitchen ", startsNewTakes: true)
        let first = try #require(firstResult)
        #expect(first.name == "Kitchen" && library.starting == first)
        let secondResult = library.save(options(noise: -20), as: "kitchen")
        let second = try #require(secondResult)
        #expect(library.sounds == [second] && second.id == first.id)
        #expect(library.starting.options == options(noise: -20))
        #expect(library.sound(matching: options(noise: -20)) == second)
    }

    @Test func namesThatCannotBeUsed() {
        var library = SoundLibrary()
        library.save(options(noise: -10), as: "Kitchen")
        library.save(options(noise: -20), as: "Office")
        #expect(library.problem(with: "  ") == .empty)
        #expect(library.problem(with: "standard") == .reserved)
        #expect(library.problem(with: "OFFICE") == .taken)
        #expect(library.save(options(noise: -30), as: "Standard") == nil)

        let kitchen = library.sounds[0].id
        #expect(library.problem(with: "KITCHEN", renaming: kitchen) == nil)
        library.rename(kitchen, to: "Office")
        #expect(library.sounds.map(\.name) == ["Kitchen", "Office"])
        library.rename(kitchen, to: "Studio")
        #expect(library.sounds.map(\.name) == ["Studio", "Office"])
    }

    @Test func removingTheStartingSoundGoesBackToStandard() throws {
        var library = SoundLibrary()
        let savedResult = library.save(options(noise: -10), as: "Kitchen", startsNewTakes: true)
        let saved = try #require(savedResult)
        library.remove(saved.id)
        #expect(library == SoundLibrary())
        #expect(library.starting == SoundLibrary.standard)
    }

    @Test func suggestsAFreeName() {
        var library = SoundLibrary()
        #expect(library.suggestedName == "My sound")
        library.save(options(noise: -10), as: "My Sound")
        #expect(library.suggestedName == "My sound 2")
    }

    @Test func survivesSavingAndDamage() throws {
        var library = SoundLibrary()
        library.save(options(noise: -13.37), as: "Kitchen", startsNewTakes: true)
        let decoded = try JSONDecoder().decode(SoundLibrary.self, from: JSONEncoder().encode(library))
        #expect(decoded == library && decoded.starting.name == "Kitchen")
        #expect(try JSONDecoder().decode(SoundLibrary.self, from: Data(#"{"sounds":3}"#.utf8)) == SoundLibrary())
    }

    // MARK: Loudness of an export

    /// Bursts of a tone, loud and quiet, like phrases.
    private func voice(peak: Float) -> [Float] {
        (0..<48_000 * 6).map { i in
            let t = Float(i) / 48_000
            return peak * (Int(t * 2) % 2 == 0 ? 1 : 0.4) * sin(2 * .pi * 220 * t)
        }
    }

    @Test(arguments: [-23.0, -16, -14]) func aResultCanBeBroughtToAnotherLoudness(target: Double) {
        var x = voice(peak: 0.3)
        let step = LoudnessStep(targetLUFS: target, ceilingDB: -1, maxGainDB: 30, maxLimitingDB: 6)
        let result = step.process(&x, sampleRate: 48_000)
        #expect(result.reachedTarget)
        #expect(abs(Loudness.integratedLUFS(x, sampleRate: 48_000) - target) < 0.2)
        #expect(Loudness.truePeakDB(x) <= -0.9)
    }

    @Test func silenceIsLeftAlone() {
        var x = [Float](repeating: 0, count: 48_000)
        let result = LoudnessStep(targetLUFS: -16, ceilingDB: -1, maxGainDB: 30, maxLimitingDB: 3).process(&x, sampleRate: 48_000)
        #expect(result == .init())
        #expect(x.allSatisfy { $0 == 0 })
    }
}
