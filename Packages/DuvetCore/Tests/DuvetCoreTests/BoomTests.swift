import Foundation
import Testing
@testable import DuvetCore

@Suite("Finding where a voice booms")
struct BoomTests {
    /// Noise shaped like a typical voice, a third octave at a time, with a
    /// hump of `extra` dB around `hump`.
    static func voice(hump: Double = 125, extra: Double = 0) -> [Float] {
        var out = [Double](repeating: 0, count: Int(2 * rate))
        var seed = SeededNoise(seed: 7)
        let bands = Boom.usual + [(400, 62.1), (500, 62.1), (630, 60.5)] + Boom.body
        for (frequency, level) in bands {
            let near = abs(log2(frequency / hump)) < 0.2 ? extra : 0
            // Many tones per band, so the third octave holds a set power.
            let amplitude = pow(10, (level + near - 85) / 20) / 5.0.squareRoot()
            for k in 0..<10 {
                let f = frequency * pow(2, (Double(k) / 10 - 0.45) / 3), phase = Double.random(in: 0..<(2 * .pi), using: &seed)
                for n in out.indices { out[n] += amplitude * sin(2 * .pi * f * Double(n) / rate + phase) }
            }
        }
        return out.map(Float.init)
    }

    static func spectrum(_ x: [Float]) throws -> [Double] {
        try #require(Boom.spectrum(x, at: Loudness.measure(x, sampleRate: rate)))
    }

    @Test(arguments: [125.0, 200]) func itFindsTheHumpAndLevelsIt(at frequency: Double) throws {
        let s = try Self.spectrum(Self.voice(hump: frequency, extra: 6))
        let cut = try #require(Boom.cut(for: s, sampleRate: rate, atMost: 10, further: 0))
        #expect(abs(log2(cut.hump.frequency / frequency)) < 0.2, "\(cut.hump)")
        #expect(abs(cut.hump.excessDB - 6) < 1.5, "\(cut.hump)")
        let after = try #require(Boom.hump(in: s, sampleRate: rate, cut: cut.filter))
        #expect(after.excessDB < 1.5, "\(after)")
    }

    @Test func itNeverCutsDeeperThanItsLimit() throws {
        let s = try Self.spectrum(Self.voice(extra: 15))
        let cut = try #require(Boom.cut(for: s, sampleRate: rate, atMost: 6, further: 3))
        #expect(abs(cut.filter.magnitudeDB(at: cut.hump.frequency, sampleRate: rate) + 6) < 0.05)
    }

    @Test(arguments: [0.0, -3]) func aVoiceThatDoesNotBoomIsLeftExactlyAsItWas(extra: Double) throws {
        let x = Self.voice(extra: extra)
        #expect(Boom.cut(for: try Self.spectrum(x), sampleRate: rate, atMost: 10, further: 3) == nil)
        let off = NaturalChain.Settings()
        var on = off
        on.automaticBoom = true
        #expect(try NaturalChain.render(x, sampleRate: rate, settings: on).samples == NaturalChain.render(x, sampleRate: rate, settings: off).samples)
    }

    @Test func automaticCutsMoreTheMoreItBooms() throws {
        var automatic = NaturalChain.Settings()
        automatic.automaticBoom = true
        func cut(_ extra: Double) throws -> Double {
            try NaturalChain.render(Self.voice(extra: extra), sampleRate: rate, settings: automatic).report.boomCutDB ?? 0
        }
        let cuts = try [0, 2, 3, 4, 6, 12].map(cut)
        #expect(cuts[0] == 0 && cuts == cuts.sorted() && cuts[5] <= 10.05, "\(cuts)")
        // A clear boom gets what High gave it.
        var high = NaturalChain.Settings()
        high.boomCutDB = 10; high.boomFurtherDB = 3; high.dynamicBoomMaxDB = 7
        let x = Self.voice(extra: 6)
        #expect(try NaturalChain.render(x, sampleRate: rate, settings: automatic).samples == NaturalChain.render(x, sampleRate: rate, settings: high).samples)
    }

    @Test func silenceHasNoBoom() {
        let x = [Float](repeating: 0, count: Int(rate))
        #expect(Boom.spectrum(x, at: Loudness.measure(x, sampleRate: rate)) == nil)
    }
}
