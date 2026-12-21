import AVFoundation
import SwiftUI
import VoiceoverCore

/// The recorder, as one pill in the middle of the toolbar: Record, the timer,
/// a small level meter and the mic's volume, which opens the mic popover.
///
/// Every part has a fixed width, so the pill never changes size as the timer
/// runs, the countdown shows or recording starts.
struct RecorderPill: View {
    @Environment(RecorderModel.self) private var model
    /// Without the meter, for narrow windows.
    var compact = false

    private var isRecording: Bool { model.phase == .recording }

    var body: some View {
        HStack(spacing: 10) {
            PillRecordButton()
            timer
            if compact {
                Spacer(minLength: 0)
            } else {
                // Takes whatever room is left, so the parts always fit.
                PillMeter(meter: model.meter, isActive: model.isCheckingLevel || model.isTakeInProgress)
                    .frame(maxWidth: .infinity)
            }
            MicChip()
        }
        // The same gap all round the round button and the mic chip.
        .padding(Self.inset)
        .frame(width: compact ? Self.compactWidth : Self.width, height: 28 + Self.inset * 2)
        .background(Capsule().fill(isRecording ? Color.flatRecord.opacity(0.08) : Color.flatFill))
        .overlay(Capsule().strokeBorder(isRecording ? Color.flatRecord.opacity(0.7) : Color.flatLine))
        .animation(.easeOut(duration: 0.2), value: model.phase)
    }

    static let inset: CGFloat = 6
    static let width: CGFloat = 330
    static let compactWidth: CGFloat = 210

    /// The countdown in red, then the time. A dot blinks while recording, in
    /// a slot that's always there so nothing shifts.
    private var timer: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Color.flatRecord)
                .frame(width: 6, height: 6)
                .opacity(isRecording ? 1 : 0)
                .phaseAnimator([1.0, 0.25]) { dot, phase in
                    dot.opacity(isRecording ? phase : 0)
                } animation: { _ in .easeInOut(duration: 0.6) }
            Group {
                if case .roomTone(let left) = model.phase {
                    Text("\(left)")
                        .foregroundStyle(Color.flatRecord)
                        .contentTransition(.numericText(countsDown: true))
                } else {
                    Text(RecordPrompt.format(isRecording ? model.elapsed : 0))
                        .foregroundStyle(isRecording ? Color.flatInk : Color.flatInk3)
                        .contentTransition(.numericText())
                }
            }
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .frame(width: 40, alignment: .leading)
        }
        .frame(width: 51, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(timerLabel)
    }

    private var timerLabel: String {
        switch model.phase {
        case .idle: "Ready"
        case .roomTone(let left): "Starting in \(left)"
        case .recording: "Recording, \(RecordPrompt.format(model.elapsed))"
        }
    }
}

/// The small round Record / Stop button in the pill. ⌘R from anywhere.
private struct PillRecordButton: View {
    @Environment(RecorderModel.self) private var model
    @State private var isHovered = false

    var body: some View {
        Button {
            Task { await model.recordButtonPressed() }
        } label: {
            ZStack {
                Circle().fill(isHovered ? Color.flatFillHover : Color.flatFillPressed)
                RoundedRectangle(cornerRadius: model.isTakeInProgress ? 2.5 : 6)
                    .fill(Color.flatRecord)
                    .frame(width: model.isTakeInProgress ? 11 : 12, height: model.isTakeInProgress ? 11 : 12)
            }
            .frame(width: 28, height: 28)
            .contentShape(.circle)
            .animation(.snappy(duration: 0.2), value: model.isTakeInProgress)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .keyboardShortcut("r", modifiers: .command)
        .disabled(model.permission == .denied)
        .accessibilityLabel(model.isTakeInProgress ? "Stop recording" : "Record")
        .help(model.isTakeInProgress ? "Stop (⌘R)" : "Record (⌘R)")
    }
}

/// The mic's volume in the pill. Opens the mic popover.
private struct MicChip: View {
    @Environment(RecorderModel.self) private var model
    @State private var showsPopover = false

    private var tooQuiet: Bool {
        model.phase == .recording && (model.meter.zone == .tooQuiet || model.meter.zone == .silent)
    }

