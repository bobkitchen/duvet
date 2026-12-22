import SwiftUI

/// The hairline between two parts of the window, which can be dragged to
/// give one of them more room. Double-click puts it back.
struct DragDivider: View {
    enum Direction { case leftRight, upDown }

    let direction: Direction
    let label: String
    /// The size of the part being resized, as shown now.
    let size: CGFloat
    let range: ClosedRange<CGFloat>
    /// The part being resized is after the divider, so it grows as the
    /// divider moves back.
    var resizesNext = false
    let onChange: (CGFloat) -> Void
    let onReset: () -> Void

    @State private var startSize: CGFloat?
    @State private var isHovered = false

    /// How far from the line, in points, it can still be grabbed.
    private static let reach: CGFloat = 4

    private var isActive: Bool { isHovered || startSize != nil }

    var body: some View {
        Rectangle()
            .fill(isActive ? Color.flatInk3 : Color.flatLine)
            .frame(width: direction == .leftRight ? 1 : nil, height: direction == .upDown ? 1 : nil)
            .overlay {
                Color.clear
                    .contentShape(.rect)
                    .padding(direction == .leftRight ? .horizontal : .vertical, -Self.reach)
                    .onHover { isHovered = $0 }
                    .pointerStyle(direction == .leftRight ? .columnResize : .rowResize)
                    .gesture(drag)
                    .simultaneousGesture(TapGesture(count: 2).onEnded(onReset))
                    .help("Drag to resize. Double-click to put it back.")
            }
            // Above its neighbours, which would otherwise take the clicks
            // beside the line.
            .zIndex(1)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue("\(Int(size)) points")
            .accessibilityAdjustableAction { change in
                switch change {
                case .increment: onChange(size.clamped(to: range, plus: 20))
                case .decrement: onChange(size.clamped(to: range, plus: -20))
                @unknown default: break
                }
            }
    }

    /// Measured in the window, since the divider moves under the pointer.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let start = startSize ?? size
                startSize = start
                let moved = direction == .leftRight ? value.translation.width : value.translation.height
                onChange(start.clamped(to: range, plus: resizesNext ? -moved : moved))
            }
            .onEnded { _ in startSize = nil }
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>, plus change: CGFloat) -> CGFloat {
        Swift.min(Swift.max(self + change, range.lowerBound), range.upperBound).rounded()
    }
}

/// Where the window's dividers are. What's saved is what was asked for; a
/// small window shows less without forgetting it.
enum PaneSize {
    static let takes: CGFloat = 300
    static let takesMin: CGFloat = 180
    static let editorMin: CGFloat = 460
    static let waveform: CGFloat = 96
    static let waveformMin: CGFloat = 56
    static let sound: CGFloat = 290
    static let soundMin: CGFloat = 260
    static let wordsMin: CGFloat = 340
    /// What the page under the waveform keeps, however tall that is.
    static let pageMin: CGFloat = 180

    /// The sizes from `least` up to what's left of `total` once everything
    /// else has its `reserved` share.
    static func range(from least: CGFloat, in total: CGFloat, leaving reserved: CGFloat) -> ClosedRange<CGFloat> {
        least...max(least, (total - reserved).rounded(.down))
    }

    static func fit(_ saved: Double, _ range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(CGFloat(saved), range.lowerBound), range.upperBound)
    }
}
