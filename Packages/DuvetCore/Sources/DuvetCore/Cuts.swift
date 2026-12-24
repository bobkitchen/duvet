import Foundation

/// A stretch of a take that's taken out of the cleaned copy and exports.
public struct TakeCut: Codable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable {
        /// A long pause, shortened.
        case pause
        /// An earlier attempt at a phrase that was said again.
        case retake
        /// "Um", "uh" and the like.
        case filler
        /// Something said, then put right ("I'm 46, I mean I'm 48"), found
        /// by reading the words: the first version is cut.
        case correction
        /// Words the person selected and removed.
        case words
        /// A sound with no word on it: an "um" or false start the
        /// transcriber left out.
        case fumble
        /// A breath between phrases.
        case breath
    }

    public var startFrame: Int64
    public var endFrame: Int64
    public var sampleRate: Double
    public var kind: Kind

    public init(startFrame: Int64, endFrame: Int64, sampleRate: Double, kind: Kind) {
        self.startFrame = max(0, startFrame)
        self.endFrame = max(self.startFrame, endFrame)
        self.sampleRate = sampleRate
        self.kind = kind
    }

    public init(start: Double, end: Double, sampleRate: Double, kind: Kind) {
        self.init(startFrame: Int64((start * sampleRate).rounded()), endFrame: Int64((end * sampleRate).rounded()),
                  sampleRate: sampleRate, kind: kind)
    }

    public var startSeconds: Double { sampleRate > 0 ? Double(startFrame) / sampleRate : 0 }
    public var endSeconds: Double { sampleRate > 0 ? Double(endFrame) / sampleRate : 0 }
    public var seconds: ClosedRange<Double> { startSeconds...endSeconds }
}

/// Taking cuts out of audio, and finding a moment's place before and after.
public enum Cuts {
    /// Crossfade at each join, so a cut doesn't click.
    public static let crossfadeSeconds = 0.015

    /// `samples` with each range (in sample indices) taken out. Ranges may
    /// overlap or fall outside, partly or wholly; each join is crossfaded.
    public static func apply(_ samples: [Float], removing ranges: [Range<Int>], sampleRate: Double) -> [Float] {
        let merged = merge(ranges.map { $0.clamped(to: 0..<samples.count) }.filter { !$0.isEmpty })
        guard !merged.isEmpty else { return samples }
        let fade = max(1, Int(crossfadeSeconds * sampleRate))
        var out: [Float] = []
        out.reserveCapacity(samples.count)
        var position = 0
        for range in merged {
            out.append(contentsOf: samples[position..<range.lowerBound])
            position = range.upperBound
            // Fade from the audio before the cut into the end of the cut
            // itself, so the join is smooth and the length stays exact.
            let n = min(fade, out.count, range.count)
            guard n > 0 else { continue }
            let base = out.count - n
            for i in 0..<n {
                let t = Float(i + 1) / Float(n + 1)
                out[base + i] = out[base + i] * (1 - t) + samples[range.upperBound - n + i] * t
            }
        }
        out.append(contentsOf: samples[min(position, samples.count)...])
        return out
    }

    /// Sorted ranges with overlapping and touching ones joined.
    public static func merge(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// Converts between seconds in a take and seconds in an edited copy
    /// that starts at `origin` in the take and has `cuts` taken out.
    public struct Map: Sendable, Equatable {
        public var origin: Double
        /// Cuts after `origin`, merged and sorted, in seconds of the take.
        public var cuts: [ClosedRange<Double>]

        public init(origin: Double, cuts: [ClosedRange<Double>]) {
            self.origin = origin
            var merged: [ClosedRange<Double>] = []
            for cut in cuts.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                let lower = max(cut.lowerBound, origin)
                guard cut.upperBound > lower else { continue }
                if let last = merged.last, lower <= last.upperBound {
                    merged[merged.count - 1] = last.lowerBound...max(last.upperBound, cut.upperBound)
                } else {
                    merged.append(lower...cut.upperBound)
                }
            }
            self.cuts = merged
        }

        /// Seconds in the take for `edited` seconds into the copy.
        public func take(fromEdited edited: Double) -> Double {
            var time = origin + edited
            for cut in cuts where cut.lowerBound <= time {
                time += cut.upperBound - cut.lowerBound
            }
            return time
        }

        /// Seconds into the copy for `seconds` in the take; a moment inside
        /// a cut maps to where the cut was.
        public func edited(fromTake seconds: Double) -> Double {
            var removed = 0.0
            for cut in cuts {
                if seconds >= cut.upperBound { removed += cut.upperBound - cut.lowerBound }
                else if seconds > cut.lowerBound { removed += seconds - cut.lowerBound }
            }
            return max(0, seconds - origin - removed)
        }
    }
}

