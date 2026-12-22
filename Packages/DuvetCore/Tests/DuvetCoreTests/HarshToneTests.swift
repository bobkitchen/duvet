import Foundation
import Testing
@testable import DuvetCore

@Suite("Softening a harsh tone")
struct HarshToneTests {
    /// The fixture voice with a steady share of 3–6 kHz in every syllable.
    static func voice(sharp: Double) -> [Float] {
        var x = fixtureTake()
        for n in Int(3 * rate)..<x.count {
            let t = Double(n) / rate, syllables = max(0, sin(2 * .pi * 4 * t))
            for (i, f) in [3_240.0, 3_720, 4_200, 4_680, 5_160, 5_640].enumerated() {
                x[n] += Float(sharp * syllables * sin(2 * .pi * f * t + Double(i)))
            }
        }
        return x
    }

    static func excess(_ x: [Float]) -> Double {
        NaturalChain.excessBrightness(x, at: Loudness.measure(x, sampleRate: rate), sampleRate: rate) ?? 0
    }

    static func render(_ x: [Float], softened: Bool) throws -> [Float] {
        var settings = NaturalChain.Settings()
        // Without the de-esser, which works on the same part of the voice.
        settings.deEssMaxDB = 0
        if !softened { settings.harshMaxDB = 0 }
        return try NaturalChain.render(x, sampleRate: rate, startFrame: Int(3 * rate), settings: settings).samples
    }

    @Test func aHarshVoiceIsBroughtDownToUsual() throws {
        let x = Self.voice(sharp: 0.0015)
        let before = Self.excess(try Self.render(x, softened: false)), after = Self.excess(try Self.render(x, softened: true))
        #expect(before > 3, "\(before)")
        #expect(abs(after) < 1, "\(before) → \(after)")
    }

    @Test func itNeverTakesMoreThanItsLimit() {
        let x = Self.voice(sharp: 0.012)
        var softened = x
        NaturalChain.soften(&softened, at: Loudness.measure(x, sampleRate: rate), sampleRate: rate, atMost: 8)
        let taken = Self.excess(x) - Self.excess(softened)
        #expect(taken > 4 && taken <= 8.2, "\(taken)")
    }

    @Test func aSoftVoiceIsLeftExactlyAsItWas() throws {
        let x = fixtureTake()
        #expect(try Self.render(x, softened: true) == Self.render(x, softened: false))
    }

    @Test func theSwitchTurnsItOff() throws {
        var options = CleanOptions()
        #expect(options.softenTone && options.chainSettings.harshMaxDB > 0)
        options.softenTone = false
        #expect(options.chainSettings.harshMaxDB == 0)
        let saved = try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(options))
        #expect(saved == options)
    }
}
