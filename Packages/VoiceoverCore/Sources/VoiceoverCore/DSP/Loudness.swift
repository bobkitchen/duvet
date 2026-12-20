import Foundation

/// Loudness and true peak, per ITU-R BS.1770-4 and EBU R128 (mono).
public enum Loudness {
    /// The result of measuring a signal.
    public struct Measurement: Sendable, Equatable {
        /// Integrated loudness in LUFS, or `-infinity` for silence.
        public var integratedLUFS: Double
        /// Start sample of each 400 ms block that passed both gates, i.e. the
        /// parts where someone is speaking.
        public var activeBlockStarts: [Int]
        public var blockLength: Int
    }

    /// The K-weighting pre-filter and RLB high-pass for `sampleRate`.
    /// Coefficients are derived from the analogue prototypes, so they match
    /// the published 48 kHz values and work at other rates too.
    public static func kWeighting(sampleRate: Double) -> FilterCascade {
        let f1 = 1_681.974_450_955_533
        let g1 = 3.999_843_853_973_347
        let q1 = 0.707_175_236_955_419_6
        let k1 = tan(Double.pi * f1 / sampleRate)
        let vh = pow(10, g1 / 20)
        let vb = pow(vh, 0.499_666_774_154_541_6)
        let a01 = 1 + k1 / q1 + k1 * k1
        let shelf = Biquad(
            b0: (vh + vb * k1 / q1 + k1 * k1) / a01,
            b1: 2 * (k1 * k1 - vh) / a01,
            b2: (vh - vb * k1 / q1 + k1 * k1) / a01,
            a1: 2 * (k1 * k1 - 1) / a01,
            a2: (1 - k1 / q1 + k1 * k1) / a01
        )

        let f2 = 38.135_470_876_024_44
        let q2 = 0.500_327_037_323_877_3
        let k2 = tan(Double.pi * f2 / sampleRate)
        let a02 = 1 + k2 / q2 + k2 * k2
        let highPass = Biquad(
            b0: 1, b1: -2, b2: 1,
            a1: 2 * (k2 * k2 - 1) / a02,
            a2: (1 - k2 / q2 + k2 * k2) / a02
        )
        return FilterCascade([shelf, highPass])
    }

    /// Measures integrated loudness with 400 ms blocks, 75 % overlap, the
    /// −70 LUFS absolute gate and the −10 LU relative gate.
    public static func measure(_ samples: [Float], sampleRate: Double) -> Measurement {
        var weighted = samples
        var filter = kWeighting(sampleRate: sampleRate)
        filter.process(&weighted)

        let blockLength = max(1, Int((0.4 * sampleRate).rounded()))
        let step = max(1, Int((0.1 * sampleRate).rounded()))
        let squares = PrefixSquares(weighted)

        var starts: [Int] = []
        if weighted.count >= blockLength {
            starts = Array(stride(from: 0, through: weighted.count - blockLength, by: step))
        } else if !weighted.isEmpty {
            starts = [0]
        }
        let length = min(blockLength, weighted.count)
        let powers = starts.map { squares.mean(from: $0, count: length) }

        func lufs(_ power: Double) -> Double { -0.691 + 10 * log10(power) }

        let absolute = powers.indices.filter { powers[$0] > 0 && lufs(powers[$0]) > -70 }
        guard !absolute.isEmpty else {
            return Measurement(integratedLUFS: -.infinity, activeBlockStarts: [], blockLength: length)
        }
        let ungated = absolute.reduce(0) { $0 + powers[$1] } / Double(absolute.count)
        let relativeGate = lufs(ungated) - 10
        let active = absolute.filter { lufs(powers[$0]) > relativeGate }
        let gated = active.reduce(0) { $0 + powers[$1] } / Double(active.count)
        return Measurement(
            integratedLUFS: lufs(gated),
            activeBlockStarts: active.map { starts[$0] },
            blockLength: length
        )
    }

    public static func integratedLUFS(_ samples: [Float], sampleRate: Double) -> Double {
        measure(samples, sampleRate: sampleRate).integratedLUFS
    }

