import Foundation

/// The signal side of NVIDIA NemotronLabs RE-USE (OpenMDW-1.1), the model
/// behind the Clean style: the STFT it expects, the gate it applies to its
/// output and the overlapping windows long takes are cut into. The network
/// itself runs in the app (on the GPU) and is passed in as `Model`.
///
/// RE-USE was trained at 8 kHz with a 40 ms window and a 5 ms hop. Its STFT
/// scales with the sample rate, so at 48 kHz it uses a 1,920-point FFT, a
/// 240-sample hop and 961 frequency bins. Everything here mirrors NVIDIA's
/// `inference.py` and `inference_chunk.py`.
public enum ReUse {
    /// Runs the network. `magnitude` is log1p-compressed and both inputs are
    /// laid out frame by frame (`frames × bins`); the outputs use the same
    /// layout and compression.
    public typealias Model = @Sendable (_ magnitude: [Float], _ phase: [Float], _ frames: Int, _ bins: Int) throws
        -> (magnitude: [Float], phase: [Float])

    public enum ModelError: Error, Equatable {
        case wrongOutputSize(Int)
    }

    /// STFT sizes for a sample rate.
    public struct Framing: Sendable, Equatable {
        public let fftSize: Int
        public let hop: Int
        public var bins: Int { fftSize / 2 + 1 }

        public init(sampleRate: Double) {
            // inference.py: make_even(320 · sr // 8000), make_even(40 · sr // 8000).
            func makeEven(_ v: Int) -> Int { v % 2 == 0 ? v : v + 1 }
            let sr = Int(sampleRate.rounded())
            fftSize = makeEven(320 * sr / 8000)
            hop = makeEven(40 * sr / 8000)
        }

        /// Frames `torch.stft(center: true)` makes from `count` samples.
        public func frames(for count: Int) -> Int { 1 + count / hop }
    }

    /// Seconds per window and the share of a window to step by, as in
    /// NVIDIA's `inference_chunk.sh`.
    public static let windowSeconds = 5.0
    public static let hopPortion = 0.5

    // MARK: Whole takes

