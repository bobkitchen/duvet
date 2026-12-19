import Foundation

/// A mixed-radix (2, 3, 4, 5) complex FFT for any length whose prime factors
/// are 2, 3 and 5, such as DeepFilterNet's 960. Forward transforms are
/// unnormalised (Σ x·e^(−2πikn/N)); inverse ones are unnormalised too.
///
/// One instance holds its twiddles and scratch space, so it is not
/// thread-safe: use one per thread.
public final class FFT {
    public let count: Int
    private let factors: [Int]
    private let cosTable: [Double]
    private let sinTable: [Double]
    private var scratchRe: [Double]
    private var scratchIm: [Double]

    public init(count: Int) {
        precondition(count > 0)
        var n = count
        var factors: [Int] = []
        for p in [4, 2, 3, 5] {
            while n % p == 0 { factors.append(p); n /= p }
        }
        precondition(n == 1, "FFT length must factor into 2, 3 and 5")
        self.count = count
        self.factors = factors
        cosTable = (0..<count).map { cos(2 * .pi * Double($0) / Double(count)) }
        sinTable = (0..<count).map { sin(2 * .pi * Double($0) / Double(count)) }
        scratchRe = Array(repeating: 0, count: count)
        scratchIm = Array(repeating: 0, count: count)
    }

    /// Transforms `re`/`im` in place. `inverse` flips the sign of the exponent.
    public func transform(re: inout [Double], im: inout [Double], inverse: Bool = false) {
        precondition(re.count == count && im.count == count)
        let sign: Double = inverse ? 1 : -1
        cosTable.withUnsafeBufferPointer { c in
            sinTable.withUnsafeBufferPointer { s in
                re.withUnsafeMutableBufferPointer { xr in
                    im.withUnsafeMutableBufferPointer { xi in
                        scratchRe.withUnsafeMutableBufferPointer { yr in
                            scratchIm.withUnsafeMutableBufferPointer { yi in
                                Self.recurse(
                                    n: count, factorIndex: 0, factors: factors,
                                    inRe: xr.baseAddress!, inIm: xi.baseAddress!, stride: 1,
                                    outRe: yr.baseAddress!, outIm: yi.baseAddress!,
                                    cos: c.baseAddress!, sin: s.baseAddress!, total: count, sign: sign
                                )
                                xr.baseAddress!.update(from: yr.baseAddress!, count: count)
                                xi.baseAddress!.update(from: yi.baseAddress!, count: count)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Decimation in time: transform the `p` interleaved sub-sequences into
    /// consecutive blocks of `out`, then combine them with butterflies.
    private static func recurse(
        n: Int, factorIndex: Int, factors: [Int],
        inRe: UnsafePointer<Double>, inIm: UnsafePointer<Double>, stride: Int,
        outRe: UnsafeMutablePointer<Double>, outIm: UnsafeMutablePointer<Double>,
        cos: UnsafePointer<Double>, sin: UnsafePointer<Double>, total: Int, sign: Double
    ) {
        if n == 1 {
            outRe[0] = inRe[0]
            outIm[0] = inIm[0]
            return
        }
        let p = factors[factorIndex]
        let m = n / p
        for q in 0..<p {
            recurse(
                n: m, factorIndex: factorIndex + 1, factors: factors,
                inRe: inRe + q * stride, inIm: inIm + q * stride, stride: stride * p,
                outRe: outRe + q * m, outIm: outIm + q * m,
                cos: cos, sin: sin, total: total, sign: sign
            )
        }
        // Twiddle step for this level, in units of the full table.
        let step = total / n
        var tr = (0.0, 0.0, 0.0, 0.0, 0.0)
        var ti = (0.0, 0.0, 0.0, 0.0, 0.0)
        for k in 0..<m {
            // Apply twiddles W_n^(q·k) to each sub-result.
            withUnsafeMutableBytes(of: &tr) { trb in
                withUnsafeMutableBytes(of: &ti) { tib in
                    let a = trb.bindMemory(to: Double.self)
                    let b = tib.bindMemory(to: Double.self)
                    for q in 0..<p {
                        let xr = outRe[q * m + k], xi = outIm[q * m + k]
                        let idx = (q * k * step) % total
                        let wr = cos[idx], wi = sign * sin[idx]
                        a[q] = xr * wr - xi * wi
                        b[q] = xr * wi + xi * wr
                    }
                }
            }
            switch p {
            case 2:
                outRe[k] = tr.0 + tr.1; outIm[k] = ti.0 + ti.1
                outRe[k + m] = tr.0 - tr.1; outIm[k + m] = ti.0 - ti.1
            case 4:
                let ar = tr.0 + tr.2, ai = ti.0 + ti.2
                let br = tr.0 - tr.2, bi = ti.0 - ti.2
                let cr = tr.1 + tr.3, ci = ti.1 + ti.3
                // (x1 − x3) · (sign · i)
                let dr = -sign * (ti.1 - ti.3), di = sign * (tr.1 - tr.3)
                outRe[k] = ar + cr; outIm[k] = ai + ci
                outRe[k + m] = br + dr; outIm[k + m] = bi + di
                outRe[k + 2 * m] = ar - cr; outIm[k + 2 * m] = ai - ci
                outRe[k + 3 * m] = br - dr; outIm[k + 3 * m] = bi - di
            default:
                // Small DFT for radix 3 and 5.
                withUnsafeBytes(of: tr) { trb in
                    withUnsafeBytes(of: ti) { tib in
                        let a = trb.bindMemory(to: Double.self)
                        let b = tib.bindMemory(to: Double.self)
                        let rootStep = total / p
                        for r in 0..<p {
                            var sr = 0.0, si = 0.0
                            for q in 0..<p {
                                let idx = (q * r % p) * rootStep
                                let wr = cos[idx], wi = sign * sin[idx]
                                sr += a[q] * wr - b[q] * wi
                                si += a[q] * wi + b[q] * wr
                            }
                            outRe[k + r * m] = sr
                            outIm[k + r * m] = si
                        }
                    }
                }
            }
        }
    }
}
