import Foundation
import Synchronization

/// The signal processing around DeepFilterNet 3 (Schröter et al., 2023;
/// MIT / Apache-2.0), matching its reference library `libdf`: the STFT,
/// the network's input features, and applying its outputs (an ERB-band gain
/// mask plus a 5-tap complex "deep filter" on the lowest 96 bins).
///
/// The network itself is not here: it runs through Core ML in the app, behind
/// `DeepFilterNetModel`, so this file stays Foundation-only and testable.
public enum DeepFilterNet {
    public static let sampleRate = 48_000.0
    public static let fftSize = 960
    public static let hopSize = 480
    public static let freqBins = fftSize / 2 + 1   // 481
    public static let erbBands = 32
    public static let dfBins = 96
    public static let dfOrder = 5
    /// The deep filter looks this many frames ahead.
    static let dfLookahead = 2
    /// The smoothing factor for both feature normalisations: exp(−hop/(sr·1 s))
    /// rounded the way libdf rounds it.
    static let normAlpha: Float = 0.99

    /// Bins per ERB band, as libdf computes them for DeepFilterNet 3
    /// (32 bands, at least 2 bins each). Sums to 481.
    static let erbWidths = [2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 5, 5, 7, 7, 8, 10, 12, 13, 15, 18, 20, 24, 28, 31, 37, 42, 50, 56, 67]

    /// The Vorbis window, used for both analysis and synthesis.
    static let window: [Float] = (0..<fftSize).map { n in
        let s = sin(Double.pi * (Double(n) + 0.5) / Double(fftSize))
        return Float(sin(Double.pi / 2 * s * s))
    }

    /// A complex spectrogram, frame-major: bin `f` of frame `t` is at
    /// `t * freqBins + f`.
    public struct Spectrogram: Sendable, Equatable {
        public var re: [Float]
        public var im: [Float]
        public var frames: Int { re.count / DeepFilterNet.freqBins }

        public init(re: [Float], im: [Float]) {
            precondition(re.count == im.count && re.count % DeepFilterNet.freqBins == 0)
            self.re = re
            self.im = im
        }
    }

    /// The network's inputs for `frames` frames.
    public struct Features: Sendable {
        public var frames: Int
        /// ERB band energies, normalised: `[frames][32]`.
        public var erb: [Float]
        /// The lowest 96 bins, unit-normalised, channel-major as Core ML
        /// wants them: `[2 (re, im)][frames][96]`.
        public var spec: [Float]
    }

    /// The network's outputs for `frames` frames.
    public struct ModelOutput: Sendable {
        /// ERB band gains, `[frames][32]`.
        public var mask: [Float]
        /// Deep filter taps, `[5][frames][96][2 (re, im)]`.
        public var coefs: [Float]

        public init(mask: [Float], coefs: [Float]) {
            self.mask = mask
            self.coefs = coefs
        }
    }

    // MARK: STFT

    /// libdf's streaming analysis: each frame is the last 960 samples once
    /// another 480 have arrived (starting from 480 zeros), windowed, with a
    /// 1/960-scaled DFT.
    public static func analysis(_ samples: [Float]) -> Spectrogram {
        let frames = samples.count / hopSize
        var re = [Float](repeating: 0, count: frames * freqBins)
        var im = re
        let fft = FFT(count: fftSize)
        var bufRe = [Double](repeating: 0, count: fftSize)
        var bufIm = bufRe
        let scale = 1 / Double(fftSize)
        for t in 0..<frames {
            for n in 0..<fftSize {
                let i = t * hopSize + n - (fftSize - hopSize)
                bufRe[n] = i >= 0 ? Double(samples[i]) * Double(window[n]) : 0
                bufIm[n] = 0
            }
            fft.transform(re: &bufRe, im: &bufIm)
            let base = t * freqBins
            for f in 0..<freqBins {
                re[base + f] = Float(bufRe[f] * scale)
                im[base + f] = Float(bufIm[f] * scale)
            }
        }
        return Spectrogram(re: re, im: im)
    }

