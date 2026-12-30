import Foundation
import Testing
@testable import DuvetCore

@Suite("Turning breaths down")
struct BreathsTests {
    static let rate = 48_000.0

    /// Noise between two frequencies that swells and fades.
    static func hiss(_ x: inout [Float], from: Double, to: Double, level: Double, band: ClosedRange<Double>, seed: UInt64) {
        var y = [Float](repeating: 0, count: x.count)
        BreathPlacerTests.air(&y, from: from, to: to, level: level, seed: seed)
        var filter = FilterCascade([
            Biquad.highPass(frequency: band.lowerBound, sampleRate: rate), Biquad.highPass(frequency: band.lowerBound, sampleRate: rate),
            Biquad.lowPass(frequency: band.upperBound, sampleRate: rate), Biquad.lowPass(frequency: band.upperBound, sampleRate: rate),
        ])
        filter.process(&y)
        for i in x.indices { x[i] += y[i] }
    }

    /// Four seconds: a word, 1.6–2.0 s for whatever is being tried, a word.
    static func recording(room: Double = 0.0001, _ add: (inout [Float]) -> Void) -> [Float] {
        var x = [Float](repeating: 0, count: Int(4 * rate))
        BreathPlacerTests.air(&x, from: 0, to: 4, level: room, seed: 1)
        BreathPlacerTests.word(&x, from: 0.3, to: 1.4)
        add(&x)
        BreathPlacerTests.word(&x, from: 2.15, to: 3.6)
        return x
    }

    static func breath(_ x: inout [Float]) { hiss(&x, from: 1.6, to: 2.0, level: 0.05, band: 1_200...5_000, seed: 2) }

    static func level(_ x: [Float], _ from: Double, _ to: Double) -> Double {
        let part = x[Int(from * rate)..<Int(to * rate)]
        return 10 * log10(part.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(part.count) + 1e-14)
    }

    @Test func aBreathIsFound() throws {
        let found = Breaths.find(in: Self.recording(Self.breath), sampleRate: Self.rate)
        #expect(found.count == 1)
        let range = try #require(found.first).range
        #expect(abs(Double(range.lowerBound) / Self.rate - 1.6) < 0.06)
        #expect(abs(Double(range.upperBound) / Self.rate - 2.0) < 0.06)
    }

    @Test func aQuietPauseHasNone() {
        #expect(Breaths.find(in: Self.recording { _ in }, sampleRate: Self.rate).isEmpty)
    }

    /// The "s" of "stay", after a pause or before one.
    @Test func anSIsNotABreath() {
        let x = Self.recording { Self.hiss(&$0, from: 1.65, to: 1.9, level: 0.06, band: 5_500...12_000, seed: 3) }
        #expect(Breaths.find(in: x, sampleRate: Self.rate).isEmpty)
    }

    /// A soft "in" between two words was once taken for a breath.
    @Test func aSoftWordIsNotABreath() {
        let voiced = Self.recording { x in
            var y = [Float](repeating: 0, count: x.count)
            BreathPlacerTests.word(&y, from: 1.65, to: 1.9)
            for i in x.indices { x[i] += y[i] * 0.15 }
        }
        #expect(Breaths.find(in: voiced, sampleRate: Self.rate).isEmpty)
        let murmured = Self.recording { Self.hiss(&$0, from: 1.65, to: 1.9, level: 0.05, band: 300...1_500, seed: 4) }
        #expect(Breaths.find(in: murmured, sampleRate: Self.rate).isEmpty)
    }

    /// Air that runs straight into a word may be its "h".
    @Test func airRunningIntoAWordIsLeft() {
        var x = Self.recording { _ in }
        var y = [Float](repeating: 0, count: x.count)
        Self.hiss(&y, from: 1.9, to: 2.6, level: 0.05, band: 1_200...5_000, seed: 5)
        for i in 0..<Int(2.2 * Self.rate) { x[i] += y[i] }
        #expect(Breaths.find(in: x, sampleRate: Self.rate).isEmpty)
    }

    @Test func aShortPuffIsLeft() {
        let x = Self.recording { Self.hiss(&$0, from: 1.7, to: 1.77, level: 0.05, band: 1_200...5_000, seed: 6) }
        #expect(Breaths.find(in: x, sampleRate: Self.rate).isEmpty)
    }

    @Test func onlyTheBreathGetsQuieter() {
        let x = Self.recording(Self.breath)
        var y = x
        Breaths.soften(&y, Breaths.find(in: x, sampleRate: Self.rate), sampleRate: Self.rate)
        let drop = Self.level(x, 1.7, 1.9) - Self.level(y, 1.7, 1.9)
        #expect(abs(drop - Breaths.usualCutDB) < 0.5)
        #expect(x[..<Int(1.5 * Self.rate)] == y[..<Int(1.5 * Self.rate)])
        #expect(x[Int(2.1 * Self.rate)...] == y[Int(2.1 * Self.rate)...])
    }

    /// With some noise left in, a breath stops at the noise.
    @Test func itNeverLeavesAHole() throws {
        let x = Self.recording(room: 0.004, Self.breath)
        let found = Breaths.find(in: x, sampleRate: Self.rate)
        try #require(found.count == 1)
        var y = x
        Breaths.soften(&y, found, by: 60, sampleRate: Self.rate)
        #expect(Self.level(y, 1.7, 1.9) > Self.level(x, 2.03, 2.12) - 4)
    }

    @Test func cleaningTurnsThemDownUnlessAskedNotTo() throws {
        let x = Self.recording(Self.breath)
        func clean(_ change: (inout CleanOptions) -> Void) throws -> ([Float], NaturalChain.Report) {
            var options = CleanOptions()
            change(&options)
            let out = try NaturalChain.render(x, sampleRate: Self.rate, startFrame: 0, settings: options.chainSettings, denoiser: { x, _ in x })
            return (out.samples, out.report)
        }
        let (on, onReport) = try clean { _ in }
        let (off, offReport) = try clean { $0.softenBreaths = false }
        #expect(onReport.breaths == 1 && offReport.breaths == nil)
        let gap = { (y: [Float]) in Self.level(y, 0.6, 1.2) - Self.level(y, 1.7, 1.9) }
        #expect(abs(gap(on) - gap(off) - Breaths.usualCutDB) < 1)
    }

    @Test func theChoiceIsSavedAndOldSettingsGetIt() throws {
        var options = CleanOptions()
        #expect(options.softenBreaths && !options.setByHand.contains("breaths"))
        options.softenBreaths = false
        #expect(options.setByHand.contains("breaths") && options.automatic.softenBreaths)
        #expect(try !JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(options)).softenBreaths)
        #expect(try JSONDecoder().decode(CleanOptions.self, from: Data("{}".utf8)).softenBreaths)
    }
}
