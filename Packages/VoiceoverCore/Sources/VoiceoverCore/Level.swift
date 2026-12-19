import Foundation

/// Level maths for 32-bit float audio, where full scale is ±1.0.
public enum Level {
    /// The floor used for silence. Anything quieter reads as this value.
    public static let floorDB: Float = -96

    /// Converts a linear amplitude (1.0 = full scale) to dBFS.
    public static func dBFS(fromLinear linear: Float) -> Float {
        let magnitude = abs(linear)
        guard magnitude > 0 else { return floorDB }
        return max(floorDB, 20 * log10(magnitude))
    }

    /// Converts dBFS to a linear amplitude.
    public static func linear(fromDBFS dB: Float) -> Float {
        powf(10, dB / 20)
    }

    /// Largest absolute sample value. Returns 0 for an empty buffer.
    public static func peak(of samples: UnsafeBufferPointer<Float>) -> Float {
        var result: Float = 0
        for sample in samples {
            let magnitude = abs(sample)
            if magnitude > result { result = magnitude }
        }
        return result
    }

    /// Root-mean-square value. Returns 0 for an empty buffer.
    public static func rms(of samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Double = 0
        for sample in samples {
            sum += Double(sample) * Double(sample)
        }
        return Float((sum / Double(samples.count)).squareRoot())
    }

    public static func peak(of samples: [Float]) -> Float {
        samples.withUnsafeBufferPointer { peak(of: $0) }
    }

    public static func rms(of samples: [Float]) -> Float {
        samples.withUnsafeBufferPointer { rms(of: $0) }
    }
}

/// Where a level sits against the recording target.
///
/// Targets are for spoken voice recorded into 32-bit float with no processing.
/// They are judged on the held peak, which is what a person watching a meter
/// reacts to:
///
/// | Zone       | Held peak (dBFS)  | Meaning |
/// |------------|-------------------|---------|
/// | `silent`   | below −50         | No signal: wrong input, muted, or not speaking |
/// | `tooQuiet` | −50 to −18        | Move closer or raise input gain |
/// | `good`     | −18 to −6         | Target. Leaves headroom for loud words and plosives |
/// | `hot`      | −6 to −1          | Usable but close to the top |
/// | `clipping` | −1 and above      | Risk of distortion at the converter |
///
/// −18 dBFS is the usual broadcast alignment level and −6 dBFS leaves room for
/// laughs and emphasis. Float files cannot clip internally, but the mic preamp
/// and converter can, so the warning starts at −1 dBFS.
public enum LevelZone: String, Sendable, CaseIterable {
    case silent, tooQuiet, good, hot, clipping

    public static let silentBelowDB: Float = -50
    public static let goodFromDB: Float = -18
    public static let hotFromDB: Float = -6
    public static let clippingFromDB: Float = -1

    public init(peakDBFS dB: Float) {
        switch dB {
        case ..<Self.silentBelowDB: self = .silent
        case ..<Self.goodFromDB: self = .tooQuiet
        case ..<Self.hotFromDB: self = .good
        case ..<Self.clippingFromDB: self = .hot
        default: self = .clipping
        }
    }

    /// Short advice for the person recording.
    public var advice: String {
        switch self {
        case .silent: "No signal"
        case .tooQuiet: "Too quiet: move closer or raise the input level"
        case .good: "Good level"
        case .hot: "A little loud"
        case .clipping: "Too loud: back off or lower the input level"
        }
    }
}

/// Smooths raw per-buffer levels into what a meter should draw.
///
/// - The peak bar jumps up instantly and falls at `peakFallDBPerSecond`.
/// - The peak-hold line stays at the highest recent peak for `peakHoldSeconds`,
///   then falls at the same rate.
/// - RMS is smoothed with a one-pole filter of `rmsTimeConstant` seconds
///   (about 300 ms, like a VU meter).
/// - Any peak at or above `clipThresholdDB` lights the clip indicator for
///   `clipHoldSeconds`; `resetClip()` clears it early.
public struct MeterBallistics: Sendable, Equatable {
    public var peakFallDBPerSecond: Float = 20
    public var peakHoldSeconds: Double = 1.5
    public var rmsTimeConstant: Double = 0.3
    public var clipThresholdDB: Float = LevelZone.clippingFromDB
    public var clipHoldSeconds: Double = 3

    public private(set) var peakDB: Float = Level.floorDB
    public private(set) var heldPeakDB: Float = Level.floorDB
    public private(set) var rmsDB: Float = Level.floorDB
    public private(set) var isClipping = false

    private var holdRemaining: Double = 0
    private var clipRemaining: Double = 0
    private var rmsLinear: Double = 0

    public init() {}

    /// The zone the meter shows, judged on the held peak.
    public var zone: LevelZone {
        isClipping ? .clipping : LevelZone(peakDBFS: heldPeakDB)
    }

    /// Feeds one buffer's linear peak and RMS, covering `seconds` of audio.
    public mutating func update(peak: Float, rms: Float, seconds: Double) {
        let dt = max(0, seconds)
        let incomingPeakDB = Level.dBFS(fromLinear: peak)
        let fall = peakFallDBPerSecond * Float(dt)

        peakDB = max(incomingPeakDB, peakDB - fall, Level.floorDB)

        if incomingPeakDB >= heldPeakDB {
            heldPeakDB = incomingPeakDB
            holdRemaining = peakHoldSeconds
        } else if holdRemaining > dt {
            holdRemaining -= dt
        } else {
            holdRemaining = 0
            heldPeakDB = max(incomingPeakDB, heldPeakDB - fall, Level.floorDB)
        }

        if rmsTimeConstant > 0 {
            let coefficient = 1 - exp(-dt / rmsTimeConstant)
            rmsLinear += (Double(rms) - rmsLinear) * coefficient
        } else {
            rmsLinear = Double(rms)
        }
        rmsDB = Level.dBFS(fromLinear: Float(rmsLinear))

        if incomingPeakDB >= clipThresholdDB {
            isClipping = true
            clipRemaining = clipHoldSeconds
        } else if clipRemaining > dt {
            clipRemaining -= dt
        } else {
            clipRemaining = 0
            isClipping = false
        }
    }

    public mutating func resetClip() {
        isClipping = false
        clipRemaining = 0
    }

    /// Returns the meter to silence, keeping its settings.
    public mutating func reset() {
        peakDB = Level.floorDB
        heldPeakDB = Level.floorDB
        rmsDB = Level.floorDB
        isClipping = false
        holdRemaining = 0
        clipRemaining = 0
        rmsLinear = 0
    }
}