    var body: some View {
        Button { showsPopover.toggle() } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.flatWarn)
                    .frame(width: 5, height: 5)
                    .opacity(tooQuiet ? 1 : 0)
                Image(systemName: "mic.fill")
                    .imageScale(.small)
                    .foregroundStyle(Color.flatInk2)
                Text(model.micVolume.map { "\(Int(($0 * 100).rounded()))%" } ?? "Mic")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.flatInk)
                    .frame(width: 32, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color.flatInk3)
            }
            .padding(.horizontal, 8)
            .frame(width: 92, height: 28)
            .background(Capsule().fill(showsPopover ? Color.flatFillPressed : Color.flatFillHover))
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showsPopover, arrowEdge: .bottom) {
            MicPopover()
        }
        // Out of the way once Record is pressed; reopen it to adjust.
        .onChange(of: model.isTakeInProgress) { _, inProgress in
            if inProgress { showsPopover = false }
        }
        .accessibilityLabel("Microphone and volume")
        .help("Microphone, volume and level")
    }
}

/// The microphone, its volume and a live level. Opening it turns the mic
/// on, so this is also where you check your level before a take.
struct MicPopover: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            Text("Microphone")
                .font(.flatCaption)
                .foregroundStyle(Color.flatInk3)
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
                HStack {
                    Text(micName)
                        .font(.flatLabel)
                        .foregroundStyle(Color.flatInk)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.flatInk3)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Color.flatField, in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.flatFieldLine))
                .contentShape(.rect(cornerRadius: 7))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .disabled(model.isTakeInProgress)
            .help(model.isTakeInProgress ? "Stop recording to change the microphone" : "The microphone to record from")
            .padding(.top, 5)

            HStack(alignment: .firstTextBaseline) {
                Text(model.micVolume == nil ? "Level" : "Volume")
                    .font(.flatCaption)
                    .foregroundStyle(Color.flatInk3)
                Spacer()
                Text(model.meter.zone.word)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(model.meter.zone.color)
            }
            .padding(.top, 16)

            GainControl()
                .padding(.top, 6)

            Text(volumeCaption)
                .font(.flatMeta)
                .foregroundStyle(Color.flatInk3)
                .monospacedDigit()
                .padding(.top, 6)

            Text(model.meter.zone.tip(canSetVolume: model.micVolume != nil) ?? " ")
                .font(.flatMeta)
                .foregroundStyle(Color.flatInk2)
                .padding(.top, 2)

            Hairline()
                .padding(.vertical, 12)
                .padding(.horizontal, -16)

            HStack {
                Text("Mic mode")
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                Spacer()
                Text(micModeName)
                    .font(.flatMeta)
                    .foregroundStyle(model.voiceIsolationIsOn ? Color.flatWarn : Color.flatInk)
                Button("Change…") { model.showMicModePicker() }
                    .buttonStyle(.flat)
                    .controlSize(.small)
                    .help("Mic modes are set by macOS. Standard keeps your voice as it is; Duvet does the cleaning.")
            }
        }
        .padding(16)
        .frame(width: 300)
        .onAppear {
            model.refreshMicVolume()
            model.refreshMicMode()
            model.isCheckingLevel = true
        }
        .onDisappear { model.isCheckingLevel = false }
    }

    private var micName: String {
        guard let uid = model.selectedDeviceUID else { return "System Default" }
        return model.devices.first { $0.uid == uid }?.name ?? "System Default"
    }

    private var volumeCaption: String {
        guard let volume = model.micVolume else { return "This mic sets its own volume" }
        return "Drag the handle · \(Int((volume * 100).rounded()))%"
    }

    private var micModeName: String {
        switch AVCaptureDevice.activeMicrophoneMode {
        case .voiceIsolation: "Voice Isolation"
        case .wideSpectrum: "Wide Spectrum"
        default: "Standard"
        }
    }
}

/// The live level, with the green band to aim for, and the mic's volume as a
/// handle on the same bar when the mic lets apps set it.
private struct GainControl: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                PillMeter(meter: model.meter, isActive: true, height: 10)
                    .frame(height: 10)
                if let volume = model.micVolume {
                    RoundedRectangle(cornerRadius: 3.5)
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                        .frame(width: 7, height: 22)
                        .offset(x: CGFloat(volume) * (width - 7))
                }
            }
            .frame(height: 24)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    guard model.micVolume != nil, width > 7 else { return }
                    model.setMicVolume(Float(min(max((value.location.x - 3.5) / (width - 7), 0), 1)))
                }
            )
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel("Mic volume")
        .accessibilityValue(model.micVolume.map { "\(Int(($0 * 100).rounded())) percent, \(model.meter.zone.word)" } ?? model.meter.zone.word)
        .accessibilityAdjustableAction { direction in
            guard let volume = model.micVolume else { return }
            switch direction {
            case .increment: model.setMicVolume(min(1, volume + 0.05))
            case .decrement: model.setMicVolume(max(0, volume - 0.05))
            @unknown default: break
            }
        }
    }
}

