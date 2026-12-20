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

extension EditSuggestions.Suggestion {
    func cut(sampleRate: Double) -> TakeCut {
        TakeCut(start: start, end: end, sampleRate: sampleRate, kind: kind)
    }
}

/// The suggested cuts, each with a button to hear it and one to cut or keep it.
struct EditSuggestionsSection: View {
    @Environment(RecorderModel.self) private var model
    @Environment(TranscriptStore.self) private var transcripts
    let take: Take

    private var suggestions: [EditSuggestions.Suggestion] { transcripts.suggestions(for: take) }
    private var cuts: Set<TakeCut> { Set(take.cuts ?? []) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch transcripts.state(for: take.id) {
            case .transcribing, nil:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    note("Listening for long pauses, retakes and “um”s…")
                }
            case .unavailable:
                note("Suggestions need the words, and they couldn't be transcribed for this take.")
            case .ready:
                if suggestions.isEmpty {
                    note("No long pauses, retakes or “um”s found.")
                } else {
                    note(summary)
                    ForEach(suggestions) { suggestion in
                        Hairline()
                        row(suggestion)
                    }
                }
            }
            // Cuts that no longer match a suggestion (made with an earlier
            // version of the finder): shown so they can be undone.
            ForEach(otherCuts, id: \.self) { cut in
                Hairline()
                otherRow(cut)
            }
        }
    }

    private var otherCuts: [TakeCut] {
        let suggested = Set(suggestions.map { $0.cut(sampleRate: CleanRenderer.sampleRate) })
        return (take.cuts ?? []).filter { !suggested.contains($0) }
    }

    private func otherRow(_ cut: TakeCut) -> some View {
        HStack(spacing: 10) {
            Text(TrimSection.format(cut.startSeconds))
                .font(.flatMeta)
                .monospacedDigit()
                .foregroundStyle(Color.flatInk3)
                .frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text("Cut · \(String(format: "%.1f", cut.endSeconds - cut.startSeconds)) s")
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                Text("An earlier cut that no longer matches a suggestion")
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
            }
            Spacer(minLength: 8)
            Button {
                model.previewCut(take, start: cut.startSeconds, end: cut.endSeconds)
            } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(.flatQuiet)
            .help("Hear this part of the recording")
            Button("Keep") { setCut(cut, false) }
                .buttonStyle(.flat)
                .help("Put this part back")
        }
        .padding(.vertical, 8)
    }

    private var summary: String {
        let accepted = suggestions.filter { cuts.contains($0.cut(sampleRate: CleanRenderer.sampleRate)) }
        let saved = accepted.reduce(0) { $0 + $1.end - $1.start }
        let count = suggestions.count == 1 ? "1 suggestion" : "\(suggestions.count) suggestions"
        guard !accepted.isEmpty else { return "\(count). Cut the ones you don't want; nothing changes until you apply." }
        return "\(count) · \(accepted.count) cut, \(String(format: "%.1f", saved)) s shorter"
    }

    private func row(_ s: EditSuggestions.Suggestion) -> some View {
        let cut = s.cut(sampleRate: CleanRenderer.sampleRate)
        let isCut = cuts.contains(cut)
        return HStack(alignment: .center, spacing: 10) {
            Text(TrimSection.format(s.start))
                .font(.flatMeta)
                .monospacedDigit()
                .foregroundStyle(Color.flatInk3)
                .frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(title(s))
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                Text(detail(s))
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Button {
                model.previewCut(take, start: s.start, end: s.end)
            } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(.flatQuiet)
            .help("Hear this part of the recording")
            .accessibilityLabel("Hear \(title(s)) at \(TrimSection.format(s.start))")
            FlatSegmentedPicker(label: title(s), selection: Binding(
                get: { isCut },
                set: { setCut(cut, $0) }
            ), options: [false, true]) { $0 ? "Cut" : "Keep" }
            .frame(width: 112)
        }
        .padding(.vertical, 8)
    }

    private func title(_ s: EditSuggestions.Suggestion) -> String {
        switch s.kind {
        case .pause: "Long pause · \(String(format: "%.1f", s.end - s.start + EditSuggestions.keptPause)) s"
        case .retake: "Retake"
        case .filler: "“\(s.removed)”"
        }
    }

    private func detail(_ s: EditSuggestions.Suggestion) -> String {
        switch s.kind {
        case .pause: "Shortened to \(String(format: "%.1f", EditSuggestions.keptPause)) s before “\(s.kept)”"
        case .retake: "Cuts “\(s.removed)”, keeps “\(s.kept)…”"
        case .filler: "A filler word"
        }
    }

    private func setCut(_ cut: TakeCut, _ on: Bool) {
        var all = take.cuts ?? []
        all.removeAll { $0 == cut }
        if on { all.append(cut) }
        model.setCuts(all, for: take)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.flatMeta)
            .foregroundStyle(Color.flatInk2)
            .padding(.vertical, 6)
    }
}
