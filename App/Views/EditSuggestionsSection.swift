import SwiftUI
import VoiceoverCore

extension TranscriptStore {
    /// Suggested cuts for `take` from its words, inside its trim.
    func suggestions(for take: Take) -> [EditSuggestions.Suggestion] {
        let words = words(for: take.id)
        guard !words.isEmpty else { return [] }
        let rate = CleanRenderer.sampleRate
        let duration = take.duration ?? .infinity
        let earliest = Double(take.contentStartFrame) / rate
        let lower = max(earliest, take.trim?.startSeconds ?? 0)
        let upper = min(duration, take.trim?.endSeconds ?? duration)
        return EditSuggestions.find(in: words, within: lower...max(lower, upper))
    }
}

extension TranscriptStore {
    /// Suggestions not yet cut or kept.
    func pendingSuggestions(for take: Take) -> [EditSuggestions.Suggestion] {
        let cuts = Set(take.cuts ?? [])
        let kept = Set(take.keptSuggestions ?? [])
        return suggestions(for: take).filter {
            !cuts.contains($0.cut(sampleRate: CleanRenderer.sampleRate)) && !kept.contains($0.id)
        }
    }
}

extension EditSuggestions.Suggestion {
    func cut(sampleRate: Double) -> TakeCut {
        TakeCut(start: start, end: end, sampleRate: sampleRate, kind: kind)
    }
}

