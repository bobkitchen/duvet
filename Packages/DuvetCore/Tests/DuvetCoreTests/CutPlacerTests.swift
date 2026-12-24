import Foundation
import Testing
@testable import DuvetCore

@Suite("Placing cuts")
struct CutPlacerTests {
    static let rate = 16_000.0

    /// A made-up word: a 120 Hz voice whose resonances change every 60 ms,
    /// the same way every time for the same `seed`.
    static func word(_ seed: UInt64, _ seconds: Double = 0.36) -> [Float] {
        var random = SeededNoise(seed: seed * 7_919)
        let piece = 0.06, count = Int((seconds / piece).rounded(.up))
        let shapes = (0..<count).map { _ in
            [Double.random(in: 250...900, using: &random), .random(in: 900...2_400, using: &random), .random(in: 2_400...5_000, using: &random)]
        }
        return (0..<Int(seconds * rate)).map { i in
            let t = Double(i) / rate, shape = shapes[min(count - 1, Int(t / piece))]
            var sum = 0.0
            for h in 1...50 {
                let f = 120.0 * Double(h)
                let weight = zip(shape, [1.0, 0.6, 0.35]).reduce(0) { $0 + $1.1 * exp(-pow((f - $1.0) / 180, 2)) }
                sum += weight * sin(2 * .pi * f * t + 2.4 * Double(h))
            }
            return Float(sum * 0.06)
        }
    }

    static func quiet(_ seconds: Double, seed: UInt64 = 1) -> [Float] {
        var random = SeededNoise(seed: seed)
        return (0..<Int(seconds * rate)).map { _ in Float.random(in: -0.0005...0.0005, using: &random) }
    }

    /// Joins the pieces, giving each word its true times.
    static func take(_ pieces: [(text: String?, samples: [Float])]) -> (x: [Float], words: [WordCheck.Word]) {
        var x: [Float] = [], words: [WordCheck.Word] = []
        for piece in pieces {
            let start = Double(x.count) / rate
            x += piece.samples
            if let text = piece.text { words.append(.init(text: text, start: start, end: Double(x.count) / rate)) }
        }
        return (x, words)
    }

    static func shifted(_ words: [WordCheck.Word], _ i: Int, by seconds: Double) -> [WordCheck.Word] {
        var words = words
        words[i].start += seconds
        return words
    }

    static func cut(_ selection: ClosedRange<Int>, of words: [WordCheck.Word], from x: [Float]) -> ClosedRange<Double> {
        let cut = Tidy.cut(removing: selection, of: words, from: x, sampleRate: rate, within: 2...(Double(x.count) / rate), roomTone: 0..<32_000)
        return cut.start...cut.end
    }

    @Test(arguments: [-0.08, 0, 0.08])
    func aWordAfterAGapIsCutBeforeItsSoundStarts(late: Double) {
        // "house | you sold | I live": pauses before both.
        let (x, words) = Self.take([
            (nil, Self.quiet(2)), ("house", Self.word(1)), (nil, Self.quiet(0.3, seed: 2)), ("you", Self.word(14, 0.24)), ("sold", Self.word(3)),
            (nil, Self.quiet(0.3, seed: 3)), ("I", Self.word(2, 0.24)), ("live", Self.word(4)), (nil, Self.quiet(0.4, seed: 4)),
        ])
        let range = Self.cut(1...2, of: Self.shifted(Self.shifted(words, 1, by: late), 3, by: -late), from: x)
        // No scrap of either word, and the pause before it left as it was.
        #expect(range.lowerBound <= words[1].start && range.lowerBound > words[1].start - 0.03, "\(range)")
        #expect(range.upperBound <= words[3].start && range.upperBound > words[3].start - 0.03, "\(range)")
    }

