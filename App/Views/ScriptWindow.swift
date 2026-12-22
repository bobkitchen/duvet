import SwiftUI
import UniformTypeIdentifiers
import DuvetCore

/// The teleprompter, in its own window so it can sit near the microphone.
/// Write shows the script and names; Read shows it large, following the
/// voice row by row while a take is recorded.
struct ScriptWindow: View {
    static let id = "script"

    @Environment(RecorderModel.self) private var model
    @State private var mode: Mode = .write

    enum Mode: String, CaseIterable, Hashable {
        case write, read
        var title: String { self == .write ? "Write" : "Read" }
    }

    private var script: ScriptModel { model.scriptModel }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                FlatSegmentedPicker(label: "Mode", selection: $mode, options: Mode.allCases) { $0.title }
                    .frame(width: 180)
                Spacer()
                if mode == .read {
                    SizeControl(size: Binding(get: { script.fontSize }, set: { script.fontSize = $0 }))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Hairline()
            switch mode {
            case .write: ScriptEditor()
            case .read: Prompter()
            }
        }
        .background(Color.flatWindow)
        .overlay(alignment: .bottom) { NoticeStack() }
        .overlay { CountdownOverlay(style: mode == .read && !script.script.isEmpty ? .low : .full) }
        .frame(minWidth: 520, minHeight: 420)
        .toolbar {
            // The same recorder as in the main window, so nobody has to go
            // back there to start or stop.
            ToolbarItem(placement: .principal) {
                ViewThatFits {
                    RecorderPill()
                    RecorderPill(compact: true)
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .tint(.flatInk)
        .onAppear {
            script.isOpen = true
            if !script.script.isEmpty { mode = .read }
        }
        .onDisappear { script.isOpen = false }
        .onChange(of: model.isTakeInProgress) { _, recording in
            if recording && script.isInUse { mode = .read }
        }
        .task(id: mode) {
            if mode == .read, !script.script.isEmpty { await script.prepareModel() }
        }
    }
}

private struct SizeControl: View {
    @Binding var size: Double

    var body: some View {
        HStack(spacing: 6) {
            Button { size = max(ScriptModel.fontSizes.lowerBound, size - 4) } label: {
                Image(systemName: "textformat.size.smaller")
            }
            .help("Smaller text")
            Slider(value: $size, in: ScriptModel.fontSizes)
                .frame(width: 110)
                .accessibilityLabel("Text size")
            Button { size = min(ScriptModel.fontSizes.upperBound, size + 4) } label: {
                Image(systemName: "textformat.size.larger")
            }
            .help("Larger text")
        }
        .buttonStyle(.flatQuiet)
    }
}

// MARK: Write

private struct ScriptEditor: View {
    @Environment(RecorderModel.self) private var model
    @State private var importing = false
    @State private var namesText = ""

    private var script: ScriptModel { model.scriptModel }
    private var text: Binding<String> {
        Binding(get: { script.script.text }, set: { script.script.text = $0 })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                heading("Script", detail: "Long paragraphs are split into lines that fit. Type {name} for a person's name.") {
                    Button("Insert {name}") { script.script.text += (script.script.text.hasSuffix(" ") || script.script.text.isEmpty ? "" : " ") + Script.placeholder }
                        .buttonStyle(.flatQuiet)
                        .font(.system(size: 12, weight: .medium))
                }
                TextEditor(text: text)
                    .font(.system(size: 15))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 180)
                    .background(Color.flatField, in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.flatFieldLine))
                    .accessibilityLabel("Script")

                heading("Names", detail: names) {
                    Button("Import CSV…") { importing = true }
                        .buttonStyle(.flatQuiet)
                        .font(.system(size: 12, weight: .medium))
                        .help("A list of names, or a spreadsheet saved as CSV with a “Name” or “First Name” column")
                }
                .padding(.top, 20)
                TextEditor(text: $namesText)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 90)
                    .background(Color.flatField, in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.flatFieldLine))
                    .accessibilityLabel("Names, one per line")
                    .onChange(of: namesText) { _, value in
                        let parsed = ScriptNames.parse(value)
                        if parsed != script.script.names { script.script.names = parsed }
                    }

                if !script.script.names.isEmpty {
                    heading("Recording names", detail: "Each recording is called this, with the person's name in place of {name}.") { EmptyView() }
                        .padding(.top, 20)
                    TextField("Recording name", text: Binding(get: { script.script.takeName }, set: { script.script.takeName = $0 }))
                        .textFieldStyle(.roundedBorder)
                    if let first = script.script.names.first {
                        Text("For example “\(script.script.takeName(for: first))”")
                            .font(.flatMeta)
                            .foregroundStyle(Color.flatInk2)
                            .padding(.top, 4)
                    }
                }
            }
            .padding(20)
        }
        .onAppear { namesText = script.script.names.joined(separator: "\n") }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]) { result in
            guard case .success(let url) = result else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let content = try? String(contentsOf: url, encoding: .utf8) {
                let parsed = ScriptNames.parse(content)
                script.script.names = parsed
                namesText = parsed.joined(separator: "\n")
            }
        }
    }

    private var names: String {
        let count = script.script.names.count
        if count == 0 {
            return script.script.usesNames
                ? "One per line, or import a CSV. Each name gets its own recording."
                : "Optional: add {name} to the script, then the names to read it for."
        }
        return count == 1 ? "1 name: one recording for them." : "\(count) names: one recording each, in order."
    }

    private func heading<Accessory: View>(_ title: String, detail: String, @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.flatHeading).foregroundStyle(Color.flatInk)
                Text(detail).font(.flatMeta).foregroundStyle(Color.flatInk2)
            }
            Spacer()
            accessory()
        }
        .padding(.bottom, 8)
    }
}