    /// Cleans `samples` window by window: 5 s windows every 2.5 s, cross-faded
    /// with a Hann window, the last one aligned with the end of the take.
    public static func enhance(_ samples: [Float], sampleRate: Double, model: Model) throws -> [Float] {
        let n = samples.count
        guard n > 0 else { return [] }
        let chunk = Int(windowSeconds * sampleRate)
        let hop = Int(hopPortion * Double(chunk))
        if n <= chunk {
            return try enhanceWindow(samples, sampleRate: sampleRate, model: model)
        }
        let count = max(1, Int((Double(n - chunk) / Double(hop)).rounded(.up)) + 1)
        let window = (0..<chunk).map { max(Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(chunk))), 1e-7) }
        var out = [Float](repeating: 0, count: n)
        var weight = [Float](repeating: 0, count: n)
        for i in 0..<count {
            let start = i < count - 1 ? i * hop : n - chunk
            let piece = try enhanceWindow(Array(samples[start..<start + chunk]), sampleRate: sampleRate, model: model)
            for j in 0..<chunk {
                out[start + j] += piece[j] * window[j]
                weight[start + j] += window[j]
            }
        }
        for j in 0..<n { out[j] /= weight[j] }
        return out
    }

    /// One window through the model: STFT, network, gate, inverse STFT.
    public static func enhanceWindow(_ samples: [Float], sampleRate: Double, model: Model) throws -> [Float] {
        let framing = Framing(sampleRate: sampleRate)
        let (mag, pha, frames) = analyze(samples, framing: framing)
        let out = try model(mag, pha, frames, framing.bins)
        guard out.magnitude.count == frames * framing.bins, out.phase.count == frames * framing.bins else {
            throw ModelError.wrongOutputSize(out.magnitude.count)
        }
        var magnitude = out.magnitude
        gate(&magnitude, frames: frames, bins: framing.bins)
        return synthesize(magnitude: magnitude, phase: out.phase, frames: frames, framing: framing, count: samples.count)
    }

    /// Keeps some of the original under the cleaned signal, as DeepFilterNet's
    /// attenuation limit does: a 12 dB limit removes at most 12 dB of noise.
    /// Infinity keeps the cleaned signal as it is. Both must be the same length.
    public static func limit(_ enhanced: [Float], original: [Float], attenuationLimitDB: Double) -> [Float] {
        precondition(enhanced.count == original.count)
        guard attenuationLimitDB.isFinite else { return enhanced }
        let lim = Float(pow(10, -abs(attenuationLimitDB) / 20))
        return zip(enhanced, original).map { $0 * (1 - lim) + $1 * lim }
    }

    /// NVIDIA's fix for a "strange sweep artifact": a frame where more than
    /// half the bins come out at or below zero is silenced entirely.
    public static func gate(_ magnitude: inout [Float], frames: Int, bins: Int) {
        for t in 0..<frames {
            let row = t * bins
            var zeros = 0
            for k in 0..<bins where !(magnitude[row + k] > 0) { zeros += 1 }
            if Double(zeros) / Double(bins) > 0.5 {
                for k in 0..<bins { magnitude[row + k] = 0 }
            }
        }
    }

    // MARK: STFT

    /// The periodic Hann window `torch.hann_window` makes.
    static func hann(_ n: Int) -> [Double] {
        (0..<n).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n)) }
    }

    /// `torch.stft(center: true, pad_mode: "reflect")` with a Hann window
    /// the size of the FFT. Returns log1p(|X|) and the phase, frame by frame.
    public static func analyze(_ x: [Float], framing: Framing) -> (magnitude: [Float], phase: [Float], frames: Int) {
        let n = framing.fftSize, half = n / 2, bins = framing.bins
        let frames = framing.frames(for: x.count)
        let window = hann(n)
        // Reflect-pad by half a window on each side (no edge repeat).
        func sample(_ i: Int) -> Double {
            guard !x.isEmpty else { return 0 }
            var j = i
            let last = x.count - 1
            if last == 0 { return Double(x[0]) }
            while j < 0 || j > last {
                if j < 0 { j = -j }
                if j > last { j = 2 * last - j }
            }
            return Double(x[j])
        }
        let fft = FFT(count: n)
        var mag = [Float](repeating: 0, count: frames * bins)
        var pha = [Float](repeating: 0, count: frames * bins)
        var re = [Double](repeating: 0, count: n), im = [Double](repeating: 0, count: n)
        for t in 0..<frames {
            let start = t * framing.hop - half
            for i in 0..<n {
                re[i] = sample(start + i) * window[i]
                im[i] = 0
            }
            fft.transform(re: &re, im: &im)
            // The DC and Nyquist bins of a real signal are real; rounding
            // can leave a tiny imaginary part that flips their phase to −π.
            im[0] = 0
            im[half] = 0
            for k in 0..<bins {
                mag[t * bins + k] = Float(log1p((re[k] * re[k] + im[k] * im[k]).squareRoot()))
                pha[t * bins + k] = Float(atan2(im[k], re[k]))
            }
        }
        return (mag, pha, frames)
    }

    /// `torch.istft(center: true)` of expm1(relu(magnitude))·e^(i·phase),
    /// then padded with 1e-8 or cut to `count` samples, as `inference.py` does.
    public static func synthesize(magnitude: [Float], phase: [Float], frames: Int, framing: Framing, count: Int) -> [Float] {
        let n = framing.fftSize, half = n / 2, bins = framing.bins, hop = framing.hop
        let window = hann(n)
        let total = n + hop * (frames - 1)
        var acc = [Double](repeating: 0, count: total)
        var env = [Double](repeating: 0, count: total)
        let fft = FFT(count: n)
        var re = [Double](repeating: 0, count: n), im = [Double](repeating: 0, count: n)
        for t in 0..<frames {
            for k in 0..<bins {
                let m = expm1(Double(max(magnitude[t * bins + k], 0)))
                let p = Double(phase[t * bins + k])
                re[k] = m * cos(p)
                im[k] = m * sin(p)
            }
            // A one-sided spectrum: the DC and Nyquist bins are taken as real.
            im[0] = 0
            im[half] = 0
            for k in 1..<half {
                re[n - k] = re[k]
                im[n - k] = -im[k]
            }
            fft.transform(re: &re, im: &im, inverse: true)
            let start = t * hop
            for i in 0..<n {
                acc[start + i] += re[i] / Double(n) * window[i]
                env[start + i] += window[i] * window[i]
            }
        }
        let length = hop * (frames - 1)
        var out = [Float](repeating: 1e-8, count: count)
        for i in 0..<min(length, count) {
            let e = env[half + i]
            out[i] = Float(e > 1e-11 ? acc[half + i] / e : acc[half + i])
        }
        return out
    }
}

/// Reads the `.safetensors` format (little-endian, 32-bit float tensors
/// only), which is how NVIDIA ships the RE-USE weights.
public enum SafeTensors {
    public struct Tensor: Sendable {
        public let shape: [Int]
        public let values: [Float]
    }

    public enum ParseError: Error, Equatable {
        case truncated
        case badHeader
        case unsupportedType(String)
    }

    public static func parse(_ data: Data) throws -> [String: Tensor] {
        guard data.count >= 8 else { throw ParseError.truncated }
        let headerSize = data.prefix(8).enumerated().reduce(0) { $0 | (Int($1.element) << (8 * $1.offset)) }
        guard headerSize > 0, 8 + headerSize <= data.count else { throw ParseError.truncated }
        let header = data.subdata(in: data.startIndex + 8 ..< data.startIndex + 8 + headerSize)
        guard let json = try JSONSerialization.jsonObject(with: header) as? [String: Any] else { throw ParseError.badHeader }
        let base = data.startIndex + 8 + headerSize
        var tensors: [String: Tensor] = [:]
        for (name, value) in json where name != "__metadata__" {
            guard let entry = value as? [String: Any],
                  let dtype = entry["dtype"] as? String,
                  let shape = entry["shape"] as? [Int],
                  let offsets = entry["data_offsets"] as? [Int], offsets.count == 2
            else { throw ParseError.badHeader }
            guard dtype == "F32" else { throw ParseError.unsupportedType(dtype) }
            let count = shape.reduce(1, *)
            guard offsets[1] - offsets[0] == count * 4, base + offsets[1] <= data.endIndex else { throw ParseError.truncated }
            let bytes = data.subdata(in: base + offsets[0] ..< base + offsets[1])
            let values = bytes.withUnsafeBytes { raw in
                (0..<count).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
            }
            tensors[name] = Tensor(shape: shape, values: values)
        }
        return tensors
    }
}