/// Suggested cuts found in a take's words: long pauses, retakes after a
/// fumble (keeping the last attempt), and fillers.
public enum EditSuggestions {
    public struct Suggestion: Sendable, Equatable, Identifiable {
        public var kind: TakeCut.Kind
        /// The stretch to take out, in seconds of the take.
        public var start: Double
        public var end: Double
        /// The words taken out ("I'm the vice pres"); empty for a pause.
        public var removed: String
        /// The words just after, that are kept ("I'm the vice president").
        public var kept: String
        /// How long the thing found lasts: a pause before it's shortened
        /// (longer than the cut), otherwise the cut itself.
        public var span: Double
        /// True when the cut can't land in a quiet moment and may sound
        /// abrupt: left out of Remove All, offered in review.
        public var rough: Bool
        /// Why it was suggested, when a reading of the words found it
        /// ("age 46 → 48").
        public var note: String?
        /// Other places the cut could go, to choose from by listening.
        public var check: JoinCheck?

        public init(kind: TakeCut.Kind, start: Double, end: Double, removed: String, kept: String,
                    span: Double? = nil, rough: Bool = false, note: String? = nil) {
            self.note = note
            self.kind = kind
            self.start = start
            self.end = end
            self.removed = removed
            self.kept = kept
            self.span = span ?? (end - start)
            self.rough = rough
        }

        public var id: String { "\(kind.rawValue)-\(Int((start * 1000).rounded()))-\(Int((end * 1000).rounded()))" }
    }

