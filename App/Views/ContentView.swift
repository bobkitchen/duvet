import AppKit
import SwiftUI
import VoiceoverCore

struct ContentView: View {
    @Environment(RecorderModel.self) private var model
    @Environment(AssistantHub.self) private var assistants
    @AppStorage("showsCleaningPanel") private var showsCleaningPanel = true
    @State private var waveforms = WaveformStore()
    @State private var transcripts = TranscriptStore()
    @State private var dropTargeted = false
    @State private var spaceMonitor: Any?
    @Environment(\.openWindow) private var openWindow

    /// The recording rail's width while the editor is showing.
    static let railWidth: CGFloat = 300
    static let editorMinWidth: CGFloat = 460

    var body: some View {
        HStack(spacing: 0) {
            // Recording rail: timer, Record, level and the takes. Narrow, so
            // the editor gets the room; full width when the editor is hidden.
            VStack(spacing: 0) {
                Hairline()
                RecorderSection()
                Hairline()
                TakesListView()
            }
            .frame(width: showsCleaningPanel ? Self.railWidth : nil)
            .frame(maxWidth: showsCleaningPanel ? nil : .infinity)

            if showsCleaningPanel {
                Rectangle().fill(Color.flatLine).frame(width: 1)
                VStack(spacing: 0) {
                    Hairline()
                    CleaningPanel()
                }
                .frame(minWidth: Self.editorMinWidth, maxWidth: .infinity)
            }
        }
        .background(Color.flatWindow)
        .overlay(alignment: .bottom) { NoticeStack() }
        .overlay { CountdownOverlay() }
        .frame(minWidth: showsCleaningPanel ? Self.railWidth + 1 + Self.editorMinWidth : 520, minHeight: 560)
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
                            Text("Drop to add as takes").font(.flatHeading)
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
            ToolbarItem(placement: .primaryAction) {
                MicrophoneMenu()
            }
            .sharedBackgroundVisibility(.hidden)

            // Keeps the microphone and output menus from touching.
            ToolbarSpacer(.fixed, placement: .primaryAction)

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
                    Label("Script", systemImage: "text.alignleft")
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
                .help(showsCleaningPanel ? "Hide the Editor" : "Show the Editor: trim, style and mix for the selected take")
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

/// The timer, what to do now, the Record button and the level meter.
private struct RecorderSection: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 16) {
                RecordPrompt()
                Spacer(minLength: 0)
                RecordButton()
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Input level")
                        .font(.flatCaption)
                        .foregroundStyle(Color.flatInk3)
                    Spacer()
                    Toggle(isOn: $model.isCheckingLevel) {
                        Text("Check level")
                            .font(.flatMeta)
                            .foregroundStyle(Color.flatInk2)
                    }
                    .toggleStyle(.flatSwitch)
                    .fixedSize()
                    .help("Keep the microphone open between takes so you can set your level.")
                }
                LevelMeterView(meter: model.meter, isActive: model.isCheckingLevel || model.isTakeInProgress)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 20)
    }
}

/// The microphone, as a field-style menu in the toolbar.
private struct MicrophoneMenu: View {
    @Environment(RecorderModel.self) private var model

    private var current: String {
        guard let uid = model.selectedDeviceUID else { return "System Default" }
        return model.devices.first { $0.uid == uid }?.name ?? "System Default"
    }

    var body: some View {
        @Bindable var model = model
        DeviceMenu(systemImage: "mic", title: current, accessibilityName: "Microphone") {
            Picker("Microphone", selection: $model.selectedDeviceUID) {
                Text("System Default").tag(String?.none)
                if !model.devices.isEmpty { Divider() }
                ForEach(model.devices) { device in
                    Text(device.name).tag(Optional(device.uid))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .disabled(model.isTakeInProgress)
        .help("The microphone to record from")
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
              : "Where takes play: speakers, headphones or AirPods. Recording still uses the microphone on the left.")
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

/// The big timer and what to do right now: stay quiet, speak, or the level advice.
struct RecordPrompt: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if case .roomTone(let left) = model.phase {
                    // The countdown: the room is being recorded meanwhile, for
                    // cleaning, but that part is never shown.
                    Text("\(left)")
                        .foregroundStyle(Color.flatRecord)
                        .contentTransition(.numericText(countsDown: true))
                } else {
                    Text(Self.format(model.phase == .recording ? model.elapsed : 0))
                        .foregroundStyle(Color.flatInk)
                        .contentTransition(.numericText())
                }
            }
            .font(.system(size: 34, weight: .semibold))
            .kerning(-0.6)
            .monospacedDigit()
            Text(title)
                .font(.flatHeading)
                .foregroundStyle(model.phase == .recording ? Color.flatRecord : Color.flatInk)
                .padding(.top, 8)
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(Color.flatInk2)
                .padding(.top, 2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .animation(.default, value: model.phase)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        switch model.phase {
        case .idle: "Ready"
        case .roomTone: "Get ready…"
        case .recording: "Speak now"
        }
    }

    private var detail: String {
        switch model.phase {
        case .idle:
            model.isCheckingLevel ? model.meter.zone.advice : "Press Record. It counts down from 3, then you speak."
        case .roomTone:
            "Stay quiet and start speaking when it ends"
        case .recording:
            model.meter.zone.advice
        }
    }

    static func format(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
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
private struct CountdownOverlay: View {
    @Environment(RecorderModel.self) private var model
    @AppStorage("showsCleaningPanel") private var showsCleaningPanel = true

    var body: some View {
        ZStack {
            if case .roomTone(let left) = model.phase {
                Color.flatWindow.opacity(0.72)
                VStack(spacing: 6) {
                    Text("\(left)")
                        .font(.system(size: 132, weight: .semibold).monospacedDigit())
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
                // Over the editor, beside the Record button, when it shows.
                .padding(.leading, showsCleaningPanel ? ContentView.railWidth : 0)
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.phase)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
