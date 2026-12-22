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
    @Environment(\.openWindow) private var openWindow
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
        .frame(minWidth: showsCleaningPanel ? PaneSize.takes + 1 + PaneSize.editorMin : 520, minHeight: 560)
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
                ViewThatFits {
                    RecorderPill()
                    RecorderPill(compact: true)
                }
            }
            .sharedBackgroundVisibility(.hidden)

            ToolbarItem(placement: .primaryAction) {
                OutputMenu()
            }
            .sharedBackgroundVisibility(.hidden)

            if !assistants.clients.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    AssistantChip()
                }
                .sharedBackgroundVisibility(.hidden)
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    openWindow(id: ScriptWindow.id)
                } label: {
                    Label("Teleprompter", image: .teleprompter)
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.flatQuiet)
                .help("Open the teleprompter: a script that scrolls as you read it")
            }
            .sharedBackgroundVisibility(.hidden)

            ToolbarItem(placement: .primaryAction) {
                Button {
                    showsCleaningPanel.toggle()
                } label: {
                    Label(showsCleaningPanel ? "Hide Editor" : "Show Editor", systemImage: "sidebar.trailing")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.flatQuiet)
                .help(showsCleaningPanel ? "Hide the Editor" : "Show the Editor: the words and sound of the selected recording")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .tint(.flatInk)
        .environment(waveforms)
        .environment(transcripts)
        .onAppear {
            model.refresh()
            spaceMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [model] event in
                Self.handleSpace(event, model: model) ? nil : event
            }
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

/// Formats seconds as m:ss.
enum RecordPrompt {
    static func format(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}

/// Where takes play: speakers, headphones or AirPods, as a field-style menu.
private struct OutputMenu: View {
    @Environment(RecorderModel.self) private var model

    /// The saved choice is set but not connected right now.
    private var isMissing: Bool { model.selectedOutputUID != nil && model.activeOutputDevice == nil }

    private var current: String {
        if let device = model.activeOutputDevice { return device.name }
        if isMissing, let name = model.selectedOutputName { return name }
        return "System Default"
    }

    var body: some View {
        @Bindable var model = model
        DeviceMenu(systemImage: "headphones", title: current, accessibilityName: "Playback", dimmed: isMissing) {
            Picker("Play Through", selection: $model.selectedOutputUID) {
                Text("System Default").tag(String?.none)
                Divider()
                ForEach(model.outputDevices) { device in
                    Text(device.name).tag(Optional(device.uid))
                }
                if isMissing, let uid = model.selectedOutputUID {
                    Text("\(model.selectedOutputName ?? "Saved device") (not connected)").tag(Optional(uid))
                }
            }
            .pickerStyle(.inline)
        }
        .help(isMissing
              ? "Playback goes to the system default until \(current) is connected again"
              : "Where you hear playback: speakers, headphones or AirPods. Recording still uses the microphone on the left.")
    }
}

/// A device choice drawn as a WhoNext-style field: icon, name, chevron.
private struct DeviceMenu<Content: View>: View {
    let systemImage: String
    let title: String
    let accessibilityName: String
    var dimmed = false
    @ViewBuilder let content: Content

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .foregroundStyle(Color.flatInk2)
                Text(title)
                    .foregroundStyle(dimmed ? Color.flatInk2 : Color.flatInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 170, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.flatInk2)
            }
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Color.flatField, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.flatFieldLine))
            .contentShape(.rect(cornerRadius: 8))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("\(accessibilityName): \(title)")
    }
}


/// A calm, dismissible notice at the top of the window.
extension ContentView {
    /// Space plays or pauses the selected take, unless the main window isn't
    /// in front or a text field is being typed in.
    @MainActor
    static func handleSpace(_ event: NSEvent, model: RecorderModel) -> Bool {
        guard event.keyCode == 49, !event.isARepeat,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock).isEmpty,
              let window = event.window, window.isKeyWindow, window.attachedSheet == nil,
              window.identifier?.rawValue.hasPrefix("main") == true || window.title == "Duvet",
              !(window.firstResponder is NSText)
        else { return false }
        model.togglePlayPause()
        return true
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