    /// Pauses longer than this are shortened...
    public static let longPause = 0.8
    /// ...to this.
    public static let keptPause = 0.4
    /// Words that say the last bit was wrong: "no, I don't", "actually",
    /// "sorry", "I mean", "wait".
    static let correctionCues: Set<String> = ["no", "actually", "sorry", "mean", "wait", "rather", "correction", "scratch"]
    /// Words that repeat on purpose: "good. Really good."
    /// Cues that say "starting that again": "I mean", "sorry", "actually".
    static let restartCues: Set<String> = ["mean", "sorry", "actually", "correction", "rather"]
    static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand",
    ]

    /// A token cut at a letter-digit join, as the transcriber sometimes
    /// runs words together ("I'm48" is "I'm" then "48").
    static func stem(_ token: String) -> String {
        guard let first = token.first else { return token }
        let isDigit: (Character) -> Bool = { $0.isNumber }
        return String(token.prefix { isDigit($0) == isDigit(first) })
    }

    /// "48", "forty-six" (normalized to "fortysix"), "I'm48" counts too.
    static func isNumber(_ token: String) -> Bool {
        if token.contains(where: \.isNumber) { return true }
        return numberWords.contains(token) || numberWords.contains { token.hasPrefix($0) && numberWords.contains(String(token.dropFirst($0.count))) }
    }

    static let intensifiers: Set<String> = ["really", "very", "so", "truly", "just", "much", "more", "most", "quite", "too"]
    static let fillers: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "er", "erm", "ah", "hmm", "mm", "mhm"]

    /// Finds suggestions among `words` (in seconds of the take), keeping to
    /// `within` (the trimmed part).
    public static func find(in words: [WordCheck.Word], within: ClosedRange<Double>? = nil) -> [Suggestion] {
        let tokens = words.map { normalize($0.text) }
        var found: [Suggestion] = []

        func before(_ i: Int) -> Double {
            i > 0 ? (words[i - 1].end + words[i].start) / 2 : max(0, words[i].start - 0.05)
        }
        func after(_ i: Int) -> Double {
            i + 1 < words.count ? (words[i].end + words[i + 1].start) / 2 : words[i].end + 0.05
        }
        func text(_ range: Range<Int>) -> String {
            range.map { words[$0].text }.joined(separator: " ")
        }

        // Retakes: a phrase said again soon after, with little in between.
        var i = 0
        while i < words.count {
            var best: (restart: Int, length: Int)?
            for j in (i + 1)..<min(words.count, i + 14) {
                var length = 0
                while j + length < words.count, i + length < j, !tokens[i + length].isEmpty,
                      tokens[i + length] == tokens[j + length] {
                    length += 1
                }
                let between = j - i - length
                // A fumble leaves at most a broken word before the restart,
                // or a few if the speaker stopped to start again.
                let paused = words[j].start - words[j - 1].end >= 0.25
                // "I live in Manchester. No, I don't. I live in Nairobi": a
                // spoken correction can put more words between the tries.
                // Only when the first try goes on past the repeated words
                // ("I live in Manchester"), not when it ends with them ("the
                // fifth of March, no, the sixth of March").
                let corrected = length >= 2 && between <= 8 && i + length < j
                    && !correctionCues.contains(tokens[i + length])
                    && ((i + length)..<j).contains { correctionCues.contains(tokens[$0]) }
                let isRetake = (length >= 3 && between <= (paused ? 3 : 1))
                    || (length == 2 && between <= (paused ? 1 : 0))
                    || corrected
                    || (length == 1 && j == i + 1 && tokens[i].count <= 4)  // "the the", "I I"
                if isRetake {
                    best = (j, length)
                    break
                }
            }
            if let best {
                found.append(Suggestion(
                    kind: .retake, start: before(i), end: before(best.restart),
                    removed: text(i..<best.restart),
                    kept: text(best.restart..<min(words.count, best.restart + max(best.length, 4)))
                ))
                i = best.restart
            } else {
                i += 1
            }
        }

        // Reworded endings: "Vice President of Programming. Emergency
        // Programming" or "of programming, actually emergency programming".
        // The first ending is taken out, with any "actually" or "sorry" after
        // it, and the new words before the repeat are kept.
        for index in words.indices {
            let token = tokens[index]
            guard token.count >= 4, !intensifiers.contains(token),
                  !found.contains(where: { $0.kind == .retake && $0.start <= words[index].start && words[index].end <= $0.end })
            else { continue }
            let breaks = words[index].text.last.map { ",.;:!?…".contains($0) } ?? false
                || (index + 1 < words.count && words[index + 1].start - words[index].end >= 0.25)
            guard breaks else { continue }
            for repeatAt in stride(from: index + 2, to: min(words.count, index + 6), by: 1) where tokens[repeatAt] == token {
                var firstNew = index + 1
                while firstNew < repeatAt, correctionCues.contains(tokens[firstNew]) { firstNew += 1 }
                let added = tokens[firstNew..<repeatAt]
                guard !added.isEmpty, added.count <= 2,
                      !added.contains(where: { intensifiers.contains($0) || correctionCues.contains($0) })
                else { break }
                found.append(Suggestion(
                    kind: .retake, start: before(index), end: before(firstNew),
                    removed: text(index..<firstNew),
                    kept: text(firstNew..<min(words.count, repeatAt + 3))
                ))
                break
            }
        }

        // A middle put right, with the same start and end: "the fifth of
        // March, no, the sixth of March" → "the sixth of March". The words
        // from the first difference to the second are taken out.
        for cue in words.indices where correctionCues.contains(tokens[cue]) && cue > 0 {
            var restart = cue + 1
            while restart < words.count, correctionCues.contains(tokens[restart]) || tokens[restart] == "i" && restart + 1 < words.count && tokens[restart + 1] == "mean" {
                restart += tokens[restart] == "i" ? 2 : 1
            }
            let last = cue - 1
            guard restart < words.count, tokens[last].count >= 2 else { continue }
            // The first try's ending, said again within a few words.
            guard let rejoin = (restart..<min(words.count, restart + 6)).first(where: { tokens[$0] == tokens[last] }) else { continue }
            var ending = 1
            while last - ending >= 0, rejoin - ending > restart, tokens[last - ending] == tokens[rejoin - ending] { ending += 1 }
            let secondMiddle = restart..<(rejoin - ending + 1)
            guard (1...3).contains(secondMiddle.count) else { continue }
            let firstStart = last - ending + 1 - secondMiddle.count
            guard firstStart >= 0 else { continue }
            // The same opening ("the"), then something different.
            var common = 0
            while common < secondMiddle.count - 1, tokens[firstStart + common] == tokens[restart + common] { common += 1 }
            guard common >= 1, tokens[firstStart + common] != tokens[restart + common] else { continue }
            let from = firstStart + common, to = restart + common
            guard !found.contains(where: { $0.start < before(to) && before(from) < $0.end }) else { continue }
            found.append(Suggestion(
                kind: .retake, start: before(from), end: before(to),
                removed: text(from..<to), kept: text(to..<min(words.count, to + 4))
            ))
        }

        // Corrections after "I mean", "sorry" or "actually": "I'm forty-six,
        // I mean I'm 48" or "it's 46, sorry, 48". The words from where the
        // new try starts over are taken out, with the cue.
        for cue in words.indices where restartCues.contains(tokens[cue])
            && (tokens[cue] != "mean" || (cue > 0 && tokens[cue - 1] == "i")) {
            let cueStart = tokens[cue] == "mean" ? cue - 1 : cue
            var restart = cue + 1
            while restart < words.count, restartCues.contains(tokens[restart]) { restart += 1 }
            guard restart < words.count, cueStart > 0 else { continue }
            let next = stem(tokens[restart])
            var from: Int?
            // Starts over from the same word: "I'm forty-six, I mean I'm 48".
            for i in stride(from: cueStart - 1, through: max(0, cueStart - 6), by: -1) where stem(tokens[i]) == next && !next.isEmpty {
                from = i
                break
            }
            // A number put right: "46, sorry, 48".
            if from == nil, isNumber(tokens[cueStart - 1]), isNumber(tokens[restart]) {
                var i = cueStart - 1
                while i > 0, isNumber(tokens[i - 1]) { i -= 1 }
                from = i
            }
            guard let from,
                  !found.contains(where: { $0.kind == .retake && $0.start < before(restart) && before(from) < $0.end })
            else { continue }
            found.append(Suggestion(
                kind: .retake, start: before(from), end: before(restart),
                removed: text(from..<restart),
                kept: text(restart..<min(words.count, restart + 4))
            ))
        }

        // Fillers.
        for (index, token) in tokens.enumerated() where fillers.contains(token) {
            // Tight to the word, so a long pause beside it is still its own cut.
            found.append(Suggestion(kind: .filler,
                                    start: max(before(index), words[index].start - 0.1),
                                    end: min(after(index), words[index].end + 0.1),
                                    removed: words[index].text, kept: ""))
        }

        // Long pauses, shortened to `keptPause`.
        for index in words.indices.dropFirst() {
            let gap = words[index].start - words[index - 1].end
            guard gap > longPause else { continue }
            let margin = keptPause / 2
            found.append(Suggestion(
                kind: .pause, start: words[index - 1].end + margin, end: words[index].start - margin,
                removed: "", kept: text(index..<min(words.count, index + 4)), span: gap
            ))
        }

        // Retakes and fillers win over a pause they overlap.
        let wordCuts = found.filter { $0.kind != .pause }
        found.removeAll { pause in
            pause.kind == .pause && wordCuts.contains { $0.start < pause.end && pause.start < $0.end }
        }
        if let within {
            found.removeAll { $0.start < within.lowerBound || $0.end > within.upperBound }
        }
        return found.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
    }

    /// Lower case, without punctuation, so "President," matches "president".
    static func normalize(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" })
    }
}

