import Foundation

/// Checks a cut by listening: the seconds either side of the join are put
/// through a transcriber, which should hear every word that's kept and none
/// of the ones taken out.
public struct JoinCheck: Sendable, Equatable {
    /// What's played before the cut and after it, in seconds of the
    /// recording; the cut's own edges complete them.
    public var from: Double
    public var to: Double
    /// The words that should be heard.
    public var expected: [String]
    /// The places the cut could go, best first.
    public var places: [ClosedRange<Double>]

    /// Seconds of speech played on each side.
    static let context = 2.5

    /// `words[removed]` are taken out.
    init?(removing removed: Range<Int>, of words: [WordCheck.Word], within: ClosedRange<Double>, places: [ClosedRange<Double>]) {
        guard places.count > 1, removed.lowerBound > 0 || removed.upperBound < words.count else { return nil }
        let before = words[..<removed.lowerBound].filter { $0.start >= words[removed.lowerBound].start - Self.context && $0.start >= within.lowerBound }
        let last = words[removed.upperBound - 1].end
        let after = words[removed.upperBound...].filter { $0.end <= last + Self.context && $0.end <= within.upperBound + 0.05 }
        guard let first = places.first else { return nil }
        from = max(within.lowerBound, (before.first?.start ?? first.lowerBound) - 0.1)
        to = min(within.upperBound, (after.last?.end ?? first.upperBound) + 0.1)
        expected = (before + after).map { EditSuggestions.normalize($0.text) }.filter { !$0.isEmpty }
        self.places = places
        guard !expected.isEmpty else { return nil }
    }

    /// The audio to listen to for one place.
    public func audio(for place: ClosedRange<Double>, from samples: [Float], sampleRate: Double) -> [Float] {
        func frame(_ seconds: Double) -> Int { min(samples.count, max(0, Int((seconds * sampleRate).rounded()))) }
        let a = frame(from), b = max(a, frame(place.lowerBound)), c = frame(place.upperBound), d = max(c, frame(to))
        return Array(samples[a..<b]) + Array(samples[c..<d])
    }

    /// How many words were lost, added or changed.
    public func mistakes(heard: [WordCheck.Word]) -> Int {
        let heard = WordCheck.splittingNumbers(heard).map { EditSuggestions.normalize($0.text) }.filter { !$0.isEmpty }
        var row = Array(0...heard.count)
        for (i, word) in expected.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, other) in heard.enumerated() {
                let next = min(row[j] + 1, row[j + 1] + 1, diagonal + (word == other ? 0 : 1))
                diagonal = row[j + 1]
                row[j + 1] = next
            }
        }
        return row[heard.count]
    }
}
