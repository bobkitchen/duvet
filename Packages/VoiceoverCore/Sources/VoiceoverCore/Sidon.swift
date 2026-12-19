import Foundation

/// Sidon speech restoration ("Studio" style): everything except running the
/// two networks. The networks read w2v-BERT 2.0 features of 16 kHz audio and
/// write 48 kHz audio; the app runs them with Core ML and passes them in as
/// a `Model`.
///
/// Sidon regenerates the voice, so its phase has nothing to do with the
/// input's above a few hundred hertz. Adding the two waveforms would sound
/// like two voices; `blend` mixes their spectra instead and keeps Sidon's
/// phase, so there's only ever one voice.
public enum Sidon {
    public static let inputRate = 16_000.0
    public static let outputRate = 48_000.0
    /// Feature frames per network run (about 10 s); the Core ML models are
    /// fixed at this length.
    public static let framesPerRun = 499
    public static let featureSize = 160
    /// 48 kHz output samples per feature frame (20 ms).
    public static let samplesPerFrame = 960
    /// Output samples per network run.
    public static let outputPerRun = 479_014
    /// Frames shared by neighbouring runs, so each has context at the seam.
    static let overlapFrames = 50
    /// The crossfade at a seam, in frames (80 ms). Two runs regenerate the
    /// voice slightly differently, so a long crossfade would sound like two
    /// voices; a short one at the quietest point of the overlap is unheard.
    static let crossfadeFrames = 4
    /// Sidon's output, with the reference's 10 ms of padding in front, comes
    /// out 7 ms late; it's moved back so it lines up with the input.
    static let outputDelay = 336

    /// Runs the predictor and vocoder on `framesPerRun × featureSize`
    /// features (row-major) and returns `outputPerRun` samples at 48 kHz.
    public typealias Model = @Sendable ([Float]) throws -> [Float]

    public enum ModelError: Error {
        case wrongOutputSize(Int)
    }

    // MARK: Restoring

    /// Restores 48 kHz `samples` and returns the same number of samples,
    /// lined up with and level-matched to the input. Takes shorter than a
    /// tenth of a second come back unchanged.
    public static func restore(_ samples: [Float], model: Model) throws -> [Float] {
        let n = samples.count
        guard n >= Int(outputRate / 10) else { return samples }

        // Sidon's own demo peak-normalises to 0.9 first.
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        guard peak > 0 else { return samples }
        let normalised = samples.map { $0 * (0.9 / peak) }

        var x16 = downsampleBy3(normalised)
        // Like the reference: 10 ms of silence either side, so the first
        // and last frames are centred on real audio.
        x16 = [Float](repeating: 0, count: 160) + x16 + [Float](repeating: 0, count: 160)
        let (values, frames) = features(x16)
        guard frames > 0 else { return samples }

        let starts = runStarts(frames: frames)
        let cuts = seams(starts: starts, frames: frames, energy: frameEnergy(samples, frames: frames))
        let total = frames * samplesPerFrame + outputDelay
        var out = [Float](repeating: 0, count: max(total, n + outputDelay))
        let fade = crossfadeFrames * samplesPerFrame

        for (k, start) in starts.enumerated() {
            let input = runInput(values, frames: frames, start: start)
            let audio = try model(input)
            guard audio.count == outputPerRun else { throw ModelError.wrongOutputSize(audio.count) }

            // This run owns the output between the seam before it and the
            // seam after it, fading across each seam.
            let from = k == 0 ? 0 : cuts[k - 1] * samplesPerFrame - fade / 2
            let to = k == starts.count - 1 ? out.count : cuts[k] * samplesPerFrame + fade / 2
            let offset = start * samplesPerFrame
            for j in max(from, offset)..<min(to, offset + outputPerRun, out.count) {
                var w: Float = 1
                if k > 0 { w = rampUp(Float(j - from) / Float(fade)) }
                if k < starts.count - 1 { w = min(w, rampUp(Float(to - j) / Float(fade))) }
                out[j] += audio[j - offset] * w
            }
        }

        var restored = Array(out[outputDelay..<min(outputDelay + n, out.count)])
        if restored.count < n { restored += [Float](repeating: 0, count: n - restored.count) }

        // Back to the input's level (Sidon has its own idea of loudness).
        let inRMS = rms(samples), outRMS = rms(restored)
        if outRMS > 0 {
            let g = inRMS / outRMS
            for i in restored.indices { restored[i] *= g }
        }
        return restored
    }

