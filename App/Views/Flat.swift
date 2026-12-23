import AppKit
import DuvetCore
import SwiftUI

// The flat look Duvet shares with WhoNext (its build 127, "without the
// glass"): warm off-white or charcoal surfaces, hairlines, neutral filled
// buttons, segmented switches with a white thumb, grey selection, ink in place
// of blue, and red only for recording.

// MARK: - Colours

extension Color {
    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    private static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }

    private static func ink(_ light: CGFloat, _ dark: CGFloat) -> Color {
        dynamic(light: NSColor(white: 0, alpha: light), dark: NSColor(white: 1, alpha: dark))
    }

    /// The window and its panes.
    static let flatWindow = dynamic(light: hex(0xFBFBFA), dark: hex(0x1F1F1F))
    /// Text and the selected radio dot.
    static let flatInk = dynamic(light: hex(0x1D1C1B), dark: hex(0xECEBE9))
    /// Secondary text: meta lines, help lines.
    static let flatInk2 = dynamic(light: hex(0x6B6864), dark: hex(0xA09D98))
    /// Tertiary text and marks: the meter scale, idle waveforms.
    static let flatInk3 = dynamic(light: hex(0x75726D), dark: hex(0x94908A))
    /// Button and track fill, then its hover and pressed steps.
    static let flatFill = ink(0.055, 0.075)
    static let flatFillHover = ink(0.085, 0.11)
    static let flatFillPressed = ink(0.12, 0.15)
    /// Hairline dividers.
    static let flatLine = ink(0.09, 0.08)
    /// The selected row.
    static let flatSelection = ink(0.075, 0.08)
    /// A field's fill and inner edge (the microphone menu).
    static let flatField = ink(0.045, 0.06)
    static let flatFieldLine = ink(0.07, 0.07)
    /// The selected segment.
    static let flatThumb = dynamic(light: hex(0xFFFFFF), dark: hex(0x4A4A4C))
    /// The one main action: dark ink in light mode, light ink in dark.
    static let flatPrimary = dynamic(light: hex(0x262523), dark: hex(0xE9E8E6))
    static let flatPrimaryText = dynamic(light: hex(0xFFFFFF), dark: hex(0x1A1A1A))
    /// Recording only.
    static let flatRecord = Color(nsColor: hex(0xD93A3A))
    /// Cleaned.
    static let flatGood = dynamic(light: hex(0x2F9E5B), dark: hex(0x3DB56D))
    /// Settings changed, words may differ, a hot level.
    static let flatWarn = dynamic(light: hex(0xC27A12), dark: hex(0xE0A040))
}

// MARK: - Type

extension Font {
    /// The take's name at the top of the Cleaning panel.
    static let flatTitle = Font.system(size: 16, weight: .semibold)
    /// Section headers and row titles.
    static let flatHeading = Font.system(size: 13, weight: .semibold)
    /// Setting names.
    static let flatLabel = Font.system(size: 13, weight: .medium)
    /// Meta lines, help lines, small buttons.
    static let flatMeta = Font.system(size: 12)
    /// Scale numbers and other captions. Nothing smaller.
    static let flatCaption = Font.system(size: 11, weight: .medium)
}

// MARK: - Buttons

private struct FlatMetrics {
    let height: CGFloat
    let padding: CGFloat
    let fontSize: CGFloat
    let radius: CGFloat

    init(_ size: ControlSize) {
        switch size {
        case .mini: (height, padding, fontSize, radius) = (18, 7, 11, 5)
        case .small: (height, padding, fontSize, radius) = (24, 10, 12, 6)
        case .large, .extraLarge: (height, padding, fontSize, radius) = (32, 16, 14, 8)
        default: (height, padding, fontSize, radius) = (28, 12, 13, 7)
        }
    }
}

/// A neutral filled button; `prominent` fills it with ink for the one main action.
struct FlatButtonStyle: ButtonStyle {
    var prominent = false
    /// Its right side is square, against the other half of a split button.
    var joinsTrailing = false

    /// The corners of a large split button's other half.
    static let trailingHalf = RectangleCornerRadii(bottomTrailing: 8, topTrailing: 8)

    func makeBody(configuration: Configuration) -> some View {
        FlatButtonBody(configuration: configuration, prominent: prominent, joinsTrailing: joinsTrailing)
    }
}

