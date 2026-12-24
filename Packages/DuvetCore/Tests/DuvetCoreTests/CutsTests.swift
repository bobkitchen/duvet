import Foundation
import Testing
@testable import DuvetCore

@Suite("Cuts and edit suggestions")
struct CutsTests {
    /// Words spoken one after another, 0.3 s each with 0.1 s between,
    /// with extra pauses after the words at the given indices.
    func words(_ text: String, pauses: [Int: Double] = [:]) -> [WordCheck.Word] {
        var time = 1.0
        return text.split(separator: " ").enumerated().map { index, word in
            let w = WordCheck.Word(text: String(word), start: time, end: time + 0.3)
            time += 0.4 + (pauses[index] ?? 0)
            return w
        }
    }

    @Test func aRetakeKeepsTheLastAttempt() {
        let w = words("I'm the vice pres I'm the vice president of emergencies")
        let found = EditSuggestions.find(in: w)
        #expect(found.count == 1)
        let s = found[0]
        #expect(s.kind == .retake)
        #expect(s.removed == "I'm the vice pres")
        #expect(s.start < w[0].start && s.end > w[3].end && s.end < w[4].start)
    }

    @Test func aRewordedEndingIsFound() {
        let w = words("I'm the Vice President of Programming. Emergency Programming at the International Rescue Committee")
        let found = EditSuggestions.find(in: w)
        #expect(found.map(\.removed) == ["Programming."])
        #expect(found.first?.kept.hasPrefix("Emergency Programming") == true)
    }

    @Test func actuallyIsTakenOutWithTheOldEnding() {
        let found = EditSuggestions.find(in: words("head of programming, actually emergency programming at the IRC"))
        #expect(found.map(\.removed) == ["programming, actually"])
    }

    @Test func aSpokenCorrectionIsFound() {
        let w = words("and I live in Manchester. No, I don't. I live in Nairobi, Kenya.")
        let found = EditSuggestions.find(in: w)
        #expect(found.map(\.removed) == ["I live in Manchester. No, I don't."])
        #expect(found.first?.kept.hasPrefix("I live in Nairobi") == true)
    }

    @Test func iMeanStartsOver() {
        let found = EditSuggestions.find(in: words("I'm forty-six, I mean I'm48. And my favourite colour is blue"))
        #expect(found.map(\.removed) == ["I'm forty-six, I mean"])
        let spaced = EditSuggestions.find(in: words("I'm 46, I mean I'm 48 and I live in Nairobi"))
        #expect(spaced.map(\.removed) == ["I'm 46, I mean"])
    }

    @Test func aNumberPutRight() {
        let found = EditSuggestions.find(in: words("the meeting is at 46, sorry, 48 Kenyatta Avenue"))
        #expect(found.map(\.removed) == ["46, sorry,"])
    }

    @Test func iMeanInPassingIsLeftAlone() {
        #expect(EditSuggestions.find(in: words("it was great, I mean really great fun for everyone")).isEmpty)
        #expect(EditSuggestions.find(in: words("I mean what I say and I say what I mean")).isEmpty)
    }

    // What the on-device model reported for real takes, good and bad.
    typealias Q = EditSuggestions.Quote

    @Test func aQuotedCorrectionWidensToWhereItStartsOver() {
        let w = words("I'm based in Manchester. No, I'm not. I'm based in Nairobi, Kenya. I'm forty-six, I mean I'm48. And")
        let found = EditSuggestions.corrections(from: [
            Q(mistake: "No, I'm not.", correction: "I'm based in Nairobi, Kenya.", reason: "location"),
            Q(mistake: "I'm forty-six, I mean", correction: "I'm48.", reason: "age 46 → 48"),
        ], in: w)
        #expect(found.map(\.removed) == ["I'm based in Manchester. No, I'm not.", "I'm forty-six, I mean"])
        #expect(found.map(\.kind) == [.correction, .correction])
        #expect(found.last?.note == "age 46 → 48")
    }

    /// "of" is said everywhere: the correction has to be there too.
    @Test func aShortQuoteFindsTheRightPlace() {
        let w = words("She is one of the best of them all and the director of, of operations in Nairobi")
        let found = EditSuggestions.corrections(from: [Q(mistake: "of,", correction: "of operations", reason: "")], in: w)
        #expect(found.map(\.removed) == ["of,"])
        #expect(found.first?.kept.hasPrefix("of operations") == true)
        // Said nowhere: nothing, not the nearest "of".
        #expect(EditSuggestions.corrections(from: [Q(mistake: "of", correction: "of finance", reason: "")], in: w).isEmpty)
    }

