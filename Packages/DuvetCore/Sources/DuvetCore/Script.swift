import Foundation

/// A script to read, with an optional name placeholder (`{name}`) and a
/// list of names to read it for, one take each.
public struct Script: Codable, Sendable, Equatable {
    public static let placeholder = "{name}"

    public var text: String
    /// People to record it for, in order; empty for a single script.
    public var names: [String]
    /// What each take is called; `{name}` is replaced. Used with names.
    public var takeName: String

    public init(text: String = "", names: [String] = [], takeName: String = Script.placeholder) {
        self.text = text
        self.names = names
        self.takeName = takeName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        names = try c.decodeIfPresent([String].self, forKey: .names) ?? []
        takeName = try c.decodeIfPresent(String.self, forKey: .takeName) ?? Script.placeholder
    }

    public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public var usesNames: Bool { text.contains(Script.placeholder) }

    /// The script for one person: `{name}` replaced, or left as is.
    public func lines(for name: String?) -> [ScriptLine] {
        ScriptLine.split(text, name: name)
    }

    /// The take's name for `name`, e.g. "Thank you, Margaret".
    public func takeName(for name: String) -> String {
        let template = takeName.trimmingCharacters(in: .whitespaces)
        let filled = (template.isEmpty ? Script.placeholder : template).replacingOccurrences(of: Script.placeholder, with: name)
        return filled.trimmingCharacters(in: .whitespaces)
    }
}

/// One line of a script as typed, which may be a whole paragraph, and its
/// words for following along.
public struct ScriptLine: Sendable, Equatable {
    public var text: String
    public var words: [ScriptWord]
    /// Where each word starts in `text`, in characters.
    var wordStarts: [Int]

    /// Lines are the script's own lines; blank lines are dropped.
    static func split(_ text: String, name: String?) -> [ScriptLine] {
        text.components(separatedBy: .newlines).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            var shown = ""
            var words: [ScriptWord] = []
            var starts: [Int] = []
            func add(_ piece: String) -> [ScriptWord] {
                let found = ScriptWord.placed(in: piece)
                starts += found.map { shown.count + $0.start }
                shown += piece
                return found.map(\.word)
            }
            var rest = Substring(line)
            while let range = rest.range(of: Script.placeholder) {
                words += add(String(rest[..<range.lowerBound]))
                // A name may be heard in any spelling, so its words match anything.
                let parts = add(name ?? Script.placeholder)
                if parts.isEmpty { starts.append(shown.count) }
                words += (parts.isEmpty ? [ScriptWord(text: "", isName: true)] : parts.map { ScriptWord(text: $0.text, isName: true) })
                rest = rest[range.upperBound...]
            }
            words += add(String(rest))
            return ScriptLine(text: shown, words: words, wordStarts: starts)
        }
    }
}

/// One line as it's shown: as much of a script line as fits across the
/// window. The reading is followed row by row.
public struct ScriptRow: Sendable, Equatable {
    public var text: String
    /// The script line it's part of.
    public var line: Int
    /// Its words, counted through the whole script as `ScriptFollower` does.
    public var words: Range<Int>
    /// Whether it's the first row of its line.
    public var startsLine: Bool

    /// Breaks `lines` into rows no wider than `width`, between words.
    /// `measure` gives the width of a piece of text.
    public static func rows(of lines: [ScriptLine], width: Double, measure: (String) -> Double) -> [ScriptRow] {
        let space = measure(" ")
        var widths: [Substring: Double] = [:]
        var rows: [ScriptRow] = []
        var wordsBefore = 0
        for (index, line) in lines.enumerated() {
            let first = rows.count
            var row: [Substring] = []
            var rowWidth = 0.0, rowEnd = 0, next = 0
            func finish() {
                let from = next
                while next < line.words.count, line.wordStarts[next] < rowEnd { next += 1 }
                rows.append(ScriptRow(text: row.joined(separator: " "), line: index,
                                      words: wordsBefore + from..<wordsBefore + next, startsLine: rows.count == first))
            }
            for token in line.text.split(whereSeparator: \.isWhitespace) {
                let tokenWidth = widths[token] ?? measure(String(token))
                widths[token] = tokenWidth
                if !row.isEmpty, rowWidth + space + tokenWidth > width {
                    finish()
                    row = []
                    rowWidth = 0
                }
                rowWidth += (row.isEmpty ? 0 : space) + tokenWidth
                row.append(token)
                rowEnd = line.text.distance(from: line.text.startIndex, to: token.endIndex)
            }
            // The last row takes whatever words are left.
            rowEnd = .max
            if !row.isEmpty { finish() }
            wordsBefore += line.words.count
        }
        return rows
    }
}