/// A level bar: the green band to aim for, and the level coloured by zone.
struct PillMeter: View {
    let meter: MeterBallistics
    let isActive: Bool
    var height: CGFloat = 6

    static let minDB: Float = -60

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.flatFillPressed)
                Rectangle()
                    .fill(Color.flatGood.opacity(0.3))
                    .frame(width: x(LevelZone.hotFromDB, width) - x(LevelZone.goodFromDB, width))
                    .offset(x: x(LevelZone.goodFromDB, width))
                if isActive {
                    Rectangle()
                        .fill(meter.zone.barColor)
                        .frame(width: x(meter.rmsDB, width))
                }
            }
            .clipShape(.rect(cornerRadius: height / 2))
            .animation(.linear(duration: 0.08), value: meter)
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private func x(_ dB: Float, _ width: CGFloat) -> CGFloat {
        let clamped = min(max(dB, Self.minDB), 0)
        return CGFloat((clamped - Self.minDB) / -Self.minDB) * width
    }
}

extension LevelZone {
    /// One word for the level.
    var word: String {
        switch self {
        case .silent: "No sound"
        case .tooQuiet: "Too quiet"
        case .good: "Good"
        case .hot: "A little loud"
        case .clipping: "Too loud"
        }
    }

    var color: Color {
        switch self {
        case .silent, .tooQuiet: .flatInk2
        case .good: .flatGood
        case .hot: .flatWarn
        case .clipping: .flatRecord
        }
    }

    var barColor: Color {
        switch self {
        case .silent, .tooQuiet: .flatInk3
        case .good: .flatGood
        case .hot: .flatWarn
        case .clipping: .flatRecord
        }
    }

    /// What to do about it, only when something needs doing.
    func tip(canSetVolume: Bool) -> String? {
        switch self {
        case .silent: "Say something to check"
        case .tooQuiet: canSetVolume ? "Move closer, or drag the handle right" : "Move closer to the mic"
        case .good, .hot: nil
        case .clipping: canSetVolume ? "Move back, or drag the handle left" : "Move back from the mic"
        }
    }
}

/// Shown in place of the editor while a take is being recorded: the take
/// drawing as you speak, and Stop.
struct LiveTakeView: View {
    @Environment(RecorderModel.self) private var model

    private var countingDown: Bool { if case .roomTone = model.phase { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(countingDown ? "New take" : "Recording")
                    .font(.flatTitle)
                    .foregroundStyle(Color.flatInk)
                Text(countingDown ? "Starting…" : "\(RecordPrompt.format(model.elapsed)) · \(micName)")
                    .font(.flatMeta)
                    .monospacedDigit()
                    .foregroundStyle(Color.flatInk2)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            LiveWaveform(levels: model.liveLevels)
                .frame(height: 120)
                .background(Color.flatFill, in: .rect(cornerRadius: 6))
                .padding(.horizontal, 20)
                .padding(.top, 12)

            Spacer()
            Text("Press the red square or ⌘R to stop.")
                .font(.flatMeta)
                .foregroundStyle(Color.flatInk3)
                .frame(maxWidth: .infinity)
                .opacity(countingDown ? 0 : 1)
            Spacer()

            Hairline()
            HStack {
                Circle().fill(Color.flatRecord).frame(width: 7, height: 7)
                Text(countingDown ? "Getting ready" : "Recording")
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                Spacer()
                Button {
                    Task { await model.recordButtonPressed() }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(.flat)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(Color.flatWindow)
    }

    private var micName: String {
        guard let uid = model.selectedDeviceUID else { return "System Default" }
        return model.devices.first { $0.uid == uid }?.name ?? "System Default"
    }
}

/// The take as it's recorded: bars scroll left once the view is full, with a
/// red line at the newest moment.
private struct LiveWaveform: View {
    let levels: [Float]

    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 3
            let capacity = max(1, Int(size.width / step) - 1)
            let shown = levels.suffix(capacity)
            let midY = size.height / 2
            for (i, level) in shown.enumerated() {
                let h = max(2, CGFloat(level * level) * size.height * 0.95)
                let rect = CGRect(x: CGFloat(i) * step, y: midY - h / 2, width: 2, height: h)
                context.fill(Path(rect), with: .color(.flatInk2))
            }
            let x = min(CGFloat(shown.count) * step, size.width - 2)
            context.fill(Path(CGRect(x: x, y: 0, width: 2, height: size.height)), with: .color(.flatRecord))
        }
        .accessibilityHidden(true)
    }
}
