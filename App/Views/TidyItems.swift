import SwiftUI
import DuvetCore

/// One line in the editor's list: something Tidy Up found that's still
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
    /// The id of the item this cut is in the editor's list.
    var itemID: String { "cut-\(startFrame)-\(endFrame)" }
}

extension TranscriptStore {
    /// Everything Tidy Up found in `take`, inside its trim (empty until it
    /// has run), as found: edges not adjusted.
    func suggestions(for take: Take) -> [EditSuggestions.Suggestion] {
        let range = Self.keptRange(of: take)
        return (tidied[take.id]?.found ?? []).filter { $0.start >= range.lowerBound - 0.01 && $0.end <= range.upperBound + 0.01 }
    }

    /// The editor's list, in time order: the take's cuts, and what Tidy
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
        case .correction: "Something said, then put right: the first version is cut. Found by reading the words."
        case .fumble: "A sound with no word on it, like a stumble or an “uhhh” the transcriber left out"
        case .filler: "“Um”, “uh” and the like"
        case .pause: "A long pause, shortened rather than removed"
        case .breath: "An audible breath between phrases"
        case .words: "Words you removed"
        }
    }
}

extension TidyItem {
    /// "the **uh** roads": the words either side, and what's taken out.
    func context(in words: [WordCheck.Word]) -> Text {
        let inside = words.filter { WordLane.covers(range, $0) }
        // The nearest word either side that isn't taken out (word times can
        // overlap a cut by a little).
        let middleTime = (range.lowerBound + range.upperBound) / 2
        let before = words.last { ($0.start + $0.end) / 2 < range.lowerBound + 0.02 && !inside.contains($0) && $0.end < middleTime }
        let after = words.first { ($0.start + $0.end) / 2 > range.upperBound - 0.02 && !inside.contains($0) && $0.start > middleTime }
        let middle: String = switch kind {
        case .pause: "‖ pause"
        case .breath: "(breath)"
        case .fumble where inside.isEmpty: "(sound)"
        default: inside.isEmpty ? "…" : inside.map(\.text).joined(separator: " ")
        }
        var marked = Text(middle)
            .fontWeight(.medium)
            .foregroundStyle(state == .found ? Color.flatWarn : Color.flatInk3)
        if state == .removed { marked = marked.strikethrough() }
        let lead = Text(before.map { "…\($0.text) " } ?? "").foregroundStyle(Color.flatInk2)
        let tail = Text(after.map { " \($0.text)…" } ?? "").foregroundStyle(Color.flatInk2)
        return Text("\(lead)\(marked)\(tail)").font(.system(size: 13))
    }
}

extension RecorderModel {
    /// Takes `list` out of the take. `keepOpen` leaves the first one open, so
    /// it can be heard and put back.
    func remove(_ list: [TidyItem], from take: Take, transcripts: TranscriptStore, keepOpen: Bool = false) {
        guard !list.isEmpty else { return }
        let cuts = list.map {
            TakeCut(start: $0.range.lowerBound, end: $0.range.upperBound, sampleRate: CleanRenderer.sampleRate, kind: $0.kind)
        }
        setCuts((take.cuts ?? []) + cuts, for: take)
        if keepOpen, let cut = cuts.first {
            transcripts.focused = cut.itemID
        } else if let focused = transcripts.focused, list.contains(where: { $0.id == focused }) {
            transcripts.focused = nil
        }
    }

    func putBack(_ item: TidyItem, in take: Take, transcripts: TranscriptStore) {
        guard let cut = item.cut else { return }
        if transcripts.focused == item.id { transcripts.focused = nil }
        setCuts((take.cuts ?? []).filter { $0 != cut }, for: take)
    }
}

/// One line in the Tidy Up list: a cut, a one-off sound to take out from
/// under the voice, or all the mouth clicks together.
enum TidyLine: Identifiable, Equatable {
    case edit(TidyItem)
    case sound(SoundEvent)
    case clicks(Int, softened: Bool)

