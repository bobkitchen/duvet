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