    @Test func madeUpOrEmptyQuotesAreDropped() {
        let w = words("Did we finish on time? No. But we finished, and the families got their shelter before the rains. I'm forty-six, I mean I'm48. And more")
        let found = EditSuggestions.corrections(from: [
            Q(mistake: "No.", correction: "But we finished", reason: "denial"),                       // only "no"
            Q(mistake: "before the rains.", correction: "before the rains.", reason: "same"),          // no change
            Q(mistake: "I'm forty-six, I mean I'm48.", correction: "I'm forty-eight.", reason: "age"), // correction isn't next
            Q(mistake: "twelve, sorry,", correction: "fifteen", reason: "not in the words"),           // not said
        ], in: w)
        #expect(found.isEmpty)
    }

    @Test func aMiddlePutRightKeepsTheNewOne() {
        let found = EditSuggestions.find(in: words("We land in Nairobi on the fifth of March, no, the sixth of March, and leave later"))
        #expect(found.map(\.removed) == ["fifth of March, no, the"])
    }

    @Test func emphasisIsNotACorrection() {
        #expect(EditSuggestions.find(in: words("the food was good. Really good. We ate it all")).isEmpty)
        #expect(EditSuggestions.find(in: words("we work in Kenya, in Somalia and in Sudan")).isEmpty)
    }

    @Test func aStutterIsFound() {
        let found = EditSuggestions.find(in: words("this is the the plan"))
        #expect(found.map(\.removed) == ["the"])
    }

    @Test func ordinarySpeechHasNoRetakes() {
        let found = EditSuggestions.find(in: words("the head of the team spoke to the head of the board about the plan"))
        #expect(found.isEmpty)
    }

    @Test func longPausesAreShortenedAndFillersFound() {
        let found = EditSuggestions.find(in: words("hello um there friend", pauses: [2: 1.5]))
        #expect(found.map(\.kind) == [.filler, .pause])
        let pause = found[1]
        #expect(abs((pause.end - pause.start) - (1.6 - EditSuggestions.keptPause)) < 0.001)
    }

    @Test func aPauseBeforeAFillerIsStillSuggested() {
        let found = EditSuggestions.find(in: words("emergencies um today the weather", pauses: [0: 1.5]))
        #expect(found.map(\.kind) == [.pause, .filler])
    }

    @Test func suggestionsStayInsideTheTrim() {
        let w = words("one one two three four", pauses: [3: 2])
        let found = EditSuggestions.find(in: w, within: 0...2)
        #expect(found.map(\.kind) == [.retake])
    }

    @Test func cutsOutsideTheAudioAreIgnored() {
        // As when the end of a take is trimmed off along with a cut in it.
        let samples = [Float](repeating: 0.5, count: 1000)
        let out = Cuts.apply(samples, removing: [1200..<1500, -300..<(-100)], sampleRate: 1000)
        #expect(out == samples)
    }

    @Test func applyRemovesTheRangesWithACrossfade() {
        let rate = 1000.0
        let samples = (0..<1000).map { Float($0) }
        let out = Cuts.apply(samples, removing: [100..<200, 150..<300, 800..<900], sampleRate: rate)
        #expect(out.count == 1000 - 200 - 100)
        #expect(out[50] == 50)
        #expect(out.last == 999)
    }

    @Test func mapRoundTrips() {
        let map = Cuts.Map(origin: 2, cuts: [3...4, 6...6.5, 1...1.5])
        #expect(map.cuts == [3...4, 6...6.5])
        #expect(map.take(fromEdited: 0.5) == 2.5)
        #expect(map.take(fromEdited: 1.5) == 4.5)
        #expect(map.take(fromEdited: 3.5) == 7)
        for t in [2.5, 4.5, 5.9, 7.0] { #expect(abs(map.take(fromEdited: map.edited(fromTake: t)) - t) < 1e-9) }
        #expect(map.edited(fromTake: 3.5) == 1)
    }

    @Test func oldTakesDecodeWithoutCuts() throws {
        let json = #"{"id":"D9C424A1-2E02-459B-A57F-BB86DE23FC9D","name":"a","fileName":"a.wav","createdAt":0}"#
        let take = try JSONDecoder().decode(Take.self, from: Data(json.utf8))
        #expect(take.cuts == nil)
    }
}

@Suite("Recording report")
struct RecordingReportTests {
    @Test func quietTakesGetGainAdvice() {
        let rate = 48_000.0
        let tone = [Float](repeating: 0.001, count: 48_000 * 2)
        let voice = (0..<48_000).map { Float(sin(Double($0) * 0.05) * 0.1) }  // peaks at −20 dBFS
        let report = RecordingReport.analyze(tone + voice, sampleRate: rate, voice: tone.count..<(tone.count + voice.count), roomTone: 0..<tone.count)
        #expect(abs(report.peakDB - -20) < 0.1)
        #expect(report.advice == .quiet(raiseBy: 14))
        #expect(abs((report.roomToneDB ?? 0) - -60) < 0.1)
    }

