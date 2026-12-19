import Foundation
import Testing
@testable import VoiceoverCore

@Suite struct ReUseTests {
    /// Three tones with a slow tremolo, 0.2 s at 48 kHz.
    static let tones: [Float] = (0..<9_600).map { i in
        let n = Double(i)
        let x = 0.3 * sin(2 * .pi * 440 * n / 48_000) + 0.1 * sin(2 * .pi * 3_000 * n / 48_000)
            + 0.05 * sin(2 * .pi * 11_000 * n / 48_000)
        return Float(x * (1 + 0.5 * sin(2 * .pi * 3 * n / 48_000)))
    }

    /// Difference between two angles, wrapped to ±π.
    static func angleDifference(_ a: Float, _ b: Float) -> Float {
        let d = (a - b).truncatingRemainder(dividingBy: 2 * .pi)
        return min(abs(d), 2 * .pi - abs(d))
    }

    @Test func framingScalesWithTheSampleRate() {
        let f48 = ReUse.Framing(sampleRate: 48_000)
        #expect(f48.fftSize == 1_920 && f48.hop == 240 && f48.bins == 961)
        let f8 = ReUse.Framing(sampleRate: 8_000)
        #expect(f8.fftSize == 320 && f8.hop == 40)
        // 44.1 kHz: 320 · 44100 // 8000 = 1764, 40 · 44100 // 8000 = 220.
        let f44 = ReUse.Framing(sampleRate: 44_100)
        #expect(f44.fftSize == 1_764 && f44.hop == 220)
        #expect(f48.frames(for: 240_000) == 1_001)
    }

    /// `torch.stft` (2.2.2, Hann 1920, hop 240, centre, reflect) of the tones.
    @Test func analysisMatchesTorch() {
        let framing = ReUse.Framing(sampleRate: 48_000)
        let (mag, pha, frames) = ReUse.analyze(Self.tones, framing: framing)
        #expect(frames == 41)
        let expected: [((Int, Int), Float, Float)] = [
            ((0, 18), 3.961490, 3.141593),
            ((5, 18), 5.075181, -1.593616),
            ((10, 120), 4.222982, -1.570796),
            ((20, 440), 3.592013, -1.570796),
            ((40, 0), 2.162409, 3.141593),
            ((40, 960), 0.022863, 3.141593),
            ((13, 77), 0.000332, -1.117350),
        ]
        for ((frame, bin), m, p) in expected {
            let i = frame * framing.bins + bin
            #expect(abs(mag[i] - m) < 1e-4, "magnitude (\(frame), \(bin))")
            // Very quiet bins have a less certain phase.
            #expect(Self.angleDifference(pha[i], p) < (m < 0.01 ? 2e-2 : 1e-3), "phase (\(frame), \(bin))")
        }
    }

    /// `torch.istft` of a made-up spectrum: two ridges with a sloping phase.
    @Test func synthesisMatchesTorch() {
        let framing = ReUse.Framing(sampleRate: 48_000)
        let frames = 41, bins = framing.bins
        var mag = [Float](repeating: 0, count: frames * bins), pha = mag
        for f in 0..<frames {
            for k in 0..<bins {
                let fk = Float(k), ff = Float(f)
                mag[f * bins + k] = 2 * exp(-(fk - 40 - ff) * (fk - 40 - ff) / 50) + 0.5 * exp(-(fk - 300) * (fk - 300) / 200)
                pha[f * bins + k] = 0.37 * fk + 0.11 * ff * fk / 10
            }
        }
        let y = ReUse.synthesize(magnitude: mag, phase: pha, frames: frames, framing: framing, count: 9_600)
        #expect(y.count == 9_600)
        let expected: [(Int, Float)] = [(0, 8.3638333e-06), (100, 1.1033339e-05), (1_234, 8.8991085e-04), (4_800, 1.8520197e-03), (9_599, 1.7522550e-03)]
        for (i, v) in expected {
            #expect(abs(y[i] - v) < 1e-6 + 1e-3 * abs(v), "sample \(i): \(y[i]) vs \(v)")
        }
    }

    @Test func analysisThenSynthesisGivesTheSignalBack() {
        let framing = ReUse.Framing(sampleRate: 48_000)
        let (mag, pha, frames) = ReUse.analyze(Self.tones, framing: framing)
        let y = ReUse.synthesize(magnitude: mag, phase: pha, frames: frames, framing: framing, count: Self.tones.count)
        let worst = zip(y, Self.tones).map { abs($0 - $1) }.max() ?? 1
        #expect(worst < 1e-5)
    }

    @Test func shortOutputIsPaddedTheWayNVIDIADoes() {
        // 1,000 samples make 5 frames, which give back 4 × 240 = 960 samples.
        let framing = ReUse.Framing(sampleRate: 48_000)
        let x = Array(Self.tones.prefix(1_000))
        let (mag, pha, frames) = ReUse.analyze(x, framing: framing)
        let y = ReUse.synthesize(magnitude: mag, phase: pha, frames: frames, framing: framing, count: x.count)
        #expect(y.count == 1_000)
        #expect(y[960...].allSatisfy { $0 == 1e-8 })
    }