public struct ScriptWord: Sendable, Equatable {
    /// Normalised: lowercase, no punctuation.
    public var text: String
    /// Part of the person's name: matches any heard word.
    public var isName: Bool

    public init(text: String, isName: Bool = false) {
        self.text = text
        self.isName = isName
    }

    /// The words of `text`, with where each starts in characters.
    static func placed(in text: String) -> [(word: ScriptWord, start: Int)] {
        text.split(whereSeparator: { $0.isWhitespace || $0 == "—" || $0 == "–" || $0 == "/" }).flatMap { piece in
            let word = WordCheck.normalise(String(piece))
            let start = text.distance(from: text.startIndex, to: piece.startIndex)
            return word.isEmpty ? [] : expanded(word).map { (ScriptWord(text: $0), start) }
        }
    }

    func matches(_ heard: String) -> Bool {
        isName || text == heard || ScriptWord.sameNumber(text, heard)
    }

    /// "40" and "forty", "1st" and "first" are often transcribed either way.
    static func sameNumber(_ a: String, _ b: String) -> Bool {
        guard a.first?.isNumber == true || b.first?.isNumber == true else { return false }
        return spelled(a) == spelled(b)
    }

    private static func spelled(_ word: String) -> String {
        let digits = word.prefix { $0.isNumber }
        guard !digits.isEmpty, let value = Int(digits), value < 1_000_000 else { return word }
        let ordinal = word.count > digits.count
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = ordinal ? .ordinal : .spellOut
        if ordinal {
            formatter.numberStyle = .spellOut
            let words = formatter.string(from: NSNumber(value: value)) ?? word
            return WordCheck.normalise(ordinalWords(words))
        }
        return WordCheck.normalise(formatter.string(from: NSNumber(value: value)) ?? word)
    }

    /// "twenty-one" → "twenty-first", for "21st".
    private static func ordinalWords(_ words: String) -> String {
        let irregular = ["one": "first", "two": "second", "three": "third", "five": "fifth", "eight": "eighth", "nine": "ninth", "twelve": "twelfth"]
        var parts = words.split(whereSeparator: { $0 == " " || $0 == "-" }).map(String.init)
        guard var last = parts.popLast() else { return words }
        if let word = irregular[last] { last = word } else if last.hasSuffix("y") { last = String(last.dropLast()) + "ieth" } else { last += "th" }
        return (parts + [last]).joined(separator: " ")
    }

    /// Contractions as two words, so "couldn't" matches "could not".
    static func expanded(_ word: String) -> [String] {
        let whole = ["won't": ["will", "not"], "can't": ["can", "not"], "cannot": ["can", "not"], "shan't": ["shall", "not"],
                     "let's": ["let", "us"], "i'm": ["i", "am"], "it's": ["it", "is"], "that's": ["that", "is"],
                     "what's": ["what", "is"], "there's": ["there", "is"], "here's": ["here", "is"]]
        if let parts = whole[word] { return parts }
        for (suffix, rest) in [("n't", "not"), ("'re", "are"), ("'ll", "will"), ("'ve", "have"), ("'d", "would")] where word.hasSuffix(suffix) && word.count > suffix.count {
            return [String(word.dropLast(suffix.count)), rest]
        }
        return [word]
    }
}

