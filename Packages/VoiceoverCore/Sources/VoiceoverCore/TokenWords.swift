import Foundation

extension WordCheck {
    /// One piece of a word as a transcriber like Parakeet gives it: "▁Kit",
    /// "chen", ".". A piece starting with a space or "▁" starts a new word.
    public struct Token: Sendable, Equatable {
        public var text: String
        public var start: Double
        public var end: Double

        public init(text: String, start: Double, end: Double) {
            self.text = text
            self.start = start
            self.end = end
        }
    }

    /// Joins pieces into words. Punctuation joins the word before it but
    /// doesn't stretch its time: a full stop is often timed well after the word.
    public static func words(from tokens: [Token]) -> [Word] {
        var words: [Word] = []
        for token in tokens {
            guard !token.text.isEmpty, token.text != "<blank>", token.text != "<pad>" else { continue }
            let startsWord = token.text.first == " " || token.text.first == "▁"
            let text = startsWord ? String(token.text.drop { $0 == " " || $0 == "▁" }) : token.text
            guard !text.isEmpty else { continue }
            let isPunctuation = text.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
            if !startsWord, var last = words.popLast() {
                last.text += text
                if !isPunctuation { last.end = max(last.end, token.end) }
                words.append(last)
            } else if isPunctuation, var last = words.popLast() {
                // A stray "▁," or a lone dash: keep it with the word before.
                last.text += text
                words.append(last)
            } else {
                words.append(Word(text: text, start: token.start, end: token.end))
            }
        }
        return words
    }
}
