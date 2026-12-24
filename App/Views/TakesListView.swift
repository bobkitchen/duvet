import AppKit
import SwiftUI
import DuvetCore

/// The list of takes, newest first, drawn like WhoNext's Meetings list: the
/// length in a right-aligned time column, the name in bold, a grey status line
/// with a coloured dot, the waveform at true length, and a grey selected row.
struct TakesListView: View {
    @Environment(RecorderModel.self) private var model
    @State private var renaming: Take?
    @State private var newName = ""
    /// Not enough room for a row of buttons beside a take's name.
    @State private var isNarrow = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Recordings")
                    .font(.flatHeading)
                    .fixedSize()
                if !model.takes.isEmpty, !isNarrow {
                    Text("\(model.takes.count)")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.flatInk2)
                }
                Spacer(minLength: 0)
                if model.importingCount > 0 {
                    ProgressView().controlSize(.mini)
                    Text(model.importingCount == 1 ? "Importing…" : "Importing \(model.importingCount) files…")
                        .font(.flatMeta).foregroundStyle(Color.flatInk2)
                }
                Button("Import…", systemImage: "square.and.arrow.down.on.square") { model.chooseFilesToImport() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.flatQuiet)
                    .help("Add audio or video files as recordings (or drop them on the window)")
                Button("Show in Finder", systemImage: "folder") { model.openTakesFolder() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.flatQuiet)
                    .help("Open the recordings folder (~/Music/Duvet)")
            }
            .padding(.leading, 22)
            .padding(.trailing, 16)
            .padding(.top, 12)
            .padding(.bottom, 4)

            if model.takes.isEmpty {
                ContentUnavailableView(
                    "No recordings yet",
                    systemImage: "waveform",
                    description: Text("Your recordings will appear here and in Music ▸ Duvet. You can also drop in audio or video files.")
                )
                .foregroundStyle(Color.flatInk2)
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.takes) { take in
                            TakeRow(take: take, isSelected: model.selectedTakeID == take.id, onRename: { startRenaming(take) })
                                .onTapGesture { model.selectedTakeID = take.id }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
                .focusable()
                .focusEffectDisabled()
                .onMoveCommand(perform: moveSelection)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 260 } action: { isNarrow = $0 }
        .alert("Rename Recording", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let take = renaming { model.rename(take, to: newName) }
                renaming = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private func startRenaming(_ take: Take) {
        newName = take.name
        renaming = take
    }

    /// Up and down arrows move the selection, as in a list.
    private func moveSelection(_ direction: MoveCommandDirection) {
        let takes = model.takes
        guard !takes.isEmpty else { return }
        let index = takes.firstIndex { $0.id == model.selectedTakeID } ?? -1
        switch direction {
        case .up: model.selectedTakeID = takes[max(0, index - 1)].id
        case .down: model.selectedTakeID = takes[min(takes.count - 1, index + 1)].id
        default: break
        }
    }
}

private struct TakeRow: View {
    @Environment(RecorderModel.self) private var model
    @Environment(WaveformStore.self) private var waveforms
    @Environment(\.openWindow) private var openWindow
    let take: Take
    let isSelected: Bool
    let onRename: () -> Void
    @State private var isHovered = false

    private var url: URL { model.url(for: take) }
    private var isCleaning: Bool { model.cleaning.contains(take.id) }
    private var isPlaying: Bool { model.player.playingID == take.id }

