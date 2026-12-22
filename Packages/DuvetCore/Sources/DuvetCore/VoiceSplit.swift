import Foundation

/// Splits a recording into voice, room echo and background noise, so each
/// can be turned up or down on its own (the Clean style's faders).
///
/// Two denoisers run on the same audio: DeepFilterNet, which removes noise
/// but keeps most of the echo, and RE-USE, which removes both. In one shared
/// spectrum (DeepFilterNet's), for every time and frequency:
/// - voice is the share RE-USE keeps;
/// - echo is the share DeepFilterNet keeps beyond that;
/// - noise is the rest.
///
/// The shares are smoothed so the result doesn't warble. They always add up
/// to 1, so the three parts sum back to the original exactly, and moving a
/// fader only re-weights the kept spectrum: no model runs again.
public enum VoiceSplit {
    public enum Part: String, CaseIterable, Codable, Sendable {
        case voice, echo, noise
    }

    /// The voice and echo shares, frame-major on DeepFilterNet's grid
    /// (bin `f` of frame `t` at `t * freqBins + f`). Noise is
    /// `1 − voice − echo`. Every value is within 0…1, and voice + echo ≤ 1.
    public struct Masks: Sendable, Equatable {
        public var voice: [Float]
        public var echo: [Float]
        public var frames: Int { voice.count / DeepFilterNet.freqBins }

        public init(voice: [Float], echo: [Float]) {
            precondition(voice.count == echo.count && voice.count % DeepFilterNet.freqBins == 0)
            self.voice = voice
            self.echo = echo
        }

        public func noise(_ i: Int) -> Float { max(0, 1 - voice[i] - echo[i]) }
    }

    /// A recording's spectrum and masks, kept so a fader move only re-mixes.
    public struct Analysis: Sendable {
        /// Samples in the recording.
        public let count: Int
        public let spectrum: DeepFilterNet.Spectrogram
        public let masks: Masks

        public init(count: Int, spectrum: DeepFilterNet.Spectrogram, masks: Masks) {
            precondition(spectrum.re.count == masks.voice.count)
            self.count = count
            self.spectrum = spectrum
            self.masks = masks
        }
    }

    /// Linear gains for the three parts.
    public struct Gains: Sendable, Equatable {
        public var voice: Float
        public var echo: Float
        public var noise: Float

        public init(voice: Float, echo: Float, noise: Float) {
            self.voice = voice
            self.echo = echo
            self.noise = noise
        }

        public static let unity = Gains(voice: 1, echo: 1, noise: 1)

        public static func only(_ part: Part) -> Gains {
            Gains(voice: part == .voice ? 1 : 0, echo: part == .echo ? 1 : 0, noise: part == .noise ? 1 : 0)
        }
    }

    /// How far the masks are averaged: ±2 frames (about ±20 ms) and ±2 bins
    /// (about ±100 Hz).
    static let timeRadius = 2
    static let binRadius = 2

    /// Splits `original`, given what DeepFilterNet (`noiseRemoved`) and
    /// RE-USE (`voiceOnly`) made of it. All three must be the same length
    /// and time-aligned.
    public static func analyze(original: [Float], noiseRemoved: [Float], voiceOnly: [Float]) -> Analysis {
        precondition(original.count == noiseRemoved.count && original.count == voiceOnly.count)
        let x = spectrum(original)
        let masks = Self.masks(original: x, noiseRemoved: spectrum(noiseRemoved), voiceOnly: spectrum(voiceOnly))
        return Analysis(count: original.count, spectrum: x, masks: masks)
    }

