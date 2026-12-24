import AppKit
import SwiftUI
import DuvetCore

/// Editing the take. Tidy Up looks for ums, fumbles, retakes, long pauses,
/// mouth clicks and one-off sounds like a cough or a door. What it finds is
/// listed and marked in the waveform and the words: remove all of it, or
/// just the ones ticked. Click one to hear it and drag its edges up close. Words can also be selected
/// and removed by hand. The recording is never changed: cuts apply to the
/// cleaned copy and exports.
struct EditSection: View {
    @Environment(RecorderModel.self) private var model
    @Environment(TranscriptStore.self) private var transcripts
    let take: Take

    /// Found changes ticked for Remove Selected, by item id.
    @State private var ticked: Set<String> = []
    /// Whether the list of what was removed is open, once nothing is left to tidy.
    @State private var showsRemoved = false


    private var items: [TidyLine] { model.tidyLines(for: take, transcripts: transcripts) }
    private var found: [TidyLine] { items.filter { !$0.isRemoved } }
    private var removed: [TidyLine] { items.filter(\.isRemoved) }
    private var tickedFound: [TidyLine] { found.filter { ticked.contains($0.id) } }
    private var requested: Bool { transcripts.requested.contains(take.id) }
    private var words: [WordCheck.Word] { transcripts.words(for: take.id) }
    private var selection: RecorderModel.WordSelection? {
        model.wordSelection.flatMap { $0.takeID == take.id ? $0 : nil }
    }
    private var transcribing: Bool {
        switch transcripts.state(for: take.id) {
        case .transcribing, nil: true
        default: false
        }
    }
    /// Between pressing Tidy Up and the list being ready.
    private var busy: Bool {
        requested && (transcribing || model.checkingSounds.contains(take.id) || transcripts.tidying.contains(take.id) || transcripts.tidied[take.id] == nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if busy {
                busyCard
            } else if !found.isEmpty {
                list
            } else if requested || !removed.isEmpty {
                doneCard
            } else {
                startCard
            }
            wordsSection
        }
        .padding(.top, 16)
        .task(id: tidyKey) {
            guard requested else { return }
            await transcripts.tidyUp(take, url: model.url(for: take))
        }
        .onDisappear { model.wordSelection = nil; transcripts.focused = nil }
        .onChange(of: take.id) {
            transcripts.focused = nil
            ticked = []
            showsRemoved = false
            model.wordSelection = nil
        }
    }

    /// Runs Tidy Up again when the take, its trim or its words change.
    private var tidyKey: String {
        let words: String = switch transcripts.state(for: take.id) {
        case .ready(let words): TranscriptStore.signature(words)
        case .unavailable: "none"
        default: "waiting"
        }
        return "\(take.id)-\(requested)-\(take.trim?.startFrame ?? 0)-\(take.trim?.endFrame ?? 0)-\(words)"
    }

    // MARK: Tidy Up