    @Test func clippingIsCountedByPlace() {
        var x = [Float](repeating: 0.2, count: 1000)
        for i in 100..<110 { x[i] = 1 }
        for i in 500..<503 { x[i] = -1 }
        let report = RecordingReport.analyze(x, sampleRate: 48_000, voice: 0..<1000, roomTone: nil)
        #expect(report.advice == .clipped(places: 2))
    }

    @Test func paceAndLongestPause() {
        let words = [0.0, 0.5, 1.0, 3.0].map { WordCheck.Word(text: "w", start: $0, end: $0 + 0.4) }
        let pace = SpeechPace(words: words)
        #expect(pace != nil)
        #expect(abs((pace?.longestPause ?? 0) - 1.6) < 1e-9)
        #expect(abs((pace?.wordsPerMinute ?? 0) - 4 / 3.4 * 60) < 1e-9)
    }
}

@Suite("Removing words")
struct RemovingWordsTests {
    @Test func cutsHalfOfEachGap() {
        let words = [0.0, 1.0, 2.0].map { WordCheck.Word(text: "w", start: $0, end: $0 + 0.6) }
        let middle = EditSuggestions.cutRange(removing: 1...1, of: words)
        #expect(abs(middle.lowerBound - 0.8) < 1e-9 && abs(middle.upperBound - 1.8) < 1e-9)
        let first = EditSuggestions.cutRange(removing: 0...0, of: words)
        #expect(first.lowerBound == 0 && abs(first.upperBound - 0.8) < 1e-9)
        let last = EditSuggestions.cutRange(removing: 1...2, of: words)
        #expect(abs(last.upperBound - 2.65) < 1e-9)
    }
}

@Suite("Pause finder")
struct PauseFinderTests {
    /// Tone, then voice / silence / voice / trailing silence.
    @Test func findsPausesInTheAudio() {
        let rate = 16_000.0
        func noise(_ s: Double, _ amp: Float) -> [Float] { (0..<Int(s * rate)).map { _ in Float.random(in: -amp...amp) } }
        func voice(_ s: Double) -> [Float] { (0..<Int(s * rate)).map { Float(sin(Double($0) * 0.07)) * 0.3 } }
        let tone = noise(2, 0.002)
        let x = tone + voice(2) + noise(1.5, 0.002) + voice(2) + noise(0.4, 0.002) + voice(1) + noise(1.2, 0.002)
        let pauses = PauseFinder.find(x, sampleRate: rate, within: 2...(Double(x.count) / rate),
                                      roomTone: 0..<tone.count)
        #expect(pauses.count == 2)
        // The middle pause keeps 0.4 s: cut 1.1 s of 1.5.
        #expect(abs((pauses[0].end - pauses[0].start) - 1.1) < 0.06)
        // The trailing one is cut to the end of the range, keeping 0.2 s.
        #expect(abs(pauses[1].end - Double(x.count) / rate) < 0.03)
    }

