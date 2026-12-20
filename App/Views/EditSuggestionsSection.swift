import SwiftUI
import VoiceoverCore

extension TranscriptStore {
    /// Suggested cuts for `take`: retakes and fillers from its words, and
    /// long pauses from its audio (once found), inside its trim.
    func suggestions(for take: Take) -> [EditSuggestions.Suggestion] {
        let words = words(for: take.id)
        let wordCuts = words.isEmpty ? [] :
            EditSuggestions.find(in: words, within: Self.keptRange(of: take)).filter { $0.kind != .pause }
        let pauses = (pauses[take.id]?.found ?? []).filter { pause in
            !wordCuts.contains { $0.start < pause.end && pause.start < $0.end }
        }
        return (wordCuts + pauses).sorted { $0.start < $1.start }
    }
}

extension TranscriptStore {
    /// Suggestions not yet cut or kept.
    func pendingSuggestions(for take: Take) -> [EditSuggestions.Suggestion] {
        let cuts = (take.cuts ?? []).map(\.seconds)
        let kept = Set(take.keptSuggestions ?? [])
        return suggestions(for: take).filter { s in
            !kept.contains(s.id) && !cuts.contains { $0.lowerBound < s.end && s.start < $0.upperBound }
        }
    }
}

extension EditSuggestions.Suggestion {
    func cut(sampleRate: Double) -> TakeCut {
        TakeCut(start: start, end: end, sampleRate: sampleRate, kind: kind)
    }
}

