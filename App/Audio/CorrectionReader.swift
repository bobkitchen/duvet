import Foundation
import FoundationModels
import OSLog
import VoiceoverCore

/// Reads a take's words with Apple's on-device language model to find where
/// the speaker corrected themselves: "I'm based in Manchester. No, I'm not.
/// I'm based in Nairobi." Word patterns catch repeats; this catches the rest.
///
/// The model only quotes words. Duvet checks every quote against the words
/// and their times (`EditSuggestions.corrections`), so a misread is dropped
/// rather than cut. Without Apple Intelligence it finds nothing, and Tidy Up
/// works from the word patterns alone.
enum CorrectionReader {
    @Generable
    struct Correction {
        @Guide(description: "The exact words the speaker took back, copied from the transcript, including words like 'no', 'sorry', 'I mean' or 'actually' that announce the correction")
        var mistake: String
        @Guide(description: "The exact words that come right after and say it correctly, copied from the transcript")
        var correction: String
        @Guide(description: "A few words on what changed, e.g. 'age 46 → 48'")
        var reason: String
    }

    @Generable
    struct Findings {
        @Guide(description: "Each self-correction. Empty when the speaker never takes anything back.")
        var corrections: [Correction]
    }

    static let instructions = """
    You read transcripts of someone recording their voice. Find only the places where the speaker \
    says something, realises it is wrong or badly said, and immediately says it again differently. \
    The second version replaces the first. Copy the words exactly as they appear.

    Example: "I live in Leeds, sorry, I live in York now." → mistake "I live in Leeds, sorry,", correction "I live in York".
    Example: "the director of, of operations" → mistake "of,", correction "of operations".
    Example: "I work in sales. No, I don't. I work in marketing." → mistake "I work in sales. No, I don't.", correction "I work in marketing".
    Example: "We met on Tuesday, I mean Wednesday, at noon." → mistake "Tuesday, I mean", correction "Wednesday".

    Not corrections: emphasis ("good, really good"), lists, contrasts ("forty, not fifty"), \
    answers to a question ("Did it work? No."), or anything the speaker meant to say. \
    Most transcripts have no corrections; then return none.
    """

    /// Whether the model can be used on this Mac now.
    static var isAvailable: Bool { SystemLanguageModel.default.isAvailable }

    /// Words per reading: well inside the model's context with the
    /// instructions and the answer. Readings overlap so a correction across
    /// a boundary is seen whole in one of them.
    static let window = 350
    static let overlap = 40

    /// Corrections in `words`, checked against them. Empty when the model
    /// isn't available, fails or takes too long.
    static func find(in words: [WordCheck.Word]) async -> [EditSuggestions.Suggestion] {
        let usesChatGPT = await ChatGPTAccount.shared.canUsePlan
        if usesChatGPT { log.notice("ChatGPT model: \(ChatGPTReader.chosenModel ?? "none chosen", privacy: .public)") }
        log.notice("Reading \(words.count, privacy: .public) words; ChatGPT plan: \(usesChatGPT, privacy: .public)")
        guard words.count >= 4 else { return [] }
        // Signed in with ChatGPT: a far stronger reader. Falls back to
        // Apple's model if ChatGPT can't answer now.
        if usesChatGPT {
            do {
                let quotes = try await ChatGPTReader.read(words)
                await ChatGPTAccount.shared.report(nil)
                let kept = EditSuggestions.corrections(from: quotes, in: words)
                log.notice("ChatGPT read \(words.count, privacy: .public) words: \(quotes.count, privacy: .public) suggested, \(kept.count, privacy: .public) kept")
                for q in quotes {
                    log.notice("ChatGPT quote: mistake «\(q.mistake, privacy: .public)» correction «\(q.correction, privacy: .public)»")
                }
                return kept
            } catch {
                log.error("ChatGPT failed: \(String(describing: error), privacy: .public)")
                await ChatGPTAccount.shared.report(error.localizedDescription)
            }
        }
        guard isAvailable else { return [] }
        var quotes: [EditSuggestions.Quote] = []
        var start = 0
        while start < words.count {
            let end = min(words.count, start + window)
            let text = words[start..<end].map(\.text).joined(separator: " ")
            quotes += await read(text)
            if end == words.count { break }
            start = end - overlap
        }
        let kept = EditSuggestions.corrections(from: quotes, in: words)
        log.notice("Apple read \(words.count, privacy: .public) words: \(quotes.count, privacy: .public) suggested, \(kept.count, privacy: .public) kept")
        return kept
    }

    private static let log = Logger(subsystem: "com.bobkitchen.voiceover", category: "CorrectionReader")

    private static func read(_ text: String) async -> [EditSuggestions.Quote] {
        await withTaskGroup(of: [EditSuggestions.Quote]?.self) { group in
            group.addTask {
                let session = LanguageModelSession(instructions: instructions)
                guard let response = try? await session.respond(
                    to: "Transcript:\n\(text)", generating: Findings.self,
                    options: GenerationOptions(sampling: .greedy)
                ) else { return [] }
                return response.content.corrections.map {
                    EditSuggestions.Quote(mistake: $0.mistake, correction: $0.correction, reason: $0.reason)
                }
            }
            // Tidy Up shouldn't wait on a stuck model.
            group.addTask {
                try? await Task.sleep(for: .seconds(20))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
    }
}
