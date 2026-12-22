import SwiftUI
import DuvetCore

/// The teleprompter, in its own window so it can sit near the microphone.
/// One button goes between drafting the script and having it ready: large,
/// and following the voice row by row while it's recorded.
struct ScriptWindow: View {
    static let id = "script"

    @Environment(RecorderModel.self) private var model
    @State private var wantsReady = false
    @State private var isNarrow = false

    /// Shown large, to read from. There's nothing to read until it's written.
    private var isReady: Bool { wantsReady && !script.script.isEmpty }

    private var script: ScriptModel { model.scriptModel }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if isReady { Prompter() } else { ScriptEditor() }
        }
        .background(Color.flatWindow)
        .overlay(alignment: .bottom) { NoticeStack() }
        .overlay { CountdownOverlay(style: isReady ? .low : .full) }
        .frame(minWidth: 520, minHeight: 420)
        .toolbar {
            // The same recorder as in the main window, so nobody has to go
            // back there to start or stop.
            ToolbarItem(placement: .principal) {
                RecorderPill(compact: isNarrow)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        // The title would push the recorder into the overflow menu in a narrow
        // window. It's still in the Window menu.
        .toolbar(removing: .title)
        .onGeometryChange(for: Bool.self) { $0.size.width < 620 } action: { isNarrow = $0 }
        .tint(.flatInk)
        .onAppear {
            script.isOpen = true
            wantsReady = !script.script.isEmpty
        }
        .onDisappear { script.isOpen = false }
        .onChange(of: model.isTakeInProgress) { _, recording in
            if recording && script.isInUse { wantsReady = true }
        }
        .task(id: isReady) {
            if isReady { await script.prepareModel() }
        }
    }

    /// The same row in both states, with the button always in the same place.
    private var header: some View {
        HStack(spacing: 12) {
            if isReady {
                PrompterStatus()
                Spacer(minLength: 8)
                TextOptionsButton()
            } else {
                Text("Type or paste what you want to say.")
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                Spacer(minLength: 8)
            }
            toggle
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
    }

    private var toggle: some View {
        Button {
            if !isReady { script.resetFollower() }
            wantsReady = !isReady
        } label: {
            Text(isReady ? "Edit" : "Ready").frame(width: 44)
        }
        .buttonStyle(isReady ? .flat : .flatProminent)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(script.script.isEmpty || model.isTakeInProgress)
        .help(isReady ? "Change the script (⌘↩)" : "Show the script large, ready to read (⌘↩)")
    }
}

/// How the large script looks: opens the size, spacing and alignment choices.
private struct TextOptionsButton: View {
    @State private var showsOptions = false

    var body: some View {
        Button { showsOptions.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "textformat.size")
                Text("Text")
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color.flatInk3)
            }
        }
        .buttonStyle(.flat)
        .help("Text size, line spacing and alignment")
        .popover(isPresented: $showsOptions, arrowEdge: .bottom) { TextOptions() }
    }
}

private struct TextOptions: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        @Bindable var script = model.scriptModel
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 14) {
            GridRow {
                title("Size")
                HStack(spacing: 8) {
                    Slider(value: $script.fontSize, in: ScriptModel.fontSizes)
                        .accessibilityLabel("Text size")
                    Text("\(Int(script.fontSize.rounded()))")
                        .font(.flatMeta).monospacedDigit()
                        .foregroundStyle(Color.flatInk2)
                        .frame(width: 20, alignment: .trailing)
                }
            }
            GridRow {
                title("Line spacing")
                FlatSegmentedPicker(label: "Line spacing", selection: $script.spacing, options: ScriptModel.Spacing.allCases) { $0.title }
            }
            GridRow {
                title("Alignment")
                FlatSegmentedPicker(label: "Alignment", selection: $script.alignment, options: ScriptModel.Alignment.allCases) { $0.title }
            }
        }
        .padding(16)
        .fixedSize()
        .tint(.flatInk)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Color.flatInk)
    }
}

// MARK: Draft

private struct ScriptEditor: View {
    @Environment(RecorderModel.self) private var model

    private var script: ScriptModel { model.scriptModel }
    @FocusState private var focused: Bool

    private var text: Binding<String> {
        Binding(get: { script.script.text }, set: { script.script.text = $0 })
    }

    var body: some View {
        TextEditor(text: text)
            .font(.system(size: 15))
            .scrollContentBackground(.hidden)
            .focused($focused)
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.flatField, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.flatFieldLine))
            .accessibilityLabel("Script")
            .padding(20)
            .onAppear { focused = true }
    }
}

// MARK: Ready

/// How following is going, or what to do next.
private struct PrompterStatus: View {
    @Environment(RecorderModel.self) private var model
    private var script: ScriptModel { model.scriptModel }

    var body: some View {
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
                Text(message)
            case .idle:
                Text(model.isTakeInProgress ? "" : "Press Record: the script follows as you read · ↑↓ to move")
            }
        }
        .font(.flatMeta)
        .foregroundStyle(Color.flatInk2)
        .lineLimit(2)
    }
}

private struct Prompter: View {
    @Environment(RecorderModel.self) private var model
    @FocusState private var focused: Bool
    /// The script as it fits the window.
    @State private var rows: [ScriptRow] = []

    private var script: ScriptModel { model.scriptModel }

    var body: some View {
        lines
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.downArrow) { script.nudge(byRows: 1, in: rows); return .handled }
        .onKeyPress(.upArrow) { script.nudge(byRows: -1, in: rows); return .handled }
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
                                    .frame(maxWidth: .infinity, alignment: script.alignment == .center ? .center : .leading)
                                    .padding(.top, index == 0 ? 0 : script.fontSize * (row.startsLine ? script.spacing.betweenLines : script.spacing.betweenRows))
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
                .onChange(of: script.spacing) { proxy.scrollTo(current, anchor: Self.eyeLevel) }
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