    /// One run's features. A take shorter than a run is padded with its own
    /// frames mirrored back and forth, which upsets the network much less
    /// than silence would.
    static func runInput(_ values: [Float], frames: Int, start: Int) -> [Float] {
        var input = [Float](repeating: 0, count: framesPerRun * featureSize)
        for t in 0..<framesPerRun {
            var src = start + t
            if src >= frames {
                // Mirror: frames-1, frames-2, ... 0, 1, ...
                let period = max(2 * frames - 2, 1)
                let m = (src - (frames - 1)) % period
                src = m < frames ? frames - 1 - m : m - (frames - 1)
                if frames == 1 { src = 0 }
            }
            let s = src * featureSize
            input.replaceSubrange(t * featureSize..<(t + 1) * featureSize, with: values[s..<s + featureSize])
        }
        return input
    }

    /// The input's energy in each 20 ms output frame.
    static func frameEnergy(_ samples: [Float], frames: Int) -> [Double] {
        (0..<frames).map { t in
            let lo = min(t * samplesPerFrame, samples.count)
            let hi = min(lo + samplesPerFrame, samples.count)
            var e = 0.0
            for i in lo..<hi { e += Double(samples[i]) * Double(samples[i]) }
            return e
        }
    }

    /// For each pair of neighbouring runs, the frame to cut over at: the
    /// quietest stretch of the overlap, keeping 10 frames clear of either
    /// run's edge.
    static func seams(starts: [Int], frames: Int, energy: [Double]) -> [Int] {
        guard starts.count > 1 else { return [] }
        return (0..<(starts.count - 1)).map { k in
            let lo = starts[k + 1] + 10
            let hi = min(starts[k] + framesPerRun, frames) - 10
            guard lo < hi else { return (starts[k + 1] + starts[k] + framesPerRun) / 2 }
            var best = lo, bestEnergy = Double.infinity
            for c in lo...hi {
                var e = 0.0
                for t in max(0, c - crossfadeFrames / 2)..<min(frames, c + crossfadeFrames / 2) { e += energy[t] }
                if e < bestEnergy { bestEnergy = e; best = c }
            }
            return best
        }
    }

    /// Where each network run starts, in frames. Runs overlap by
    /// `overlapFrames`; the last one is moved back to end with the take, so
    /// only takes shorter than one run are padded.
    static func runStarts(frames: Int) -> [Int] {
        guard frames > framesPerRun else { return [0] }
        let hop = framesPerRun - overlapFrames
        var starts: [Int] = []
        var s = 0
        while s + framesPerRun < frames {
            starts.append(s)
            s += hop
        }
        starts.append(frames - framesPerRun)
        return starts
    }

    static func rampUp(_ t: Float) -> Float {
        let c = min(max(t, 0), 1)
        return 0.5 - 0.5 * cos(.pi * c)
    }

    static func rms(_ x: [Float]) -> Float {
        guard !x.isEmpty else { return 0 }
        var sum = 0.0
        for v in x { sum += Double(v) * Double(v) }
        return Float((sum / Double(x.count)).squareRoot())
    }

    // MARK: Blending

