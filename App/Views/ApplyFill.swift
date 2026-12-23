import DuvetCore
import SwiftUI

extension EnvironmentValues {
    /// How far along the setting in this control is, while it takes effect.
    @Entry var applying: ApplyProgress?
}

/// Draws a control as it fills green and shows its tick, frame by frame
/// while there's something to show.
struct ApplyLook<Content: View>: View {
    let progress: ApplyProgress?
    @ViewBuilder let content: (ApplyProgress.Look) -> Content

    var body: some View {
        TimelineView(.animation(paused: progress == nil)) { context in
            content(progress?.look(at: context.date) ?? .none)
        }
    }
}

/// The green, filling from the left.
struct ApplyFill: View {
    let look: ApplyProgress.Look

    var body: some View {
        GeometryReader { space in
            Rectangle()
                .fill(Color.flatGood)
                .frame(width: space.size.width * look.fill)
        }
        .opacity(look.opacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The white tick that stands in for the label once it's done.
struct ApplyTick: View {
    let look: ApplyProgress.Look
    var size: CGFloat = 11

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(.white)
            .opacity(look.tick)
            .scaleEffect(0.7 + 0.3 * look.tick)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
