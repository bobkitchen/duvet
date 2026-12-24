import Foundation

/// One pass over a take that finds everything worth tidying: retakes and
/// repeated words and fillers in the words, and in the audio the long pauses,
/// the "ums" the transcriber left out, and breaths.
public enum Tidy {
    /// How much to look for.
    public enum Strength: String, CaseIterable, Codable, Sendable {
        /// Only the obvious: retakes, fillers, pauses over 1.2 s.
        case gentle
        /// Adds sounds with no words on them, breaths, and pauses over 0.8 s.
        case normal
        /// Pauses over 0.5 s and shorter fumbles too.
        case thorough

        public var pauseLongerThan: Double {
            switch self {
            case .gentle: 1.2
            case .normal: 0.8
            case .thorough: 0.5
            }
        }

        var listensForSounds: Bool { self != .gentle }

        /// The shortest wordless sound counted as a fumble.
        var shortestFumble: Double { self == .thorough ? 0.1 : 0.15 }
    }

    /// How much of a pause is left after a sentence, a comma, or mid-phrase.
    public static let keptAfterSentence = 0.6
    public static let keptAfterComma = 0.4
    public static let keptMidPhrase = 0.3

    /// Everything to tidy inside `within` (seconds of the take), sorted, in
    /// seconds of the take. `roomTone` (frames) is what silence sounds like.
    public static func find(_ samples: [Float], sampleRate: Double, within: ClosedRange<Double>,
                            roomTone: Range<Int>? = nil, words: [WordCheck.Word],
                            strength: Strength = .normal,
                            corrections: [EditSuggestions.Suggestion] = []) -> [EditSuggestions.Suggestion] {
        let inside = words.filter { $0.end > within.lowerBound && $0.start < within.upperBound }
        var found = EditSuggestions.find(in: words, within: within).filter { $0.kind != .pause }
        // Corrections found by reading the words, where the word patterns
        // found nothing.
        for correction in corrections
        where correction.start >= within.lowerBound && correction.end <= within.upperBound
            && !found.contains(where: { $0.start < correction.end && correction.start < $0.end }) {
            found.append(correction)
        }
        guard let track = LevelTrack(samples, sampleRate: sampleRate, within: within, roomTone: roomTone) else {
            return found.sorted { $0.start < $1.start }
        }

        // Without words, every phrase would look like a wordless sound.
        if strength.listensForSounds, !inside.isEmpty {
            for sound in sounds(in: track, samples: samples, words: inside, strength: strength)
            where !found.contains(where: { overlaps($0, sound) }) {
                found.append(sound)
            }
        }
        let pauses = PauseFinder.find(in: track, longerThan: strength.pauseLongerThan, words: inside) { before in
            keep(after: before)
        }
        for var pause in pauses {
            // A pause running into something else found (an "um" right after
            // it, say) stops short of it rather than being lost.
            for other in found where other.kind != .breath && overlaps(other, pause) {
                if other.start > pause.start { pause.end = min(pause.end, other.start - 0.06) }
                if other.end < pause.end { pause.start = max(pause.start, other.end + 0.06) }
                if other.start <= pause.start && other.end >= pause.end { pause.end = pause.start }
            }
            guard pause.end - pause.start >= 0.15 else { continue }
            // A pause swallows a breath inside it.
            found.removeAll { $0.kind == .breath && overlaps($0, pause) }
            found.append(pause)
        }
        return found.map { suggestion in
            var smoothed = betweenWords(suggestion, samples: samples, in: track, within: within, words: words)
                ?? smooth(outToQuiet(suggestion, in: track, words: words), in: track)
            // The track starts on a 20 ms frame; keep cuts inside the range.
            smoothed.start = max(smoothed.start, within.lowerBound)
            smoothed.end = min(smoothed.end, within.upperBound)
            return smoothed
        }
            .filter { $0.end - $0.start > 0.03 }
            .sorted { $0.start < $1.start }
    }

    /// How long a pause stays after `word`: longer at the end of a sentence.
    static func keep(after word: WordCheck.Word?) -> Double {
        guard let last = word?.text.trimmingCharacters(in: .whitespaces).last else { return keptMidPhrase }
        if ".?!…".contains(last) { return keptAfterSentence }
        if ",;:—–-".contains(last) { return keptAfterComma }
        return keptMidPhrase
    }

    static func overlaps(_ a: EditSuggestions.Suggestion, _ b: EditSuggestions.Suggestion) -> Bool {
        a.start < b.end && b.start < a.end
    }

