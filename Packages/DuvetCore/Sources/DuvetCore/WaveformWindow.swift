import Foundation

/// The stretch of a recording the waveform shows: all of it, or zoomed in on
/// a part. In seconds, and never outside the recording.
public struct WaveformWindow: Equatable, Sendable {
    /// Zoomed in no further than this many seconds across.
    public static let shortest = 0.5

    public let whole: ClosedRange<Double>
    public private(set) var shown: ClosedRange<Double>

    public init(whole: ClosedRange<Double>) {
        self.whole = whole
        shown = whole
    }

    public var length: Double { shown.upperBound - shown.lowerBound }
    public var wholeLength: Double { whole.upperBound - whole.lowerBound }
    public var isZoomed: Bool { length < wholeLength - 1e-6 }
    public var canZoomIn: Bool { length > Self.shortest + 1e-6 }

    /// Shows `range`, moved or shortened as needed to stay in the recording.
    public mutating func show(_ range: ClosedRange<Double>) {
        let wanted = max(range.upperBound - range.lowerBound, Self.shortest)
        guard wanted < wholeLength else { shown = whole; return }
        let middle = (range.lowerBound + range.upperBound) / 2
        let lower = min(max(middle - wanted / 2, whole.lowerBound), whole.upperBound - wanted)
        shown = lower...(lower + wanted)
    }

    /// Zooms in (`factor` over 1) or out, keeping `time` where it is.
    public mutating func zoom(by factor: Double, around time: Double) {
        guard factor > 0, length > 0 else { return }
        let wanted = min(max(length / factor, Self.shortest), wholeLength)
        guard wanted < wholeLength else { shown = whole; return }
        let part = (min(max(time, shown.lowerBound), shown.upperBound) - shown.lowerBound) / length
        let lower = min(max(time - part * wanted, whole.lowerBound), whole.upperBound - wanted)
        shown = lower...(lower + wanted)
    }

    public mutating func pan(by seconds: Double) {
        show((shown.lowerBound + seconds)...(shown.upperBound + seconds))
    }

    /// An edit with room either side to hear and drag it.
    public mutating func show(edit range: ClosedRange<Double>) {
        let room = max(1.5, range.upperBound - range.lowerBound)
        show((range.lowerBound - room)...(range.upperBound + room))
    }
}

/// Dragging an edit in the waveform: either end, or all of it.
public enum EditGrip: Equatable, Sendable {
    case start, end, all

    /// `range` with this grip moved by `delta` seconds, kept inside `limits`
    /// and no shorter than `shortest`.
    public func move(_ range: ClosedRange<Double>, by delta: Double, within limits: ClosedRange<Double>,
                     shortest: Double = 0.03) -> ClosedRange<Double> {
        let length = range.upperBound - range.lowerBound
        switch self {
        case .start:
            let lower = max(limits.lowerBound, range.lowerBound + delta)
            return min(lower, range.upperBound - min(shortest, length))...range.upperBound
        case .end:
            let upper = min(limits.upperBound, range.upperBound + delta)
            return range.lowerBound...max(upper, range.lowerBound + min(shortest, length))
        case .all:
            guard length < limits.upperBound - limits.lowerBound else { return range }
            let lower = min(max(range.lowerBound + delta, limits.lowerBound), limits.upperBound - length)
            return lower...(lower + length)
        }
    }

    /// How far the edit at `range` can reach: to its neighbours, or the ends
    /// of `kept`.
    public static func limits(of range: ClosedRange<Double>, among others: [ClosedRange<Double>],
                              kept: ClosedRange<Double>) -> ClosedRange<Double> {
        let before = others.map(\.upperBound).filter { $0 <= range.lowerBound + 1e-6 }.max() ?? kept.lowerBound
        let after = others.map(\.lowerBound).filter { $0 >= range.upperBound - 1e-6 }.min() ?? kept.upperBound
        let lower = min(range.lowerBound, max(before, kept.lowerBound))
        return lower...max(range.upperBound, min(after, kept.upperBound))
    }
}
