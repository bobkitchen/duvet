import Foundation

/// A second-order IIR filter in transposed direct form II, with double
/// precision state. Designs follow Robert Bristow-Johnson's Audio EQ Cookbook.
public struct Biquad: Sendable, Equatable {
    public let b0, b1, b2, a1, a2: Double
    private var z1 = 0.0
    private var z2 = 0.0

    /// Coefficients already divided by a0.
    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0
        self.b1 = b1
        self.b2 = b2
        self.a1 = a1
        self.a2 = a2
    }

    private init(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) {
        self.init(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    @inline(__always)
    public mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    public mutating func process(_ samples: inout [Float]) {
        for i in samples.indices {
            samples[i] = Float(process(Double(samples[i])))
        }
    }

    public mutating func reset() {
        z1 = 0
        z2 = 0
    }

    /// Gain in dB at `frequency`.
    public func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        let nr = b0 + b1 * c1 + b2 * c2
        let ni = -(b1 * s1 + b2 * s2)
        let dr = 1 + a1 * c1 + a2 * c2
        let di = -(a1 * s1 + a2 * s2)
        return 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di))
    }

    // MARK: Designs

    private struct Prototype {
        let cosw: Double
        let alpha: Double
        init(frequency: Double, q: Double, sampleRate: Double) {
            let w0 = 2 * Double.pi * frequency / sampleRate
            cosw = cos(w0)
            alpha = sin(w0) / (2 * q)
        }
    }

    public static func highPass(frequency: Double, q: Double = 1 / 2.0.squareRoot(), sampleRate: Double) -> Biquad {
        let p = Prototype(frequency: frequency, q: q, sampleRate: sampleRate)
        return Biquad(
            b0: (1 + p.cosw) / 2, b1: -(1 + p.cosw), b2: (1 + p.cosw) / 2,
            a0: 1 + p.alpha, a1: -2 * p.cosw, a2: 1 - p.alpha
        )
    }

    public static func lowPass(frequency: Double, q: Double = 1 / 2.0.squareRoot(), sampleRate: Double) -> Biquad {
        let p = Prototype(frequency: frequency, q: q, sampleRate: sampleRate)
        return Biquad(
            b0: (1 - p.cosw) / 2, b1: 1 - p.cosw, b2: (1 - p.cosw) / 2,
            a0: 1 + p.alpha, a1: -2 * p.cosw, a2: 1 - p.alpha
        )
    }

    /// Band-pass with 0 dB gain and zero phase at `frequency`.
    public static func bandPass(frequency: Double, q: Double, sampleRate: Double) -> Biquad {
        let p = Prototype(frequency: frequency, q: q, sampleRate: sampleRate)
        return Biquad(
            b0: p.alpha, b1: 0, b2: -p.alpha,
            a0: 1 + p.alpha, a1: -2 * p.cosw, a2: 1 - p.alpha
        )
    }

    public static func peaking(frequency: Double, q: Double, gainDB: Double, sampleRate: Double) -> Biquad {
        let p = Prototype(frequency: frequency, q: q, sampleRate: sampleRate)
        let a = pow(10, gainDB / 40)
        return Biquad(
            b0: 1 + p.alpha * a, b1: -2 * p.cosw, b2: 1 - p.alpha * a,
            a0: 1 + p.alpha / a, a1: -2 * p.cosw, a2: 1 - p.alpha / a
        )
    }
}

/// Biquads run one after another.
public struct FilterCascade: Sendable {
    public var stages: [Biquad]

    public init(_ stages: [Biquad]) {
        self.stages = stages
    }

    /// Fourth-order Butterworth high-pass (24 dB per octave).
    public static func butterworthHighPass4(frequency: Double, sampleRate: Double) -> FilterCascade {
        FilterCascade([
            .highPass(frequency: frequency, q: 0.541_196_100_146_197, sampleRate: sampleRate),
            .highPass(frequency: frequency, q: 1.306_562_964_876_377, sampleRate: sampleRate),
        ])
    }

    public mutating func process(_ samples: inout [Float]) {
        for i in stages.indices {
            stages[i].process(&samples)
        }
    }

    public func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
        stages.reduce(0) { $0 + $1.magnitudeDB(at: frequency, sampleRate: sampleRate) }
    }
}