    /// Mixes `wet` (Sidon's output) into `dry` by `mix` (0 = all dry, 1 = all
    /// wet), in the spectrum: magnitudes are mixed geometrically and the phase
    /// is the wet signal's. Both must be the same length.
    public static func blend(dry: [Float], wet: [Float], mix: Double) -> [Float] {
        precondition(dry.count == wet.count, "blend needs equal lengths")
        let m = min(max(mix, 0), 1)
        if m <= 0 { return dry }
        if m >= 1 { return wet }

        let size = 1024, hop = 256
        let window: [Double] = (0..<size).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(size)) }
        let n = dry.count
        let frames = (n + size) / hop + 1
        let padded = frames * hop + size
        var out = [Double](repeating: 0, count: padded)
        var norm = [Double](repeating: 0, count: padded)
        let fft = FFT(count: size)
        var dRe = [Double](repeating: 0, count: size), dIm = dRe
        var wRe = dRe, wIm = dRe

        for f in 0..<frames {
            let start = f * hop - size // so the first frame overlaps sample 0
            for k in 0..<size {
                let i = start + k
                let inRange = i >= 0 && i < n
                dRe[k] = inRange ? Double(dry[i]) * window[k] : 0
                wRe[k] = inRange ? Double(wet[i]) * window[k] : 0
                dIm[k] = 0
                wIm[k] = 0
            }
            fft.transform(re: &dRe, im: &dIm)
            fft.transform(re: &wRe, im: &wIm)
            for k in 0..<size {
                let dMag = (dRe[k] * dRe[k] + dIm[k] * dIm[k]).squareRoot()
                let wMag = (wRe[k] * wRe[k] + wIm[k] * wIm[k]).squareRoot()
                let mag = pow(max(wMag, 1e-12), m) * pow(max(dMag, 1e-12), 1 - m)
                if wMag > 1e-9 {
                    wRe[k] *= mag / wMag
                    wIm[k] *= mag / wMag
                } else if dMag > 1e-9 {
                    wRe[k] = dRe[k] * mag / dMag
                    wIm[k] = dIm[k] * mag / dMag
                } else {
                    wRe[k] = 0
                    wIm[k] = 0
                }
            }
            fft.transform(re: &wRe, im: &wIm, inverse: true)
            for k in 0..<size {
                let j = f * hop + k
                out[j] += wRe[k] / Double(size) * window[k]
                norm[j] += window[k] * window[k]
            }
        }
        var result = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let j = i + size
            result[i] = norm[j] > 1e-9 ? Float(out[j] / norm[j]) : 0
        }
        return result
    }

    // MARK: Resampling

    /// 48 kHz → 16 kHz exactly as torchaudio's default `resample` does it
    /// (Hann-windowed sinc, 6 zero crossings, cutoff at 0.99 × 8 kHz), since
    /// that's how Sidon's training audio was made. Linear phase, no delay.
    public static func downsampleBy3(_ x: [Float]) -> [Float] {
        let taps = resampleKernel
        let width = (taps.count - 3) / 2
        let outCount = (x.count + 2) / 3
        var y = [Float](repeating: 0, count: outCount)
        x.withUnsafeBufferPointer { xs in
            for o in 0..<outCount {
                var acc: Float = 0
                for k in 0..<taps.count {
                    let i = 3 * o - width + k
                    if i >= 0 && i < xs.count { acc += xs[i] * taps[k] }
                }
                y[o] = acc
            }
        }
        return y
    }

    /// torchaudio's `_get_sinc_resample_kernel` for 3 → 1, rolloff 0.99,
    /// lowpass_filter_width 6: 2 × 19 + 3 taps.
    static let resampleKernel: [Float] = {
        let orig = 3.0, base = 0.99, zeroCrossings = 6.0
        let width = Int((zeroCrossings * orig / base).rounded(.up)) // 19
        return (0..<(2 * width + 3)).map { k in
            var t = Double(k - width) / orig * base
            t = min(max(t, -zeroCrossings), zeroCrossings)
            let window = pow(cos(t * .pi / zeroCrossings / 2), 2)
            let x = t * .pi
            let sinc = x == 0 ? 1 : sin(x) / x
            return Float(sinc * window * base / orig)
        }
    }()

    // MARK: Features

    /// w2v-BERT 2.0 (SeamlessM4T) input features of 16 kHz audio: 80 Kaldi
    /// log-mel bands every 10 ms, each band normalised to zero mean and unit
    /// variance over the clip, then pairs of frames side by side. Returns the
    /// values row-major and the number of rows.
    public static func features(_ x: [Float]) -> (values: [Float], frames: Int) {
        let frameLength = 400, hop = 160, fftSize = 512, bands = 80
        guard x.count >= frameLength else { return ([], 0) }
        let count = 1 + (x.count - frameLength) / hop
        let window = povey
        let filters = melFilters
        let fft = FFT(count: fftSize)
        var re = [Double](repeating: 0, count: fftSize)
        var im = re
        var power = [Double](repeating: 0, count: fftSize / 2 + 1)
        var logMel = [Double](repeating: 0, count: count * bands)

        for t in 0..<count {
            let start = t * hop
            var mean = 0.0
            for k in 0..<frameLength {
                re[k] = Double(x[start + k]) * 32_768
                mean += re[k]
            }
            mean /= Double(frameLength)
            for k in 0..<frameLength { re[k] -= mean }
            for k in stride(from: frameLength - 1, through: 1, by: -1) { re[k] -= 0.97 * re[k - 1] }
            re[0] *= 1 - 0.97
            for k in 0..<frameLength { re[k] *= window[k] }
            for k in frameLength..<fftSize { re[k] = 0 }
            for k in 0..<fftSize { im[k] = 0 }
            fft.transform(re: &re, im: &im)
            for k in 0...fftSize / 2 { power[k] = re[k] * re[k] + im[k] * im[k] }
            for b in 0..<bands {
                var e = 0.0
                for (k, w) in filters[b] { e += power[k] * w }
                logMel[t * bands + b] = log(max(e, 1.192092955078125e-07))
            }
        }

        // Per-band mean and (n - 1) variance, as the reference does.
        for b in 0..<bands {
            var mean = 0.0
            for t in 0..<count { mean += logMel[t * bands + b] }
            mean /= Double(count)
            var v = 0.0
            for t in 0..<count {
                let d = logMel[t * bands + b] - mean
                v += d * d
            }
            v /= Double(max(count - 1, 1))
            let scale = 1 / (v + 1e-7).squareRoot()
            for t in 0..<count { logMel[t * bands + b] = (logMel[t * bands + b] - mean) * scale }
        }

        // An odd frame count gets a zero frame, then pairs go side by side.
        let paired = (count + 1) / 2
        var values = [Float](repeating: 0, count: paired * featureSize)
        for t in 0..<count {
            let row = t / 2, half = t % 2
            for b in 0..<bands {
                values[row * featureSize + half * bands + b] = Float(logMel[t * bands + b])
            }
        }
        return (values, paired)
    }

    /// The Povey window: a Hann window to the power 0.85 (symmetric).
    static let povey: [Double] = (0..<400).map { n in
        pow(0.5 - 0.5 * cos(2 * .pi * Double(n) / 399), 0.85)
    }

    /// 80 triangular filters on the Kaldi mel scale from 20 Hz to 8 kHz,
    /// triangular in mel, over the 512-point FFT's bins; each as
    /// (bin, weight) pairs with non-zero weight. Bin 256 gets no weight.
    static let melFilters: [[(Int, Double)]] = {
        func mel(_ hz: Double) -> Double { 1127 * log(1 + hz / 700) }
        let bands = 80
        let lo = mel(20), hi = mel(8_000)
        let edges = (0..<(bands + 2)).map { lo + (hi - lo) * Double($0) / Double(bands + 1) }
        let binMel = (0..<256).map { mel(31.25 * Double($0)) }
        return (0..<bands).map { b in
            var row: [(Int, Double)] = []
            for k in 0..<256 {
                let down = (binMel[k] - edges[b]) / (edges[b + 1] - edges[b])
                let up = (edges[b + 2] - binMel[k]) / (edges[b + 2] - edges[b + 1])
                let w = max(0, min(down, up))
                if w > 0 { row.append((k, w)) }
            }
            return row
        }
    }()
}
