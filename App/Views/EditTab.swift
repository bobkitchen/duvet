import SwiftUI
import VoiceoverCore

/// Edit: change what's said by editing the words. Tidy Up finds retakes,
/// fumbles, ums, long pauses and breaths in one pass; they're marked in the
/// words, to remove all at once or one by one. Words can also be selected and
/// removed by hand. Nothing touches the recording: cuts apply to the cleaned
/// copy and exports.
struct EditTab: View {
    @Environment(RecorderModel.self) private var model
    @Environment(TranscriptStore.self) private var transcripts
    let take: Take

    @AppStorage("tidyStrength") private var strength: Tidy.Strength = .normal
    /// The suggestion being reviewed, by id; nil when not reviewing.
    private var reviewing: String? {
        get { transcripts.reviewing }
        nonmutating set { transcripts.reviewing = newValue }
    }

    private var found: [EditSuggestions.Suggestion] { transcripts.suggestions(for: take) }
    private var pending: [EditSuggestions.Suggestion] { transcripts.pendingSuggestions(for: take) }
    /// What review steps through: everything found of a kind that's on.
    private var reviewList: [EditSuggestions.Suggestion] { found.filter { !transcripts.offKinds.contains($0.kind) } }
    private var selection: RecorderModel.WordSelection? {
        model.wordSelection.flatMap { $0.takeID == take.id ? $0 : nil }
    }
    private var cuts: [ClosedRange<Double>] { (take.cuts ?? []).map(\.seconds) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch transcripts.state(for: take.id) {
            case .transcribing, nil:
                tidyCard
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    if let preparing = transcripts.preparing {
                        note("Downloading the transcriber, first time only… \(Int(preparing * 100))%")
                    } else {
                        note("Transcribing the words…")
                    }
                }
            case .unavailable:
                tidyCard
                note("The words couldn't be transcribed for this take, so Tidy Up can only shorten its pauses. You can still trim it with the handles on the waveform.")
            case .ready:
                tidyCard
                if let selection { selectionCard(selection) }
                words
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    note("Select words and press Delete to cut them. Click a marker to cut it, or anything crossed out to put it back. Your recording is never changed.")
                    Spacer(minLength: 8)
                    TrimMenu(take: take)
                }
            }
            cutsRow
        }
        .padding(.top, 16)
        .task(id: tidyKey) {
            await transcripts.tidyUp(take, url: model.url(for: take), strength: strength)
        }
        .onDisappear { model.wordSelection = nil; reviewing = nil }
        .onChange(of: take.id) { reviewing = nil; model.wordSelection = nil }
    }

    /// Runs Tidy Up again when the take, its trim, the strength or its words change.
    private var tidyKey: String {
        let words: String = switch transcripts.state(for: take.id) {
        case .ready(let words): TranscriptStore.signature(words)
        case .unavailable: "none"
        default: "waiting"
        }
        return "\(take.id)-\(take.trim?.startFrame ?? 0)-\(take.trim?.endFrame ?? 0)-\(strength.rawValue)-\(words)"
    }

    // MARK: Tidy Up

    @ViewBuilder
    private var tidyCard: some View {
        if let id = reviewing, let index = reviewList.firstIndex(where: { $0.id == id }) {
            reviewCard(index)
        } else if transcripts.tidying.contains(take.id) {
            card {
                ProgressView().controlSize(.small)
                Text("Tidying up…")
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                note("Listening for retakes, fumbles, ums, long pauses and breaths.")
                Spacer(minLength: 0)
            }
        } else if transcripts.tidied[take.id] == nil {
            card {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tidy up this take")
                        .font(.flatLabel)
                        .foregroundStyle(Color.flatInk)
                    note("Finds retakes, fumbles, ums, long pauses and breaths in one pass.")
                }
                Spacer(minLength: 8)
                strengthPicker
                tidyButton(prominent: true)
                    .disabled(transcripts.state(for: take.id) == .transcribing)
            }
        } else {
            summaryCard
        }
    }

    private var summaryCard: some View {
        let removable = pending.filter { !$0.rough }
        let saves = removable.reduce(0) { $0 + ($1.end - $1.start) }
        let rough = pending.count - removable.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.flatLabel)
                        .foregroundStyle(Color.flatInk)
                    if !pending.isEmpty {
                        note(String(format: "Marked in the words. Removing them saves %.1f s.", saves)
                             + (rough > 0 ? " \(rough == 1 ? "One" : "\(rough)") may sound abrupt, so Remove All leaves \(rough == 1 ? "it" : "them") for you to review." : ""))
                    }
                }
                Spacer(minLength: 8)
                strengthPicker
                if pending.isEmpty {
                    tidyButton(prominent: false)
                } else {
                    Button("Review") { startReview() }
                        .buttonStyle(.flat)
                        .help("Hear each one and choose to remove or keep it")
                    Button("Remove All") {
                        model.setCuts((take.cuts ?? []) + removable.map { $0.cut(sampleRate: CleanRenderer.sampleRate) }, for: take)
                    }
                    .buttonStyle(.flatProminent)
                    .disabled(removable.isEmpty)
                    .help("Cut everything ticked below")
                }
            }
            let kinds = TakeCut.Kind.tidyKinds.filter { kind in found.contains { $0.kind == kind } }
            if !kinds.isEmpty {
                HStack(spacing: 8) {
                    ForEach(kinds, id: \.self) { kind in kindToggle(kind) }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.flatFill, in: .rect(cornerRadius: 8))
    }

    private var headline: String {
        if found.isEmpty { return "Nothing to tidy: no retakes, fumbles, ums or long pauses." }
        if pending.isEmpty { return "Everything Tidy Up found has been dealt with." }
        return pending.count == 1 ? "Found 1 thing to tidy" : "Found \(pending.count) things to tidy"
    }

    private func kindToggle(_ kind: TakeCut.Kind) -> some View {
        let all = found.filter { $0.kind == kind }
        let open = all.filter { s in
            !(take.keptSuggestions ?? []).contains(s.id) && !cuts.contains { $0.lowerBound < s.end && s.start < $0.upperBound }
        }
        let isOn = !transcripts.offKinds.contains(kind)
        return Button {
            if isOn { transcripts.offKinds.insert(kind) } else { transcripts.offKinds.remove(kind) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isOn ? Color.flatInk : Color.flatInk3)
                Text("\(open.isEmpty ? all.count : open.count)")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                Text(kind.count(open.isEmpty ? all.count : open.count) + (open.isEmpty ? " · done" : ""))
                    .font(.flatMeta)
            }
            .foregroundStyle(isOn ? Color.flatInk : Color.flatInk3)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.flatWindow.opacity(isOn ? 1 : 0.5), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.flatLine))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(kind.explanation + (isOn ? ". Click to leave these out." : ". Click to include these."))
        .accessibilityLabel("\(open.count) \(kind.count(open.count))")
        .accessibilityValue(isOn ? "Included" : "Left out")
    }

    private var strengthPicker: some View {
        FlatSegmentedPicker(label: "How much to find", selection: $strength, options: Tidy.Strength.allCases) { $0.title }
            .frame(width: 210)
            .help("Gentle finds only the obvious; Thorough also finds shorter pauses and fumbles")
    }

    private func tidyButton(prominent: Bool) -> some View {
        Button(prominent ? "Tidy Up" : "Tidy Up Again") {
            reviewing = nil
            Task { await transcripts.tidyUp(take, url: model.url(for: take), strength: strength, force: true) }
        }
        .buttonStyle(prominent ? .flatProminent : .flat)
        .disabled(transcripts.tidying.contains(take.id))
        .help("Find retakes, fumbles, ums, long pauses and breaths in one pass")
    }

    // MARK: Review

    private func startReview() {
        guard let first = pending.first else { return }
        reviewing = first.id
        preview(first)
    }

    private func reviewCard(_ index: Int) -> some View {
        let list = reviewList
        let s = list[index]
        let isCut = cuts.contains { $0.lowerBound < s.end && s.start < $0.upperBound }
        let isKept = (take.keptSuggestions ?? []).contains(s.id)
        return card {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(index + 1) of \(list.count) · \(title(s))" + (isCut ? " · removed" : isKept ? " · kept" : ""))
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                Text(detail(s))
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button { step(-1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.flatQuiet)
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(index == 0)
                .help("Previous (←)")
                .accessibilityLabel("Previous")
            Button { step(1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.flatQuiet)
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(index == list.count - 1)
                .help("Next (→)")
                .accessibilityLabel("Next")
            Button { if let s = current { preview(s) } } label: { Image(systemName: "play.fill") }
                .buttonStyle(.flatQuiet)
                .keyboardShortcut("p", modifiers: [])
                .help("Hear it with a moment either side (P)")
                .accessibilityLabel("Hear it")
            if isCut {
                Button("Put Back") { if let s = current { model.restoreCut(at: (s.start + s.end) / 2, for: live) } }
                    .buttonStyle(.flat)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Keep") { keepCurrent() }
                .buttonStyle(.flat)
                .keyboardShortcut("k", modifiers: [])
                .help("Leave this in (K)")
                Button("Remove") { removeCurrent() }
                .buttonStyle(.flatProminent)
                .keyboardShortcut(.defaultAction)
                .help("Cut it (Return)")
            }
            Button("Done") { reviewing = nil; model.player.stop() }
                .buttonStyle(.flatQuiet)
                .keyboardShortcut(.cancelAction)
        }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.flatWarn.opacity(0.6)))
    }

    // Keyboard shortcuts can keep an old copy of a button's action, so these
    // read the current item and take when they run, not when drawn.

    /// The take as it is now.
    private var live: Take { model.takes.first { $0.id == take.id } ?? take }

    /// The item being reviewed, as it is now.
    private var current: EditSuggestions.Suggestion? {
        reviewList.first { $0.id == reviewing }
    }

    private func keepCurrent() {
        guard let s = current else { return }
        if !(live.keptSuggestions ?? []).contains(s.id) { model.keepSuggestion(s.id, for: live) }
        advance(after: s)
    }

    private func removeCurrent() {
        guard let s = current else { return }
        if (live.keptSuggestions ?? []).contains(s.id) { model.unkeepSuggestion(s.id, for: live) }
        model.setCuts((live.cuts ?? []) + [s.cut(sampleRate: CleanRenderer.sampleRate)], for: live)
        advance(after: s)
    }

    /// On to the next one still to deal with, or out of review.
    private func advance(after s: EditSuggestions.Suggestion) {
        let list = reviewList
        guard let index = list.firstIndex(where: { $0.id == s.id }) else { reviewing = nil; return }
        let open = Set(transcripts.pendingSuggestions(for: live).map(\.id)).subtracting([s.id])
        if let next = list[(index + 1)...].first(where: { open.contains($0.id) })
            ?? list[..<index].first(where: { open.contains($0.id) }) {
            reviewing = next.id
            preview(next)
        } else {
            reviewing = nil
            model.player.stop()
        }
    }

    private func step(_ by: Int) {
        let list = reviewList
        guard let index = list.firstIndex(where: { $0.id == reviewing }), list.indices.contains(index + by) else { return }
        reviewing = list[index + by].id
        preview(list[index + by])
    }

    private func preview(_ s: EditSuggestions.Suggestion) {
        model.player.stop()
        model.previewCut(take, start: s.start, end: s.end)
    }

    private func title(_ s: EditSuggestions.Suggestion) -> String {
        switch s.kind {
        case .pause: String(format: "A long pause (%.1f s)", s.span)
        case .retake: "A retake"
        case .filler: "“\(s.removed)”"
        case .fumble: "A fumble"
        case .breath: "A breath"
        case .words: "Words"
        }
    }

    private func detail(_ s: EditSuggestions.Suggestion) -> String {
        let abrupt = s.rough ? " The cut may sound abrupt: listen before removing it." : ""
        let before = s.kept.isEmpty ? "" : " before “\(s.kept)”"
        return switch s.kind {
        case .pause: String(format: "Shortens it to %.1f s%@.", s.span - (s.end - s.start), before) + abrupt
        case .retake: "Cuts “\(s.removed)”, keeping “\(s.kept)”." + abrupt
        case .filler: "A filler word." + abrupt
        case .fumble: "A sound with no word on it\(before), probably an “um” or a false start." + abrupt
        case .breath: "An audible breath\(before)." + abrupt
        case .words: "“\(s.removed)”"
        }
    }

    // MARK: Words

    private var words: some View {
        let duration = max(take.duration ?? 0, 0.01)
        return WordLane(take: take, duration: duration, kept: TranscriptStore.keptRange(of: take), editing: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.flatWindow, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.flatLine))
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
            Button { model.previewCut(take, start: s.cut.lowerBound, end: s.cut.upperBound) } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(.flatQuiet)
            .help("Hear this part of the recording, with a moment either side")
            .accessibilityLabel("Hear this part")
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

extension Tidy.Strength {
    var title: String {
        switch self {
        case .gentle: "Gentle"
        case .normal: "Normal"
        case .thorough: "Thorough"
        }
    }
}
