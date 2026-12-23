import SwiftUI

/// Opens the teleprompter. Beside the recorder, since you read as you record.
struct TeleprompterButton: View {
    /// Just the icon, for narrow windows.
    var compact = false
    @Environment(\.openWindow) private var openWindow
    @State private var isHovered = false

    var body: some View {
        Button {
            openWindow(id: ScriptWindow.id)
        } label: {
            HStack(spacing: 7) {
                Image(.teleprompter)
                if !compact {
                    Text("Teleprompter").fixedSize()
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.flatInk)
            .padding(.horizontal, compact ? 0 : 15)
            .frame(width: compact ? Self.height : nil, height: Self.height)
            .background(Capsule().fill(isHovered ? Color.flatFillHover : Color.flatFill))
            .overlay(Capsule().strokeBorder(Color.flatLine))
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Open the teleprompter: a script that scrolls as you read it")
        .accessibilityLabel("Teleprompter")
    }

    /// As tall as the recorder.
    private static let height = 28 + RecorderPill.inset * 2
}
