import Foundation
import Testing
@testable import DuvetCore

@Suite("The Bass and Even out volume sliders")
struct SliderTests {
    let rate = 48_000.0

    static func options(bass: Double = 0, evenness: Double = 0) -> CleanOptions {
        var o = CleanOptions()
        o.bass = bass; o.evenness = evenness
        return o
    }

    /// Lows against the rest of the voice, so loudness doesn't matter.
    func lows(_ x: [Float]) throws -> Double {
        let s = try BoomTests.spectrum(x), bin = rate / Double(s.count * 2)
        func power(_ band: ClosedRange<Double>) -> Double { s.indices.filter { band.contains(Double($0) * bin) }.reduce(0) { $0 + s[$1] } }
        return 10 * log10(power(100...220) / power(700...2_500))
    }

    @Test func leftAloneTheyDoNothing() {
        #expect(CleanOptions().chainSettings == NaturalChain.Settings())
        #expect(CleanOptions().bassText == "As recorded" && CleanOptions().trebleText == "As recorded" && CleanOptions().evennessText == "Off")
    }

    /// Each step along the slider has to be heard, whatever the voice is
    /// like: one that booms, and one that doesn't.
    @Test(arguments: [0.0, 6]) func bassGoesDownAndUpAllTheWay(extra: Double) throws {
        let voice = BoomTests.voice(extra: extra)
        let levels = try [-1, -0.5, 0, 0.5, 1].map { place in
            try lows(NaturalChain.render(voice, sampleRate: rate, settings: Self.options(bass: place).chainSettings).samples)
        }
        for (less, more) in zip(levels, levels.dropFirst()) { #expect(more - less > 1, "\(levels)") }
        #expect(levels[2] - levels[0] > 5 && levels[2] - levels[0] < 10.5)
        #expect(levels[4] - levels[2] > 2.5 && levels[4] - levels[2] < 4.5)
    }

    /// What Treble adds has to reach the real highs, not only 2–3 kHz.
    @Test func trebleGoesDownAndUpAllTheWay() throws {
        var o = CleanOptions()
        func change(at frequency: Double, tone: Double) throws -> Double {
            var x = (0..<Int(rate * 2)).map { n -> Float in
                let t = Double(n) / rate
                return Float(0.05 * sin(2 * .pi * 500 * t) + 0.01 * sin(2 * .pi * frequency * t))
            }
            o.setTone(tone)
            x = try NaturalChain.render(x, sampleRate: rate, settings: o.chainSettings).samples
            return bandDB(x, at: frequency, q: 20) - bandDB(x, at: 500, q: 20)
        }
        for frequency in [2_500.0, 5_000, 8_000] {
            let middle = try change(at: frequency, tone: 0)
            #expect(try change(at: frequency, tone: 1) - middle > 2.5)
        }
        #expect(try change(at: 4_400, tone: -1) - change(at: 4_400, tone: 0) < -4)
    }

    @Test func bassReportsWhereItWorked() throws {
        func place(_ bass: Double) throws -> Double? {
            try NaturalChain.render(BoomTests.voice(hump: 125, extra: 6), sampleRate: rate, settings: Self.options(bass: bass).chainSettings).report.bassHz
        }
        #expect(try place(0) == nil)
        let found = try #require(try place(-0.5))
        #expect(abs(found - 125) < 20)
        #expect(try place(0.5) == Boom.warmth)
    }

    @Test func eveningOutBringsWordsTogether() throws {
        // The same voice, loud for a second and then 10 dB quieter, twice.
        let voice = BoomTests.voice(), half = Int(rate)
        let uneven = (0..<2).flatMap { _ in voice.indices.map { voice[$0] * ($0 < half ? 1 : 0.316) } }
        func gap(_ evenness: Double) throws -> Double {
            let x = try NaturalChain.render(uneven, sampleRate: rate, settings: Self.options(evenness: evenness).chainSettings).samples
            func level(_ range: Range<Int>) -> Double { 10 * log10(range.reduce(0.0) { $0 + Double(x[$1] * x[$1]) } / Double(range.count)) }
            return level(half / 4..<half * 3 / 4) - level(half * 5 / 4..<half * 7 / 4)
        }
        let gaps = try [0, 0.33, 0.66, 1].map(gap)
        #expect(abs(gaps[0] - 10) < 0.5)
        for (less, more) in zip(gaps, gaps.dropFirst()) { #expect(more < less - 0.5, "\(gaps)") }
        #expect(gaps[3] < 6, "\(gaps)")
    }

    @Test func theyStayInRangeAndAreSaved() throws {
        var o = Self.options(bass: -3, evenness: 4)
        #expect(o.bass == -1 && o.evenness == 1)
        o.bass = -0.37; o.evenness = 0.21
        #expect(try JSONDecoder().decode(CleanOptions.self, from: JSONEncoder().encode(o)) == o)
        #expect(try JSONDecoder().decode(NaturalChain.Settings.self, from: JSONEncoder().encode(o.chainSettings)) == o.chainSettings)
    }

    /// Evenness was saved in steps in build 15.
    @Test func stepsFromBeforeTheSliderKeepTheirSound() throws {
        for (step, ratio) in [("off", 1.0), ("light", 1.8), ("medium", 2.5), ("strong", 3.5)] {
            let o = try JSONDecoder().decode(CleanOptions.self, from: Data(#"{"toneVersion":2,"strength":"\#(step)"}"#.utf8))
            #expect(abs(o.chainSettings.compressionRatio - ratio) < 0.001 && o.strength.rawValue == step)
        }
    }

    /// They're the person's own, so they aren't "set by hand", Use Automatic
    /// leaves them be, and the next recording starts with them.
    @Test func theyCountAsSliders() {
        let o = Self.options(bass: 0.5, evenness: 0.5)
        #expect(!o.setByHand.contains("evenness") && !o.setByHand.contains("boom"))
        for next in [o.automatic, o.startingPoint] { #expect(next.bass == 0.5 && next.evenness == 0.5) }
    }
}
