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
/// fader only re-weights the recording's spectrum: no model runs again.
public enum VoiceSplit {
    public enum Part: String, CaseIterable, Codable, Sendable {
        case voice, echo, noise
    }

    /// The voice and echo shares, frame-major on DeepFilterNet's grid
    /// (bin `f` of frame `t` at `t * freqBins + f`). Noise is
    /// `1 − voice − echo`. Every value is within 0…1, and voice + echo ≤ 1.
    ///
    /// Kept in 16 bits each (finer than can be heard: −100 dB), as an hour
    /// has 170 million of them.
    public struct Masks: Sendable, Equatable {
        let voiceShares: [UInt16]
        let echoShares: [UInt16]
        static let whole: Float = 65_535

        public var count: Int { voiceShares.count }
        public var frames: Int { count / DeepFilterNet.freqBins }
        /// All the voice shares, unpacked: twice the size, so not to be kept.
        public var voice: [Float] { voiceShares.map { Float($0) / Self.whole } }
        /// All the echo shares, unpacked.
        public var echo: [Float] { echoShares.map { Float($0) / Self.whole } }

        public init(voice: [Float], echo: [Float]) {
            precondition(voice.count == echo.count)
            let packed = zip(voice, echo).map { Self.packed(voice: $0, echo: $1) }
            self.init(voiceShares: packed.map(\.voice), echoShares: packed.map(\.echo))
        }

        init(voiceShares: [UInt16], echoShares: [UInt16]) {
            precondition(voiceShares.count == echoShares.count && voiceShares.count % DeepFilterNet.freqBins == 0)
            self.voiceShares = voiceShares
            self.echoShares = echoShares
        }

        /// Rounded so the two still add up to no more than 1.
        static func packed(voice: Float, echo: Float) -> (voice: UInt16, echo: UInt16) {
            let v = (min(1, max(0, voice)) * whole).rounded(), e = (min(1, max(0, echo)) * whole).rounded()
            return (UInt16(v), UInt16(min(e, whole - v)))
        }

        public func noise(_ i: Int) -> Float { Float(65_535 - Int(voiceShares[i]) - Int(echoShares[i])) / Self.whole }
    }

    /// A recording and its masks, kept so a fader move only re-mixes. The
    /// spectrum is worked out again as it's mixed: it would take twice the
    /// room of the recording.
    public struct Analysis: Sendable {
        public let samples: [Float]
        public let masks: Masks

        /// Samples in the recording.
        public var count: Int { samples.count }
        /// What this keeps in memory, in bytes.
        public var byteCount: Int { samples.count * 4 + masks.count * 4 }

