import SwiftUI

/// The round button: a red dot to record, a red square to stop.
struct RecordButton: View {
    @Environment(RecorderModel.self) private var model
    @State private var isHovered = false

    var body: some View {
        Button {
            Task { await model.recordButtonPressed() }
        } label: {
            ZStack {
                Circle()
                    .fill(isHovered ? Color.flatFillHover : Color.flatFill)
                RoundedRectangle(cornerRadius: model.isTakeInProgress ? 5 : 13)
                    .fill(Color.flatRecord)
                    .frame(
                        width: model.isTakeInProgress ? 22 : 26,
                        height: model.isTakeInProgress ? 22 : 26
                    )
            }
            .frame(width: 64, height: 64)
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

/// The red "● 0:07 · Stop" pill in the toolbar while a take records.
struct RecordingPill: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        Button {
            Task { await model.recordButtonPressed() }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(.white).frame(width: 8, height: 8)
                Text("\(RecordPrompt.format(model.elapsed)) · Stop")
                    .monospacedDigit()
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Color.flatRecord, in: .rect(cornerRadius: 6))
            .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop recording")
        .help("Stop (⌘R)")
    }
}