    var body: some View {
        // One layout for every width: the words get whole lines, and Play sits
        // with the waveform it plays.
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Text(take.name)
                    .font(.flatHeading)
                    .foregroundStyle(Color.flatInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(take.name)
                Spacer(minLength: 4)
                wordsButton
                moreButton
            }
            statusLine
            HStack(spacing: 10) {
                playButton
                Waveform(
                    bars: waveforms.overview(for: url), isSelected: isSelected,
                    kept: take.trim.map { $0.startSeconds...$0.endSeconds }, duration: take.duration,
                    hidden: take.hiddenLeadSeconds
                )
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            isSelected ? Color.flatSelection : (isHovered ? Color.flatFill : .clear),
            in: .rect(cornerRadius: 8)
        )
        .contentShape(.rect(cornerRadius: 8))
        .onHover { isHovered = $0 }
        .contextMenu { actions }
        // Drag into Mail, Finder or an editor: the cleaned M4A (or the
        // recording if not cleaned), or the cleaned WAV with Option held.
        .draggable(model.dragURL(for: take, wav: NSEvent.modifierFlags.contains(.option)))
        .task(id: url) { await waveforms.load(url) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: Status

    /// How it stands, its length and when it was made. In a narrow column the
    /// time of day goes first, then the date.
    private var statusLine: some View {
        HStack(spacing: 6) {
            if isCleaning, !model.isCleaned(take) {
                ProgressView().controlSize(.mini)
            } else {
                StatusDot(color: statusColor)
            }
            let length = take.shownDuration.map { RecordPrompt.format($0) } ?? "–"
            let start = (notes + [length]).joined(separator: " · ")
            let day = take.createdAt.formatted(.dateTime.month(.abbreviated).day())
            ViewThatFits(in: .horizontal) {
                Text("\(start) · \(take.createdAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                Text("\(start) · \(day)")
                Text(start)
            }
            .font(.flatMeta)
            .monospacedDigit()
            .foregroundStyle(Color.flatInk2)
            .lineLimit(1)
        }
        .help(statusText)
        .accessibilityElement(children: .combine)
        .accessibilityValue(statusText)
    }

    private var statusColor: Color {
        if model.resultProblem[take.id] != nil { return .flatWarn }
        if model.isCleaned(take) { return .flatGood }
        return .flatInk3.opacity(0.6)
    }

    /// In full, for the help tag.
    private var statusText: String {
        (model.isCleaned(take) && model.improving[take.id] == nil ? ["Ready"] + notes : notes).joined(separator: " · ")
    }

    /// Anything worth saying; the green dot alone means it's ready.
    private var notes: [String] {
        var parts: [String] = []
        if model.improving[take.id] != nil {
            parts.append("Finishing touches…")
        } else if !model.isCleaned(take) {
            parts.append(isCleaning ? "Getting ready…" : "Original only")
        }
        if take.isImported {
            parts.append("Imported")
        } else if take.roomTone?.isUsable == false {
            parts.append("Short quiet start")
        }
        if take.trim != nil { parts.append("Trimmed") }
        return parts
    }

    // MARK: Buttons

    @ViewBuilder
    private var wordsButton: some View {
        if model.checkingWords.contains(take.id) {
            ProgressView()
                .controlSize(.mini)
                .help("Checking the words…")
                .accessibilityLabel("Checking the words of \(take.name)")
        } else if let check = model.wordCheck(for: take), !check.differences.isEmpty {
            Button { compare() } label: {
                Image(systemName: "exclamationmark.bubble")
                    .foregroundStyle(Color.flatWarn)
            }
            .buttonStyle(.flatQuiet)
            .disabled(model.isTakeInProgress)
            .accessibilityLabel("Words differ")
            .help(check.differences.count == 1
                  ? "One place where the result's words may differ. Click to compare."
                  : "\(check.differences.count) places where the result's words may differ. Click to compare.")
        }
    }

    /// Everything else, Trash included.
    private var moreButton: some View {
        Menu {
            actions
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: 24, height: 24)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.flatQuiet)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.isTakeInProgress)
        .help("Rename, share, export or move to Trash")
        .accessibilityLabel("More actions for \(take.name)")
        // Lines the dots up with the row's edge.
        .padding(.trailing, -6)
    }

    /// Plays the take as it stands, so removed words stay out.
    private var playButton: some View {
        let playing = model.isPlaying(take)
        let version = model.currentVersion(of: take)
        return Button {
            model.toggleCurrentPlayback(take)
        } label: {
            Label(playing ? "Stop" : "Play", systemImage: playing ? "stop.fill" : "play.fill")
                .labelStyle(.iconOnly)
                .imageScale(.small)
                .frame(width: 16)
        }
        .buttonStyle(.flat)
        .controlSize(.small)
        .disabled(model.isTakeInProgress)
        .help(playing ? "Stop" : version.playHelp)
        .accessibilityLabel(playing ? "Stop" : "Play \(take.name)")
    }

    private func compare() {
        model.openComparison(take)
        openWindow(id: CompareWindow.id)
    }

    @ViewBuilder
    private var actions: some View {
        if model.currentVersion(of: take) != .original {
            Button(isPlaying ? "Stop" : "Play Original", systemImage: "play") { model.togglePlayback(take) }
                .disabled(model.isTakeInProgress)
        }
        Button("Rename…", systemImage: "pencil") { onRename() }
        Button("Show in Finder", systemImage: "folder") { model.revealInFinder(take) }
        if model.isCleaned(take) {
            Button("Compare Original and Result", systemImage: "square.split.2x1") { compare() }
                .disabled(model.isTakeInProgress)
            Button("Check Words", systemImage: "text.badge.checkmark") { Task { await model.checkWords(take) } }
                .disabled(model.checkingWords.contains(take.id))
            Button("Show Result in Finder", systemImage: "wand.and.sparkles") { model.revealCleaned(take) }
        }
        Divider()
        ShareLink(item: model.shareURL(for: take)) {
            Label(model.isCleaned(take) ? "Share…" : "Share Original…", systemImage: "square.and.arrow.up")
        }
        Button("Export…", systemImage: "square.and.arrow.down") { model.exporting = take }
        Divider()
        Button("Move to Trash", systemImage: "trash", role: .destructive) { model.moveToTrash(take) }
    }
}

/// The take's waveform, one bar per quarter second, so length reads as duration.
private struct Waveform: View {
    let bars: [Float]?
    let isSelected: Bool
    /// The trimmed part in seconds; bars outside it are drawn faint.
    var kept: ClosedRange<Double>? = nil
    /// The take's length, for how much time each bar covers.
    var duration: Double? = nil
    /// Seconds at the start left out: a recorded take's room tone.
    var hidden: Double = 0

    var body: some View {
        Canvas { context, size in
            guard let bars, !bars.isEmpty else { return }
            let step: CGFloat = 3.5
            let color = isSelected ? Color.flatInk.opacity(0.7) : Color.flatInk3.opacity(0.45)
            let perBar = max(WaveformStore.secondsPerBar, (duration ?? 0) / Double(WaveformStore.maxBars))
            let skipped = min(bars.count, Int((hidden / perBar).rounded()))
            for (index, value) in bars.dropFirst(skipped).enumerated() {
                let x = CGFloat(index) * step
                guard x + 2 <= size.width else { break }
                let height = max(2, CGFloat(value) * size.height)
                let rect = CGRect(x: x, y: (size.height - height) / 2, width: 2, height: height)
                let middle = (Double(index + skipped) + 0.5) * perBar
                let outside = kept.map { !$0.contains(middle) } ?? false
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(outside ? color.opacity(0.3) : color))
            }
        }
        .frame(height: 16)
        .accessibilityHidden(true)
    }
}

extension RecorderModel.Version {
    /// What pressing Play gives, for its help tag.
    var playHelp: String {
        switch self {
        case .cleaned: "Play the recording with your edits and sound settings"
        case .edited: "Play the recording with your edits taken out, before cleaning"
        case .original: "Play the original"
        case .removed: "Play only the noise that's taken out"
        }
    }
}
