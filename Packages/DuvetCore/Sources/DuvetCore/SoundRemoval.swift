import Foundation

/// Takes one-off sounds out of a take, after noise removal:
/// - between words, the stretch is replaced with room tone, matched in
///   level and crossfaded, so there's neither a gap nor dead silence;
/// - over words, only the voice is kept for that stretch and the rest is
///   turned down hard, in the frequencies the sound occupies.
public enum SoundRemoval {
    public enum Method: String, Codable, Sendable {
        /// Replaced with room tone: the sound is gone.
        case roomTone
        /// Over words: turned down, which may leave some of it.
        case reduced
    }

    public struct Outcome: Codable, Sendable, Equatable {
        public var id: UUID
        public var method: Method
        /// How far the stretch was turned down in the sound's frequencies, in dB.
        public var reductionDB: Double

        public init(id: UUID, method: Method, reductionDB: Double) {
            self.id = id
            self.method = method
            self.reductionDB = reductionDB
        }
    }

    /// One sound to remove, in samples of the audio being cleaned.
    public struct Target: Sendable, Equatable {
        public var id: UUID
        public var range: Range<Int>
        public var isBreath: Bool

        public init(id: UUID, range: Range<Int>, isBreath: Bool = false) {
            self.id = id
            self.range = range
            self.isBreath = isBreath
        }
    }

    /// How far the rest is turned down over words.
    public static let reductionDB = 30.0
    /// Padding around each sound, in seconds.
    public static let padSeconds = 0.05