// MARK: Read

private struct Prompter: View {
    @Environment(RecorderModel.self) private var model
    @FocusState private var focused: Bool
    /// The script as it fits the window.
    @State private var rows: [ScriptRow] = []

    private var script: ScriptModel { model.scriptModel }

    var body: some View {
        VStack(spacing: 0) {
            bar
            Hairline()
            if script.script.isEmpty {
                ContentUnavailableView {
                    Label { Text("No script yet") } icon: { Image(.teleprompter).resizable().scaledToFit().frame(width: 44) }
                } description: {
                    Text("Write or paste one in Write.")
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                lines
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.downArrow) { script.nudge(byRows: 1, in: rows); return .handled }
        .onKeyPress(.upArrow) { script.nudge(byRows: -1, in: rows); return .handled }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            if let name = script.currentName {
                Button { script.moveName(by: -1) } label: { Image(systemName: "chevron.left") }
                    .disabled(script.nameIndex == 0 || model.isTakeInProgress)
                    .help("Previous name")
                VStack(alignment: .leading, spacing: 1) {
                    Text("For \(name)").font(.flatHeading).foregroundStyle(Color.flatInk)
                    Text("\(script.nameIndex + 1) of \(script.script.names.count) · the recording will be “\(script.takeName ?? name)”")
                        .font(.flatMeta).foregroundStyle(Color.flatInk2)
                }
                Button { script.moveName(by: 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(script.nameIndex >= script.script.names.count - 1 || model.isTakeInProgress)
                    .help("Next name")
            }
            Spacer()
            statusText
        }
        .buttonStyle(.flatQuiet)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var statusText: some View {
        HStack(spacing: 6) {
            switch script.status {
            case .preparing:
                ProgressView().controlSize(.mini)
                Text("Getting speech recognition ready…")
            case .listening:
                Circle().fill(Color.flatRecord).frame(width: 7, height: 7)
                Text("Following your voice · ↑↓ to move")
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.flatWarn)
                Text(message).lineLimit(1)
            case .idle:
                Text(model.isTakeInProgress ? "" : "Press Record: the script follows as you read · ↑↓ to move")
            }
        }
        .font(.flatMeta)
        .foregroundStyle(Color.flatInk2)
    }

    private var lines: some View {
        let current = script.follower.currentRow(in: rows)
        let finished = script.follower.isFinished
        return GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        // Room above the first row, so it can sit at eye level.
                        Color.clear.frame(height: geometry.size.height * 0.3)
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            Button { script.nudge(byRows: index - current, in: rows) } label: {
                                Text(row.text)
                                    .font(.system(size: script.fontSize, weight: index == current && !finished ? .semibold : .regular))
                                    .lineLimit(1)
                                    // Only for a single word wider than the window.
                                    .minimumScaleFactor(0.2)
                                    .foregroundStyle(color(index, current: current, finished: finished))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, index == 0 ? 0 : script.fontSize * (row.startsLine ? 0.75 : 0.2))
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            // The arrow keys stay with the script.
                            .focusable(false)
                            .id(index)
                            .accessibilityAddTraits(index == current && !finished ? .isSelected : [])
                        }
                        Color.clear.frame(height: geometry.size.height * 0.6)
                    }
                    .padding(.horizontal, Self.margin)
                }
                .onChange(of: current) { _, row in
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(row, anchor: Self.eyeLevel) }
                }
                // New rows after a resize or a change of text size: stay put.
                .onChange(of: rows) { proxy.scrollTo(script.follower.currentRow(in: rows), anchor: Self.eyeLevel) }
                .onAppear { proxy.scrollTo(current, anchor: Self.eyeLevel) }
            }
            .onChange(of: Layout(lines: script.lines, width: geometry.size.width - Self.margin * 2, fontSize: script.fontSize), initial: true) { _, layout in
                rows = layout.rows
            }
        }
    }

    private static let margin: CGFloat = 32
    private static let eyeLevel = UnitPoint(x: 0.5, y: 0.3)

    /// What the rows depend on. Measured in the current row's weight, the
    /// widest, so a row never breaks differently when it's its turn.
    private struct Layout: Equatable {
        let lines: [ScriptLine]
        let width: CGFloat
        let fontSize: Double

        var rows: [ScriptRow] {
            let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            return ScriptRow.rows(of: lines, width: width - 4) { ($0 as NSString).size(withAttributes: [.font: font]).width }
        }
    }

    private func color(_ index: Int, current: Int, finished: Bool) -> Color {
        // The row just left may still have a word or two to say.
        if !finished, index == current - 1 { return Color.flatInk3 }
        if finished || index < current { return Color.flatInk3.opacity(0.55) }
        return index == current ? Color.flatInk : Color.flatInk2
    }
}