    @Test(arguments: [-0.06, 0, 0.06])
    func wordsSaidAgainWithoutAGapAreLinedUp(late: Double) {
        // "I'm the vice of | the vice president", all run together.
        let (x, words) = Self.take([
            (nil, Self.quiet(2)), ("I'm", Self.word(5)), ("the", Self.word(6)), ("vice", Self.word(7)), ("of", Self.word(8)),
            ("the", Self.word(6)), ("vice", Self.word(7)), ("president", Self.word(9)), (nil, Self.quiet(0.4, seed: 4)),
        ])
        let range = Self.cut(1...3, of: Self.shifted(words, 1, by: late), from: x)
        // Exactly one attempt comes out, wherever in it the join falls.
        let whole = words[4].start - words[1].start
        #expect(abs(range.upperBound - range.lowerBound - whole) < 0.012, "\(range)")
    }

    @Test func aJoinInTheMiddleOfSoundIsMarkedRough() throws {
        let (x, words) = Self.take([
            (nil, Self.quiet(2)), ("one", Self.word(10)), ("two", Self.word(11)), ("three", Self.word(12)), ("four", Self.word(13)), (nil, Self.quiet(0.4, seed: 4)),
        ])
        let track = try #require(LevelTrack(x, sampleRate: Self.rate, within: 2...(Double(x.count) / Self.rate), roomTone: 0..<32_000))
        let suggestion = EditSuggestions.Suggestion(kind: .words, start: words[1].start, end: words[2].start, removed: "two", kept: "three")
        let placed = try #require(Tidy.betweenWords(suggestion, samples: x, in: track, within: 2...(Double(x.count) / Self.rate), words: words))
        #expect(placed.rough)
        // Never into the middle of the word before.
        #expect(placed.start > (words[0].start + words[0].end) / 2)
    }

    @Test func removingTheLastWordStaysInsideTheRecording() {
        let (x, words) = Self.take([(nil, Self.quiet(2)), ("one", Self.word(10)), (nil, Self.quiet(0.2)), ("two", Self.word(11))])
        let range = Self.cut(1...1, of: words, from: x)
        #expect(range.lowerBound >= 2 && range.upperBound <= Double(x.count) / Self.rate && range.upperBound > range.lowerBound)
    }

    @Test func listeningChoosesThePlaceThatKeepsEveryWord() throws {
        let words = ["in", "the", "kingdom", "and", "I", "had", "I", "have", "a", "dog"].enumerated()
            .map { WordCheck.Word(text: $1, start: 2 + Double($0) * 0.3, end: 2.25 + Double($0) * 0.3) }
        let check = try #require(JoinCheck(removing: 4..<6, of: words, within: 2...5, places: [2.9...3.8, 3.2...3.8]))
        #expect(check.expected == ["in", "the", "kingdom", "and", "i", "have", "a", "dog"])
        func heard(_ text: String) -> [WordCheck.Word] { text.split(separator: " ").map { .init(text: String($0), start: 0, end: 0) } }
        #expect(check.mistakes(heard: heard("In the kingdom, and I have a dog.")) == 0)
        #expect(check.mistakes(heard: heard("In the kingdom. I have a dog.")) == 1)
        #expect(check.mistakes(heard: []) == 8)
        // The sound either side of the cut, joined.
        let samples = [Float](repeating: 0.1, count: 60_000)
        let seconds = Double(check.audio(for: 3.2...3.8, from: samples, sampleRate: 10_000).count) / 10_000
        #expect(abs(seconds - (check.to - check.from - 0.6)) < 0.001)
    }

    /// Words deleted at the very end all go, the last one too.
    @Test(arguments: [1...2, 0...2, 2...2])
    func deletingToTheEndTakesTheLastWord(selection: ClosedRange<Int>) throws {
        let (x, words) = Self.take([(nil, Self.quiet(2)), ("one", Self.word(1)), (nil, Self.quiet(0.15)), ("two", Self.word(2)),
                                    (nil, Self.quiet(0.15)), ("three", Self.word(3)), (nil, Self.quiet(0.6))])
        let cut = Tidy.cut(removing: selection, of: words, from: x, sampleRate: Self.rate, within: 2...(Double(x.count) / Self.rate), roomTone: 0..<32_000)
        #expect(cut.end >= words[2].end - 0.02, "\(cut.end) of \(words[2].end)")
        #expect(abs(cut.start - words[selection.lowerBound].start) < 0.15)
    }
}
