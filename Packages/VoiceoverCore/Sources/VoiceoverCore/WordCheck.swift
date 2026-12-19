import Foundation

/// Compares what was said in a take with what the cleaned copy says, to
/// catch a regenerated voice (Studio) changing a word. The transcribing is
/// done by the app (Apple's SpeechAnalyzer); this lines the words up and
/// reports the differences.
public enum WordCheck {
    public struct Word: Codable, Sendable, Equatable {
        public var text: String
        /// Seconds from the start of the cleaned copy (the original's times
        /// are shifted to match).
        public var start: Double
        public var end: Double

        public init(text: String, start: Double, end: Double) {
            self.text = text
            self.start = start
            self.end = end
        }
    }

    public struct Difference: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            /// Words in the original came out as other words.
            case changed
            /// Words in the original are gone.
            case missing
            /// Words appear that weren't in the original.
            case added
        }

        public var kind: Kind
        public var original: [String]
        public var cleaned: [String]
        /// Where it happens in the cleaned copy, in seconds.
        public var start: Double
        public var end: Double
    }

    public struct Result: Codable, Sendable, Equatable {
        public var differences: [Difference]
        /// Words in the original, for "all 42 words match".
        public var wordCount: Int

        public init(differences: [Difference], wordCount: Int) {
            self.differences = differences
            self.wordCount = wordCount
        }
    }

    /// Lowercased, without punctuation, so "School." matches "school".
    public static func normalise(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" })
    }

    /// The differences between two transcripts, in order. Words are matched
    /// by longest common subsequence on their normalised text; each run of
    /// unmatched words between matches is one difference.
    public static func compare(original: [Word], cleaned: [Word]) -> Result {
        let a = original.filter { !normalise($0.text).isEmpty }
        let b = cleaned.filter { !normalise($0.text).isEmpty }
        let na = a.map { normalise($0.text) }, nb = b.map { normalise($0.text) }
        let n = a.count, m = b.count

        // lengths[i][j]: LCS of a[i...] and b[j...].
        var lengths = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lengths[i][j] = na[i] == nb[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
                }
            }
        }

        var differences: [Difference] = []
        var i = 0, j = 0
        var pendingA: [Word] = [], pendingB: [Word] = []

        func flush() {
            guard !pendingA.isEmpty || !pendingB.isEmpty else { return }
            let kind: Difference.Kind = pendingA.isEmpty ? .added : pendingB.isEmpty ? .missing : .changed
            let timed = pendingB.isEmpty ? pendingA : pendingB
            differences.append(Difference(
                kind: kind,
                original: pendingA.map(\.text),
                cleaned: pendingB.map(\.text),
                start: timed.first!.start,
                end: timed.last!.end
            ))
            pendingA = []
            pendingB = []
        }

        while i < n || j < m {
            if i < n && j < m && na[i] == nb[j] {
                flush()
                i += 1
                j += 1
            } else if j < m && (i == n || lengths[i][j + 1] >= lengths[i + 1][j]) {
                pendingB.append(b[j])
                j += 1
            } else {
                pendingA.append(a[i])
                i += 1
            }
        }
        flush()
        return Result(differences: differences, wordCount: n)
    }
}