private struct FlatButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let prominent: Bool
    let joinsTrailing: Bool
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        let metrics = FlatMetrics(controlSize)
        let trailing = joinsTrailing ? 0 : metrics.radius
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: metrics.radius, bottomLeadingRadius: metrics.radius,
            bottomTrailingRadius: trailing, topTrailingRadius: trailing
        )
        configuration.label
            .font(.system(size: metrics.fontSize, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(prominent ? Color.flatPrimaryText : Color.flatInk)
            .padding(.horizontal, metrics.padding)
            .frame(minHeight: metrics.height)
            .background(fill, in: shape)
            .overlay {
                if prominent {
                    shape
                        .fill(configuration.isPressed ? Color.black.opacity(0.15) : Color.white.opacity(isHovered ? 0.1 : 0))
                }
            }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    private var fill: Color {
        if prominent { return .flatPrimary }
        if configuration.isPressed { return .flatFillPressed }
        return isHovered && isEnabled ? .flatFillHover : .flatFill
    }
}

/// An icon or text button with no fill until hovered: the panel toggle, Defaults.
struct FlatQuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FlatQuietBody(configuration: configuration)
    }
}

private struct FlatQuietBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .foregroundStyle(isHovered && isEnabled ? Color.flatInk : Color.flatInk2)
            .padding(.horizontal, 6)
            .frame(minWidth: 26, minHeight: 26)
            .background(
                configuration.isPressed ? Color.flatFillPressed : (isHovered && isEnabled ? Color.flatFill : .clear),
                in: .rect(cornerRadius: 7)
            )
            .contentShape(.rect(cornerRadius: 7))
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { isHovered = $0 }
    }
}

extension ButtonStyle where Self == FlatButtonStyle {
    static var flat: FlatButtonStyle { FlatButtonStyle() }
    static var flatProminent: FlatButtonStyle { FlatButtonStyle(prominent: true) }
}

extension ButtonStyle where Self == FlatQuietButtonStyle {
    static var flatQuiet: FlatQuietButtonStyle { FlatQuietButtonStyle() }
}

// MARK: - Segmented switch

/// A segmented control with a sliding white thumb, in place of `.segmented`.
struct FlatSegmentedPicker<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String
    @Namespace private var thumb
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.applying) private var applying

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button {
                    selection = option
                } label: {
                    ApplyLook(progress: isSelected ? applying : nil) { look in
                        Text(title(option))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isSelected ? Color.flatInk : Color.flatInk2)
                            .opacity(1 - look.tick)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 22)
                            .background { ApplyFill(look: look).clipShape(.rect(cornerRadius: 6)) }
                            .overlay { ApplyTick(look: look) }
                    }
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.flatThumb)
                                    .shadow(color: .black.opacity(0.14), radius: 1, y: 1)
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(Color.flatFill, in: .rect(cornerRadius: 8))
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.45)
        .animation(.snappy(duration: 0.2), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

// MARK: - Switch

/// A small switch filled with ink when on.
struct FlatSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        FlatSwitchBody(configuration: configuration)
    }
}

private struct FlatSwitchBody: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.applying) private var applying

    var body: some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                configuration.label
                Spacer(minLength: 0)
                ApplyLook(progress: applying) { look in
                    Capsule()
                        .fill(configuration.isOn ? Color.flatPrimary : Color.flatFillPressed)
                        .overlay { ApplyFill(look: look).clipShape(.capsule) }
                        .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                            Circle()
                                .fill(configuration.isOn ? Color.flatPrimaryText : Color.flatThumb)
                                .shadow(color: .black.opacity(0.14), radius: 1, y: 1)
                                .padding(2)
                                .opacity(1 - look.tick)
                        }
                        .overlay { ApplyTick(look: look, size: 10) }
                }
                .frame(width: 30, height: 18)
                    .animation(.snappy(duration: 0.15), value: configuration.isOn)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

extension ToggleStyle where Self == FlatSwitchStyle {
    static var flatSwitch: FlatSwitchStyle { FlatSwitchStyle() }
}

// MARK: - Small pieces

/// The coloured dot in front of a status line.
struct StatusDot: View {
    let color: Color

    var body: some View {
        Circle().fill(color).frame(width: 6, height: 6)
            .accessibilityHidden(true)
    }
}

/// A one-pixel divider in the hairline colour.
struct Hairline: View {
    var body: some View {
        Rectangle().fill(Color.flatLine).frame(height: 1)
    }
}
