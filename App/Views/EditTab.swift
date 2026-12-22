import AppKit
import SwiftUI
import DuvetCore

/// Edit: tidy the take in three steps. Tidy Up looks for ums, fumbles,
/// retakes and long pauses. What it finds is listed and marked in the
/// waveform and the words: remove all of it, or just the ones ticked. Click
/// one to hear it and drag its edges up close. Words can also be selected
/// and removed by hand. The recording is never changed: cuts apply to the
/// cleaned copy and exports.
struct EditTab: View {
    @Environment(RecorderModel.self) private var model
    @Environment(TranscriptStore.self) private var transcripts
    let take: Take

    @AppStorage("tidyStrength") private var strength: Tidy.Strength = .normal
    /// Found changes ticked for Remove Selected, by item id.
    @State private var ticked: Set<String> = []
    /// Whether the list of what was removed is open, once nothing is left to tidy.
    @State private var showsRemoved = false

    static let changeEditorID = "changeEditor"

    private var items: [TidyItem] { transcripts.items(for: take) }
    private var found: [TidyItem] { items.filter { $0.state == .found } }
    private var removed: [TidyItem] { items.filter { $0.state == .removed } }
    private var tickedFound: [TidyItem] { found.filter { ticked.contains($0.id) } }
    private var focusedItem: TidyItem? { transcripts.focused.flatMap { id in items.first { $0.id == id } } }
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
        requested && (transcribing || transcripts.tidying.contains(take.id) || transcripts.tidied[take.id] == nil)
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
            if let focusedItem {
                ChangeEditor(take: take, item: focusedItem, context: context(focusedItem),
                             remove: { remove([focusedItem], keepOpen: true) },
                             putBack: { putBack(focusedItem) })
                    .id(Self.changeEditorID)
            }
            wordsSection
        }
        .padding(.top, 16)
        .task(id: tidyKey) {
            guard requested else { return }
            await transcripts.tidyUp(take, url: model.url(for: take), strength: strength)
        }
        .onDisappear { model.wordSelection = nil; transcripts.focused = nil }
        .onChange(of: take.id) {
            transcripts.focused = nil
            ticked = []
            showsRemoved = false
            model.wordSelection = nil
        }
    }

    /// Runs Tidy Up again when the take, its trim, the strength or its words change.
    private var tidyKey: String {
        let words: String = switch transcripts.state(for: take.id) {
        case .ready(let words): TranscriptStore.signature(words)
        case .unavailable: "none"
        default: "waiting"
        }
        return "\(take.id)-\(requested)-\(take.trim?.startFrame ?? 0)-\(take.trim?.endFrame ?? 0)-\(strength.rawValue)-\(words)"
    }

    // MARK: Step 1: Tidy Up

    private var startCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Tidy up this take")
                    .font(.flatHeading)
                    .foregroundStyle(Color.flatInk)
                note("Finds ums, fumbles, retakes and long pauses, and shows you each one. Nothing is removed until you say so.")
            }
            HStack(spacing: 10) {
                FlatSegmentedPicker(label: "How hard to look", selection: $strength, options: Tidy.Strength.allCases) { $0.title }
                    .frame(width: 250)
                    .help("Gentle: only the obvious. Thorough: also short pauses and breaths.")
                Spacer(minLength: 8)
                Button("Tidy Up") { start() }
                    .buttonStyle(.flatProminent)
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .help("Look for things to tidy (⇧⌘T)")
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
        Task { await transcripts.tidyUp(take, url: model.url(for: take), strength: strength, force: true) }
    }

    // MARK: Step 2: the list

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
                lookMenu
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
        VStack(spacing: 0) {
            ForEach(items) { item in row(item) }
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
                    if requested || needsCleaning { note(subline) }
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
                lookMenu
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
        let inside = removed.filter { $0.range.upperBound > kept.lowerBound && $0.range.lowerBound < kept.upperBound }
        return String(format: "%d removed, %.1f s shorter", inside.count, inside.reduce(0) { $0 + $1.length })
    }

    /// The cleaned copy was made before the latest edits.
    private var needsCleaning: Bool {
        (model.cleanedInfo[take.fileName] ?? nil) != nil && model.cutsChangedSinceCleaning(take)
    }

    private var headline: String {
        if !found.isEmpty { return found.count == 1 ? "Found 1 thing to tidy" : "Found \(found.count) things to tidy" }
        if !removed.isEmpty { return "All tidied" }
        return "Nothing to tidy"
    }

    private var subline: String {
        var parts: [String] = []
        if !found.isEmpty {
            parts.append("Tick the ones to remove, or remove them all. Click one to hear it and adjust its edges.")
        } else if removed.isEmpty {
            parts.append(strength == .thorough ? "Nothing stood out." : "Nothing stood out. Thorough looks harder.")
        }
        if !removed.isEmpty {
            if requested { parts.append(removedSummary + ".") }
            if needsCleaning { parts.append("Clean again in step 2 to put them in the cleaned copy.") }
        }
        return parts.joined(separator: " ")
    }

    /// Tidy Up again, choosing how hard to look.
    private var lookMenu: some View {
        Menu {
            Section("How hard to look") {
                ForEach(Tidy.Strength.allCases, id: \.self) { option in
                    Button {
                        strength = option
                        start()
                    } label: {
                        if option == strength { Label(option.title, systemImage: "checkmark") } else { Text(option.title) }
                    }
                }
            }
        } label: {
            Text(requested ? "Look Again" : "Tidy Up")
                .font(.system(size: 12, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Gentle finds only the obvious; Thorough also short pauses and breaths")
    }

    private func row(_ item: TidyItem) -> some View {
        let isFocused = transcripts.focused == item.id
        let isTicked = ticked.contains(item.id)
        return HStack(spacing: 10) {
            if item.state == .found {
                Button {
                    if isTicked { ticked.remove(item.id) } else { ticked.insert(item.id) }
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
            Text(item.kind.tag)
                .font(.flatCaption)
                .foregroundStyle(item.state == .found ? Color.flatWarn : Color.flatInk3)
                .frame(width: 64, alignment: .leading)
                .help(item.kind.explanation)
            context(item)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(item.note.map { "Why: \($0)" } ?? "")
            if let note = item.note, item.state == .found {
                Text(note)
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk3)
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
            Spacer(minLength: 8)
            if item.rough && item.state == .found {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.flatWarn)
                    .help("There's no quiet moment to cut at, so this may sound abrupt. Listen before removing it.")
                    .accessibilityLabel("May sound abrupt")
            }
            Text(String(format: "%.1f s", item.length))
                .font(.flatMeta)
                .monospacedDigit()
                .foregroundStyle(Color.flatInk2)
                .frame(width: 42, alignment: .trailing)
            if item.state == .removed {
                Button("Put Back") { putBack(item) }
                    .buttonStyle(.flatQuiet)
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isFocused ? Color.flatSelection : Color.clear)
        .contentShape(.rect)
        .onTapGesture { transcripts.focused = isFocused ? nil : item.id }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isFocused ? .isSelected : [])
    }

    private var footer: some View {
        HStack(spacing: 8) {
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
                    model.setCuts(nil, for: take)
                }
                .buttonStyle(.flatQuiet)
                .font(.system(size: 12, weight: .medium))
                .help("Put back everything that was removed")
            }
            Spacer(minLength: 8)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    /// "the **uh** roads": the words either side, and what's taken out.
    private func context(_ item: TidyItem) -> Text {
        let inside = words.filter { WordLane.covers(item.range, $0) }
        // The nearest word either side that isn't taken out (word times can
        // overlap a cut by a little).
        let middleTime = (item.range.lowerBound + item.range.upperBound) / 2
        let before = words.last { ($0.start + $0.end) / 2 < item.range.lowerBound + 0.02 && !inside.contains($0) && $0.end < middleTime }
        let after = words.first { ($0.start + $0.end) / 2 > item.range.upperBound - 0.02 && !inside.contains($0) && $0.start > middleTime }
        let middle: String = switch item.kind {
        case .pause: "‖ pause"
        case .breath: "(breath)"
        case .fumble where inside.isEmpty: "(sound)"
        default: inside.isEmpty ? "…" : inside.map(\.text).joined(separator: " ")
        }
        var marked = Text(middle)
            .fontWeight(.medium)
            .foregroundStyle(item.state == .found ? Color.flatWarn : Color.flatInk3)
        if item.state == .removed { marked = marked.strikethrough() }
        let lead = Text(before.map { "…\($0.text) " } ?? "").foregroundStyle(Color.flatInk2)
        let tail = Text(after.map { " \($0.text)…" } ?? "").foregroundStyle(Color.flatInk2)
        return Text("\(lead)\(marked)\(tail)").font(.system(size: 13))
    }

    // MARK: Step 3: remove

    private func remove(_ list: [TidyItem], keepOpen: Bool = false) {
        guard !list.isEmpty else { return }
        let cuts = list.map {
            TakeCut(start: $0.range.lowerBound, end: $0.range.upperBound, sampleRate: CleanRenderer.sampleRate, kind: $0.kind)
        }
        model.setCuts((take.cuts ?? []) + cuts, for: take)
        ticked.subtract(list.map(\.id))
        if keepOpen, let cut = cuts.first {
            transcripts.focused = cut.itemID
        } else if let focused = transcripts.focused, list.contains(where: { $0.id == focused }) {
            transcripts.focused = nil
        }
    }

    private func putBack(_ item: TidyItem) {
        guard let cut = item.cut else { return }
        if transcripts.focused == item.id { transcripts.focused = nil }
        model.setCuts((take.cuts ?? []).filter { $0 != cut }, for: take)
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
                note("The words couldn't be transcribed for this take, so Tidy Up can only shorten its pauses.")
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

extension EditSuggestions.Suggestion {
    func cut(sampleRate: Double) -> TakeCut {
        TakeCut(start: start, end: end, sampleRate: sampleRate, kind: kind)
    }
}