    /// The smoothed masks from the three spectra.
    public static func masks(
        original x: DeepFilterNet.Spectrogram,
        noiseRemoved d: DeepFilterNet.Spectrogram,
        voiceOnly r: DeepFilterNet.Spectrogram
    ) -> Masks {
        let n = x.re.count
        precondition(d.re.count == n && r.re.count == n)
        var voice = [Float](repeating: 1, count: n)
        var echo = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let mx = (x.re[i] * x.re[i] + x.im[i] * x.im[i]).squareRoot()
            // Digital silence: nothing to split, so leave it with the voice.
            guard mx > 1e-12 else { continue }
            let kept = min(1, (r.re[i] * r.re[i] + r.im[i] * r.im[i]).squareRoot() / mx)
            let keptWithEcho = min(1, (d.re[i] * d.re[i] + d.im[i] * d.im[i]).squareRoot() / mx)
            voice[i] = kept
            echo[i] = max(0, keptWithEcho - kept)
        }
        let frames = n / DeepFilterNet.freqBins
        // Averaging with positive weights that sum to 1 keeps each mask in
        // 0…1 and voice + echo ≤ 1, so noise stays in 0…1 as well.
        return Masks(voice: smooth(voice, frames: frames), echo: smooth(echo, frames: frames))
    }

    /// `analysis`'s recording with each part scaled by its gain.
    public static func mix(_ analysis: Analysis, gains: Gains) -> [Float] {
        mix(spectrum: analysis.spectrum, masks: analysis.masks, gains: gains, count: analysis.count)
    }

    /// One part on its own.
    public static func part(_ part: Part, of analysis: Analysis) -> [Float] {
        mix(analysis, gains: .only(part))
    }

    /// The masks applied to another recording of the same length, such as
    /// the take before the chain's gain and high-pass: its voice, echo and
    /// noise, which sum back to it exactly.
    public static func parts(of samples: [Float], masks: Masks) -> (voice: [Float], echo: [Float], noise: [Float]) {
        let x = spectrum(samples)
        precondition(x.re.count == masks.voice.count, "the masks are for a recording of another length")
        func one(_ part: Part) -> [Float] { mix(spectrum: x, masks: masks, gains: .only(part), count: samples.count) }
        return (one(.voice), one(.echo), one(.noise))
    }

    // MARK: Spectrum

    /// Frames handled by one task when spreading work over the cores.
    static let framesPerTask = 512

    /// The spectrum on DeepFilterNet's grid, padded so the last samples get
    /// frames of their own. The same as `DeepFilterNet.analysis` of the
    /// padded samples, computed on all cores.
    public static func spectrum(_ samples: [Float]) -> DeepFilterNet.Spectrogram {
        let fftSize = DeepFilterNet.fftSize, hop = DeepFilterNet.hopSize, bins = DeepFilterNet.freqBins
        let padded = samples + [Float](repeating: 0, count: fftSize)
        let frames = padded.count / hop
        var re = [Float](repeating: 0, count: frames * bins)
        var im = re
        let window = DeepFilterNet.window
        let scale = 1 / Double(fftSize)
        let tasks = (frames + framesPerTask - 1) / framesPerTask
        padded.withUnsafeBufferPointer { input in
            re.withUnsafeMutableBufferPointer { reOut in
                im.withUnsafeMutableBufferPointer { imOut in
                    let input = SendableConstPointer(input.baseAddress!)
                    let reOut = SendablePointer(reOut.baseAddress!), imOut = SendablePointer(imOut.baseAddress!)
                    DispatchQueue.concurrentPerform(iterations: tasks) { task in
                        let fft = FFT(count: fftSize)
                        var bufRe = [Double](repeating: 0, count: fftSize)
                        var bufIm = bufRe
                        for t in (task * framesPerTask)..<min(frames, (task + 1) * framesPerTask) {
                            for n in 0..<fftSize {
                                let i = t * hop + n - (fftSize - hop)
                                bufRe[n] = i >= 0 ? Double(input[i]) * Double(window[n]) : 0
                                bufIm[n] = 0
                            }
                            fft.transform(re: &bufRe, im: &bufIm)
                            for f in 0..<bins {
                                reOut[t * bins + f] = Float(bufRe[f] * scale)
                                imOut[t * bins + f] = Float(bufIm[f] * scale)
                            }
                        }
                    }
                }
            }
        }
        return DeepFilterNet.Spectrogram(re: re, im: im)
    }

    /// The masked spectrum turned back into `count` samples, aligned with
    /// the input of `spectrum`: `DeepFilterNet.synthesis` with the gains
    /// applied on the way, computed on all cores.
    static func mix(spectrum x: DeepFilterNet.Spectrogram, masks: Masks, gains: Gains, count: Int) -> [Float] {
        let fftSize = DeepFilterNet.fftSize, hop = DeepFilterNet.hopSize, bins = DeepFilterNet.freqBins
        let frames = x.frames
        let tasks = (frames + framesPerTask - 1) / framesPerTask
        let window = DeepFilterNet.window
        // Each task overlap-adds its frames into its own stretch; the
        // stretches overlap by one FFT and are summed after.
        let stretch = framesPerTask * hop + fftSize
        var partial = [Float](repeating: 0, count: tasks * stretch)
        partial.withUnsafeMutableBufferPointer { buffer in
            let out = SendablePointer(buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: tasks) { task in
                let fft = FFT(count: fftSize)
                var bufRe = [Double](repeating: 0, count: fftSize)
                var bufIm = bufRe
                let first = task * framesPerTask
                for t in first..<min(frames, first + framesPerTask) {
                    let base = t * bins
                    for f in 0..<bins {
                        let v = masks.voice[base + f], e = masks.echo[base + f]
                        let g = gains.voice * v + gains.echo * e + gains.noise * max(0, 1 - v - e)
                        bufRe[f] = Double(x.re[base + f] * g)
                        bufIm[f] = Double(x.im[base + f] * g)
                    }
                    for f in 1..<(fftSize / 2) {
                        bufRe[fftSize - f] = bufRe[f]
                        bufIm[fftSize - f] = -bufIm[f]
                    }
                    bufIm[0] = 0
                    bufIm[fftSize / 2] = 0
                    fft.transform(re: &bufRe, im: &bufIm, inverse: true)
                    let offset = task * stretch + (t - first) * hop
                    for n in 0..<fftSize {
                        out[offset + n] += Float(bufRe[n]) * window[n]
                    }
                }
            }
        }
        let delay = fftSize - hop
        var result = [Float](repeating: 0, count: count)
        for task in 0..<tasks {
            let start = task * framesPerTask * hop - delay
            for n in 0..<stretch {
                let i = start + n
                if i >= 0 && i < count { result[i] += partial[task * stretch + n] }
            }
        }
        return result
    }

    /// A box average over ±`timeRadius` frames and ±`binRadius` bins,
    /// over the neighbours that exist at the edges.
    static func smooth(_ m: [Float], frames: Int) -> [Float] {
        let bins = DeepFilterNet.freqBins
        var across = [Float](repeating: 0, count: m.count)
        for t in 0..<frames {
            let base = t * bins
            for f in 0..<bins {
                let lo = max(0, f - binRadius), hi = min(bins - 1, f + binRadius)
                var sum: Float = 0
                for k in lo...hi { sum += m[base + k] }
                across[base + f] = sum / Float(hi - lo + 1)
            }
        }
        var out = [Float](repeating: 0, count: m.count)
        for t in 0..<frames {
            let lo = max(0, t - timeRadius), hi = min(frames - 1, t + timeRadius)
            let scale = 1 / Float(hi - lo + 1)
            for f in 0..<bins {
                var sum: Float = 0
                for s in lo...hi { sum += across[s * bins + f] }
                out[t * bins + f] = min(1, max(0, sum * scale))
            }
        }
        return out
    }
}
