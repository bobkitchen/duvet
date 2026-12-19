import AVFoundation
import Speech
import VoiceoverCore

/// Transcribes a take and its cleaned copy on this Mac with Apple's
/// SpeechAnalyzer and compares the words (VoiceoverCore's `WordCheck`).
enum WordChecker {
    enum CheckError: LocalizedError {
        case unsupportedLanguage

        var errorDescription: String? {
            "The word check isn't available for this Mac's language."
        }
    }

    /// Compares the part of the original the cleaned copy covers (from
    /// `startSeconds`, for `lengthSeconds`) with the cleaned copy. May
    /// download the speech model for this Mac's language the first time.
    static func check(original: URL, startSeconds: Double, lengthSeconds: Double, cleaned: URL) async throws -> WordCheck.Result {
        let before = try await transcribe(original).compactMap { word -> WordCheck.Word? in
            let w = WordCheck.Word(text: word.text, start: word.start - startSeconds, end: word.end - startSeconds)
            return w.end > 0 && w.start < lengthSeconds ? w : nil
        }
        let after = try await transcribe(cleaned)
        return WordCheck.compare(original: before, cleaned: after)
    }

    static func transcribe(_ url: URL) async throws -> [WordCheck.Word] {
        let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
        guard let locale else { throw CheckError.unsupportedLanguage }
        let transcriber = SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange]
        )
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let file = try AVAudioFile(forReading: url)
        let collect = Task {
            var words: [WordCheck.Word] = []
            for try await result in transcriber.results {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty else { continue }
                    words.append(WordCheck.Word(text: text, start: range.start.seconds, end: range.end.seconds))
                }
            }
            return words
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collect.value
    }
}