extension EditSuggestions {
    /// A correction as a reader of the words reported it: the words taken
    /// back, the words that put them right, and why.
    public struct Quote: Sendable, Equatable {
        public var mistake: String
        public var correction: String
        public var reason: String
        /// The mistake is exactly the words to cut and the correction
        /// starts right after it: no widening, no words skipped between.
        public var exact: Bool

        public init(mistake: String, correction: String, reason: String, exact: Bool = false) {
            self.exact = exact
            self.mistake = mistake
            self.correction = correction
            self.reason = reason
        }
    }

    /// Words that only announce or deny ("no", "sorry", "I mean", "I'm
    /// not"): a cut of nothing but these isn't a correction.
    static let announcing: Set<String> = [
        "no", "nope", "yes", "sorry", "actually", "i", "mean", "wait", "oh", "well", "not", "don't", "didn't",
        "isn't", "wasn't", "i'm", "it's", "that's", "let", "me", "rather", "correction", "and", "so", "um", "uh",
    ]

    /// Turns `quotes` into suggestions, keeping only those that hold up: the
    /// mistake is found in `words`, the correction starts within three words
    /// after it (its first two words, not just one: "of" alone is said
    /// everywhere), and the cut holds more than "no" or "sorry". When the
    /// correction starts over from words said just before the mistake ("I'm
    /// based in Manchester. No, I'm not. I'm based in Nairobi"), the cut
    /// starts from there.
    public static func corrections(from quotes: [Quote], in words: [WordCheck.Word]) -> [Suggestion] {
        let tokens = words.map { normalize($0.text) }
        func split(_ text: String) -> [String] {
            text.split(whereSeparator: \.isWhitespace)
                .flatMap { WordCheck.numberParts(String($0)) }
                .map { normalize($0) }.filter { !$0.isEmpty }
        }
        func same(_ a: String, _ b: String) -> Bool { a == b || (stem(a) == stem(b) && !stem(a).isEmpty) }
        func matches(_ needle: [String], at i: Int) -> Bool {
            i >= 0 && i + needle.count <= tokens.count && zip(needle, tokens[i...]).allSatisfy { same($0, $1) }
        }
        func before(_ i: Int) -> Double {
            i > 0 ? (words[i - 1].end + words[i].start) / 2 : max(0, words[i].start - 0.05)
        }

        var found: [Suggestion] = []
        for quote in quotes {
            let mistake = split(quote.mistake), correction = split(quote.correction)
            guard !mistake.isEmpty, mistake.count <= 20, !correction.isEmpty, mistake != correction else { continue }
            // The correction comes right after.
            let reach = quote.exact ? 1 : 4
            /// How many of the correction's words are said from `i` on.
            func agreed(at i: Int) -> Int {
                var said = 0
                for token in tokens[i...] where said < correction.count {
                    if said + 1 < correction.count, token == correction[said] + correction[said + 1] {
                        said += 2   // a number run onto the word: "I'm48"
                    } else if same(correction[said], token) {
                        said += 1
                    } else {
                        break
                    }
                }
                return said
            }
            // Where the most of it was said; the first such place.
            var best: (start: Int, restart: Int, agreed: Int)?
            for start in tokens.indices where matches(mistake, at: start) {
                let end = start + mistake.count
                for restart in end..<max(end, min(tokens.count, end + reach)) {
                    let count = agreed(at: restart)
                    guard count >= min(2, correction.count), count > best?.agreed ?? 0 else { continue }
                    best = (start, restart, count)
                }
            }
            if let (start, restart, _) = best {
                var from = start
                // Starting over: the correction's opening words were said
                // just before the mistake.
                for length in stride(from: min(4, correction.count), through: 2, by: -1) where !quote.exact {
                    let opening = Array(correction.prefix(length))
                    if let earlier = stride(from: start, through: max(0, start - 8), by: -1).first(where: { matches(opening, at: $0) }) {
                        from = earlier
                        break
                    }
                }
                let cut = from..<restart
                guard cut.count <= 20, tokens[cut].contains(where: { !announcing.contains($0) && !$0.isEmpty }),
                      !found.contains(where: { $0.start < before(restart) && before(from) < $0.end })
                else { continue }
                found.append(Suggestion(
                    kind: .correction, start: before(from), end: before(restart),
                    removed: cut.map { words[$0].text }.joined(separator: " "),
                    kept: (restart..<min(words.count, restart + 4)).map { words[$0].text }.joined(separator: " "),
                    note: quote.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : quote.reason
                ))
            }
        }
        return found.sorted { $0.start < $1.start }
    }

    /// The stretch to take out when `words[selection]` are removed: from
    /// halfway into the gap before the first to halfway into the gap after
    /// the last, so the pause left behind is the average of the two.
    public static func cutRange(removing selection: ClosedRange<Int>, of words: [WordCheck.Word]) -> ClosedRange<Double> {
        let first = selection.lowerBound, last = selection.upperBound
        let start = first > 0
            ? (words[first - 1].end + words[first].start) / 2
            : max(0, words[first].start - 0.05)
        let end = last + 1 < words.count
            ? (words[last].end + words[last + 1].start) / 2
            : words[last].end + 0.05
        return start...max(start, end)
    }
}