    /// Mean power of `samples` over the given blocks, in dB (not K-weighted).
    /// Used to set thresholds relative to how loud the speech actually is.
    public static func levelDB(_ samples: [Float], blockStarts: [Int], blockLength: Int) -> Double {
        guard !blockStarts.isEmpty else { return -.infinity }
        let squares = PrefixSquares(samples)
        let total = blockStarts.reduce(0) { $0 + squares.mean(from: $1, count: blockLength) }
        return 10 * log10(max(total / Double(blockStarts.count), 1e-20))
    }

    /// True peak in dBTP, from 4× oversampling.
    public static func truePeakDB(_ samples: [Float]) -> Double {
        let peaks = TruePeak.perSample(samples)
        let peak = peaks.max() ?? 0
        return peak > 0 ? 20 * log10(Double(peak)) : -.infinity
    }
}

/// 4× oversampling peak estimate. For each sample `n`, the largest magnitude
/// at `n` and at the three points between `n` and `n + 1`, interpolated with a
/// windowed-sinc filter of 12 taps per phase (as BS.1770-4 Annex 2 suggests).
enum TruePeak {
    static let halfWidth = 6
    /// taps[p][j] weights x[n + j - halfWidth + 1] for the point n + (p + 1) / 4.
    static let taps: [[Double]] = (1...3).map { phase in
        let t = Double(phase) / 4
        var row = (0..<(2 * halfWidth)).map { j -> Double in
            let x = t - Double(j - halfWidth + 1)
            let sinc = x == 0 ? 1 : sin(Double.pi * x) / (Double.pi * x)
            let window = 0.5 * (1 + cos(Double.pi * x / (Double(halfWidth) + 0.5)))
            return sinc * window
        }
        let sum = row.reduce(0, +)
        row = row.map { $0 / sum }
        return row
    }

    /// The largest of each sample and the three points between it and the
    /// next, 4× oversampled. Runs in chunks on all cores; each output
    /// depends only on the input, so the result is the same either way.
    static func perSample(_ x: [Float]) -> [Float] {
        let n = x.count
        var out = [Float](repeating: 0, count: n)
        guard n > 0 else { return out }
        let rows = taps.flatMap { $0 }
        let width = 2 * halfWidth
        let chunk = 65_536
        let chunks = (n + chunk - 1) / chunk
        x.withUnsafeBufferPointer { input in
            out.withUnsafeMutableBufferPointer { output in
                let output = SendablePointer(output.baseAddress!)
                let input = SendableConstPointer(input.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: chunks) { c in
                    let lo = c * chunk, hi = min(n, lo + chunk)
                    for i in lo..<hi {
                        var peak = abs(input[i])
                        for p in 0..<3 {
                            var acc = 0.0
                            for j in 0..<width {
                                let k = i + j - halfWidth + 1
                                if k >= 0 && k < n { acc += rows[p * width + j] * Double(input[k]) }
                            }
                            peak = max(peak, Float(abs(acc)))
                        }
                        output[i] = peak
                    }
                }
            }
        }
        return out
    }
}

/// Raw pointers handed to `concurrentPerform`, where each iteration
/// touches its own range.
struct SendablePointer<T>: @unchecked Sendable {
    let base: UnsafeMutablePointer<T>
    init(_ base: UnsafeMutablePointer<T>) { self.base = base }
    subscript(i: Int) -> T {
        get { base[i] }
        nonmutating set { base[i] = newValue }
    }
}

struct SendableConstPointer<T>: @unchecked Sendable {
    let base: UnsafePointer<T>
    init(_ base: UnsafePointer<T>) { self.base = base }
    subscript(i: Int) -> T { base[i] }
}

/// Running sums of squares for fast block means.
struct PrefixSquares {
    private var sums: [Double]

    init(_ samples: [Float]) {
        sums = [Double](repeating: 0, count: samples.count + 1)
        var total = 0.0
        for (i, s) in samples.enumerated() {
            total += Double(s) * Double(s)
            sums[i + 1] = total
        }
    }

    func mean(from start: Int, count: Int) -> Double {
        let end = min(start + count, sums.count - 1)
        guard end > start else { return 0 }
        return (sums[end] - sums[start]) / Double(end - start)
    }
}
