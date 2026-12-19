import AppKit
import SwiftUI
import VoiceoverCore

struct ContentView: View {
    @Environment(RecorderModel.self) private var model
    @AppStorage("showsCleaningPanel") private var showsCleaningPanel = true

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 18) {
                banners
                inputRow
                LevelMeterView(meter: model.meter, isActive: model.isCheckingLevel || model.isTakeInProgress)
                RecordPrompt()
                RecordButton()
            }
            .padding(24)

            Divider()

            TakesListView()
        }
        .frame(minWidth: 460, minHeight: 560)
        .inspector(isPresented: $showsCleaningPanel) {
            CleaningPanel()
                .inspectorColumnWidth(min: 290, ideal: 320, max: 400)
        }
        .toolbar {
            ToolbarItem {
                Button {
                    showsCleaningPanel.toggle()
                } label: {
                    Label(showsCleaningPanel ? "Hide Cleaning Panel" : "Show Cleaning Panel", systemImage: "sidebar.trailing")
                }
                .help(showsCleaningPanel ? "Hide the Cleaning panel" : "Show the Cleaning panel: how the selected take is cleaned")
            }
        }

        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    @ViewBuilder
    private var banners: some View {
        if model.permission == .denied {
            Banner(
                symbol: "mic.slash",
                tint: .red,
                message: "Voiceover can't use the microphone. Allow it in System Settings ▸ Privacy & Security ▸ Microphone.",
                actionTitle: "Open System Settings",
                action: { model.openPrivacySettings() }
            )
        }
        if model.showsVoiceIsolationHint {
            Banner(
                symbol: "waveform.badge.mic",
                tint: .orange,
                message: "Voice Isolation is on. It can colour your voice and can't be undone later. Wide Spectrum or Standard records the natural sound; Voiceover cleans it afterwards.",
                actionTitle: "Change Mic Mode…",
                action: { model.showMicModePicker() },
                onClose: { model.dismissVoiceIsolationHint() }
            )
        }
        if let message = model.errorMessage {
            Banner(
                symbol: "exclamationmark.triangle",
                tint: .yellow,
                message: message,
                actionTitle: "Dismiss",
                action: { model.errorMessage = nil }
            )
        }
    }

    private var inputRow: some View {
        @Bindable var model = model
        return HStack(spacing: 12) {
            Picker("Microphone", selection: $model.selectedDeviceUID) {
                Text("System Default").tag(String?.none)
                if !model.devices.isEmpty { Divider() }
                ForEach(model.devices) { device in
                    Text(device.name).tag(Optional(device.uid))
                }
            }
            .disabled(model.isTakeInProgress)

            Toggle("Check level", isOn: $model.isCheckingLevel)
            .toggleStyle(.switch)
            .controlSize(.small)
            .fixedSize()
            .help("Keep the microphone open between takes so you can set your level.")
        }
    }
}

/// What to do right now: stay quiet, speak, or the level advice.
private struct RecordPrompt: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.title2.weight(.semibold))
                .contentTransition(.numericText())
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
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
            "\(Self.format(model.elapsed)) · \(model.meter.zone.advice)"
        }
    }

    static func format(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}

/// A calm, dismissible notice at the top of the window.
struct Banner: View {
    let symbol: String
    let tint: Color
    let message: String
    let actionTitle: String
    let action: @MainActor () -> Void
    /// Shows a close button that hides the banner for good.
    var onClose: (@MainActor () -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .font(.title3)
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(actionTitle) { action() }
                .controlSize(.small)
            if let onClose {
                Button("Don't Show Again", systemImage: "xmark") { onClose() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
                    .help("Don't show this again")
            }
        }
        .padding(12)
        .background(tint.opacity(0.12), in: .rect(cornerRadius: 10))
    }
}
