import AppKit
import SwiftUI
import DuvetCore

struct ContentView: View {
    @Environment(RecorderModel.self) private var model
    @Environment(AssistantHub.self) private var assistants
    @AppStorage("showsCleaningPanel") private var showsCleaningPanel = true
    @State private var waveforms = WaveformStore()
    @State private var transcripts = TranscriptStore()
    @State private var dropTargeted = false
    @State private var spaceMonitor: Any?
    @Environment(\.undoManager) private var undoManager

    /// The takes column's width while the editor is showing.
    @AppStorage("takesWidth") private var takesWidth = Double(PaneSize.takes)
    @State private var windowWidth: CGFloat = 1000

    private var takesRange: ClosedRange<CGFloat> {
        PaneSize.range(from: PaneSize.takesMin, in: windowWidth, leaving: PaneSize.editorMin + 1)
    }

    var body: some View {
        let railWidth = PaneSize.fit(takesWidth, takesRange)
        HStack(spacing: 0) {
            // The takes. Narrow, so the editor gets the room; full width when
            // the editor is hidden. Recording lives in the toolbar.
            VStack(spacing: 0) {
                Hairline()
                TakesListView()
            }
            .frame(width: showsCleaningPanel ? railWidth : nil)
            .frame(maxWidth: showsCleaningPanel ? nil : .infinity)

            if showsCleaningPanel {
                DragDivider(
                    direction: .leftRight, label: "Width of the recordings column",
                    size: railWidth, range: takesRange,
                    onChange: { takesWidth = Double($0) },
                    onReset: { takesWidth = Double(PaneSize.takes) }
                )
                VStack(spacing: 0) {
                    Hairline()
                    if model.isTakeInProgress {
                        LiveTakeView()
                    } else {
                        CleaningPanel()
                    }
                }
                .frame(minWidth: PaneSize.editorMin, maxWidth: .infinity)
            }
        }
        .background(Color.flatWindow)
        .overlay(alignment: .bottom) { NoticeStack() }
        .overlay { CountdownOverlay() }
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        .frame(minWidth: showsCleaningPanel ? PaneSize.takes + 1 + PaneSize.editorMin : 660, minHeight: 560)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(RecorderModel.canImport)
            guard !files.isEmpty, !model.isTakeInProgress else { return false }
            Task { await model.importFiles(files) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.flatInk.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Color.flatWindow.opacity(0.85), in: .rect(cornerRadius: 12))
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 28))
                            Text("Drop to add as recordings").font(.flatHeading)
                            Text("Audio, or the sound of a video. Your files aren't changed.").font(.flatMeta).foregroundStyle(Color.flatInk2)
                        }
                        .foregroundStyle(Color.flatInk)
                    }
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .sheet(item: Binding(get: { model.exporting }, set: { model.exporting = $0 })) { take in
            ExportSheet(take: take)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                // By the window's width: a toolbar hides what doesn't fit,
                // Record too, rather than offering it less room.
                HStack(spacing: 10) {
                    TeleprompterButton(compact: windowWidth < 870)
                    RecorderPill(compact: windowWidth < 990)
                }
            }
            .sharedBackgroundVisibility(.hidden)

            // One item, so the gaps between its parts are ours.
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 12) {
                    if !assistants.clients.isEmpty { AssistantChip(compact: windowWidth < 770) }
                    // Otherwise it's part of the Play button.
                    if !showsCleaningPanel { OutputMenu(look: .toolbar) }
                    Button {
                        showsCleaningPanel.toggle()
                    } label: {
                        Label(showsCleaningPanel ? "Hide Editor" : "Show Editor", systemImage: "sidebar.trailing")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.flatQuiet)
                    .help(showsCleaningPanel ? "Hide the Editor" : "Show the Editor: the words and sound of the selected recording")
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .tint(.flatInk)
        .environment(waveforms)
        .environment(transcripts)
        .onAppear {
            begin()
        }
        .onDisappear {
            if let spaceMonitor { NSEvent.removeMonitor(spaceMonitor) }
            spaceMonitor = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }
}

extension ContentView {
    private func begin() {
        transcripts.locate = { [model] id in
            guard let take = model.takes.first(where: { $0.id == id }) else { return nil }
            return model.store.url(for: take)
        }
        model.refresh()
        spaceMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [model] event in
            Self.handleSpace(event, model: model) ? nil : event
        }
    }
}

/// Formats seconds as m:ss.
enum RecordPrompt {
    static func format(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}

extension ContentView {
    /// Space plays or pauses the selected take, unless the main window isn't
    /// in front or a text field is being typed in.
    @MainActor
    static func handleSpace(_ event: NSEvent, model: RecorderModel) -> Bool {
        guard event.keyCode == 49, !event.isARepeat,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock).isEmpty,
              let window = event.window, window.isKeyWindow, window.attachedSheet == nil,
              window.identifier?.rawValue.hasPrefix("main") == true || window.title == "Duvet",
              !(window.firstResponder is NSText), !isOnControl(window)
        else { return false }
        return model.togglePlayPause()
    }

    /// Whether the keyboard is on a button or another control, which Space
    /// then presses. The recordings list isn't one: there it plays.
    @MainActor
    private static func isOnControl(_ window: NSWindow) -> Bool {
        guard let view = window.firstResponder as? NSView, view !== window.contentView else { return false }
        if view is NSTableView { return false }
        return view is NSControl || NSApp.isFullKeyboardAccessEnabled
    }
}

/// 3, 2, 1 across the window after Record is pressed, so it can't be missed.
/// Clicks go through to the window, so Stop still works.
struct CountdownOverlay: View {
    enum Style {
        /// Over the whole window.
        case full
        /// Along the bottom, leaving a script's first lines to read.
        case low
    }

    @Environment(RecorderModel.self) private var model
    var style = Style.full

    var body: some View {
        ZStack {
            if case .roomTone(let left) = model.phase {
                if style == .full { Color.flatWindow.opacity(0.72) }
                VStack(spacing: 6) {
                    Text("\(left)")
                        .font(.system(size: style == .full ? 132 : 72, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.flatRecord)
                        .contentTransition(.numericText(countsDown: true))
                        .id(left)
                        .transition(.scale(scale: 1.3).combined(with: .opacity))
                    Text("Get ready to speak")
                        .font(.flatHeading)
                        .foregroundStyle(Color.flatInk)
                    Text("Stay quiet until it ends")
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                }
                .padding(.vertical, style == .full ? 0 : 14)
                .frame(maxWidth: style == .full ? nil : .infinity, maxHeight: style == .full ? nil : .infinity, alignment: .bottom)
                .background(alignment: .bottom) {
                    if style == .low { Color.flatWindow.frame(height: 160).overlay(alignment: .top) { Hairline() } }
                }
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.phase)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
