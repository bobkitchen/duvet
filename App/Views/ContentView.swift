import AppKit
import SwiftUI
import VoiceoverCore

struct ContentView: View {
    @Environment(RecorderModel.self) private var model
    @AppStorage("showsCleaningPanel") private var showsCleaningPanel = true
    @State private var waveforms = WaveformStore()

    var body: some View {
        VStack(spacing: 0) {
            Hairline()
            banners
            RecorderSection()
            Hairline()
            TakesListView()
        }
        .background(Color.flatWindow)
        .frame(minWidth: 520, minHeight: 560)
        .inspector(isPresented: $showsCleaningPanel) {
            CleaningPanel()
                .background(Color.flatWindow)
                .inspectorColumnWidth(min: 300, ideal: 340, max: 420)
        }
        .sheet(item: Binding(get: { model.exporting }, set: { model.exporting = $0 })) { take in
            ExportSheet(take: take)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                MicrophoneMenu()
            }
            .sharedBackgroundVisibility(.hidden)

            if model.isTakeInProgress {
                ToolbarItem(placement: .primaryAction) {
                    RecordingPill()
                }
                .sharedBackgroundVisibility(.hidden)
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    showsCleaningPanel.toggle()
                } label: {
                    Label(showsCleaningPanel ? "Hide Cleaning Panel" : "Show Cleaning Panel", systemImage: "sidebar.trailing")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.flatQuiet)
                .help(showsCleaningPanel ? "Hide the Cleaning panel" : "Show the Cleaning panel: how the selected take is cleaned")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .tint(.flatInk)
        .environment(waveforms)
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    @ViewBuilder
    private var banners: some View {
        let any = model.permission == .denied || model.showsVoiceIsolationHint || model.errorMessage != nil
        if any {
            VStack(spacing: 8) {
                if model.permission == .denied {
                    Banner(
                        tint: .flatRecord,
                        message: "Voiceover can't use the microphone. Allow it in System Settings ▸ Privacy & Security ▸ Microphone.",
                        actionTitle: "Open System Settings",
                        action: { model.openPrivacySettings() }
                    )
                }
                if model.showsVoiceIsolationHint {
                    Banner(
                        tint: .flatWarn,
                        message: "Voice Isolation is on. It can colour your voice and can't be undone later. Wide Spectrum or Standard records the natural sound; Voiceover cleans it afterwards.",
                        actionTitle: "Change Mic Mode…",
                        action: { model.showMicModePicker() },
                        onClose: { model.dismissVoiceIsolationHint() }
                    )
                }
                if let message = model.errorMessage {
                    Banner(
                        tint: .flatWarn,
                        message: message,
                        actionTitle: "Dismiss",
                        action: { model.errorMessage = nil }
                    )
                }
            }
            .padding([.horizontal, .top], 16)
        }
    }
}

/// The timer, what to do now, the Record button and the level meter.
private struct RecorderSection: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 24) {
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
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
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
        Menu {
            Picker("Microphone", selection: $model.selectedDeviceUID) {
                Text("System Default").tag(String?.none)
                if !model.devices.isEmpty { Divider() }
                ForEach(model.devices) { device in
                    Text(device.name).tag(Optional(device.uid))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "mic")
                    .foregroundStyle(Color.flatInk2)
                Text(current)
                    .foregroundStyle(Color.flatInk)
                    .lineLimit(1)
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
        .disabled(model.isTakeInProgress)
        .help("The microphone to record from")
        .accessibilityLabel("Microphone: \(current)")
    }
}

/// The big timer and what to do right now: stay quiet, speak, or the level advice.
struct RecordPrompt: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Self.format(model.phase == .recording ? model.elapsed : 0))
                .font(.system(size: 34, weight: .semibold))
                .kerning(-0.6)
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(Color.flatInk)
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
        case .roomTone(let left): "Stay quiet… \(left)"
        case .recording: "Speak now"
        }
    }

    private var detail: String {
        switch model.phase {
        case .idle:
            model.isCheckingLevel ? model.meter.zone.advice : "Press Record. You'll get 3 seconds of quiet first."
        case .roomTone:
            "Capturing room tone so the background can be cleaned later"
        case .recording:
            model.meter.zone.advice
        }
    }

    static func format(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}

/// A calm, dismissible notice at the top of the window.
struct Banner: View {
    let tint: Color
    let message: String
    let actionTitle: String
    let action: @MainActor () -> Void
    /// Shows a close button that hides the banner for good.
    var onClose: (@MainActor () -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            StatusDot(color: tint)
            Text(message)
                .font(.flatMeta)
                .foregroundStyle(Color.flatInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(actionTitle) { action() }
                .buttonStyle(.flat)
                .controlSize(.small)
            if let onClose {
                Button("Don't Show Again", systemImage: "xmark") { onClose() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.flatQuiet)
                    .help("Don't show this again")
            }
        }
        .padding(12)
        .background(Color.flatFill, in: .rect(cornerRadius: 8))
    }
}