    private var startCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Tidy up this recording")
                    .font(.flatHeading)
                    .foregroundStyle(Color.flatInk)
                note("Finds ums, retakes, long pauses, coughs, clicks and other noises, and shows you each one. Nothing is removed until you say so.")
            }
            HStack(spacing: 10) {
                Spacer(minLength: 8)
                Button("Tidy Up") { start() }
                    .buttonStyle(.flatProminent)
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                    .help("Look for things to tidy (⇧⌘U)")
            }
        }
        .padding(14)
        .background(Color.flatFill, in: .rect(cornerRadius: 8))
    }

    private var busyCard: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            if let preparing = transcripts.preparing {
                note("Downloading the transcriber, first time only… \(Int(preparing * 100))%")
            } else if transcribing {
                note("Transcribing the words…")
            } else {
                note("Looking for things to tidy…")
            }
            Spacer()
        }
        .padding(14)
        .background(Color.flatFill, in: .rect(cornerRadius: 8))
    }

    private func start() {
        transcripts.request(take)
        transcripts.focused = nil
        ticked = []
        Task { await transcripts.tidyUp(take, url: model.url(for: take), force: true) }
        if take.sounds == nil { Task { await model.findSounds(take) } }
    }

    // MARK: What was found

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(headline)
                        .font(.flatHeading)
                        .foregroundStyle(Color.flatInk)
                    note(subline)
                    problemNote
                }
                Spacer(minLength: 8)
                lookAgain
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            itemRows
        }
        .background(Color.flatFill, in: .rect(cornerRadius: 8))
    }

    @ViewBuilder
    private var itemRows: some View {
        Hairline()
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in row(item) }
            StillAudible(take: take)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        .padding(.vertical, 4)
        Hairline()
        footer
    }

    @ViewBuilder
    private var problemNote: some View {
        if let problem = ChatGPTAccount.shared.problem {
            HStack(spacing: 6) {
                Text(problem)
                    .font(.flatMeta).foregroundStyle(Color.flatWarn)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Manage Usage") { NSWorkspace.shared.open(ChatGPTAccount.manageUsageURL) }
                    .buttonStyle(.link)
                    .font(.flatMeta)
            }
        }
    }

    /// Nothing left to decide: one line, so the words have the room.
    private var doneCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if requested || !removed.isEmpty {
                            Image(systemName: "checkmark").foregroundStyle(Color.flatGood)
                                .font(.system(size: 11, weight: .semibold))
                                .accessibilityHidden(true)
                        }
                        Text(requested ? headline : removedSummary)
                            .font(.flatHeading)
                            .foregroundStyle(Color.flatInk)
                    }
                    if requested { note(subline) }
                    // Said here too, where it's all that shows.
                    if !showsRemoved { StillAudible(take: take) }
                    problemNote
                }
                Spacer(minLength: 8)
                if !removed.isEmpty {
                    Button(showsRemoved ? "Hide" : "Show") { showsRemoved.toggle() }
                        .buttonStyle(.flatQuiet)
                        .font(.system(size: 12, weight: .medium))
                        .help(showsRemoved ? "Hide what was removed" : "List what was removed, to hear it or put it back")
                        .accessibilityLabel(showsRemoved ? "Hide what was removed" : "Show what was removed")
                }
                lookAgain
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            if showsRemoved, !removed.isEmpty { itemRows }
        }
        .background(Color.flatFill, in: .rect(cornerRadius: 8))
    }

    private var removedSummary: String {
        // Cuts in a part trimmed off no longer count.
        let kept = TranscriptStore.keptRange(of: take)
        let inside = removed.filter { line in
            line.range.map { $0.upperBound > kept.lowerBound && $0.lowerBound < kept.upperBound } ?? true
        }
        let shorter = inside.reduce(0) { $0 + $1.secondsCut }
        return shorter > 0 ? String(format: "%d removed, %.1f s shorter", inside.count, shorter) : "\(inside.count) removed"
    }

    private var headline: String {
        if !found.isEmpty { return found.count == 1 ? "Found 1 thing to tidy" : "Found \(found.count) things to tidy" }
        if !removed.isEmpty { return "All tidied" }
        return "Nothing to tidy"
    }

    private var subline: String {
        var parts: [String] = []
        if !found.isEmpty {
            parts.append("Tick the ones to remove, or remove them all. Click a cut to hear it and adjust its edges.")
        } else if removed.isEmpty {
            parts.append("Nothing stood out.")
        }
        if !removed.isEmpty {
            if requested { parts.append(removedSummary + ".") }
        }
        return parts.joined(separator: " ")
    }

    private var lookAgain: some View {
        Button(requested ? "Look Again" : "Tidy Up") { start() }
            .buttonStyle(.flatQuiet)
            .font(.system(size: 12, weight: .medium))
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .help("Look through the recording again (⇧⌘U)")
    }

    private func row(_ line: TidyLine) -> some View {
        let isFocused = transcripts.focused == line.id
        let isTicked = ticked.contains(line.id)
        return HStack(spacing: 10) {
            if !line.isRemoved {
                Button {
                    if isTicked { ticked.remove(line.id) } else { ticked.insert(line.id) }
                } label: {
                    Image(systemName: isTicked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 14))
                        .foregroundStyle(isTicked ? Color.flatInk : Color.flatInk3)
                }
                .buttonStyle(.plain)
                .frame(width: 18)
                .help(isTicked ? "Untick" : "Tick to remove with Remove Selected")
                .accessibilityLabel(isTicked ? "Ticked" : "Not ticked")
            } else {
                Image(systemName: "scissors")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.flatInk3)
                    .frame(width: 18)
                    .help("Removed")
                    .accessibilityLabel("Removed")
            }
            description(of: line)
            Spacer(minLength: 8)
            if case .edit(let item) = line, item.rough, item.state == .found {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.flatWarn)
                    .help("There's no quiet moment to cut at, so this may sound abrupt. Listen before removing it.")
                    .accessibilityLabel("May sound abrupt")
            }
            if case .sound(let sound) = line { playButton(sound) }
            if line.isRemoved {
                Button("Put Back") { putBack(line) }
                    .buttonStyle(.flatQuiet)
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isFocused ? Color.flatSelection : Color.clear)
        .contentShape(.rect)
        .onTapGesture {
            // Only a cut has edges to drag in the waveform.
            if case .edit = line { transcripts.focused = isFocused ? nil : line.id }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isFocused ? .isSelected : [])
    }

    @ViewBuilder
    private func description(of line: TidyLine) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            switch line {
            case .edit(let item):
                item.context(in: words)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(item.note.map { "Why: \($0)" } ?? "")
                detail(item.kind.tag, "\(String(format: "%.1f s", item.length))\(item.state == .found ? item.note.map { " · \($0)" } ?? "" : "")", line)
                    .help(item.kind.explanation)
            case .sound(let sound):
                Text("\(sound.title) at \(TrimSection.format(sound.startSeconds - take.hiddenLeadSeconds))")
                    .font(.system(size: 13)).monospacedDigit()
                    .foregroundStyle(line.isRemoved ? Color.flatInk2 : Color.flatInk)
                detail("Noise", model.removalDetail(of: sound, in: take), line)
                    .help("Taken out from under your words where it can be; the recording stays the same length")
            case .clicks:
                Text("Mouth clicks")
                    .font(.system(size: 13))
                    .foregroundStyle(line.isRemoved ? Color.flatInk2 : Color.flatInk)
                detail("Clicks", line.isRemoved ? "softened" : "small sharp sounds, all through", line)
                    .help("Takes the sharp edge out of each click and leaves the voice under it")
            }
        }
    }

    private func detail(_ tag: String, _ text: String, _ line: TidyLine) -> some View {
        Text("\(Text(tag).foregroundStyle(line.isRemoved ? Color.flatInk3 : Color.flatWarn)) · \(text)")
            .font(.flatMeta)
            .monospacedDigit()
            .foregroundStyle(Color.flatInk3)
            .lineLimit(1)
    }

    private func playButton(_ sound: SoundEvent) -> some View {
        let playing = model.player.playingID == sound.id
        return Button {
            model.playSound(sound, in: take)
        } label: {
            Image(systemName: playing ? "stop.fill" : "play.fill")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Color.flatWindow, in: .circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.flatInk)
        .help(playing ? "Stop" : "Play this sound in the original")
        .accessibilityLabel(playing ? "Stop \(sound.title)" : "Play \(sound.title)")
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                bulkButtons
                Spacer(minLength: 8)
                removeButtons
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { bulkButtons }
                HStack(spacing: 8) { removeButtons }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var bulkButtons: some View {
        if !found.isEmpty {
            let all = tickedFound.count == found.count
            Button(all ? "Untick All" : "Tick All") {
                ticked = all ? [] : Set(found.map(\.id))
            }
            .buttonStyle(.flatQuiet)
            .font(.system(size: 12, weight: .medium))
        }
        if !removed.isEmpty {
            Button("Put Back All") {
                transcripts.focused = nil
                model.putBack(removed, in: take, transcripts: transcripts)
            }
            .buttonStyle(.flatQuiet)
            .font(.system(size: 12, weight: .medium))
            .help("Put back everything that was removed")
        }
    }

    @ViewBuilder
    private var removeButtons: some View {
        if !found.isEmpty {
            Button("Remove Selected (\(tickedFound.count))") { remove(tickedFound) }
                .buttonStyle(.flat)
                .disabled(tickedFound.isEmpty)
                .help("Remove the ones ticked")
            Button("Remove All (\(found.count))") { remove(found) }
                .buttonStyle(.flatProminent)
                .help("Remove everything found")
        }
    }

    // MARK: Removing

    private func remove(_ list: [TidyLine]) {
        model.remove(list, from: take, transcripts: transcripts)
        ticked.subtract(list.map(\.id))
    }

    private func putBack(_ line: TidyLine) {
        model.putBack([line], in: take, transcripts: transcripts)
    }

    // MARK: Words

    @ViewBuilder
    private var wordsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Words")
                .font(.flatHeading)
                .foregroundStyle(Color.flatInk)
            switch transcripts.state(for: take.id) {
            case .transcribing, nil:
                if !busy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        note(transcripts.preparing.map { "Downloading the transcriber, first time only… \(Int($0 * 100))%" }
                             ?? "Transcribing the words…")
                    }
                }
            case .unavailable:
                note("The words couldn't be transcribed for this recording, so Tidy Up can only shorten its pauses.")
            case .ready:
                if let selection { selectionCard(selection) }
                WordLane(take: take, duration: max(take.duration ?? 0, 0.01), kept: TranscriptStore.keptRange(of: take), editing: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.flatWindow, in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.flatLine))
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    note("Select words and press Delete to remove them. Click anything crossed out to put it back.")
                    Spacer(minLength: 8)
                    TrimMenu(take: take)
                }
            }
        }
    }

    private func selectionCard(_ s: RecorderModel.WordSelection) -> some View {
        HStack(spacing: 10) {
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
            Button("Remove") { model.removeSelectedWords(of: words) }
                .buttonStyle(.flatProminent)
                .keyboardShortcut(.delete, modifiers: [])
                .help("Remove these words (Delete)")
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

extension EditSuggestions.Suggestion {
    func cut(sampleRate: Double) -> TakeCut {
        TakeCut(start: start, end: end, sampleRate: sampleRate, kind: kind)
    }
}
