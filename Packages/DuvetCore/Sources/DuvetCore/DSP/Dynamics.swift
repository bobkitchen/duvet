import Foundation

/// One-pole smoothing coefficient for a time constant.
@inline(__always)
func smoothingCoefficient(seconds: Double, sampleRate: Double) -> Double {
    seconds > 0 ? exp(-1 / (seconds * sampleRate)) : 0
}

@inline(__always)
func decibels(_ linear: Double) -> Double { 20 * log10(max(linear, 1e-12)) }

@inline(__always)
func linear(_ decibels: Double) -> Double { pow(10, decibels / 20) }

/// Turns down one band of frequencies only while it is louder than a
/// threshold, and leaves the rest of the signal alone:
/// `y = x + (g - 1) · band(x)`.
///
/// With a band-pass this is a dynamic EQ cut (de-boom, de-ess); with a
/// low-pass it is a dynamic low cut (de-plosive).
public struct DynamicBand: Sendable {
    public var band: Biquad
    public var thresholdDB: Double
    public var ratio: Double
    public var maxReductionDB: Double
    public var attack: Double
    public var release: Double

    public init(band: Biquad, thresholdDB: Double, ratio: Double, maxReductionDB: Double, attack: Double, release: Double) {
        self.band = band
        self.thresholdDB = thresholdDB
        self.ratio = ratio
        self.maxReductionDB = maxReductionDB
        self.attack = attack
        self.release = release
    }

    /// Processes `samples` in place. Returns the largest cut applied, in dB.
    @discardableResult
    public mutating func process(_ samples: inout [Float], sampleRate: Double) -> Double {
        let attackCoef = smoothingCoefficient(seconds: attack, sampleRate: sampleRate)
        let releaseCoef = smoothingCoefficient(seconds: release, sampleRate: sampleRate)
        let slope = 1 - 1 / ratio
        var envelope = 0.0
        var deepest = 0.0
        for i in samples.indices {
            let x = Double(samples[i])
            let b = band.process(x)
            let level = abs(b)
            let coef = level > envelope ? attackCoef : releaseCoef
            envelope = coef * envelope + (1 - coef) * level
            let over = decibels(envelope) - thresholdDB
            guard over > 0 else { continue }
            let cut = min(over * slope, maxReductionDB)
            deepest = max(deepest, cut)
            samples[i] = Float(x + (linear(-cut) - 1) * b)
        }
        return deepest
    }
}

/// Feed-forward compressor with an RMS detector and a soft knee.
public struct Compressor: Sendable {
    public var thresholdDB: Double
    public var ratio: Double
    public var kneeDB: Double
    public var maxReductionDB: Double
    public var attack: Double
    public var release: Double
    /// Time constant of the RMS detector.
    public var detector: Double

    public init(
        thresholdDB: Double, ratio: Double, kneeDB: Double = 8, maxReductionDB: Double = 12,
        attack: Double = 0.008, release: Double = 0.15, detector: Double = 0.01
    ) {
        self.thresholdDB = thresholdDB
        self.ratio = ratio
        self.kneeDB = kneeDB
        self.maxReductionDB = maxReductionDB
        self.attack = attack
        self.release = release
        self.detector = detector
    }

    /// Static curve: how many dB to take off a signal at `level` dB.
    public func reduction(atLevel level: Double) -> Double {
        let over = level - thresholdDB
        let slope = 1 - 1 / ratio
        let cut: Double
        if 2 * over < -kneeDB {
            cut = 0
        } else if 2 * abs(over) <= kneeDB {
            let x = over + kneeDB / 2
            cut = slope * x * x / (2 * kneeDB)
        } else {
            cut = slope * over
        }
        return min(cut, maxReductionDB)
    }