/// Names for the script: one per line, or a CSV whose header has a column
/// called "name" (or "first name"), or a single column.
public enum ScriptNames {
    public static func parse(_ text: String) -> [String] {
        let rows = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = rows.first else { return [] }
        let separator: Character? = first.contains("\t") ? "\t" : (first.contains(",") || first.contains(";") ? (first.contains(";") && !first.contains(",") ? ";" : ",") : nil)
        guard let separator else { return rows.map(unquote) }
        let header = fields(first, separator: separator).map { $0.lowercased() }
        let wanted = ["name", "first name", "firstname", "first_name", "full name", "fullname"]
        if let column = header.firstIndex(where: { wanted.contains($0) }) {
            return rows.dropFirst().compactMap { row in
                let values = fields(row, separator: separator)
                guard column < values.count else { return nil }
                let value = values[column]
                return value.isEmpty ? nil : value
            }
        }
        // No name column: the first field of each row.
        return rows.compactMap { fields($0, separator: separator).first }.filter { !$0.isEmpty }
    }

    static func unquote(_ value: String) -> String {
        var v = value.trimmingCharacters(in: .whitespaces)
        if v.count >= 2, v.hasPrefix("\""), v.hasSuffix("\"") { v = String(v.dropFirst().dropLast()) }
        return v.replacingOccurrences(of: "\"\"", with: "\"")
    }

    /// One CSV row, with quoted fields that may hold the separator.
    static func fields(_ row: String, separator: Character) -> [String] {
        var out: [String] = []
        var field = ""
        var quoted = false
        var previous: Character?
        for ch in row {
            if ch == "\"" {
                if quoted, previous == "\"" { field.append("\"") ; previous = nil; continue }
                quoted.toggle()
            } else if ch == separator, !quoted {
                out.append(field.trimmingCharacters(in: .whitespaces))
                field = ""
            } else {
                field.append(ch)
            }
            previous = ch
        }
        out.append(field.trimmingCharacters(in: .whitespaces))
        return out.map { $0.replacingOccurrences(of: "\"\"", with: "\"") }
    }
}

/// Follows a reading through the script, word by word, as the speech
/// recogniser hears it. It only moves forward, within a window of upcoming
/// words, and needs more agreement the further it would jump, so ad-libs,
/// restarts and repeated phrases don't throw it.
public struct ScriptFollower: Sendable, Equatable {
    public let words: [ScriptWord]
    /// Where each line starts in `words`.
    public let lineStarts: [Int]
    /// The next word expected: everything before it has been read.
    public private(set) var position = 0
    /// Recent heard words, for checking a jump.
    private var recent: [String] = []

    /// How far ahead it looks for the next word.
    public static let window = 40

    public init(lines: [ScriptLine]) {
        var all: [ScriptWord] = []
        var starts: [Int] = []
        for line in lines {
            starts.append(all.count)
            all += line.words
        }
        words = all
        lineStarts = starts
    }

    /// The line being read: the one holding the next expected word.
    public var currentLine: Int {
        guard !lineStarts.isEmpty else { return 0 }
        let p = min(position, max(0, words.count - 1))
        return (lineStarts.lastIndex { $0 <= p }) ?? 0
    }

    public var isFinished: Bool { position >= words.count }

    /// Words are heard about a second and a half after they're said, which
    /// is about this many words.
    static let lead = 3

    /// The row being read, among the rows its lines were broken into. It
    /// moves on when the last few words of a row are left, as by then
    /// they've been said, but never before half the row was heard.
    public func currentRow(in rows: [ScriptRow]) -> Int {
        let p = min(position, max(0, words.count - 1))
        guard let row = rows.lastIndex(where: { $0.words.lowerBound <= p }) else { return 0 }
        let read = position - rows[row].words.lowerBound, left = rows[row].words.upperBound - position
        return left <= Self.lead && read > 0 && read >= left && row < rows.count - 1 ? row + 1 : row
    }

    /// This place, unless it's only a few words back from `shown`. The
    /// recogniser changes its mind about the last words it heard, and at the
    /// end of a row that would flick the script back and forth.
    public func steadied(from shown: ScriptFollower) -> ScriptFollower {
        shown.words == words && (1...3).contains(shown.position - position) ? shown : self
    }