    /// Sounds between the words with no word on them: a voiced one is a
    /// fumble ("um", a broken-off syllable); a quiet, hissy one is a breath.
    static func sounds(in track: LevelTrack, samples: [Float], words: [WordCheck.Word],
                       strength: Strength) -> [EditSuggestions.Suggestion] {
        let runs = track.runs(below: track.threshold(0.2), above: true, bridge: 2)
        var found: [EditSuggestions.Suggestion] = []
        for run in runs {
            let a = track.seconds(run.lowerBound), b = track.seconds(run.upperBound)
            let length = b - a
            guard length >= 0.08, length <= 1.5 else { continue }
            // Most of it must lie outside every word.
            let covered = words.reduce(0.0) { $0 + max(0, min(b, $1.end) - max(a, $1.start)) }
            guard covered < 0.25 * length else { continue }

            let peak = track.levels[run].max() ?? track.silence
            let crossings = zeroCrossingsPerSecond(samples, from: a, to: b, sampleRate: track.sampleRate)
            let hissy = crossings > 2500
            let isBreath = hissy && peak < track.speech - 4
            if !isBreath {
                guard length >= strength.shortestFumble, peak >= track.threshold(0.5) else { continue }
            }
            // Out to the quiet either side, but never into a word.
            let before = words.last { $0.end <= a + 0.05 }?.end ?? track.seconds(0)
            let after = words.first { $0.start >= b - 0.05 }?.start ?? track.seconds(track.levels.count)
            let start = max(before, a - 0.04), end = min(after, b + 0.04)
            guard end > start else { continue }
            let next = words.first { $0.start >= b - 0.05 }?.text ?? ""
            found.append(EditSuggestions.Suggestion(kind: isBreath ? .breath : .fumble, start: start, end: end,
                                                    removed: "", kept: next))
        }
        return found + hesitations(in: track, samples: samples, runs: runs, words: words, strength: strength)
    }

    /// How long a word can plausibly last: longer than this and the
    /// transcriber has stretched it over something else.
    static func plausibleLength(of word: WordCheck.Word) -> Double {
        0.25 + 0.09 * Double(EditSuggestions.normalize(word.text).count)
    }

    /// "Uhhh"s hidden inside a word: the transcriber often stretches the
    /// word after a hesitation back over it ("roads" lasting two seconds).
    /// Inside such a word, a sustained, steady, voiced sound quieter than the
    /// speech, with other speech beside it, is taken to be the hesitation.
    static func hesitations(in track: LevelTrack, samples: [Float], runs: [Range<Int>], words: [WordCheck.Word],
                            strength: Strength) -> [EditSuggestions.Suggestion] {
        var found: [EditSuggestions.Suggestion] = []
        let shortest = strength == .thorough ? 0.25 : 0.3
        for word in words where word.end - word.start > plausibleLength(of: word) {
            let span = (word.start - 0.05)...(word.end + 0.05)
            let inside = runs.indices.filter {
                track.seconds(runs[$0].upperBound) > word.start && track.seconds(runs[$0].lowerBound) < word.end
            }
            for index in inside {
                let run = runs[index]
                let a = track.seconds(run.lowerBound), b = track.seconds(run.upperBound)
                guard span.contains(a), span.contains(b), b - a >= shortest, b - a <= 2.5 else { continue }
                // The word itself must be somewhere else in its span.
                let rest = inside.filter { $0 != index }.reduce(0.0) { total, other in
                    let r = runs[other]
                    return total + max(0, min(word.end, track.seconds(r.upperBound)) - max(word.start, track.seconds(r.lowerBound)))
                }
                guard rest >= 0.15 else { continue }
                let levels = track.levels[run].sorted()
                let median = levels[levels.count / 2]
                let steady = Double(levels.filter { abs($0 - median) <= 4 }.count) / Double(levels.count)
                guard median < track.speech - 3, (levels.last ?? median) < track.speech + 2, steady >= 0.7,
                      zeroCrossingsPerSecond(samples, from: a, to: b, sampleRate: track.sampleRate) < 2500 else { continue }
                // Out into the quiet either side, but not into the next sound.
                let before = index > 0 ? track.seconds(runs[index - 1].upperBound) : track.seconds(0)
                let after = index + 1 < runs.count ? track.seconds(runs[index + 1].lowerBound) : track.seconds(track.levels.count)
                let start = max(before, a - 0.06), end = min(after, b + 0.06)
                found.append(EditSuggestions.Suggestion(kind: .fumble, start: start, end: end, removed: "", kept: word.text))
            }
        }
        return found
    }