    /// An exact deletion from a reader that picked the words itself:
    /// cut just those, even across a number run onto a word.
    @Test func anExactDeletionCutsJustThoseWords() {
        var time = 1.0
        let w = WordCheck.splittingNumbers("We raised$2 million last year, no wait, it was closer to3 million, which is a record"
            .split(separator: " ").map { defer { time += 0.4 }; return WordCheck.Word(text: String($0), start: time, end: time + 0.3) })
        let found = EditSuggestions.corrections(from: [
            .init(mistake: "We raised $2 million last year, no wait,", correction: "it was closer", reason: "2 → 3 million", exact: true),
        ], in: w)
        #expect(found.count == 1)
        #expect(found.first?.removed == "We raised $2 million last year, no wait,")
        #expect(found.first?.kept.hasPrefix("it was closer") == true)
        // The kept words must follow at once.
        #expect(EditSuggestions.corrections(from: [
            .init(mistake: "We raised $2 million", correction: "it was closer", reason: "", exact: true),
        ], in: w).isEmpty)
    }

    /// A number run onto the word before it is a word of its own, so a
    /// quoted "$2" can be found.
    @Test func numbersGluedOnAreSplitOff() {
        let tokens = [("▁We", 0.0, 0.2), ("▁raised", 0.3, 0.6), ("$", 0.7, 0.75), ("2", 0.75, 0.9),
                      ("▁million", 1.0, 1.4), ("▁to", 2.0, 2.1), ("3", 2.2, 2.4)]
            .map { WordCheck.Token(text: $0.0, start: $0.1, end: $0.2) }
        let words = WordCheck.words(from: tokens)
        #expect(words.map(\.text) == ["We", "raised", "$2", "million", "to", "3"])
        #expect(words[2].start == 0.7)
        let saved = WordCheck.splittingNumbers([WordCheck.Word(text: "I'm48.", start: 1, end: 1.6)])
        #expect(saved.map(\.text) == ["I'm", "48."])
        #expect(abs(saved[1].end - 1.6) < 1e-9)
    }

    /// A take whose length isn't known yet is read to the end, not crashed on.
    @Test func anOpenEndedRangeIsReadToTheEnd() {
        let rate = 16_000.0
        let x = [Float](repeating: 0.001, count: Int(2 * rate)) + (0..<Int(2 * rate)).map { Float(sin(Double($0) * 0.07)) * 0.3 }
            + [Float](repeating: 0.001, count: Int(2 * rate))
        let found = Tidy.find(x, sampleRate: rate, within: 2...Double.infinity, roomTone: 0..<Int(2 * rate), words: [])
        #expect(found.contains { $0.kind == .pause })
    }

    /// A last word said so softly it's as quiet as the room: the trailing
    /// pause starts after it instead of cutting it.
    @Test func aSoftWordIsNotCutAsAPause() {
        let rate = 16_000.0
        func noise(_ s: Double, _ amp: Float) -> [Float] { (0..<Int(s * rate)).map { _ in Float.random(in: -amp...amp) } }
        func voice(_ s: Double) -> [Float] { (0..<Int(s * rate)).map { Float(sin(Double($0) * 0.07)) * 0.3 } }
        let tone = noise(2, 0.002)
        let x = tone + voice(2) + noise(3, 0.002)
        let end = Double(x.count) / rate
        let story = WordCheck.Word(text: "story.", start: 4.2, end: 4.8)
        let pauses = PauseFinder.find(x, sampleRate: rate, within: 2...end, roomTone: 0..<tone.count,
                                      words: [WordCheck.Word(text: "life", start: 3.5, end: 3.95), story])
        #expect(pauses.count == 1)
        #expect(pauses.allSatisfy { $0.start >= story.end || $0.end <= story.start })
        #expect(abs(pauses[0].end - end) < 0.03)
    }
}

@Suite("Tidy up")
struct TidyTests {
    static let rate = 16_000.0
    static func noise(_ s: Double, _ amp: Float) -> [Float] {
        var random = SeededNoise()
        return (0..<Int(s * rate)).map { _ in Float.random(in: -amp...amp, using: &random) }
    }
    static func voice(_ s: Double) -> [Float] { (0..<Int(s * rate)).map { Float(sin(Double($0) * 0.07)) * 0.3 } }
    static func word(_ text: String, _ start: Double, _ end: Double) -> WordCheck.Word {
        WordCheck.Word(text: text, start: start, end: end)
    }

    /// Room tone; "Hello there." ; 1.2 s pause; "We went" ; an "um" with no
    /// word; a breath; "home" ; trailing silence.
    static let audio: [Float] = noise(2, 0.002) + voice(1.5) + noise(1.2, 0.002) + voice(1) + noise(0.3, 0.002)
        + voice(0.3) + noise(0.3, 0.002) + noise(0.3, 0.03) + noise(0.3, 0.002) + voice(1) + noise(1, 0.002)
    static let words = [word("Hello", 2.0, 2.7), word("there.", 2.8, 3.5), word("We", 4.7, 5.0),
                        word("went", 5.1, 5.7), word("home", 7.2, 8.2)]
    static var range: ClosedRange<Double> { 2...(Double(audio.count) / rate) }