        public init(samples: [Float], masks: Masks) {
            precondition(masks.frames == VoiceSplit.frames(for: samples.count), "the masks are for a recording of another length")
            self.samples = samples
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
    /// and time-aligned. Works through the recording in stretches, on all
    /// cores, so only the masks are ever held for all of it.
    public static func analyze(original: [Float], noiseRemoved: [Float], voiceOnly: [Float]) -> Analysis {
        precondition(original.count == noiseRemoved.count && original.count == voiceOnly.count)
        let bins = DeepFilterNet.freqBins, fftSize = DeepFilterNet.fftSize, count = original.count
        let frames = frames(for: count)
        let scale = 1 / Double(fftSize)
        var voiceShares = [UInt16](repeating: 0, count: frames * bins)
        var echoShares = voiceShares
        voiceShares.withUnsafeMutableBufferPointer { voiceOut in
            echoShares.withUnsafeMutableBufferPointer { echoOut in
                let voiceOut = SendablePointer(voiceOut.baseAddress!), echoOut = SendablePointer(echoOut.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: (frames + framesPerTask - 1) / framesPerTask) { task in
                    let first = task * framesPerTask, last = min(frames, first + framesPerTask)
                    // The smoothing looks a little either side.
                    let lo = max(0, first - timeRadius), hi = min(frames, last + timeRadius)
                    var voice = [Float](repeating: 1, count: (hi - lo) * bins)
                    var echo = [Float](repeating: 0, count: (hi - lo) * bins)
                    let fft = FFT(count: fftSize)
                    var xRe = [Double](repeating: 0, count: fftSize), xIm = xRe, rRe = xRe, rIm = xRe
                    for t in lo..<hi {
                        // Two recordings in one transform, told apart after.
                        load(original, frame: t, into: &xRe)
                        load(noiseRemoved, frame: t, into: &xIm)
                        load(voiceOnly, frame: t, into: &rRe)
                        for n in 0..<fftSize { rIm[n] = 0 }
                        fft.transform(re: &xRe, im: &xIm)
                        fft.transform(re: &rRe, im: &rIm)
                        for f in 0..<bins {
                            let g = (fftSize - f) % fftSize
                            let mx = Float(hypot(xRe[f] + xRe[g], xIm[f] - xIm[g]) / 2 * scale)
                            // Digital silence: nothing to split, so leave it with the voice.
                            guard mx > 1e-12 else { continue }
                            let md = Float(hypot(xIm[f] + xIm[g], xRe[g] - xRe[f]) / 2 * scale)
                            let mr = Float(hypot(rRe[f], rIm[f]) * scale)
                            let kept = min(1, mr / mx), keptWithEcho = min(1, md / mx)
                            voice[(t - lo) * bins + f] = kept
                            echo[(t - lo) * bins + f] = max(0, keptWithEcho - kept)
                        }
                    }
                    // Averaging with positive weights that sum to 1 keeps each
                    // mask in 0…1 and voice + echo ≤ 1, so noise is as well.
                    voice = smooth(voice, frames: hi - lo)
                    echo = smooth(echo, frames: hi - lo)
                    for i in (first * bins)..<(last * bins) {
                        let packed = Masks.packed(voice: voice[i - lo * bins], echo: echo[i - lo * bins])
                        voiceOut[i] = packed.voice
                        echoOut[i] = packed.echo
                    }
                }
            }
        }
        return Analysis(samples: original, masks: Masks(voiceShares: voiceShares, echoShares: echoShares))
    }

    /// `analysis`'s recording with each part scaled by its gain.
    public static func mix(_ analysis: Analysis, gains: Gains) -> [Float] {
        mix(analysis.samples, masks: analysis.masks, gains: gains)
    }

    /// One part on its own.
    public static func part(_ part: Part, of analysis: Analysis) -> [Float] {
        mix(analysis, gains: .only(part))
    }

    /// The masks applied to another recording of the same length, such as
    /// the take before the chain's gain and high-pass: its voice, echo and
    /// noise, which sum back to it exactly.
    public static func parts(of samples: [Float], masks: Masks) -> (voice: [Float], echo: [Float], noise: [Float]) {
        func one(_ part: Part) -> [Float] { mix(samples, masks: masks, gains: .only(part)) }
        return (one(.voice), one(.echo), one(.noise))
    }

    // MARK: Spectrum

    /// Frames handled by one task when spreading work over the cores.
    static let framesPerTask = 512

    /// Frames in the spectrum of `count` samples.
    static func frames(for count: Int) -> Int { (count + DeepFilterNet.fftSize) / DeepFilterNet.hopSize }

    /// Frame `t` of `samples`, windowed, silent past both ends.
    private static func load(_ samples: [Float], frame t: Int, into buffer: inout [Double]) {
        let fftSize = DeepFilterNet.fftSize, window = DeepFilterNet.window
        let start = t * DeepFilterNet.hopSize - (fftSize - DeepFilterNet.hopSize)
        for n in 0..<fftSize {
            let i = start + n
            buffer[n] = i >= 0 && i < samples.count ? Double(samples[i]) * Double(window[n]) : 0
        }
    }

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

    /// `samples` with the masks' parts scaled by `gains`: `spectrum`, the
    /// gains, and `DeepFilterNet.synthesis`, a frame at a time on all cores,
    /// so nothing the size of the spectrum is ever held.
    static func mix(_ samples: [Float], masks: Masks, gains: Gains) -> [Float] {
        let fftSize = DeepFilterNet.fftSize, bins = DeepFilterNet.freqBins
        precondition(masks.frames == frames(for: samples.count), "the masks are for a recording of another length")
        let scale = 1 / Double(fftSize)
        return overlapAdd(frames: masks.frames, count: samples.count) { frames, add in
            let fft = FFT(count: fftSize)
            var re = [Double](repeating: 0, count: fftSize), im = re
            var one = [Double](repeating: 0, count: bins), two = one
            func load(gainsOf t: Int, into g: inout [Double]) {
                for f in 0..<bins {
                    let v = Float(masks.voiceShares[t * bins + f]) / Masks.whole, e = Float(masks.echoShares[t * bins + f]) / Masks.whole
                    g[f] = Double(gains.voice * v + gains.echo * e + gains.noise * max(0, 1 - v - e))
                }
            }
            // Two frames in one transform: the first in the real part, the
            // next in the imaginary. Scaling each by its own gains, still
            // together, is `a·Z(f) + b·conj Z(−f)`.
            for t in stride(from: frames.lowerBound, to: frames.upperBound, by: 2) {
                let pair = t + 1 < frames.upperBound
                VoiceSplit.load(samples, frame: t, into: &re)
                load(gainsOf: t, into: &one)
                if pair {
                    VoiceSplit.load(samples, frame: t + 1, into: &im)
                    load(gainsOf: t + 1, into: &two)
                } else {
                    for n in 0..<fftSize { im[n] = 0 }
                }
                fft.transform(re: &re, im: &im)
                for f in 0..<bins {
                    let g = (fftSize - f) % fftSize
                    let a = (one[f] + two[f]) / 2 * scale, b = (one[f] - two[f]) / 2 * scale
                    let zr = re[f], zi = im[f], yr = re[g], yi = im[g]
                    re[f] = a * zr + b * yr
                    im[f] = a * zi - b * yi
                    re[g] = a * yr + b * zr
                    im[g] = a * yi - b * zi
                }
                fft.transform(re: &re, im: &im, inverse: true)
                add(t, re)
                if pair { add(t + 1, im) }
            }
        }
    }

    /// A spectrum from `spectrum` turned back into `count` samples, aligned
    /// with its input.
    static func synthesis(_ x: DeepFilterNet.Spectrogram, count: Int) -> [Float] {
        let fftSize = DeepFilterNet.fftSize, bins = DeepFilterNet.freqBins
        return overlapAdd(frames: x.frames, count: count) { frames, add in
            let fft = FFT(count: fftSize)
            var re = [Double](repeating: 0, count: fftSize), im = re
            for t in frames {
                for f in 0..<bins {
                    re[f] = Double(x.re[t * bins + f])
                    im[f] = Double(x.im[t * bins + f])
                }
                for f in 1..<(fftSize / 2) {
                    re[fftSize - f] = re[f]
                    im[fftSize - f] = -im[f]
                }
                im[0] = 0
                im[fftSize / 2] = 0
                fft.transform(re: &re, im: &im, inverse: true)
                add(t, re)
            }
        }
    }

    /// Windows and adds up frames made by `make` (given the frames to make
    /// and where to put each), a stretch of them on each core.
    private static func overlapAdd(
        frames: Int, count: Int, make: @Sendable (Range<Int>, _ add: (Int, [Double]) -> Void) -> Void
    ) -> [Float] {
        let fftSize = DeepFilterNet.fftSize, hop = DeepFilterNet.hopSize, window = DeepFilterNet.window
        let delay = fftSize - hop, stretch = framesPerTask * hop
        let tasks = (frames + framesPerTask - 1) / framesPerTask
        var result = [Float](repeating: 0, count: count)
        // Each stretch runs on into the next by less than one FFT: that end
        // is kept apart and added after, so no two cores write one sample.
        var ends = [Float](repeating: 0, count: tasks * fftSize)
        result.withUnsafeMutableBufferPointer { result in
            ends.withUnsafeMutableBufferPointer { ends in
                guard let base = result.baseAddress, let endsBase = ends.baseAddress else { return }
                let out = SendablePointer(base), endsOut = SendablePointer(endsBase)
                DispatchQueue.concurrentPerform(iterations: tasks) { task in
                    let first = task * framesPerTask
                    make(first..<min(frames, first + framesPerTask)) { t, samples in
                        let offset = (t - first) * hop, start = first * hop - delay
                        for n in 0..<fftSize {
                            let k = offset + n, value = Float(samples[n]) * window[n]
                            if k >= stretch {
                                endsOut[task * fftSize + k - stretch] += value
                            } else if start + k >= 0, start + k < count {
                                out[start + k] += value
                            }
                        }
                    }
                }
            }
        }
        for task in 0..<tasks {
            let start = (task + 1) * stretch - delay
            for n in 0..<fftSize where start + n >= 0 && start + n < count { result[start + n] += ends[task * fftSize + n] }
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
