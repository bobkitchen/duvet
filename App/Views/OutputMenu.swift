import SwiftUI

/// Where recordings play: speakers, headphones or AirPods. The second half of
/// the Play button, or a toolbar icon while the editor, and so Play, is hidden.
struct OutputMenu: View {
    enum Look { case besidePlay, toolbar }

    @Environment(RecorderModel.self) private var model
    let look: Look
    @State private var isHovered = false

    /// The saved choice is set but not connected right now.
    private var isMissing: Bool { model.selectedOutputUID != nil && model.activeOutputDevice == nil }

    private var current: String {
        if let device = model.activeOutputDevice { return device.name }
        if isMissing, let name = model.selectedOutputName { return name }
        return "System Default"
    }

    var body: some View {
        @Bindable var model = model
        Menu {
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
        } label: {
            label
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
        .help(isMissing
              ? "\(current) isn’t connected, so recordings play through the system default"
              : "Plays through: \(current). Click to choose speakers, headphones or AirPods.")
        .accessibilityLabel(isMissing ? "Play through: \(current), not connected" : "Play through: \(current)")
    }

    private var icon: some View {
        HStack(spacing: 5) {
            Image(systemName: isMissing ? "exclamationmark.triangle.fill" : "headphones")
                .font(.system(size: 13, weight: .medium))
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var label: some View {
        switch look {
        case .besidePlay:
            let shape = UnevenRoundedRectangle(cornerRadii: FlatButtonStyle.trailingHalf)
            icon
                .foregroundStyle(Color.flatPrimaryText)
                .padding(.horizontal, 9)
                .frame(height: 32)
                .background(Color.flatPrimary, in: shape)
                .overlay(shape.fill(Color.white.opacity(isHovered ? 0.1 : 0)))
                .contentShape(shape)
        case .toolbar:
            icon
                .foregroundStyle(isHovered ? Color.flatInk : Color.flatInk2)
                .padding(.horizontal, 6)
                .frame(height: 26)
                .background(isHovered ? Color.flatFill : .clear, in: .rect(cornerRadius: 7))
                .contentShape(.rect(cornerRadius: 7))
        }
    }
}