    var id: String {
        switch self {
        case .edit(let item): item.id
        case .sound(let sound): "sound-\(sound.id)"
        case .clicks: "clicks"
        }
    }

    var isRemoved: Bool {
        switch self {
        case .edit(let item): item.state == .removed
        case .sound(let sound): sound.remove
        case .clicks(_, let softened): softened
        }
    }

    /// Where it is, in seconds of the take. Clicks are all through it.
    var range: ClosedRange<Double>? {
        switch self {
        case .edit(let item): item.range
        case .sound(let sound): sound.startSeconds...max(sound.startSeconds, sound.endSeconds)
        case .clicks: nil
        }
    }

    /// How much shorter it makes the result. Only cuts do.
    var secondsCut: Double {
        if case .edit(let item) = self { item.length } else { 0 }
    }
}

extension RecorderModel {
    /// Fewer mouth clicks than this aren't worth a line.
    private static let clicksWorthMentioning = 3

    /// The Tidy Up list: cuts and sounds in time order, then the clicks.
    /// Before Tidy Up has looked, only what's already removed.
    func tidyLines(for take: Take, transcripts: TranscriptStore) -> [TidyLine] {
        let looked = transcripts.requested.contains(take.id)
        let kept = TranscriptStore.keptRange(of: take)
        let sounds = (take.sounds ?? []).filter {
            $0.remove || (looked && $0.isUnwanted && $0.endSeconds > kept.lowerBound && $0.startSeconds < kept.upperBound)
        }
        var lines = transcripts.items(for: take).map(TidyLine.edit) + sounds.map(TidyLine.sound)
        lines.sort { ($0.range?.lowerBound ?? 0) < ($1.range?.lowerBound ?? 0) }
        let clicks = (cleanedInfo[take.fileName] ?? nil)?.report.clicks ?? 0
        let softened = options(for: take).removeClicks
        if clicks > 0, softened || (looked && clicks >= Self.clicksWorthMentioning) {
            lines.append(.clicks(clicks, softened: softened))
        }
        return lines
    }

    func remove(_ lines: [TidyLine], from take: Take, transcripts: TranscriptStore) {
        setRemoved(true, lines, in: take)
        remove(lines.compactMap { if case .edit(let item) = $0 { item } else { nil } }, from: take, transcripts: transcripts)
        if lines.count > 1 { undoManager?.setActionName("Tidy Up") }
    }

    func putBack(_ lines: [TidyLine], in take: Take, transcripts: TranscriptStore) {
        setRemoved(false, lines, in: take)
        let cuts = lines.compactMap { if case .edit(let item) = $0 { item.cut } else { nil } }
        guard !cuts.isEmpty else { return }
        if let focused = transcripts.focused, lines.contains(where: { $0.id == focused }) { transcripts.focused = nil }
        let left = (take.cuts ?? []).filter { !cuts.contains($0) }
        setCuts(left.isEmpty ? nil : left, for: take)
        if lines.count > 1 { undoManager?.setActionName("Put Back") }
    }

    /// The sounds and clicks among `lines`; cuts are their own thing.
    private func setRemoved(_ removed: Bool, _ lines: [TidyLine], in take: Take) {
        for line in lines {
            switch line {
            case .edit: break
            case .sound(let sound): setRemove(removed, sound: sound, in: take)
            case .clicks:
                var options = options(for: take)
                options.removeClicks = removed
                setOptions(options, for: take)
            }
        }
    }

    /// How a one-off sound was taken out, or how long it is.
    func removalDetail(of sound: SoundEvent, in take: Take) -> String {
        if sound.remove, !soundsChangedSinceCleaning(take), let outcome = soundOutcome(sound, in: take) {
            switch outcome.method {
            case .roomTone: return "replaced with room tone"
            case .reduced: return "over your words, turned down as far as it goes"
            }
        }
        return String(format: "%.1f s", sound.endSeconds - sound.startSeconds)
    }
}
