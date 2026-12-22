import Foundation
import Synchronization
import Testing
@testable import DuvetCore

@Suite struct FFTTests {
    @Test(arguments: [8, 12, 15, 60, 960])
    func matchesTheDefinition(count: Int) {
        var re = (0..<count).map { sin(Double($0) * 0.37) + 0.2 * Double($0 % 3) }
        var im = (0..<count).map { cos(Double($0) * 0.11) }
        let xr = re, xi = im
        FFT(count: count).transform(re: &re, im: &im)
        for k in [0, 1, count / 3, count - 1] {
            var sr = 0.0, si = 0.0
            for n in 0..<count {
                let a = -2 * Double.pi * Double(k * n) / Double(count)
                sr += xr[n] * cos(a) - xi[n] * sin(a)
                si += xr[n] * sin(a) + xi[n] * cos(a)
            }
            #expect(abs(re[k] - sr) < 1e-9)
            #expect(abs(im[k] - si) < 1e-9)
        }
    }

    @Test func inverseUndoesForward() {
        let fft = FFT(count: 960)
        var re = (0..<960).map { sin(Double($0) * 0.05) }
        var im = [Double](repeating: 0, count: 960)
        let original = re
        fft.transform(re: &re, im: &im)
        fft.transform(re: &re, im: &im, inverse: true)
        for n in [0, 100, 959] { #expect(abs(re[n] / 960 - original[n]) < 1e-12) }
    }
}

/// Reference values come from DeepFilterNet's own `libdf` (Python
/// `df_features`) on the same 0.2 s signal.
@Suite struct DeepFilterNetTests {
    let signal: [Float] = (0..<9_600).map { n in
        let t = Double(n) / 48_000
        return Float(0.3 * sin(2 * .pi * 440 * t) + 0.1 * sin(2 * .pi * 3_000 * t + 0.5) + 0.05 * sin(2 * .pi * 97 * t))
    }

    func close(_ a: Float, _ b: Double, _ tolerance: Double) -> Bool { abs(Double(a) - b) <= tolerance }

    @Test func analysisMatchesLibdf() {
        let spec = DeepFilterNet.analysis(signal)
        #expect(spec.frames == 20)
        func bin(_ t: Int, _ f: Int) -> (Float, Float) {
            (spec.re[t * 481 + f], spec.im[t * 481 + f])
        }
        for (t, f, r, i) in [(0, 9, 0.007705919910222292, 0.04372939094901085),
                             (5, 9, -5.5196884204633534e-05, 0.0876414030790329),
                             (5, 62, -0.0012558724265545607, 0.002263391623273492)] {
            let (a, b) = bin(t, f)
            #expect(close(a, r, 1e-6) && close(b, i, 1e-6), "frame \(t) bin \(f)")
        }
    }

    @Test func featuresMatchLibdf() {
        let features = DeepFilterNet.features(DeepFilterNet.analysis(signal))
        for (t, b, v) in [(0, 0, 0.5348119735717773), (5, 0, 0.3359609544277191), (5, 7, -0.25668829679489136),
                          (5, 20, -0.4930879473686218), (19, 31, -0.20522919297218323)] {
            #expect(close(features.erb[t * 32 + b], v, 1e-4), "ERB frame \(t) band \(b)")
        }
        let frames = features.frames
        for (t, f, r, i) in [(5, 3, 0.1304452121257782, 0.09856840968132019),
                             (5, 9, -0.0007389973616227508, 1.1733771562576294)] {
            #expect(close(features.spec[t * 96 + f], r, 1e-4), "spec re frame \(t) bin \(f)")
            #expect(close(features.spec[(frames + t) * 96 + f], i, 1e-4), "spec im frame \(t) bin \(f)")
        }
    }

    /// A stand-in network that passes everything through: unit gains, and a
    /// deep filter whose only tap is the current frame.
    static func identity(_ f: DeepFilterNet.Features) -> DeepFilterNet.ModelOutput {
        var coefs = [Float](repeating: 0, count: 5 * f.frames * 96 * 2)
        for t in 0..<f.frames { for b in 0..<96 { coefs[((2 * f.frames + t) * 96 + b) * 2] = 1 } }
        return .init(mask: .init(repeating: 1, count: f.frames * 32), coefs: coefs)
    }

    static func silence(_ f: DeepFilterNet.Features) -> DeepFilterNet.ModelOutput {
        .init(mask: .init(repeating: 0, count: f.frames * 32), coefs: .init(repeating: 0, count: 5 * f.frames * 96 * 2))
    }

    @Test func aPassThroughNetworkGivesBackTheInput() throws {
        let out = try DeepFilterNet.enhance(signal, model: Self.identity)
        #expect(out.count == signal.count)
        let worst = zip(out, signal).map { abs($0 - $1) }.max()!
        #expect(worst < 1e-5)
    }

    @Test func theAttenuationLimitKeepsSomeOfTheOriginal() throws {
        let out = try DeepFilterNet.enhance(signal, attenuationLimitDB: 12, model: Self.silence)
        let expected = Float(pow(10, -12.0 / 20))
        for n in stride(from: 1_000, to: 8_000, by: 997) {
            #expect(abs(out[n] - signal[n] * expected) < 1e-5)
        }
    }

    @Test func longFilesAreRunInChunksWithoutSeams() throws {
        // 70 s in 10 s chunks, 2 s of each shared with the one before.
        let long: [Float] = (0..<(70 * 48_000)).map { Float(0.2 * sin(Double($0) * 0.031)) }
        let calls = Mutex<[Int]>([])
        let out = try DeepFilterNet.enhance(long) { features in
            calls.withLock { $0.append(features.frames) }
            return Self.identity(features)
        }
        #expect(calls.withLock { $0.count } == 9)
        #expect(calls.withLock { $0.allSatisfy { $0 <= DeepFilterNet.chunkFrames } })
        let worst = zip(out, long).map { abs($0 - $1) }.max()!
        #expect(worst < 1e-5)
    }

    @Test func aWrongSizedOutputIsAnError() {
        #expect(throws: DeepFilterNet.ModelError.self) {
            try DeepFilterNet.enhance(signal) { _ in .init(mask: [0], coefs: [0]) }
        }
    }
}