    @Test func findsEverythingInOnePass() {
        let found = Tidy.find(Self.audio, sampleRate: Self.rate, within: Self.range, roomTone: 0..<32_000,
                              words: Self.words, strength: .normal)
        let kinds = found.map(\.kind)
        #expect(kinds == [.pause, .fumble, .breath, .pause], "\(found)")
        guard kinds.count == 4 else { return }
        // After a full stop, 0.6 s of the 1.2 s pause stays, give or take the
        // 60 ms each edge may move to the quietest moment.
        #expect(abs((found[0].end - found[0].start) - 0.6) < 0.121, "\(found)")
        #expect(abs(found[0].span - 1.2) < 0.06)
        #expect(found[1].start > 5.7 && found[1].end < 6.6)
        #expect(found[2].start > 6.3 && found[2].end < 7.2)
        #expect(found[2].kept == "home")
        // The trailing pause runs to the end.
        #expect(abs(found[3].end - Self.range.upperBound) < 0.03)
        #expect(found.allSatisfy { !$0.rough })
    }

    @Test func gentleLeavesSoundsAlone() {
        let found = Tidy.find(Self.audio, sampleRate: Self.rate, within: Self.range, roomTone: 0..<32_000,
                              words: Self.words, strength: .gentle)
        #expect(found.map(\.kind) == [.pause])
    }

    @Test func pausesKeepMoreAfterASentence() {
        #expect(Tidy.keep(after: Self.word("there.", 0, 1)) == Tidy.keptAfterSentence)
        #expect(Tidy.keep(after: Self.word("today,", 0, 1)) == Tidy.keptAfterComma)
        #expect(Tidy.keep(after: Self.word("going", 0, 1)) == Tidy.keptMidPhrase)
        #expect(Tidy.keep(after: nil) == Tidy.keptMidPhrase)
    }

    @Test func retakesStillComeFromTheWords() {
        let words = [Self.word("I", 2.0, 2.2), Self.word("I", 2.3, 2.5), Self.word("went", 2.6, 3.0)]
        let found = Tidy.find([Float](repeating: 0, count: 64_000), sampleRate: Self.rate, within: 0...4,
                              words: words, strength: .normal)
        #expect(found.map(\.kind) == [.retake])
    }
}

@Suite("Hidden hesitations")
struct HesitationTests {
    static let rate = 16_000.0
    static func silence(_ s: Double) -> [Float] { (0..<Int(s * rate)).map { _ in Float.random(in: -0.002...0.002) } }
    /// Speech-like: a voice whose loudness rises and falls.
    static func speech(_ s: Double) -> [Float] {
        (0..<Int(s * rate)).map { i in
            let t = Double(i) / rate
            return Float(sin(Double(i) * 0.07) * 0.3 * (0.15 + 0.85 * abs(sin(.pi * t / 0.25))))
        }
    }
    /// A held, quiet "uhhh".
    static func uhh(_ s: Double) -> [Float] { (0..<Int(s * rate)).map { Float(sin(Double($0) * 0.06)) * 0.06 } }

    @Test func anUhhInsideAStretchedWordIsFound() {
        // "the", a held "uhhh", "roads" — with "roads" stretched back over the "uhhh".
        let x = Self.silence(2) + Self.speech(0.4) + Self.silence(0.2) + Self.uhh(0.8) + Self.silence(0.15) + Self.speech(0.5) + Self.silence(0.4)
        let words = [WordCheck.Word(text: "the", start: 2.0, end: 2.4), WordCheck.Word(text: "roads", start: 2.4, end: 4.05)]
        let found = Tidy.find(x, sampleRate: Self.rate, within: 2...(Double(x.count) / Self.rate),
                              roomTone: 0..<32_000, words: words, strength: .normal)
        let fumbles = found.filter { $0.kind == .fumble }
        #expect(fumbles.count == 1, "\(found)")
        if let fumble = fumbles.first {
            #expect(fumble.start > 2.45 && fumble.start < 2.65)
            #expect(fumble.end > 3.35 && fumble.end < 3.6)
            #expect(fumble.kept == "roads")
        }
    }

