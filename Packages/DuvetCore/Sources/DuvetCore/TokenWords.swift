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
            // Numbers come without a word start: "raised" + "$2", "I'm" + "48".
            let gluedNumber = !startsWord && words.last.map { gluedAt($0.text, text) } == true
            if !startsWord, !gluedNumber, var last = words.popLast() {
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

    /// True when `next` starts a number that was run onto `word`: a letter
    /// then a digit or a currency sign ("to3", "raised$2", "the12th").
    static func gluedAt(_ word: String, _ next: String) -> Bool {
        guard let end = word.last, end.isLetter, let start = next.first else { return false }
        return start.isNumber || "$£€¥".contains(start)
    }

    /// Words saved before numbers were split off: "to3" becomes "to" and
    /// "3", the time shared by letters.
    public static func splittingNumbers(_ words: [Word]) -> [Word] {
        words.flatMap { word -> [Word] in
            let parts = numberParts(word.text)
            guard parts.count > 1 else { return [word] }
            let total = Double(parts.reduce(0) { $0 + $1.count })
            var at = word.start
            return parts.map { part in
                let length = (word.end - word.start) * Double(part.count) / total
                defer { at += length }
                return Word(text: part, start: at, end: at + length)
            }
        }
    }

    /// "raised$2" → ["raised", "$2"]; "the12th" → ["the", "12th"].
    static func numberParts(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        for character in text {
            if let last = current.last, last.isLetter, character.isNumber || "$£€¥".contains(character),
               !current.contains(where: \.isNumber) {
                parts.append(current)
                current = ""
            }
            current.append(character)
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }
}
