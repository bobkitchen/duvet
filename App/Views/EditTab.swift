import SwiftUI
import VoiceoverCore

/// Edit: change what's said by editing the words under the waveform.
/// Select words and remove them; suggested cuts are highlighted there too.
/// Nothing touches the recording: cuts apply to the cleaned copy and exports.
struct EditTab: View {
    @Environment(RecorderModel.self) private var model
    @Environment(TranscriptStore.self) private var transcripts
    let take: Take

    /// Stepping through the suggestions one at a time.
    @State private var reviewing = false
    /// Pauses longer than this are suggested for shortening.
    @AppStorage("pauseLongerThan") private var pauseLongerThan = EditSuggestions.longPause

    private var pending: [EditSuggestions.Suggestion] { transcripts.pendingSuggestions(for: take) }
    private var selection: RecorderModel.WordSelection? {
        model.wordSelection.flatMap { $0.takeID == take.id ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Edit what's said: select words above and press Delete to remove them. Click a pause (‖) to shorten it, or anything crossed out to put it back. Your recording is never changed.")
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                TrimMenu(take: take)
            }

            switch transcripts.state(for: take.id) {
            case .transcribing, nil:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    note("Transcribing the words…")
                }
            case .unavailable:
                note("The words couldn't be transcribed for this take, so there's nothing to edit here. You can still trim it with the handles on the waveform.")
            case .ready:
                if let selection { selectionCard(selection) }
                pausesRow
                suggestions
                cutsRow
            }
        }
        .padding(.top, 16)
        .task(id: "\(take.id)-\(take.trim?.startFrame ?? 0)-\(take.trim?.endFrame ?? 0)-\(pauseLongerThan)") {
            await transcripts.findPauses(in: take, url: model.url(for: take), longerThan: pauseLongerThan)
        }
        .onDisappear { model.wordSelection = nil }
        .onChange(of: take.id) { reviewing = false; model.wordSelection = nil }
    }

    // MARK: Selection

    private func selectionCard(_ s: RecorderModel.WordSelection) -> some View {
        card {
            VStack(alignment: .leading, spacing: 2) {
                Text("“\(s.text)”")
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(String(format: "%.1f s selected", s.cut.upperBound - s.cut.lowerBound))
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
            }
            Spacer(minLength: 8)
            playButton(s.cut.lowerBound, s.cut.upperBound)
            Button("Remove") { model.removeSelectedWords() }
                .buttonStyle(.flatProminent)
                .keyboardShortcut(.delete, modifiers: [])
                .help("Remove these words from the cleaned copy (Delete)")
            Button {
                model.wordSelection = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.flatQuiet)
            .keyboardShortcut(.cancelAction)
            .help("Deselect (Esc)")
            .accessibilityLabel("Deselect")
        }
    }

    // MARK: Pauses

    private var pausesRow: some View {
        HStack(spacing: 10) {
            Text("Shorten pauses longer than")
                .font(.flatMeta)
                .foregroundStyle(Color.flatInk2)
            FlatSegmentedPicker(label: "Pauses longer than", selection: $pauseLongerThan,
                                options: [0.5, 0.8, 1.2]) { String(format: "%.1f s", $0) }
                .frame(width: 170)
            Spacer()
            if transcripts.findingPauses.contains(take.id) {
                ProgressView().controlSize(.mini)
            }
            Button("Find Pauses") {
                Task { await transcripts.findPauses(in: take, url: model.url(for: take), longerThan: pauseLongerThan, force: true) }
            }
            .buttonStyle(.flatQuiet)
            .font(.system(size: 12, weight: .medium))
            .disabled(transcripts.findingPauses.contains(take.id))
            .help("Listen to the recording for pauses, and suggest shortening each to \(String(format: "%.1f", EditSuggestions.keptPause)) s")
        }
    }

    // MARK: Suggestions

    @ViewBuilder
    private var suggestions: some View {
        if reviewing, let current = pending.first {
            reviewCard(current, number: (transcripts.suggestions(for: take).count - pending.count) + 1,
                       total: transcripts.suggestions(for: take).count)
        } else if !pending.isEmpty {
            card {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pending.count == 1 ? "1 suggested cut" : "\(pending.count) suggested cuts")
                        .font(.flatLabel)
                        .foregroundStyle(Color.flatInk)
                    Text(Self.describe(pending) + ", highlighted in the words.")
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                }
                Spacer(minLength: 8)
                Button("Review") {
                    reviewing = true
                    preview(pending[0])
                }
                .buttonStyle(.flat)
                .help("Hear each one and choose to remove or keep it")
                Button("Remove All") {
                    model.setCuts((take.cuts ?? []) + pending.map { $0.cut(sampleRate: CleanRenderer.sampleRate) }, for: take)
                }
                .buttonStyle(.flatProminent)
                .help("Remove every suggested cut")
            }
        } else if transcripts.pauses[take.id] != nil, !transcripts.findingPauses.contains(take.id) {
            note(transcripts.suggestions(for: take).isEmpty
                 ? "No long pauses, retakes or filler words found."
                 : "Every suggestion has been dealt with.")
        }
    }

    private func reviewCard(_ s: EditSuggestions.Suggestion, number: Int, total: Int) -> some View {
        card {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(number) of \(total) · \(title(s))")
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                Text(detail(s))
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            playButton(s.start, s.end)
            Button("Keep") {
                model.keepSuggestion(s.id, for: take)
                advance(after: s)
            }
            .buttonStyle(.flat)
            .help("Leave this in")
            Button("Remove") {
                model.setCuts((take.cuts ?? []) + [s.cut(sampleRate: CleanRenderer.sampleRate)], for: take)
                advance(after: s)
            }
            .buttonStyle(.flatProminent)
            .help("Take this out of the cleaned copy")
            Button("Done") { reviewing = false }
                .buttonStyle(.flatQuiet)
                .keyboardShortcut(.cancelAction)
        }
    }

    private func advance(after s: EditSuggestions.Suggestion) {
        if let next = pending.first(where: { $0.id != s.id }) {
            preview(next)
        } else {
            reviewing = false
            model.player.stop()
        }
    }

    private func preview(_ s: EditSuggestions.Suggestion) {
        model.player.stop()
        model.previewCut(take, start: s.start, end: s.end)
    }

    private func title(_ s: EditSuggestions.Suggestion) -> String {
        switch s.kind {
        case .pause: String(format: "A long pause (%.1f s)", s.end - s.start + EditSuggestions.keptPause)
        case .retake: "A retake"
        case .filler: "“\(s.removed)”"
        case .words: "Words"
        }
    }

    private func detail(_ s: EditSuggestions.Suggestion) -> String {
        switch s.kind {
        case .pause: String(format: "Shortens it to %.1f s, before “%@”.", EditSuggestions.keptPause, s.kept)
        case .retake: "Removes the first try, “\(s.removed)”, and keeps “\(s.kept)…”."
        case .filler: "A filler word."
        case .words: "“\(s.removed)”"
        }
    }

    /// "a retake, 2 long pauses and an “um”"
    static func describe(_ suggestions: [EditSuggestions.Suggestion]) -> String {
        func count(_ kind: TakeCut.Kind) -> Int { suggestions.filter { $0.kind == kind }.count }
        var parts: [String] = []
        let retakes = count(.retake), pauses = count(.pause), fillers = count(.filler)
        if retakes > 0 { parts.append(retakes == 1 ? "a retake" : "\(retakes) retakes") }
        if pauses > 0 { parts.append(pauses == 1 ? "a long pause" : "\(pauses) long pauses") }
        if fillers > 0 { parts.append(fillers == 1 ? "a filler word" : "\(fillers) filler words") }
        guard parts.count > 1 else { return (parts.first ?? "").capitalizedFirst }
        return (parts.dropLast().joined(separator: ", ") + " and " + parts.last!).capitalizedFirst
    }

    // MARK: Cuts

    @ViewBuilder
    private var cutsRow: some View {
        if let cuts = take.cuts, !cuts.isEmpty {
            let saved = cuts.reduce(0) { $0 + $1.seconds.upperBound - $1.seconds.lowerBound }
            HStack(spacing: 8) {
                Text(String(format: "%@ · %.1f s shorter", cuts.count == 1 ? "1 cut" : "\(cuts.count) cuts", saved)
                     + ((model.cleanedInfo[take.fileName] ?? nil) != nil && model.cutsChangedSinceCleaning(take) ? ". Apply to hear it in the cleaned copy." : ""))
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                Spacer()
                Button("Restore All") { model.setCuts(nil, for: take) }
                    .buttonStyle(.flatQuiet)
                    .font(.system(size: 12, weight: .medium))
                    .help("Put back everything that was removed")
            }
        }
    }

    // MARK: Pieces

    private func playButton(_ start: Double, _ end: Double) -> some View {
        Button {
            model.previewCut(take, start: start, end: end)
        } label: {
            Image(systemName: "play.fill")
        }
        .buttonStyle(.flatQuiet)
        .help("Hear this part of the recording, with a moment either side")
        .accessibilityLabel("Hear this part")
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 10) { content() }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.flatFill, in: .rect(cornerRadius: 8))
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.flatMeta)
            .foregroundStyle(Color.flatInk2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
