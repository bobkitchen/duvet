import SwiftUI

/// The big round button: a red dot to record, a square to stop.
struct RecordButton: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        Button {
            Task { await model.recordButtonPressed() }
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.4), lineWidth: 3)
                    .frame(width: 84, height: 84)
                RoundedRectangle(cornerRadius: model.isTakeInProgress ? 8 : 32)
                    .fill(.red)
                    .frame(
                        width: model.isTakeInProgress ? 32 : 64,
                        height: model.isTakeInProgress ? 32 : 64
                    )
            }
            .contentShape(.circle)
            .animation(.spring(duration: 0.3), value: model.isTakeInProgress)
        }
        .buttonStyle(.plain)
        .keyboardShortcut("r", modifiers: .command)
        .disabled(model.permission == .denied)
        .accessibilityLabel(model.isTakeInProgress ? "Stop recording" : "Record")
        .help(model.isTakeInProgress ? "Stop (⌘R)" : "Record (⌘R)")
    }
}