    /// Removes `targets` from `denoised` (the take after noise removal,
    /// room tone first, the voice from `voiceStart`). `original` is the
    /// same audio before noise removal; `voiceMask`, if given, is the
    /// voice share from `VoiceSplit` on the same grid. Without it, the
    /// share is how much noise removal kept.
    public static func apply(
        _ denoised: [Float],
        original: [Float],
        targets: [Target],
        voiceStart: Int,
        voiceMask: VoiceSplit.Masks? = nil,
        sampleRate: Double
    ) -> (samples: [Float], outcomes: [Outcome]) {
        precondition(denoised.count == original.count)
        guard !targets.isEmpty, !denoised.isEmpty else { return (denoised, []) }
        let bins = DeepFilterNet.freqBins, hop = DeepFilterNet.hopSize
        let d = VoiceSplit.spectrum(denoised)
        let frames = d.frames
        // Voice share per bin.
        var share: [Float]
        if let voiceMask, voiceMask.count == d.re.count {
            share = voiceMask.voice
        } else {
            let o = VoiceSplit.spectrum(original)
            share = [Float](repeating: 1, count: d.re.count)
            for i in share.indices {
                let mo = (o.re[i] * o.re[i] + o.im[i] * o.im[i]).squareRoot()
                guard mo > 1e-9 else { continue }
                share[i] = min(1, (d.re[i] * d.re[i] + d.im[i] * d.im[i]).squareRoot() / mo)
            }
        }
        // Voice energy per frame, and a reference level for speech.
        var voiceEnergy = [Double](repeating: 0, count: frames)
        for t in 0..<frames {
            var sum = 0.0
            for f in 0..<bins {
                let i = t * bins + f
                let p = Double(d.re[i] * d.re[i] + d.im[i] * d.im[i]) * Double(share[i] * share[i])
                sum += p
            }
            voiceEnergy[t] = 10 * log10(sum + 1e-20)
        }
        // Frame t covers samples (t − 1)·hop ..< (t + 1)·hop.
        func frameSpan(_ range: Range<Int>) -> Range<Int> {
            let lo = max(0, range.lowerBound / hop), hi = min(frames, range.upperBound / hop + 2)
            return lo..<max(lo, hi)
        }
        let speechFrames = frameSpan(voiceStart..<denoised.count)
        let speechLevels = voiceEnergy[speechFrames].sorted()
        let speechRef = speechLevels.isEmpty ? 0 : speechLevels[Int(Double(speechLevels.count - 1) * 0.8)]

        var out = denoised
        var spectrum = d
        var changedFrames = Set<Int>()
        var outcomes: [Outcome] = []
        let pad = Int(padSeconds * sampleRate)

        let ordered = targets.sorted { $0.range.lowerBound < $1.range.lowerBound }
        // Filled last, so nothing copied in over words nearby undoes it.
        var fills: [(id: UUID, range: Range<Int>)] = []
        for target in ordered {
            let range = max(voiceStart, target.range.lowerBound - pad)..<min(denoised.count, target.range.upperBound + pad)
            guard range.count > 0 else { continue }
            // A breath can be as loud as a quiet voice, so its loudness says
            // nothing. What counts is that it's all air: then it goes, up to
            // the edges of the words beside it. If it isn't, the mark is on a
            // word, which is left as it is.
            if target.isBreath {
                if let air = BreathPlacer.air(in: original, target.range, sampleRate: sampleRate)?.clamped(to: range), !air.isEmpty {
                    fills.append((target.id, air))
                } else {
                    outcomes.append(Outcome(id: target.id, method: .reduced, reductionDB: 0))
                }
                continue
            }
            let span = frameSpan(range)
            // Room tone only where there's no voice at all, so no part of a
            // word is ever replaced.
            let voiced = span.filter { voiceEnergy[$0] > speechRef - 20 }.count
            if voiced == 0 {
                fills.append((target.id, range))
            } else {
                // What the voice and room usually give in each bin: the
                // louder of the half second before and after the sound
                // (power). The sound's frequencies are those where the
                // stretch is 3 dB above it.
                let side = Int(0.5 * sampleRate) / hop
                let before = max(0, span.lowerBound - side)..<span.lowerBound
                let after = span.upperBound..<min(frames, span.upperBound + side)
                var soundBin = [Bool](repeating: true, count: bins)
                var usual = [Float](repeating: 0, count: bins)
                if !before.isEmpty || !after.isEmpty {
                    func mean(_ frames: Range<Int>, _ f: Int) -> Double {
                        guard !frames.isEmpty else { return 0 }
                        return frames.reduce(0.0) { sum, t in
                            let i = t * bins + f
                            return sum + Double(d.re[i] * d.re[i] + d.im[i] * d.im[i])
                        } / Double(frames.count)
                    }
                    for f in 0..<bins {
                        let ref = max(mean(before, f), mean(after, f))
                        soundBin[f] = mean(span, f) > 2 * ref
                        usual[f] = Float(ref)
                    }
                }
                let floor = Float(pow(10, -reductionDB / 20))
                // The sound's own level in each of its bins: the median over
                // the frames where the bin is louder than usual (the sound
                // may fill only part of the stretch). Taking it away
                // (spectral subtraction) removes what the voice share alone
                // keeps, such as a horn's steady tones.
                var steady = [Float](repeating: 0, count: bins)
                for f in 0..<bins where soundBin[f] {
                    var mags = span.compactMap { t -> Float? in
                        let i = t * bins + f
                        let p = d.re[i] * d.re[i] + d.im[i] * d.im[i]
                        return p > 2 * usual[f] ? p.squareRoot() : nil
                    }
                    guard mags.count >= 3 else { continue }
                    mags.sort()
                    steady[f] = mags[mags.count / 2]
                }
                var beforePower = 0.0, afterPower = 0.0
                for (k, t) in span.enumerated() {
                    // Ease in and out over two frames.
                    let edge = min(k + 1, span.count - k)
                    let depth = Float(min(1, Double(edge) / 2))
                    for f in 0..<bins where soundBin[f] {
                        let i = t * bins + f
                        let v = share[i]
                        let byShare = v + (1 - v) * floor
                        let m = (spectrum.re[i] * spectrum.re[i] + spectrum.im[i] * spectrum.im[i]).squareRoot()
                        let ratio = m > 1e-9 ? steady[f] / m : 1
                        // Only where the bin is louder than usual, so frames
                        // between the rings aren't cut.
                        let louder = m * m > 2 * usual[f]
                        let bySubtraction = louder ? max(floor, (max(0, 1 - 2 * ratio * ratio)).squareRoot()) : 1
                        // And no louder than 6 dB over the usual level, for a
                        // sound that rises and falls (a ring, a bark).
                        let byCeiling = m * m > 4 * usual[f] ? max(floor, (4 * usual[f] / (m * m)).squareRoot()) : 1
                        let target = min(byShare, bySubtraction, byCeiling)
                        let g = 1 - depth * (1 - target)
                        let p = Double(m * m)
                        beforePower += p
                        spectrum.re[i] *= g
                        spectrum.im[i] *= g
                        afterPower += p * Double(g * g)
                    }
                    changedFrames.insert(t)
                }
                // Nothing stood out from the voice: nothing was turned down.
                let reduction = beforePower <= 0 ? 0
                    : afterPower > 0 ? 10 * log10(beforePower / afterPower) : reductionDB
                outcomes.append(Outcome(id: target.id, method: .reduced, reductionDB: reduction))
            }
        }

        if !changedFrames.isEmpty {
            // Unchanged frames give back the same samples, so only the
            // changed stretches are copied over.
            let y = VoiceSplit.synthesis(spectrum, count: denoised.count)
            for t in changedFrames {
                let lo = max(0, (t - 2) * hop), hi = min(out.count, (t + 2) * hop)
                for i in lo..<hi { out[i] = y[i] }
            }
        }
        for fill in fills {
            let replaced = rms(out, fill.range)
            fillWithRoomTone(&out, range: fill.range, voiceStart: voiceStart, sampleRate: sampleRate)
            outcomes.append(Outcome(id: fill.id, method: .roomTone, reductionDB: db(replaced) - db(rms(out, fill.range))))
        }
        let place = Dictionary(ordered.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        outcomes.sort { place[$0.id, default: 0] < place[$1.id, default: 0] }
        return (out, outcomes)
    }

    static func rms(_ x: [Float], _ range: Range<Int>) -> Double {
        guard range.count > 0 else { return 0 }
        var sum = 0.0
        for i in range { sum += Double(x[i]) * Double(x[i]) }
        return (sum / Double(range.count)).squareRoot()
    }

    static func db(_ v: Double) -> Double { 20 * log10(v + 1e-12) }

    /// Replaces `range` with room tone, looped if need be, at the level
    /// of the quieter of the 0.3 s on either side, crossfaded over 20 ms.
    static func fillWithRoomTone(_ x: inout [Float], range: Range<Int>, voiceStart: Int, sampleRate: Double) {
        let tone = roomTone(x, voiceStart: voiceStart, avoiding: range, sampleRate: sampleRate)
        guard !tone.isEmpty else {
            for i in range { x[i] = 0 }
            return
        }
        let side = Int(0.3 * sampleRate)
        let levels = [
            rms(x, max(voiceStart, range.lowerBound - side)..<range.lowerBound),
            rms(x, range.upperBound..<min(x.count, range.upperBound + side)),
        ].filter { $0 > 0 }
        let target = levels.min() ?? rms(tone, 0..<tone.count)
        let gain = Float(min(4, max(0.25, target / max(1e-9, rms(tone, 0..<tone.count)))))
        let fade = min(Int(0.02 * sampleRate), range.count / 2)
        let loopFade = min(Int(0.01 * sampleRate), tone.count / 4)
        func toneSample(_ n: Int) -> Float {
            // Loop the tone, crossfading each wrap.
            let period = max(1, tone.count - loopFade)
            let k = n % period
            if n >= period, k < loopFade {
                let a = Float(k) / Float(max(1, loopFade))
                return tone[k] * a + tone[period + k] * (1 - a)
            }
            return tone[k]
        }
        for (n, i) in range.enumerated() {
            let fill = toneSample(n) * gain
            let fromStart = n, fromEnd = range.count - 1 - n
            var a: Float = 1
            if fade > 0, fromStart < fade { a = Float(fromStart) / Float(fade) }
            if fade > 0, fromEnd < fade { a = min(a, Float(fromEnd) / Float(fade)) }
            x[i] = x[i] * (1 - a) + fill * a
        }
    }

    /// The recorded room tone (before the voice), else the quietest stretch
    /// of the voice part away from `avoiding`.
    static func roomTone(_ x: [Float], voiceStart: Int, avoiding: Range<Int>, sampleRate: Double) -> [Float] {
        let margin = Int(0.05 * sampleRate)
        if voiceStart - 2 * margin >= Int(0.25 * sampleRate) {
            return Array(x[margin..<(voiceStart - margin)])
        }
        var voice = Array(x[voiceStart...])
        let lo = avoiding.lowerBound - voiceStart, hi = avoiding.upperBound - voiceStart
        if lo >= 0, hi <= voice.count {
            // Keep the sound itself from being chosen as the quiet part.
            for i in lo..<hi { voice[i] = 1 }
        }
        guard let quiet = Silence.quietestStretch(voice, sampleRate: sampleRate, minSeconds: 0.2, maxSeconds: 1, marginDB: -.infinity) else { return [] }
        let s = Int(quiet.startFrame)
        return Array(voice[s..<(s + Int(quiet.frameCount))])
    }
}

/// Mouth clicks: short, sharp, high-frequency spikes, which the sound
/// classifier doesn't find.
public enum Declick {
    /// Takes the high frequencies out of each click (the voice underneath
    /// keeps its lows). Returns how many there are; with `softens` off it
    /// only counts them.
    @discardableResult
    public static func process(_ x: inout [Float], from start: Int = 0, softens: Bool = true, sampleRate: Double) -> Int {
        guard x.count - start > 64 else { return 0 }
        var high = Array(x[start...])
        var filter = FilterCascade([
            Biquad.highPass(frequency: 3_000, q: 0.707, sampleRate: sampleRate),
            Biquad.highPass(frequency: 3_000, q: 0.707, sampleRate: sampleRate),
        ])
        filter.process(&high)
        let n = high.count
        // What's taken out is filtered both ways: without that the filter's
        // delay leaves it out of step with the click, which makes it louder.
        let band = softens ? bothWays(x[start...], sampleRate: sampleRate) : []
        // How much of it, 0…1: worked out for every click before any is
        // taken out, as two may overlap.
        var share = [Float](repeating: 0, count: band.count)
        var sums = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { sums[i + 1] = sums[i] + Double(high[i]) * Double(high[i]) }
        let radius = Int(0.01 * sampleRate)
        func localRMS(_ i: Int) -> Float {
            let lo = max(0, i - radius), hi = min(n, i + radius + 1)
            return Float(((sums[hi] - sums[lo]) / Double(hi - lo)).squareRoot())
        }
        let maxSpan = Int(0.003 * sampleRate)
        let taper = max(1, Int(0.0005 * sampleRate))
        var count = 0
        var i = 0
        while i < n {
            let level = localRMS(i)
            if abs(high[i]) > 6 * level, abs(high[i]) > 0.002 {
                var lo = i, hi = i
                while lo > 0, i - lo < maxSpan, abs(high[lo - 1]) > 2 * level { lo -= 1 }
                while hi < n - 1, hi - i < maxSpan, abs(high[hi + 1]) > 2 * level { hi += 1 }
                if softens { soften(&share, band: band, near: i, radius: radius, sampleRate: sampleRate) }
                count += 1
                i = min(n - 1, hi + taper) + 1
            } else {
                i += 1
            }
        }
        for k in share.indices where share[k] > 0 { x[start + k] -= band[k] * share[k] }
        return count
    }

