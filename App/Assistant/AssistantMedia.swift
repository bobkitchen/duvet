import Accelerate
import AppKit
import AVFoundation
import Foundation
import ScreenCaptureKit
import DuvetCore

/// Turns a take into things an assistant can see, hear and read: pictures of
/// its waveform and spectrum, an audio clip, and measurements.
enum AssistantMedia {
    struct Pictures: Sendable {
        var pictures: [Data]
        var start: Double
        var end: Double
        var topHz: Double
    }

    struct Clip: Sendable {
        var data: Data
        var start: Double
        var end: Double
    }

    struct Measurement: Codable, Sendable {
        var take: String = ""
        var version: String = ""
        var start: Double
        var end: Double
        var integratedLUFS: Double?
        var truePeakDB: Double?
        var rmsDB: Double?
        var noiseFloorDB: Double?
        var loudestBlockDB: Double?
        var speechPercent: Double
        var clippedSamples: Int
        var note: String
    }

    enum MediaError: LocalizedError {
        case unreadable, empty
        var errorDescription: String? {
            switch self {
            case .unreadable: "The audio file couldn't be read."
            case .empty: "That part of the recording is empty."
            }
        }
    }

    // MARK: Reading

    /// Mono samples between two times, and the times actually read.
    static func read(_ url: URL, start: Double?, end: Double?) throws -> (samples: [Float], rate: Double, start: Double, end: Double) {
        guard let file = try? AVAudioFile(forReading: url) else { throw MediaError.unreadable }
        let format = file.processingFormat
        let rate = format.sampleRate
        let total = Double(file.length) / rate
        let from = max(0, min(start ?? 0, total))
        let to = max(from, min(end ?? total, total))
        let first = AVAudioFramePosition(from * rate)
        let count = AVAudioFrameCount(max(0, (to - from) * rate))
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { throw MediaError.empty }
        file.framePosition = first
        let channelCount = Int(format.channelCount), scale = 1 / Float(format.channelCount)
        var mono: [Float] = []
        mono.reserveCapacity(Int(count))
        // One read can stop a little short of the end, so read until there.
        while mono.count < Int(count) {
            try file.read(into: buffer, frameCount: count - AVAudioFrameCount(mono.count))
            guard buffer.frameLength > 0 else { break }
            guard let channels = buffer.floatChannelData else { throw MediaError.unreadable }
            for i in 0..<Int(buffer.frameLength) {
                var sum: Float = 0
                for c in 0..<channelCount { sum += channels[c][i] }
                mono.append(sum * scale)
            }
        }
        let length = mono.count
        return (mono, rate, from, from + Double(length) / rate)
    }

    // MARK: Pictures

    static func pictures(url: URL, start: Double?, end: Double?, kind: String,
                         trim: TakeTrim?, markers: [(start: Double, end: Double, label: String)]) throws -> Pictures {
        let audio = try read(url, start: start, end: end)
        var pictures: [Data] = []
        if kind != "spectrogram",
           let png = waveform(audio.samples, rate: audio.rate, start: audio.start, end: audio.end, trim: trim, markers: markers) {
            pictures.append(png)
        }
        let topHz = min(audio.rate / 2, 16_000)
        if kind != "waveform", let png = spectrogram(audio.samples, rate: audio.rate, start: audio.start, end: audio.end, topHz: topHz) {
            pictures.append(png)
        }
        return Pictures(pictures: pictures, start: audio.start, end: audio.end, topHz: topHz)
    }

    private static let width = 1600
    private static let margin = (left: 52.0, right: 16.0, top: 26.0, bottom: 30.0)