    /// Processes `samples` in place. Returns the largest cut applied, in dB.
    @discardableResult
    public func process(_ samples: inout [Float], sampleRate: Double) -> Double {
        let detectorCoef = smoothingCoefficient(seconds: detector, sampleRate: sampleRate)
        let attackCoef = smoothingCoefficient(seconds: attack, sampleRate: sampleRate)
        let releaseCoef = smoothingCoefficient(seconds: release, sampleRate: sampleRate)
        var meanSquare = 0.0
        var smoothed = 0.0
        var deepest = 0.0
        for i in samples.indices {
            let x = Double(samples[i])
            meanSquare = detectorCoef * meanSquare + (1 - detectorCoef) * x * x
            let target = reduction(atLevel: 10 * log10(max(meanSquare, 1e-24)))
            let coef = target > smoothed ? attackCoef : releaseCoef
            smoothed = coef * smoothed + (1 - coef) * target
            deepest = max(deepest, smoothed)
            samples[i] = Float(x * linear(-smoothed))
        }
        return deepest
    }
}

/// Look-ahead true-peak limiter, run on a whole take at once.
///
/// Works out the gain each sample needs to keep its 4×-oversampled peak under
/// the ceiling, takes the minimum over the look-ahead window either side,
/// recovers at the release rate and ramps with a moving average. Every
/// sample's gain is at most what its own peak needs, so nothing overshoots.
public struct TruePeakLimiter: Sendable {
    public var ceilingDB: Double
    public var lookahead: Double
    public var release: Double

    public init(ceilingDB: Double, lookahead: Double = 0.008, release: Double = 0.15) {
        self.ceilingDB = ceilingDB
        self.lookahead = lookahead
        self.release = release
    }

    /// Processes `samples` in place. Returns the largest cut applied, in dB.
    @discardableResult
    public func process(_ samples: inout [Float], sampleRate: Double) -> Double {
        let n = samples.count
        guard n > 0 else { return 0 }
        let ceiling = Float(linear(ceilingDB))
        let peaks = TruePeak.perSample(samples)
        var needed = peaks.map { $0 > ceiling ? ceiling / $0 : 1 }
        guard needed.contains(where: { $0 < 1 }) else { return 0 }

        let reach = max(1, Int(lookahead * sampleRate))
        needed = Self.slidingMinimum(needed, radius: reach)

        let releaseCoef = Float(smoothingCoefficient(seconds: release, sampleRate: sampleRate))
        var gain: Float = 1
        for i in 0..<n {
            gain = min(needed[i], 1 - (1 - gain) * releaseCoef)
            needed[i] = gain
        }

        // Ramp over the whole lookahead (16 ms at the default), longer than
        // one cycle of a low voice, so the gain change doesn't distort it.
        let smoothed = Self.movingAverage(needed, radius: reach)
        var deepest: Float = 1
        for i in 0..<n {
            samples[i] *= smoothed[i]
            deepest = min(deepest, smoothed[i])
        }
        return -decibels(Double(deepest))
    }

    /// Minimum of `values[i - radius ... i + radius]` for each `i`.
    static func slidingMinimum(_ values: [Float], radius: Int) -> [Float] {
        let n = values.count
        var out = [Float](repeating: 0, count: n)
        var window: [Int] = []   // indices, values increasing
        var head = 0
        var next = 0
        for i in 0..<n {
            let upper = min(n - 1, i + radius)
            while next <= upper {
                while window.count > head, values[window[window.count - 1]] >= values[next] {
                    window.removeLast()
                }
                window.append(next)
                next += 1
            }
            while window[head] < i - radius { head += 1 }
            out[i] = values[window[head]]
        }
        return out
    }

    /// Mean of `values[i - radius ... i + radius]`, clamped at the ends.
    static func movingAverage(_ values: [Float], radius: Int) -> [Float] {
        guard radius > 0 else { return values }
        let n = values.count
        var sums = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { sums[i + 1] = sums[i] + Double(values[i]) }
        return (0..<n).map { i in
            let lo = max(0, i - radius)
            let hi = min(n, i + radius + 1)
            return Float((sums[hi] - sums[lo]) / Double(hi - lo))
        }
    }
}