    /// Sets how much to turn down the high frequencies of the click at `hit`: to the level
    /// either side of it, for as long as it stands out (at most 3 ms each
    /// way), so what's under it, an "s" say, keeps its sound.
    private static func soften(_ share: inout [Float], band: [Float], near hit: Int, radius: Int, sampleRate: Double) {
        let n = band.count, reach = Int(0.003 * sampleRate), taper = max(1, Int(0.0005 * sampleRate))
        // A few cycles either side, so the wave crossing zero doesn't end it.
        let half = max(1, Int(0.00017 * sampleRate))
        func height(_ i: Int) -> Float {
            band[max(0, i - half)...min(n - 1, i + half)].reduce(Float(0)) { max($0, abs($1)) }
        }
        let near = max(0, hit - Int(0.001 * sampleRate))...min(n - 1, hit + Int(0.0005 * sampleRate))
        guard let centre = near.max(by: { abs(band[$0]) < abs(band[$1]) }) else { return }
        // The level around the click, leaving the click out.
        var sum = 0.0, samples = 0
        for i in max(0, centre - radius)..<min(n, centre + radius + 1) where abs(i - centre) > reach {
            sum += Double(band[i]) * Double(band[i])
            samples += 1
        }
        // A wave's peaks stand about 1.5 times over its level.
        let around = samples > 0 ? Float((sum / Double(samples)).squareRoot()) * 1.5 : 0
        var lo = centre, hi = centre
        while lo > 0, centre - lo < reach, height(lo - 1) > 1.5 * around { lo -= 1 }
        while hi < n - 1, hi - centre < reach, height(hi + 1) > 1.5 * around { hi += 1 }
        let a = max(0, lo - taper), b = min(n - 1, hi + taper)
        for k in a...b {
            var w: Float = 1
            if k < lo { w = Float(k - a) / Float(taper) }
            if k > hi { w = Float(b - k) / Float(taper) }
            let peak = height(k)
            guard peak > around else { continue }
            share[k] = max(share[k], w * (1 - around / peak))
        }
    }

    /// Everything above 3 kHz, filtered forwards and then backwards, so
    /// it's exactly in step with the sound it came from.
    private static func bothWays(_ x: ArraySlice<Float>, sampleRate: Double) -> [Float] {
        var band = Array(x)
        for _ in 0..<2 {
            var filter = FilterCascade([Biquad.highPass(frequency: 3_000, q: 0.707, sampleRate: sampleRate)])
            filter.process(&band)
            band.reverse()
        }
        return band
    }
}