    static func zeroCrossingsPerSecond(_ samples: [Float], from a: Double, to b: Double, sampleRate: Double) -> Double {
        let lower = max(0, Int(a * sampleRate)), upper = min(samples.count, Int(b * sampleRate))
        guard upper - lower > 1 else { return 0 }
        var count = 0
        for i in (lower + 1)..<upper where (samples[i] >= 0) != (samples[i - 1] >= 0) { count += 1 }
        return Double(count) / (Double(upper - lower) / sampleRate)
    }

    /// Where to cut to take out `words[selection]`, placed by the sound so
    /// the join is hard to hear.
    public static func cut(removing selection: ClosedRange<Int>, of words: [WordCheck.Word], from samples: [Float],
                           sampleRate: Double, within: ClosedRange<Double>, roomTone: Range<Int>?) -> EditSuggestions.Suggestion {
        let plain = EditSuggestions.cutRange(removing: selection, of: words)
        let suggestion = EditSuggestions.Suggestion(kind: .words, start: plain.lowerBound, end: plain.upperBound, removed: "", kept: "")
        guard let track = LevelTrack(samples, sampleRate: sampleRate, within: within, roomTone: roomTone) else { return suggestion }
        // With no word kept after it there's nothing to join to, and the last
        // word cut would be taken for the next one kept.
        let joins = selection.upperBound + 1 < words.count
        var placed = (joins ? betweenWords(suggestion, samples: samples, in: track, within: within, words: words) : nil)
            ?? smooth(suggestion, in: track)
        placed.start = max(placed.start, within.lowerBound)
        placed.end = min(placed.end, within.upperBound)
        return placed.start < placed.end ? placed : suggestion
    }

    /// A cut made from words, placed by its sound: see `CutPlacer`. Nil for
    /// the cuts that are found by their sound in the first place.
    static func betweenWords(_ suggestion: EditSuggestions.Suggestion, samples: [Float], in track: LevelTrack,
                             within: ClosedRange<Double>, words: [WordCheck.Word]) -> EditSuggestions.Suggestion? {
        guard [.retake, .correction, .words].contains(suggestion.kind) else { return nil }
        // The first word cut and the first word kept after it.
        let middle = (suggestion.start + suggestion.end) / 2
        guard let first = words.indices.min(by: { abs(words[$0].start - suggestion.start) < abs(words[$1].start - suggestion.start) }),
              let next = words.indices.min(by: { abs(words[$0].start - suggestion.end) < abs(words[$1].start - suggestion.end) }),
              first < next, words[first].start < middle, words[next].start > middle else { return nil }
        func edge(_ i: Int) -> CutPlacer.Edge {
            CutPlacer.Edge(seconds: words[i].start, earliest: i > 0 ? (words[i - 1].start + words[i - 1].end) / 2 : 0)
        }
        let placer = CutPlacer(samples, sampleRate: track.sampleRate, within: within, silence: track.silence, speech: track.speech)
        let repeated = EditSuggestions.normalize(words[first].text) == EditSuggestions.normalize(words[next].text)
        let places = placer.places(start: edge(first), end: edge(next), repeated: repeated)
        guard let placed = places.first else { return nil }
        var result = suggestion
        result.start = placed.start
        result.end = placed.end
        result.span = placed.end - placed.start
        result.rough = !placed.clean
        result.check = JoinCheck(removing: first..<next, of: words, within: within, places: places.map { $0.start...$0.end })
        return result
    }

    /// Moves each edge of a cut to the quietest moment within 60 ms, so the
    /// join falls in a gap; if an edge still lands in the voice the cut is
    /// marked rough.
    /// A word's times can stop short of its sound (a held "ummm" outlasts
    /// the time it's given), so a cut made from words that ends on voice is
    /// taken on into the gap before the next word, to where it goes quiet.
    static func outToQuiet(_ suggestion: EditSuggestions.Suggestion, in track: LevelTrack,
                           words: [WordCheck.Word]) -> EditSuggestions.Suggestion {
        if suggestion.kind == .filler { return fillerExtent(suggestion, in: track, words: words) }
        guard suggestion.kind == .retake || suggestion.kind == .correction else { return suggestion }
        let quiet = track.threshold(0.35)
        let frame = Double(track.hop) / track.sampleRate
        var result = suggestion
        if let next = words.first(where: { $0.start >= suggestion.end - 0.05 }) {
            let limit = min(next.start - 0.02, suggestion.end + 0.4)
            var i = track.index(at: suggestion.end)
            while i < track.levels.count, track.seconds(i) < limit, track.levels[i] >= quiet { i += 1 }
            if i > track.index(at: suggestion.end), track.seconds(i) < limit { result.end = track.seconds(i) + frame / 2 }
        }
        if let previous = words.last(where: { $0.end <= suggestion.start + 0.05 }) {
            let limit = max(previous.end + 0.02, suggestion.start - 0.4)
            var i = track.index(at: suggestion.start)
            while i > 0, track.seconds(i) > limit, track.levels[i] >= quiet { i -= 1 }
            if i < track.index(at: suggestion.start), track.seconds(i) > limit { result.start = track.seconds(i) + frame / 2 }
        }
        return result
    }

