import SwiftUI
import VoiceoverCore

/// One line in the Edit tab's list: something Tidy Up found that's still
/// in, or a cut already made (by Tidy Up or by hand).
struct TidyItem: Identifiable, Equatable {
    enum State { case found, removed }

    var id: String
    var kind: TakeCut.Kind
    /// What it takes out, in seconds of the take.
    var range: ClosedRange<Double>
    var state: State
    /// The cut can't land in a quiet moment and may sound abrupt.
    var rough: Bool
    /// The cut, once removed.
    var cut: TakeCut?
    /// Why it was found, for a correction ("age 46 → 48").
    var note: String? = nil

    var length: Double { range.upperBound - range.lowerBound }
}

extension TakeCut {
    /// The id of the item this cut is in the Edit tab's list.
    var itemID: String { "cut-\(startFrame)-\(endFrame)" }
}

extension TranscriptStore {
    /// Everything Tidy Up found in `take`, inside its trim (empty until it
    /// has run), as found: edges not adjusted.
    func suggestions(for take: Take) -> [EditSuggestions.Suggestion] {
        let range = Self.keptRange(of: take)
        return (tidied[take.id]?.found ?? []).filter { $0.start >= range.lowerBound - 0.01 && $0.end <= range.upperBound + 0.01 }
    }

    /// The Edit tab's list, in time order: the take's cuts, and what Tidy
    /// Up found that isn't cut, with any edges that were dragged.
    func items(for take: Take) -> [TidyItem] {
        let cuts = take.cuts ?? []
        var items = cuts.map {
            TidyItem(id: $0.itemID, kind: $0.kind, range: $0.seconds, state: .removed, rough: false, cut: $0)
        }
        for found in suggestions(for: take) {
            let range = adjustments[take.id]?[found.id] ?? found.start...found.end
            guard !cuts.contains(where: { $0.startSeconds < range.upperBound && range.lowerBound < $0.endSeconds }) else { continue }
            items.append(TidyItem(id: found.id, kind: found.kind, range: range, state: .found, rough: found.rough, cut: nil,
                                  note: found.note))
        }
        return items.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// What's found and still in: marked in the waveform and the words.
    func pendingSuggestions(for take: Take) -> [TidyItem] {
        items(for: take).filter { $0.state == .found }
    }
}

extension TakeCut.Kind {
    /// A short name for the list.
    var tag: String {
        switch self {
        case .retake: "Retake"
        case .correction: "Correction"
        case .fumble: "Fumble"
        case .filler: "Um"
        case .pause: "Pause"
        case .breath: "Breath"
        case .words: "Words"
        }
    }

    /// What the kind means, for its help.
    var explanation: String {
        switch self {
        case .retake: "A phrase started, then said again: the earlier attempt is cut"
        case .correction: "Something said, then put right: the first version is cut. Found by reading the words with Apple Intelligence."
        case .fumble: "A sound with no word on it, like a stumble or an “uhhh” the transcriber left out"
        case .filler: "“Um”, “uh” and the like"
        case .pause: "A long pause, shortened rather than removed"
        case .breath: "An audible breath between phrases"
        case .words: "Words you removed"
        }
    }
}