    /// The inverse of `analysis`, overlap-added: `frames × 480` samples,
    /// delayed by 480 against the analysis input.
    public static func synthesis(_ spec: Spectrogram) -> [Float] {
        let frames = spec.frames
        var out = [Float](repeating: 0, count: frames * hopSize + fftSize)
        let fft = FFT(count: fftSize)
        var bufRe = [Double](repeating: 0, count: fftSize)
        var bufIm = bufRe
        for t in 0..<frames {
            let base = t * freqBins
            for f in 0..<freqBins {
                bufRe[f] = Double(spec.re[base + f])
                bufIm[f] = Double(spec.im[base + f])
            }
            for f in 1..<(fftSize / 2) {
                bufRe[fftSize - f] = bufRe[f]
                bufIm[fftSize - f] = -bufIm[f]
            }
            // The DC and Nyquist bins of a real signal have no imaginary part.
            bufIm[0] = 0
            bufIm[fftSize / 2] = 0
            fft.transform(re: &bufRe, im: &bufIm, inverse: true)
            for n in 0..<fftSize {
                out[t * hopSize + n] += Float(bufRe[n]) * window[n]
            }
        }
        // Each output hop is complete once the next frame has been added.
        return Array(out[0..<(frames * hopSize)])
    }

    // MARK: Features

    public static func features(_ spec: Spectrogram) -> Features {
        let frames = spec.frames
        var erb = [Float](repeating: 0, count: frames * erbBands)
        var meanState: [Float] = (0..<erbBands).map { -60 - 30 * Float($0) / Float(erbBands - 1) }
        var low = [Float](repeating: 0, count: 2 * frames * dfBins)
        var unitState: [Float] = (0..<dfBins).map { 0.001 - 0.0009 * Float($0) / Float(dfBins - 1) }
        let a = normAlpha
        for t in 0..<frames {
            let base = t * freqBins
            var bin = 0
            for (b, width) in erbWidths.enumerated() {
                var power: Float = 0
                for f in bin..<(bin + width) {
                    let r = spec.re[base + f], i = spec.im[base + f]
                    power += r * r + i * i
                }
                bin += width
                let db = 10 * log10(power / Float(width) + 1e-10)
                meanState[b] = db * (1 - a) + meanState[b] * a
                erb[t * erbBands + b] = (db - meanState[b]) / 40
            }
            for f in 0..<dfBins {
                let r = spec.re[base + f], i = spec.im[base + f]
                unitState[f] = (r * r + i * i).squareRoot() * (1 - a) + unitState[f] * a
                let norm = unitState[f].squareRoot()
                low[t * dfBins + f] = r / norm
                low[(frames + t) * dfBins + f] = i / norm
            }
        }
        return Features(frames: frames, erb: erb, spec: low)
    }

    /// Frames `range` of `features`, for running the network in chunks.
    static func slice(_ features: Features, _ range: Range<Int>) -> Features {
        let n = range.count
        let erb = Array(features.erb[(range.lowerBound * erbBands)..<(range.upperBound * erbBands)])
        var spec = [Float](repeating: 0, count: 2 * n * dfBins)
        for c in 0..<2 {
            let from = (c * features.frames + range.lowerBound) * dfBins
            spec.replaceSubrange((c * n * dfBins)..<((c + 1) * n * dfBins), with: features.spec[from..<(from + n * dfBins)])
        }
        return Features(frames: n, erb: erb, spec: spec)
    }

    // MARK: Applying the network's output

    /// The enhanced spectrum: ERB gains on every bin, then the deep filter
    /// (applied to the unmasked input) replacing the lowest 96 bins.
    ///
    /// `attenuationLimitDB` keeps that much of the original underneath, as
    /// libdf's `--atten-lim` does: a 12 dB limit removes at most 12 dB of
    /// noise. Infinity removes as much as the network can.
    public static func apply(_ output: ModelOutput, to spec: Spectrogram, attenuationLimitDB: Double = .infinity) -> Spectrogram {
        let frames = spec.frames
        precondition(output.mask.count == frames * erbBands && output.coefs.count == dfOrder * frames * dfBins * 2)
        var out = spec
        for t in 0..<frames {
            let base = t * freqBins
            var bin = 0
            for (b, width) in erbWidths.enumerated() {
                let g = output.mask[t * erbBands + b]
                for f in bin..<(bin + width) where f >= dfBins {
                    out.re[base + f] *= g
                    out.im[base + f] *= g
                }
                bin += width
            }
            let padBefore = dfOrder - 1 - dfLookahead
            for f in 0..<dfBins {
                var sr: Float = 0, si: Float = 0
                for n in 0..<dfOrder {
                    let source = t + n - padBefore
                    guard source >= 0, source < frames else { continue }
                    let c = ((n * frames + t) * dfBins + f) * 2
                    let cr = output.coefs[c], ci = output.coefs[c + 1]
                    let xr = spec.re[source * freqBins + f], xi = spec.im[source * freqBins + f]
                    sr += xr * cr - xi * ci
                    si += xr * ci + xi * cr
                }
                out.re[base + f] = sr
                out.im[base + f] = si
            }
        }
        if attenuationLimitDB.isFinite {
            let lim = Float(pow(10, -abs(attenuationLimitDB) / 20))
            for i in out.re.indices {
                out.re[i] = out.re[i] * (1 - lim) + spec.re[i] * lim
                out.im[i] = out.im[i] * (1 - lim) + spec.im[i] * lim
            }
        }
        return out
    }