    /// An "um" is cut by its sound, not its word time: a held "uhhh" can last
    /// far longer than the transcriber says. The cut takes in the whole
    /// voiced stretch around the word, up to the next word, from just before
    /// it starts to just before the next word, so the pause after the word
    /// before is kept as it was.
    static func fillerExtent(_ suggestion: EditSuggestions.Suggestion, in track: LevelTrack,
                             words: [WordCheck.Word]) -> EditSuggestions.Suggestion {
        let inside = words.filter { ($0.start + $0.end) / 2 >= suggestion.start && ($0.start + $0.end) / 2 <= suggestion.end }
        guard let first = inside.first, let last = inside.last else { return suggestion }
        let previousEnd = words.last { $0.end <= first.start + 0.01 && $0.start < first.start }?.end ?? track.seconds(0)
        let nextStart = words.first { $0.start >= last.end - 0.01 && $0.end > last.end }?.start ?? track.seconds(track.levels.count)
        // Voiced stretches between the neighbouring words, small dips bridged.
        let voiced = track.runs(below: track.threshold(0.3), above: true, bridge: 5)
        let near = (first.start - 0.1)...(last.end + 0.1)
        let runs = voiced.map { (track.seconds($0.lowerBound), track.seconds($0.upperBound)) }
            .filter { $0.0 >= previousEnd - 0.02 && $0.0 < nextStart - 0.06 }
        // The stretch on the word, and any that follow it before the next word.
        guard let on = runs.firstIndex(where: { $0.1 >= near.lowerBound && $0.0 <= near.upperBound }) else { return suggestion }
        let a = max(runs[on].0, previousEnd + 0.02)
        let b = runs[on...].last { $0.0 < nextStart - 0.1 }.map { $0.1 } ?? runs[on].1
        let after = max(0, nextStart - b)
        var result = suggestion
        result.start = max(previousEnd + 0.02, a - 0.04)
        result.end = after > 0.1 ? nextStart - 0.08 : b + after / 2
        return result
    }

    static func smooth(_ suggestion: EditSuggestions.Suggestion, in track: LevelTrack) -> EditSuggestions.Suggestion {
        let reach = 3  // frames of 20 ms
        func quietest(near seconds: Double, limit: ClosedRange<Double>) -> Double {
            let centre = track.index(at: seconds)
            var best = centre
            for i in max(0, centre - reach)...min(track.levels.count - 1, centre + reach) {
                let time = track.seconds(i) + Double(track.hop) / track.sampleRate / 2
                guard limit.contains(time) else { continue }
                if track.levels[i] < track.levels[best] { best = i }
            }
            return best == centre ? seconds : track.seconds(best) + Double(track.hop) / track.sampleRate / 2
        }
        var smoothed = suggestion
        let middle = (suggestion.start + suggestion.end) / 2
        let edgeOfRange = track.seconds(0)...track.seconds(track.levels.count)
        if suggestion.start > edgeOfRange.lowerBound + 0.01 {
            smoothed.start = quietest(near: suggestion.start, limit: edgeOfRange.lowerBound...middle)
        }
        if suggestion.end < edgeOfRange.upperBound - 0.01 {
            smoothed.end = quietest(near: suggestion.end, limit: middle...edgeOfRange.upperBound)
        }
        let loud = track.threshold(0.5)
        let startLoud = smoothed.start > edgeOfRange.lowerBound + 0.01 && track.levels[track.index(at: smoothed.start)] >= loud
        let endLoud = smoothed.end < edgeOfRange.upperBound - 0.01 && track.levels[track.index(at: smoothed.end)] >= loud
        smoothed.rough = startLoud || endLoud
        if suggestion.kind != .pause { smoothed.span = smoothed.end - smoothed.start }
        return smoothed
    }
}
