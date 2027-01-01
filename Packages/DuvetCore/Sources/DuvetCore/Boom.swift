import Foundation

/// Finds where a voice booms: the place between 90 and 280 Hz where it stands
/// out most from a typical voice. A deep voice, a close microphone and a small
/// room each put it somewhere else, so a cut at one fixed frequency misses.
enum Boom {
    struct Hump: Equatable {
        var frequency: Double
        /// How far its highest point stands above a typical voice, in dB.
        var excessDB: Double
    }

    /// Third-octave levels of typical speech, in dB (only the shape matters),
    /// rounded from the long-term average male spectrum of Byrne et al. (1994).
    /// Higher voices have less below 160 Hz, so nothing stands out there.
    static let usual: [(frequency: Double, level: Double)] = [
        (80, 43.5), (100, 54.4), (125, 57.7), (160, 56.8), (200, 60.2), (250, 60.3), (315, 59.0),
    ]
    /// The part of the voice the lows are compared with.
    static let body: [(frequency: Double, level: Double)] = [
        (800, 56.8), (1_000, 53.7), (1_250, 53.0), (1_600, 52.0), (2_000, 48.7), (2_500, 48.1), (3_150, 46.8),
    ]
    /// Where the Bass slider adds warmth, in Hz.
    static let warmth = 160.0
    /// Where a hump may be, a sixth of an octave apart.
    static let places = (0..<11).map { 90 * pow(2, Double($0) / 6) }.filter { $0 <= 285 }

    private static let size = 8_192
    /// Enough of the take to know its tone; more would only cost time.
    private static let mostBlocks = 160

    /// The voice's power spectrum over the parts where someone is speaking.
    static func spectrum(_ x: [Float], at speech: Loudness.Measurement) -> [Double]? {
        guard speech.blockLength >= size, !speech.activeBlockStarts.isEmpty else { return nil }
        let step = max(1, speech.activeBlockStarts.count / mostBlocks)
        let fft = FFT(count: size)
        let window = (0..<size).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(size)) }
        var power = [Double](repeating: 0, count: size / 2)
        for start in stride(from: 0, to: speech.activeBlockStarts.count, by: step).map({ speech.activeBlockStarts[$0] })
        where start + size <= x.count {
            var re = window.indices.map { Double(x[start + $0]) * window[$0] }
            var im = [Double](repeating: 0, count: size)
            fft.transform(re: &re, im: &im)
            for i in power.indices { power[i] += re[i] * re[i] + im[i] * im[i] }
        }
        return power.contains { $0 > 0 } ? power : nil
    }

    /// The level of the third octave around `frequency`, in dB. `cut` is
    /// applied to the spectrum first.
    private static func level(_ spectrum: [Double], around frequency: Double, sampleRate: Double, cut: Biquad?) -> Double {
        let bin = sampleRate / Double(size), edge = pow(2, 1.0 / 6)
        let first = max(1, Int((frequency / edge / bin).rounded(.up))), last = min(spectrum.count - 1, Int(frequency * edge / bin))
        guard first <= last else { return -.infinity }
        var sum = 0.0
        for i in first...last {
            let gainDB = cut?.magnitudeDB(at: Double(i) * bin, sampleRate: sampleRate) ?? 0
            sum += spectrum[i] * pow(10, gainDB / 10)
        }
        return 10 * log10(sum)
    }

    /// The same third octave in a typical voice. It overlaps two of the bands
    /// in `usual`, and takes its share of the power of each.
    private static func usualLevel(at frequency: Double) -> Double {
        let power = usual.reduce(0.0) { sum, band in
            let overlap = 1 - 3 * abs(log2(frequency / band.frequency))
            return sum + max(0, overlap) * pow(10, band.level / 10)
        }
        return 10 * log10(power)
    }

    /// The middle of what stands out most, whether or not it's enough to matter.
    static func hump(in spectrum: [Double], sampleRate: Double, cut: Biquad? = nil) -> Hump? {
        let bodyDB = body.reduce(0.0) { $0 + level(spectrum, around: $1.frequency, sampleRate: sampleRate, cut: cut) - $1.level } / Double(body.count)
        guard bodyDB.isFinite else { return nil }
        func excess(at frequency: Double) -> Double {
            level(spectrum, around: frequency, sampleRate: sampleRate, cut: cut) - usualLevel(at: frequency) - bodyDB
        }
        let all = places.map(excess)
        guard let peak = all.indices.max(by: { all[$0] < all[$1] }) else { return nil }
        // A hump is often wide and lopsided, so aim for its middle: the
        // places beside the peak that are nearly as high.
        var first = peak, last = peak
        while first > 0, all[first - 1] > all[peak] - 3 { first -= 1 }
        while last < all.count - 1, all[last + 1] > all[peak] - 3 { last += 1 }
        let weights = (first...last).map { all[$0] - all[peak] + 3 }
        let middle = zip(first...last, weights).reduce(0.0) { $0 + log(places[$1.0]) * $1.1 } / weights.reduce(0, +)
        return Hump(frequency: exp(middle), excessDB: all[peak])
    }

    /// How far past a typical voice the automatic cut goes, and the most it
    /// and the cut on the boomiest moments may take. A slight hump is only
    /// levelled; a clear one goes a little further, because a close mic in a
    /// small room rings on where the average level doesn't show it.
    static func automatic(for hump: Hump) -> (further: Double, most: Double, dynamic: Double) {
        let clear = min(max((hump.excessDB - 1) / 2, 0), 1)
        return (3 * clear, 10, 4 + 3 * clear)
    }

    /// The cut that brings the hump level with a typical voice, `further` dB
    /// past that, and never deeper than `most` dB. Nil when nothing stands out.
    static func cut(for spectrum: [Double], sampleRate: Double, atMost most: Double, further: Double) -> (hump: Hump, filter: Biquad)? {
        guard most > 0, let hump = hump(in: spectrum, sampleRate: sampleRate), hump.excessDB > 1 else { return nil }
        let wanted = hump.excessDB + further
        guard wanted > 0.5 else { return nil }
        func filter(_ depth: Double) -> Biquad { .peaking(frequency: hump.frequency, q: 1, gainDB: -depth, sampleRate: sampleRate) }
        // The filter takes less off the third octave than its peak, so
        // measure what it does and make up the rest.
        let before = level(spectrum, around: hump.frequency, sampleRate: sampleRate, cut: nil)
        var depth = min(wanted, most)
        for _ in 0..<4 {
            let taken = before - level(spectrum, around: hump.frequency, sampleRate: sampleRate, cut: filter(depth))
            depth = min(max(0, depth + wanted - taken), most)
        }
        return (hump, filter(depth))
    }
}