    /// Takes in words as they're heard, in order.
    public mutating func hear(_ heard: [String]) {
        for word in heard { hear(word) }
    }

    public mutating func hear(_ raw: String) {
        let word = WordCheck.normalise(raw)
        guard !word.isEmpty else { return }
        let parts = ScriptWord.expanded(word)
        if parts.count > 1 {
            parts.forEach { hearOne($0) }
        } else {
            hearOne(word)
        }
    }

    private mutating func hearOne(_ word: String) {
        recent.append(word)
        if recent.count > 4 { recent.removeFirst() }
        guard position < words.count else { return }
        let end = min(words.count, position + Self.window)
        for j in position..<end where words[j].matches(word) {
            let jump = j - position
            // Words needed in agreement: the next word alone, two for a
            // short skip, three for a line or more.
            let needed = jump <= 1 ? 1 : (jump <= 6 ? 2 : 3)
            // A name matches anything, so it only counts when it's the
            // very next word; it's no evidence of a jump.
            if jump > 0, words[j].isName { continue }
            if agrees(endingAt: j, count: needed) {
                position = j + 1
                return
            }
        }
    }

    /// Whether the last `count` heard words match the script words ending at `index`.
    private func agrees(endingAt index: Int, count: Int) -> Bool {
        guard count <= recent.count, index - count + 1 >= 0 else { return false }
        for k in 0..<count {
            if !words[index - k].matches(recent[recent.count - 1 - k]) { return false }
        }
        return true
    }

    /// Moves to the start of the row `by` rows away (arrow keys).
    public mutating func nudge(byRows delta: Int, in rows: [ScriptRow]) {
        guard !rows.isEmpty else { return }
        position = rows[max(0, min(rows.count - 1, currentRow(in: rows) + delta))].words.lowerBound
        recent.removeAll()
    }
}

/// After a take: which script lines were skipped or changed.
public enum ScriptCheck {
    public struct Issue: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            /// Hardly any of the line was heard.
            case skipped
            /// Some of its words were missed or said differently.
            case changed
        }

        public var kind: Kind
        public var line: Int
        public var text: String
        /// The script's words that weren't heard.
        public var missing: [String]
    }

    public struct Result: Codable, Sendable, Equatable {
        public var issues: [Issue]
        public var lineCount: Int

        public init(issues: [Issue], lineCount: Int) {
            self.issues = issues
            self.lineCount = lineCount
        }
    }

    /// Lines up the script with what was heard (longest common subsequence,
    /// names matching anything) and reports each line that lost words: one
    /// missed word in a line of six or more is let go, as recognisers often
    /// split or join a word.
    public static func compare(lines: [ScriptLine], heard: [String]) -> Result {
        let words = lines.flatMap { $0.words }
        let said = heard.map(WordCheck.normalise).filter { !$0.isEmpty }.flatMap(ScriptWord.expanded)
        let n = words.count, m = said.count
        var lengths = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lengths[i][j] = words[i].matches(said[j]) ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
                }
            }
        }
        var matched = [Bool](repeating: false, count: n)
        var i = 0, j = 0
        while i < n && j < m {
            if words[i].matches(said[j]) && lengths[i][j] == lengths[i + 1][j + 1] + 1 {
                matched[i] = true; i += 1; j += 1
            } else if lengths[i + 1][j] >= lengths[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        var issues: [Issue] = []
        var start = 0
        for (index, line) in lines.enumerated() {
            let range = start..<(start + line.words.count)
            start = range.upperBound
            guard !range.isEmpty else { continue }
            let missing = range.filter { !matched[$0] && !words[$0].isName }
            let heardCount = range.count - missing.count
            if Double(heardCount) < 0.34 * Double(range.count) {
                issues.append(Issue(kind: .skipped, line: index, text: line.text, missing: missing.map { words[$0].text }))
            } else if missing.count >= 2 || (missing.count == 1 && range.count < 6) {
                issues.append(Issue(kind: .changed, line: index, text: line.text, missing: missing.map { words[$0].text }))
            }
        }
        return Result(issues: issues, lineCount: lines.count)
    }
}
