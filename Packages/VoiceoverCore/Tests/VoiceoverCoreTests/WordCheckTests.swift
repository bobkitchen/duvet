import Testing
@testable import VoiceoverCore

@Suite struct WordCheckTests {
    /// Words one per half second.
    func words(_ text: String) -> [WordCheck.Word] {
        text.split(separator: " ").enumerated().map { i, w in
            WordCheck.Word(text: String(w), start: Double(i) * 0.5, end: Double(i) * 0.5 + 0.4)
        }
    }

    @Test func identicalTranscriptsMatch() {
        let r = WordCheck.compare(original: words("Hello, Margaret. Thank you."), cleaned: words("hello Margaret thank you"))
        #expect(r.differences.isEmpty)
        #expect(r.wordCount == 4)
    }

    @Test func aChangedWordIsReportedWhereItIs() {
        let r = WordCheck.compare(original: words("a family in Kenya has clean water"), cleaned: words("a family in Kenya has green water"))
        #expect(r.differences.count == 1)
        let d = r.differences[0]
        #expect(d.kind == .changed && d.original == ["clean"] && d.cleaned == ["green"])
        #expect(d.start == 2.5)
    }

    @Test func missingAndAddedWordsAreTold() {
        let missing = WordCheck.compare(original: words("we are so grateful"), cleaned: words("we are grateful"))
        #expect(missing.differences.map(\.kind) == [.missing])
        #expect(missing.differences.first?.original == ["so"])

        let added = WordCheck.compare(original: words("thank you"), cleaned: words("thank you very much"))
        #expect(added.differences.map(\.kind) == [.added])
        #expect(added.differences.first?.cleaned == ["very", "much"])
    }

    @Test func separateChangesStaySeparate() {
        let r = WordCheck.compare(original: words("one two three four five"), cleaned: words("one too three for five"))
        #expect(r.differences.count == 2)
    }

    @Test func emptyTranscripts() {
        #expect(WordCheck.compare(original: [], cleaned: []).differences.isEmpty)
        #expect(WordCheck.compare(original: words("hello"), cleaned: []).differences.map(\.kind) == [.missing])
    }
}