    // MARK: Whole files

    /// The longest stretch the network is run on at once, in frames (10 s).
    /// Core ML takes up to 6000, but its time grows with the square of the
    /// length: a minute of audio took 17 s in 30 s chunks and takes 4 s in
    /// these, with the difference 29 dB below the voice.
    static let chunkFrames = 1_000
    /// Frames shared by neighbouring chunks. The first half of the overlap
    /// lets the network settle; the second half cross-fades.
    static let overlapFrames = 200

    /// Removes noise from 48 kHz audio. The result is the same length as
    /// `samples` and time-aligned with it.
    public static func enhance(
        _ samples: [Float],
        attenuationLimitDB: Double = .infinity,
        model: @Sendable (Features) throws -> ModelOutput
    ) throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        // Pad by one FFT so the last samples get frames of their own.
        let padded = samples + [Float](repeating: 0, count: fftSize)
        let spec = analysis(padded)
        let output = try runChunked(features(spec), model: model)
        let enhanced = synthesis(apply(output, to: spec, attenuationLimitDB: attenuationLimitDB))
        let delay = fftSize - hopSize
        return Array(enhanced[delay..<(delay + samples.count)])
    }

    /// Runs the network over all frames in overlapping chunks and stitches
    /// the outputs. Mask and taps act linearly on the spectrum, so blending
    /// them is the same as blending the enhanced spectra.
    static func runChunked(_ features: Features, model: @Sendable (Features) throws -> ModelOutput) throws -> ModelOutput {
        let frames = features.frames
        if frames <= chunkFrames {
            let out = try model(features)
            try check(out, frames: frames)
            return out
        }
        var mask = [Float](repeating: 0, count: frames * erbBands)
        var coefs = [Float](repeating: 0, count: dfOrder * frames * dfBins * 2)
        let advance = chunkFrames - overlapFrames
        let starts = Array(stride(from: 0, to: max(1, frames - overlapFrames), by: advance))
        // The chunks don't depend on each other, so they run side by side.
        let results = Mutex([Result<ModelOutput, any Error>?](repeating: nil, count: starts.count))
        DispatchQueue.concurrentPerform(iterations: starts.count) { i in
            let result = Result { try model(slice(features, starts[i]..<min(starts[i] + chunkFrames, frames))) }
            results.withLock { $0[i] = result }
        }
        let outputs = try results.withLock { try $0.map { try $0!.get() } }
        var previousEnd = 0
        for (start, out) in zip(starts, outputs) {
            let end = min(start + chunkFrames, frames)
            try check(out, frames: end - start)
            let fadeStart = start + overlapFrames / 2
            for t in start..<end {
                // Weight of this chunk: 0 through the settling half of the
                // overlap, rising to 1 across its second half.
                let w: Float
                if start == 0 || t >= previousEnd { w = 1 }
                else if t < fadeStart { w = 0 }
                else { w = Float(t - fadeStart + 1) / Float(previousEnd - fadeStart + 1) }
                let local = t - start
                for b in 0..<erbBands {
                    let i = t * erbBands + b
                    mask[i] = mask[i] * (1 - w) + out.mask[local * erbBands + b] * w
                }
                for n in 0..<dfOrder {
                    let to = (n * frames + t) * dfBins * 2
                    let from = (n * (end - start) + local) * dfBins * 2
                    for j in 0..<(dfBins * 2) {
                        coefs[to + j] = coefs[to + j] * (1 - w) + out.coefs[from + j] * w
                    }
                }
            }
            previousEnd = end
        }
        return ModelOutput(mask: mask, coefs: coefs)
    }

    public enum ModelError: Error {
        case wrongOutputSize
    }

    private static func check(_ out: ModelOutput, frames: Int) throws {
        guard out.mask.count == frames * erbBands, out.coefs.count == dfOrder * frames * dfBins * 2 else {
            throw ModelError.wrongOutputSize
        }
    }
}
