import SwiftUI
import VoiceoverCore

/// Trim: the take's waveform with a handle at each end of the part that's
/// kept. The recording is never cut; the trim applies to the cleaned copy,
/// Compare and exports.
struct TrimSection: View {
    @Environment(RecorderModel.self) private var model
    @Environment(WaveformStore.self) private var waveforms
    let take: Take

    /// The handles while being dragged, in seconds; nil when not dragging.
    @State private var dragging: ClosedRange<Double>?
    @State private var draggingEnd: Bool?

    private let minimumKept = 0.5
    private let step = 0.1

    private var duration: Double { max(take.duration ?? 0, 0.01) }
    private var rate: Double { CleanRenderer.sampleRate }
    /// Where the voice can start: after a recorded take's room tone.
    private var earliest: Double { min(Double(take.contentStartFrame) / rate, duration) }
    private var saved: ClosedRange<Double> {
        guard let trim = take.trim else { return earliest...duration }
        let lower = max(earliest, min(trim.startSeconds, duration))
        return lower...max(lower, min(trim.endSeconds, duration))
    }
    private var kept: ClosedRange<Double> { dragging ?? saved }
    private var url: URL { model.url(for: take) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            strip
            HStack(spacing: 8) {
                Text(summary)
                    .font(.flatMeta)
                    .monospacedDigit()
                    .foregroundStyle(Color.flatInk2)
                Spacer()
                if model.trimming.contains(take.id) {
                    ProgressView().controlSize(.mini)
                }
                Button("Trim Silence") { Task { await model.trimSilence(take) } }
                    .buttonStyle(.flatQuiet)
                    .font(.system(size: 12, weight: .medium))
                    .disabled(model.trimming.contains(take.id))
                    .help("Cut the quiet before the first word and after the last, keeping a moment either side")
            }
        }
        .task(id: url) { await waveforms.load(url) }
    }

    private var summary: String {
        let range = kept
        let length = range.upperBound - range.lowerBound
        if take.trim == nil && dragging == nil {
            return "Whole take · \(Self.format(length))"
        }
        return "\(Self.format(range.lowerBound)) – \(Self.format(range.upperBound)) · \(String(format: "%.1f", length)) s kept"
    }

    // MARK: Strip

    private var strip: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let range = kept
            let startX = x(range.lowerBound, width)
            let endX = x(range.upperBound, width)
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    draw(context, size: size, startX: startX, endX: endX)
                }
                handle(at: startX, isEnd: false, width: width)
                handle(at: endX, isEnd: true, width: width)
            }
            .contentShape(.rect)
            .gesture(drag(width: width))
        }
        .frame(height: 44)
        .background(Color.flatInk.opacity(0.04), in: .rect(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Trim")
    }

    private func draw(_ context: GraphicsContext, size: CGSize, startX: CGFloat, endX: CGFloat) {
        guard let bars = waveforms.overview(for: url), !bars.isEmpty else { return }
        let perBar = max(WaveformStore.secondsPerBar, duration / Double(WaveformStore.maxBars))
        let earliestX = x(earliest, size.width)
        for (index, value) in bars.enumerated() {
            let left = x(Double(index) * perBar, size.width)
            let right = x(Double(index + 1) * perBar, size.width)
            let barWidth = max(1, (right - left) * 0.6)
            let height = max(2, CGFloat(value) * (size.height - 10))
            let rect = CGRect(x: left, y: (size.height - height) / 2, width: barWidth, height: height)
            let middle = left + barWidth / 2
            let color: Color = middle < earliestX
                ? Color.flatInk3.opacity(0.2)                                  // room tone
                : (middle >= startX && middle <= endX ? Color.flatInk.opacity(0.7) : Color.flatInk3.opacity(0.3))
            context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color))
        }
        // One-off sounds: a mark under each, stronger if it will be removed.
        for sound in take.sounds ?? [] {
            let left = x(sound.startSeconds, size.width)
            let right = max(left + 3, x(sound.endSeconds, size.width))
            let mark = CGRect(x: left, y: size.height - 4, width: right - left, height: 3)
            context.fill(Path(roundedRect: mark, cornerRadius: 1.5), with: .color(sound.remove ? Color.flatWarn : Color.flatInk3.opacity(0.5)))
        }
        // Shade what's cut.
        let shade = Color.flatInk.opacity(0.06)
        if startX > 0 { context.fill(Path(CGRect(x: 0, y: 0, width: startX, height: size.height)), with: .color(shade)) }
        if endX < size.width {
            context.fill(Path(CGRect(x: endX, y: 0, width: size.width - endX, height: size.height)), with: .color(shade))
        }
    }

    private func handle(at position: CGFloat, isEnd: Bool, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(Color.flatInk)
            .frame(width: 3)
            .overlay(alignment: isEnd ? .topTrailing : .topLeading) {
                Capsule().fill(Color.flatInk).frame(width: 9, height: 5)
                    .offset(x: isEnd ? 3 : -3)
            }
            .offset(x: min(max(position - 1.5, 0), width - 3))
            .accessibilityElement()
            .accessibilityLabel(isEnd ? "Trim end" : "Trim start")
            .accessibilityValue(Self.format(isEnd ? kept.upperBound : kept.lowerBound))
            .accessibilityAdjustableAction { direction in
                let delta = direction == .increment ? step : -step
                var range = saved
                if isEnd {
                    range = range.lowerBound...clampEnd(range.upperBound + delta, start: range.lowerBound)
                } else {
                    range = clampStart(range.lowerBound + delta, end: range.upperBound)...range.upperBound
                }
                commit(range)
            }
    }

    // MARK: Dragging

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let time = seconds(value.location.x, width)
                let current = dragging ?? saved
                if draggingEnd == nil {
                    // Move whichever handle is nearer where the drag began.
                    let began = seconds(value.startLocation.x, width)
                    draggingEnd = abs(began - current.upperBound) < abs(began - current.lowerBound)
                }
                if draggingEnd == true {
                    dragging = current.lowerBound...clampEnd(time, start: current.lowerBound)
                } else {
                    dragging = clampStart(time, end: current.upperBound)...current.upperBound
                }
            }
            .onEnded { _ in
                if let range = dragging { commit(range) }
                dragging = nil
                draggingEnd = nil
            }
    }

    private func clampStart(_ time: Double, end: Double) -> Double {
        min(max(time, earliest), max(earliest, end - minimumKept))
    }

    private func clampEnd(_ time: Double, start: Double) -> Double {
        max(min(time, duration), min(duration, start + minimumKept))
    }

    /// Saves the trim, or clears it if it keeps the whole take.
    private func commit(_ range: ClosedRange<Double>) {
        let whole = range.lowerBound <= earliest + 0.01 && range.upperBound >= duration - 0.01
        let trim = whole ? nil : TakeTrim(
            startFrame: Int64((range.lowerBound * rate).rounded()),
            endFrame: Int64((range.upperBound * rate).rounded()),
            sampleRate: rate
        )
        if trim != take.trim { model.setTrim(trim, for: take) }
    }

    private func x(_ seconds: Double, _ width: CGFloat) -> CGFloat {
        CGFloat(seconds / duration) * width
    }

    private func seconds(_ x: CGFloat, _ width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return Double(min(max(x, 0), width) / width) * duration
    }

    /// "0:04.3".
    static func format(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }
}