    private static func bitmap(height: Int, draw: (CGContext, CGRect) -> Void) -> Data? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 0.08, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let plot = CGRect(x: margin.left, y: margin.bottom, width: Double(width) - margin.left - margin.right,
                          height: Double(height) - margin.top - margin.bottom)
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        draw(context, plot)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private static func label(_ text: String, at point: CGPoint, size: CGFloat = 12, color: NSColor = .init(white: 0.75, alpha: 1),
                              alignment: NSTextAlignment = .left) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular), .foregroundColor: color,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        var origin = point
        if alignment == .center { origin.x -= string.size().width / 2 }
        if alignment == .right { origin.x -= string.size().width }
        string.draw(at: origin)
    }

    /// Time ticks along the bottom of a plot.
    private static func timeAxis(_ context: CGContext, plot: CGRect, start: Double, end: Double) {
        let span = max(end - start, 0.001)
        let steps = [0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300]
        let step = steps.first { span / $0 <= 14 } ?? 600
        var t = (start / step).rounded(.up) * step
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.12))
        context.setLineWidth(1)
        while t <= end + 1e-9 {
            let x = plot.minX + (t - start) / span * plot.width
            context.move(to: CGPoint(x: x, y: plot.minY))
            context.addLine(to: CGPoint(x: x, y: plot.maxY))
            context.strokePath()
            let text = step < 1 ? String(format: "%.2f s", t) : String(format: "%.0f s", t)
            label(text, at: CGPoint(x: x, y: 8), size: 11, alignment: .center)
            t += step
        }
    }

    static func waveform(_ samples: [Float], rate: Double, start: Double, end: Double,
                         trim: TakeTrim?, markers: [(start: Double, end: Double, label: String)]) -> Data? {
        // Quiet takes are drawn larger: the loudest peak reaches 90% of the
        // height, and the dB guides follow.
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
        let zoom = peak > 0 ? max(1, min(100, 0.9 / Double(peak))) : 1
        return bitmap(height: 360) { context, plot in
            let middle = plot.midY
            let reach = plot.height / 2 * zoom
            // dBFS guides at -6, -12, -24.
            for db in [-6.0, -12.0, -18.0, -24.0, -36.0, -48.0] {
                let y = reach * pow(10, db / 20)
                guard y < plot.height / 2 - 6, y > 10 else { continue }
                context.setStrokeColor(CGColor(gray: 1, alpha: 0.07))
                for sign in [1.0, -1.0] {
                    context.move(to: CGPoint(x: plot.minX, y: middle + sign * y))
                    context.addLine(to: CGPoint(x: plot.maxX, y: middle + sign * y))
                }
                context.strokePath()
                label("\(Int(db)) dB", at: CGPoint(x: 6, y: middle + y - 7), size: 10)
            }
            timeAxis(context, plot: plot, start: start, end: end)
            // Min/max per column.
            let columns = Int(plot.width)
            let perColumn = Double(samples.count) / Double(columns)
            let path = CGMutablePath()
            var lows: [CGPoint] = []
            for c in 0..<columns {
                let a = Int(Double(c) * perColumn), b = max(a + 1, min(samples.count, Int(Double(c + 1) * perColumn)))
                guard a < samples.count else { break }
                var low: Float = 0, high: Float = 0
                samples.withUnsafeBufferPointer { p in
                    vDSP_minv(p.baseAddress! + a, 1, &low, vDSP_Length(b - a))
                    vDSP_maxv(p.baseAddress! + a, 1, &high, vDSP_Length(b - a))
                }
                let x = plot.minX + Double(c)
                let top = middle + max(Double(high) * reach, 0.5)
                let bottom = middle + min(Double(low) * reach, -0.5)
                if c == 0 { path.move(to: CGPoint(x: x, y: top)) } else { path.addLine(to: CGPoint(x: x, y: top)) }
                lows.append(CGPoint(x: x, y: bottom))
            }
            for point in lows.reversed() { path.addLine(to: point) }
            path.closeSubpath()
            context.addPath(path)
            context.setFillColor(CGColor(red: 0.86, green: 0.88, blue: 0.92, alpha: 1))
            context.fillPath()
            let span = max(end - start, 0.001)
            func x(_ t: Double) -> Double { plot.minX + (t - start) / span * plot.width }
            // Trim and one-off sounds.
            if let trim {
                context.setFillColor(CGColor(gray: 0.08, alpha: 0.6))
                if trim.startSeconds > start { context.fill(CGRect(x: plot.minX, y: plot.minY, width: x(trim.startSeconds) - plot.minX, height: plot.height)) }
                if trim.endSeconds < end { context.fill(CGRect(x: x(trim.endSeconds), y: plot.minY, width: plot.maxX - x(trim.endSeconds), height: plot.height)) }
                context.setStrokeColor(CGColor(gray: 0.7, alpha: 1))
                for t in [trim.startSeconds, trim.endSeconds] where t >= start && t <= end {
                    context.move(to: CGPoint(x: x(t), y: plot.minY)); context.addLine(to: CGPoint(x: x(t), y: plot.maxY))
                }
                context.strokePath()
            }
            for (index, marker) in markers.enumerated() where marker.end >= start && marker.start <= end {
                let a = x(max(marker.start, start)), b = max(a + 2, x(min(marker.end, end)))
                context.setFillColor(CGColor(red: 0.95, green: 0.6, blue: 0.2, alpha: 0.9))
                context.fill(CGRect(x: a, y: plot.maxY - 4, width: b - a, height: 4))
                label("\(index + 1) \(marker.label)", at: CGPoint(x: a, y: plot.maxY + 6), size: 10,
                      color: NSColor(red: 0.95, green: 0.6, blue: 0.2, alpha: 1))
            }
            label(zoom > 1.05 ? String(format: "Waveform (enlarged %.0f×, +%.0f dB; the guides show true dBFS)", zoom, 20 * log10(zoom)) : "Waveform",
                  at: CGPoint(x: plot.minX, y: plot.maxY + 6), size: 11)
        }
    }

    static func spectrogram(_ samples: [Float], rate: Double, start: Double, end: Double, topHz: Double) -> Data? {
        let fftSize = 2048
        let log2n = vDSP_Length(log2(Double(fftSize)))
        guard samples.count >= fftSize / 4, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }
        let height = 520
        return bitmap(height: height) { context, plot in
            let columns = Int(plot.width)
            let rows = Int(plot.height)
            var window = [Float](repeating: 0, count: fftSize)
            vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
            let windowSum = window.reduce(0, +)
            let bins = fftSize / 2
            let lowHz = 40.0
            // Each row's FFT bin, on a log frequency scale.
            let rowBins: [Int] = (0..<rows).map { r in
                let hz = lowHz * pow(topHz / lowHz, Double(r) / Double(rows - 1))
                return min(bins - 1, max(1, Int(hz / rate * Double(fftSize))))
            }
            var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
            var real = [Float](repeating: 0, count: bins), imag = [Float](repeating: 0, count: bins)
            var frame = [Float](repeating: 0, count: fftSize)
            var power = [Float](repeating: 0, count: bins)
            for c in 0..<columns {
                let centre = Int(Double(c) / Double(columns) * Double(samples.count))
                let from = centre - fftSize / 2
                for i in 0..<fftSize {
                    let j = from + i
                    frame[i] = (j >= 0 && j < samples.count) ? samples[j] * window[i] : 0
                }
                real.withUnsafeMutableBufferPointer { re in
                    imag.withUnsafeMutableBufferPointer { im in
                        var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                        frame.withUnsafeBufferPointer { f in
                            f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: bins) {
                                vDSP_ctoz($0, 2, &split, 1, vDSP_Length(bins))
                            }
                        }
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                        vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(bins))
                    }
                }
                for r in 0..<rows {
                    // Peak of the bins this row covers, so narrow tones show.
                    let a = rowBins[r], b = r + 1 < rows ? max(a, rowBins[r + 1] - 1) : a
                    var p: Float = 0
                    for k in a...b { p = max(p, power[k]) }
                    let amplitude = sqrt(p) / (windowSum / 2) / 2   // zrip scales by 2
                    let db = 20 * log10(max(amplitude, 1e-9))
                    let v = Double(min(max((db + 100) / 80, 0), 1))
                    let (red, green, blue) = heat(v)
                    let y = rows - 1 - r
                    let o = (y * columns + c) * 4
                    pixels[o] = red; pixels[o + 1] = green; pixels[o + 2] = blue; pixels[o + 3] = 255
                }
            }
            if let provider = CGDataProvider(data: Data(pixels) as CFData),
               let image = CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
                context.draw(image, in: plot)
            }
            // Frequency labels.
            for hz in [50.0, 100, 200, 500, 1000, 2000, 5000, 10000, 16000] where hz <= topHz {
                let y = plot.minY + log(hz / lowHz) / log(topHz / lowHz) * plot.height
                context.setStrokeColor(CGColor(gray: 1, alpha: 0.18))
                context.move(to: CGPoint(x: plot.minX - 4, y: y)); context.addLine(to: CGPoint(x: plot.minX, y: y))
                context.strokePath()
                label(hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz))", at: CGPoint(x: plot.minX - 8, y: y - 6), size: 10, alignment: .right)
            }
            timeAxis(context, plot: plot, start: start, end: end)
            label("Spectrogram (Hz, log scale; brighter is louder, −100 to −20 dBFS)", at: CGPoint(x: plot.minX, y: plot.maxY + 6), size: 11)
        }
    }

    /// Black → purple → orange → yellow → white.
    private static func heat(_ v: Double) -> (UInt8, UInt8, UInt8) {
        let stops: [(Double, Double, Double)] = [(0, 0, 0.02), (0.25, 0.05, 0.4), (0.7, 0.2, 0.35), (0.98, 0.55, 0.1), (1, 0.95, 0.6), (1, 1, 1)]
        let x = v * Double(stops.count - 1)
        let i = min(Int(x), stops.count - 2)
        let f = x - Double(i)
        let a = stops[i], b = stops[i + 1]
        func mix(_ p: Double, _ q: Double) -> UInt8 { UInt8(max(0, min(255, (p + (q - p) * f) * 255))) }
        return (mix(a.0, b.0), mix(a.1, b.1), mix(a.2, b.2))
    }

    // MARK: Listening

    static func clip(url: URL, start: Double?, end: Double?, maxSeconds: Double) throws -> Clip {
        let from = start ?? 0
        let audio = try read(url, start: from, end: min(end ?? .infinity, from + maxSeconds))
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("duvet-clip-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: temp) }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: audio.rate, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000,
        ]
        do {
            let file = try AVAudioFile(forWriting: temp, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let format = file.processingFormat
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audio.samples.count)) else { throw MediaError.empty }
            buffer.frameLength = AVAudioFrameCount(audio.samples.count)
            audio.samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count) }
            try file.write(from: buffer)
        }
        return Clip(data: try Data(contentsOf: temp), start: audio.start, end: audio.end)
    }

    // MARK: Measuring

    static func measure(url: URL, start: Double?, end: Double?) throws -> Measurement {
        let audio = try read(url, start: start, end: end)
        let s = audio.samples
        let lufs = Loudness.integratedLUFS(s, sampleRate: audio.rate)
        let peak = Loudness.truePeakDB(s)
        var meanSquare: Float = 0
        vDSP_measqv(s, 1, &meanSquare, vDSP_Length(s.count))
        let rms = 10 * log10(Double(max(meanSquare, 1e-12)))
        // 50 ms blocks.
        let block = max(1, Int(audio.rate * 0.05))
        var levels: [Double] = []
        var i = 0
        while i + block <= s.count {
            var ms: Float = 0
            s.withUnsafeBufferPointer { vDSP_measqv($0.baseAddress! + i, 1, &ms, vDSP_Length(block)) }
            levels.append(10 * log10(Double(max(ms, 1e-12))))
            i += block
        }
        let sorted = levels.sorted()
        let floor = sorted.isEmpty ? nil : sorted[Int(Double(sorted.count - 1) * 0.1)]
        let loudest = sorted.last
        // Speech: blocks well above the floor.
        let speech = floor.map { f in Double(levels.filter { $0 > max(f + 15, -50) }.count) / Double(max(levels.count, 1)) * 100 } ?? 0
        let clipped = s.reduce(0) { $0 + (abs($1) >= 0.999 ? 1 : 0) }
        return Measurement(
            start: audio.start.rounded(to: 3), end: audio.end.rounded(to: 3),
            integratedLUFS: lufs.finite?.rounded(to: 1), truePeakDB: peak.finite?.rounded(to: 1),
            rmsDB: rms.finite?.rounded(to: 1), noiseFloorDB: floor?.rounded(to: 1), loudestBlockDB: loudest?.rounded(to: 1),
            speechPercent: speech.rounded(to: 0), clippedSamples: clipped,
            note: "Levels are dBFS. Speech is the share of 50 ms blocks at least 15 dB above the noise floor.")
    }

    // MARK: The window

    /// The main window as it looks on screen. ScreenCaptureKit captures the
    /// app's own windows without the screen recording permission, and gets
    /// every layer right (glass, scroll views, the panel), which drawing the
    /// view hierarchy doesn't.
    @MainActor
    static func mainWindowPNG() async -> Data? {
        let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }
            ?? NSApp.windows.first { $0.isVisible && $0.level == .normal && $0.contentView != nil }
        guard let window else { return nil }
        let number = CGWindowID(window.windowNumber)
        if let content = try? await SCShareableContent.currentProcess,
           let target = content.windows.first(where: { $0.windowID == number }) {
            let filter = SCContentFilter(desktopIndependentWindow: target)
            let configuration = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            configuration.width = Int(filter.contentRect.width * scale)
            configuration.height = Int(filter.contentRect.height * scale)
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) {
                return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            }
        }
        // Fallback: draw the view hierarchy.
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