    @Test func gateSilencesMostlyEmptyFrames() {
        let bins = 4
        var m: [Float] = [
            1, 1, 1, 0,       // one zero: kept
            1, 0, -1, 1,      // two of four: kept (not more than half)
            0, 0, -2, 1,      // three: silenced
        ]
        ReUse.gate(&m, frames: 3, bins: bins)
        #expect(Array(m[0..<8]) == [1, 1, 1, 0, 1, 0, -1, 1])
        #expect(m[8...].allSatisfy { $0 == 0 })
    }

    /// A model that hands its input straight back must give the take back,
    /// through every window, including the end-aligned last one.
    @Test func longTakesAreCutIntoOverlappingWindows() throws {
        let rate = 8_000.0
        let n = Int(rate * 12.3)
        let x: [Float] = (0..<n).map { Float(0.4 * sin(Double($0) * 0.05) + 0.2 * sin(Double($0) * 0.31)) }
        let calls = Counter()
        let identity: ReUse.Model = { m, p, _, _ in calls.add(); return (m, p) }
        let y = try ReUse.enhance(x, sampleRate: rate, model: identity)
        #expect(y.count == n)
        // 5 s windows every 2.5 s: at 0, 2.5 and 5 s, and the last at 7.3 s.
        #expect(calls.value == 4)
        let worst = zip(y, x).map { abs($0 - $1) }.max() ?? 1
        #expect(worst < 1e-4)
    }

    @Test func aShortTakeIsOneWindow() throws {
        let calls = Counter()
        let identity: ReUse.Model = { m, p, _, _ in calls.add(); return (m, p) }
        let y = try ReUse.enhance(Array(Self.tones.prefix(4_000)), sampleRate: 48_000, model: identity)
        #expect(y.count == 4_000 && calls.value == 1)
        #expect(try ReUse.enhance([], sampleRate: 48_000, model: identity).isEmpty)
    }

    @Test func aModelThatReturnsTheWrongSizeIsAnError() {
        let broken: ReUse.Model = { m, p, _, _ in (Array(m.dropLast()), p) }
        #expect(throws: ReUse.ModelError.self) { try ReUse.enhance(Self.tones, sampleRate: 48_000, model: broken) }
    }

    @Test func theAttenuationLimitKeepsSomeOfTheOriginal() {
        let original: [Float] = [1, -1, 0.5, 0]
        let enhanced: [Float] = [0, 0, 0, 0]
        // 20 dB: a tenth of the original stays.
        let limited = ReUse.limit(enhanced, original: original, attenuationLimitDB: 20)
        for (a, b) in zip(limited, original.map { $0 * 0.1 }) { #expect(abs(a - b) < 1e-6) }
        #expect(ReUse.limit(enhanced, original: original, attenuationLimitDB: .infinity) == enhanced)
    }

    // MARK: safetensors

    static func safetensors(_ header: String, _ payload: [UInt8]) -> Data {
        var d = Data()
        let h = Array(header.utf8)
        var size = UInt64(h.count).littleEndian
        withUnsafeBytes(of: &size) { d.append(contentsOf: $0) }
        d.append(contentsOf: h)
        d.append(contentsOf: payload)
        return d
    }

    @Test func safetensorsReadsFloatTensors() throws {
        let values: [Float] = [1, -2.5, 3, 0.25, 7, 8]
        let bytes = values.flatMap { v in withUnsafeBytes(of: v.bitPattern.littleEndian) { Array($0) } }
        let header = #"{"__metadata__":{"format":"pt"},"a":{"dtype":"F32","shape":[2,2],"data_offsets":[0,16]},"b":{"dtype":"F32","shape":[2],"data_offsets":[16,24]}}"#
        let tensors = try SafeTensors.parse(Self.safetensors(header, bytes))
        #expect(tensors.count == 2)
        #expect(tensors["a"]?.shape == [2, 2] && tensors["a"]?.values == [1, -2.5, 3, 0.25])
        #expect(tensors["b"]?.values == [7, 8])
    }

    @Test func safetensorsRejectsBadFiles() {
        #expect(throws: SafeTensors.ParseError.truncated) { try SafeTensors.parse(Data([1, 2, 3])) }
        let short = Self.safetensors(#"{"a":{"dtype":"F32","shape":[4],"data_offsets":[0,16]}}"#, [0, 0, 0, 0])
        #expect(throws: SafeTensors.ParseError.truncated) { try SafeTensors.parse(short) }
        let half = Self.safetensors(#"{"a":{"dtype":"F16","shape":[2],"data_offsets":[0,4]}}"#, [0, 0, 0, 0])
        #expect(throws: SafeTensors.ParseError.unsupportedType("F16")) { try SafeTensors.parse(half) }
        #expect(throws: SafeTensors.ParseError.badHeader) { try SafeTensors.parse(Self.safetensors("[1]", [])) }
    }
}

/// Counts model calls from a `@Sendable` closure.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