    @Test func ordinaryWordsAreNotHesitations() {
        let x = Self.silence(2) + Self.speech(0.4) + Self.silence(0.2) + Self.speech(0.5) + Self.silence(0.4)
        let words = [WordCheck.Word(text: "the", start: 2.0, end: 2.4), WordCheck.Word(text: "roads", start: 2.4, end: 3.1)]
        let found = Tidy.find(x, sampleRate: Self.rate, within: 2...(Double(x.count) / Self.rate),
                              roomTone: 0..<32_000, words: words, strength: .thorough)
        #expect(found.allSatisfy { $0.kind != TakeCut.Kind.fumble }, "\(found)")
    }
}

@Suite("Words from transcriber pieces")
struct TokenWordsTests {
    @Test func piecesJoinIntoWords() {
        let tokens: [WordCheck.Token] = [
            .init(text: "▁K", start: 4.88, end: 5.04), .init(text: "it", start: 5.04, end: 5.2),
            .init(text: "chen", start: 5.2, end: 5.36), .init(text: " spe", start: 5.52, end: 5.6),
            .init(text: "aking", start: 5.6, end: 5.76), .init(text: ".", start: 5.76, end: 5.84),
            .init(text: " I", start: 5.84, end: 5.92), .init(text: "'", start: 5.92, end: 6.0), .init(text: "m", start: 6.0, end: 6.08),
        ]
        let words = WordCheck.words(from: tokens)
        #expect(words.map(\.text) == ["Kitchen", "speaking.", "I'm"])
        #expect(words[0].start == 4.88 && words[0].end == 5.36)
        // The full stop doesn't stretch the word.
        #expect(words[1].end == 5.76)
        #expect(words[2].end == 6.08)
    }

    @Test func blanksAndStrayPunctuationAreHandled() {
        let tokens: [WordCheck.Token] = [
            .init(text: "<blank>", start: 0, end: 0.1), .init(text: "▁Um", start: 6.0, end: 6.32),
            .init(text: "▁,", start: 6.48, end: 6.64), .init(text: "▁today", start: 6.64, end: 7.04),
        ]
        let words = WordCheck.words(from: tokens)
        #expect(words.map(\.text) == ["Um,", "today"])
        #expect(words[0].end == 6.32)
    }
}

@Suite("Um cuts")
struct FillerCutTests {
    @Test func aHeldUhhIsCutWhole() {
        let rate = 16_000.0
        func quiet(_ s: Double) -> [Float] { (0..<Int(s * rate)).map { _ in Float.random(in: -0.002...0.002) } }
        func voice(_ s: Double, _ amp: Float) -> [Float] { (0..<Int(s * rate)).map { Float(sin(Double($0) * 0.07)) * amp } }
        // "the", a gap, a long quiet "uhhh", a short gap, "roads".
        let x = quiet(2) + voice(0.4, 0.3) + quiet(0.2) + voice(0.9, 0.05) + quiet(0.15) + voice(0.5, 0.3) + quiet(0.5)
        // The transcriber gives "uh" only its first moment.
        let words = [WordCheck.Word(text: "the", start: 2.0, end: 2.35), WordCheck.Word(text: "uh", start: 2.6, end: 2.9),
                     WordCheck.Word(text: "roads", start: 3.65, end: 4.1)]
        let found = Tidy.find(x, sampleRate: rate, within: 2...(Double(x.count) / rate), roomTone: 0..<32_000,
                              words: words, strength: .normal)
        let um = found.first { $0.kind == .filler }
        #expect(um != nil, "\(found)")
        if let um {
            #expect(um.start > 2.42 && um.start < 2.6, "\(um)")
            #expect(um.end > 3.5 && um.end < 3.65, "\(um)")
        }
    }
}

@Suite("Hidden room tone")
struct HiddenRoomToneTests {
    @Test func aRecordingHidesItsRoomTone() {
        let take = Take(name: "t", fileName: "t.wav", createdAt: .now, duration: 20,
                        roomTone: RoomTone(frameCount: 144_000, sampleRate: 48_000))
        #expect(take.hiddenLeadSeconds == 3)
        #expect(take.shownDuration == 17)
    }

    @Test func anImportHidesNothing() {
        var take = Take(name: "t", fileName: "t.wav", createdAt: .now, duration: 20,
                        roomTone: RoomTone(frameCount: 144_000, sampleRate: 48_000))
        take.importedFrom = "t.wav"
        #expect(take.hiddenLeadSeconds == 0)
        #expect(take.shownDuration == 20)
    }
}
