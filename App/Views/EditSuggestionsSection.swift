import SwiftUI
import VoiceoverCore

extension TranscriptStore {
    /// Everything Tidy Up found in `take`, inside its trim (empty until it
    /// has run).
    func suggestions(for take: Take) -> [EditSuggestions.Suggestion] {
        let range = Self.keptRange(of: take)
        return (tidied[take.id]?.found ?? []).filter { $0.start >= range.lowerBound - 0.01 && $0.end <= range.upperBound + 0.01 }
    }

    /// Suggestions still to deal with: not cut, not kept, and of a kind
    /// that's switched on.
    func pendingSuggestions(for take: Take) -> [EditSuggestions.Suggestion] {
        let cuts = (take.cuts ?? []).map(\.seconds)
        let kept = Set(take.keptSuggestions ?? [])
        return suggestions(for: take).filter { s in
            !offKinds.contains(s.kind) && !kept.contains(s.id)
                && !cuts.contains { $0.lowerBound < s.end && s.start < $0.upperBound }
        }
    }
}

extension EditSuggestions.Suggestion {
    func cut(sampleRate: Double) -> TakeCut {
        TakeCut(start: start, end: end, sampleRate: sampleRate, kind: kind)
    }
}

extension TakeCut.Kind {
    /// The kinds Tidy Up finds, in the order they're shown.
    static let tidyKinds: [TakeCut.Kind] = [.retake, .fumble, .filler, .pause, .breath]

    func count(_ n: Int) -> String {
        switch self {
        case .retake: n == 1 ? "Retake" : "Retakes"
        case .fumble: n == 1 ? "Fumble" : "Fumbles"
        case .filler: n == 1 ? "Um or uh" : "Ums and uhs"
        case .pause: n == 1 ? "Long pause" : "Long pauses"
        case .breath: n == 1 ? "Breath" : "Breaths"
        case .words: "Words"
        }
    }

    /// What the kind means, for its tick box's help.
    var explanation: String {
        switch self {
        case .retake: "A phrase started, then said again: the earlier attempt is cut"
        case .fumble: "A sound with no word on it, like an “um” the transcriber left out"
        case .filler: "“Um”, “uh” and the like, as transcribed"
        case .pause: "Pauses are shortened, not removed: a little more is kept after a sentence"
        case .breath: "Audible breaths between phrases. Usually best left in"
        case .words: "Words you removed"
        }
    }
}
