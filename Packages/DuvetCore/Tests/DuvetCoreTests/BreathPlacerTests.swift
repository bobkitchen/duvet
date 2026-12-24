import Foundation
import Testing
@testable import DuvetCore

@Suite("Placing breaths")
struct BreathPlacerTests {
    static let rate = 48_000.0

    /// Buzz at 120 Hz with a sharp start, like a word.
    static func word(_ x: inout [Float], from: Double, to: Double) {
        for i in Int(from * rate)..<Int(to * rate) {
            let phase = 2 * Double.pi * 120 * Double(i) / rate
            x[i] += Float((1...30).reduce(0.0) { $0 + sin(phase * Double($1)) / Double($1) } * 0.15)
        }
    }

    /// Noise that swells and fades, like air.
    static func air(_ x: inout [Float], from: Double, to: Double, level: Double, seed: UInt64) {
        var state = seed
        let a = Int(from * rate), b = Int(to * rate)
        for i in a..<b {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let noise = Double(state >> 33) / Double(1 << 30) - 1
            x[i] += Float(noise * level * sin(.pi * Double(i - a) / Double(b - a)).squareRoot())
        }
    }

    static func recording(breath: Bool, hiss: Bool = false) -> [Float] {
        var x = [Float](repeating: 0, count: Int(4 * rate))
        air(&x, from: 0, to: 4, level: 0.0002, seed: 1)
        word(&x, from: 0.3, to: 1.4)
        if breath { air(&x, from: 1.6, to: 2.0, level: 0.02, seed: 2) }
        if hiss { air(&x, from: 1.7, to: 1.78, level: 0.02, seed: 3) }
        word(&x, from: 2.15, to: 3.6)
        return x
    }

    static func found(in x: [Float]) -> [SoundEvent] {
        let windows = [1.25, 1.5].map { ClassifierWindow(start: $0, duration: 1, confidences: ["breathing": 0.8]) }
        return SoundFinder.events(windows: windows, samples: x, sampleRate: rate)
    }

    @Test func aBreathIsMarkedNotTheWordAfterIt() throws {
        let breath = try #require(Self.found(in: Self.recording(breath: true)).first)
        #expect(abs(breath.startSeconds - 1.6) < 0.05)
        #expect(abs(breath.endSeconds - 2.0) < 0.05)
    }

    @Test func noBreathMeansNoMark() {
        #expect(Self.found(in: Self.recording(breath: false)).isEmpty)
    }

    @Test func aShortHissIsNotABreath() {
        #expect(Self.found(in: Self.recording(breath: false, hiss: true)).isEmpty)
    }
}
