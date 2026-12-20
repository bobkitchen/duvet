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
    @State private var nearHandle = false
    @Environment(\.displayScale) private var displayScale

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
            VStack(spacing: 3) {
                strip
                ruler
            }
            HStack(spacing: 8) {
                Text(summary)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .help("Start – end of the part kept, and its length")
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
        .task(id: url) { await waveforms.loadDetail(url) }
    }

    private var summary: String {
        let range = kept
        let length = range.upperBound - range.lowerBound
        if take.trim == nil && dragging == nil {
            return "Whole take · \(Self.exact(length))"
        }
        return "\(Self.exact(range.lowerBound)) – \(Self.exact(range.upperBound)) · \(String(format: "%.3f", length)) s"
    }

    // MARK: Strip

    private var strip: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let range = kept
            let startX = x(range.lowerBound, width)
            let endX = x(range.upperBound, width)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    draw(context, size: size, startX: startX, endX: endX)
                }
                handle(at: startX, isEnd: false, width: width)
                handle(at: endX, isEnd: true, width: width)
                if dragging != nil {
                    timecode(range.lowerBound, at: startX, isEnd: false, active: draggingEnd == false, width: width)
                    timecode(range.upperBound, at: endX, isEnd: true, active: draggingEnd == true, width: width)
                }
            }
            .contentShape(.rect)
            .gesture(drag(width: width))
            .onContinuousHover { phase in
                if case .active(let point) = phase {
                    nearHandle = min(abs(point.x - startX), abs(point.x - endX)) <= 6
                } else {
                    nearHandle = false
                }
            }
            .pointerStyle(nearHandle || dragging != nil ? .columnResize : nil)
        }
        .frame(height: 96)
        .background(Color.flatInk.opacity(0.035), in: .rect(cornerRadius: 6))
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Trim")
    }

    /// Seconds along the take, under the waveform: a labelled tick at a round
    /// step that leaves room for its label, and a small tick halfway.
    private var ruler: some View {
        Canvas { context, size in
            let perSecond = size.width / duration
            let steps: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
            let step = steps.first { $0 * perSecond >= 56 } ?? 600
            var i = 0
            while Double(i) * step / 2 <= duration + 1e-9 {
                let time = Double(i) * step / 2
                let x = min(CGFloat(time) * perSecond, size.width - 0.5)
                let major = i.isMultiple(of: 2)
                context.fill(Path(CGRect(x: x, y: 0, width: 0.5, height: major ? 5 : 3)),
                             with: .color(Color.flatInk3))
                if major, x < size.width - 24 {
                    let label = Text(Self.rulerLabel(time, step: step))
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(Color.flatInk3)
                    context.draw(label, at: CGPoint(x: x + 2, y: 5), anchor: .topLeading)
                }
                i += 1
            }
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }

    static func rulerLabel(_ seconds: Double, step: Double) -> String {
        if step < 1 { return String(format: "%.1fs", seconds) }
        let whole = Int(seconds.rounded())
        if step >= 60 || whole >= 60 { return String(format: "%d:%02d", whole / 60, whole % 60) }
        return "\(whole)s"
    }

    /// The waveform, one column per screen pixel: each column spans the lowest
    /// to the highest sample in its slice of time, so it follows the real wave.
    private func draw(_ context: GraphicsContext, size: CGSize, startX: CGFloat, endX: CGFloat) {
        let middle = size.height / 2
        let reach = middle - 4
        // Centre line.
        context.fill(Path(CGRect(x: 0, y: middle - 0.25, width: size.width, height: 0.5)),
                     with: .color(Color.flatInk.opacity(0.12)))
        guard let wave = waveforms.detail(for: url), wave.count > 0, size.width > 0 else { return }

        let column = 1 / max(displayScale, 1)
        let columns = Int((size.width / column).rounded(.up))
        var shape = Path()
        var tops: [CGPoint] = []
        var bottoms: [CGPoint] = []
        tops.reserveCapacity(columns + 1)
        bottoms.reserveCapacity(columns + 1)
        for i in 0...columns {
            let px = min(CGFloat(i) * column, size.width)
            let from = seconds(px - column / 2, size.width)
            let to = max(from + wave.secondsPerBucket, seconds(px + column / 2, size.width))
            let (low, high) = wave.range(from: from, to: to) ?? (0, 0)
            // Keep at least a hairline so silence still reads as the line.
            let top = middle - max(CGFloat(high) * reach, column / 2)
            let bottom = middle - min(CGFloat(low) * reach, -column / 2)
            tops.append(CGPoint(x: px, y: top))
            bottoms.append(CGPoint(x: px, y: bottom))
        }
        shape.move(to: tops[0])
        for point in tops.dropFirst() { shape.addLine(to: point) }
        for point in bottoms.reversed() { shape.addLine(to: point) }
        shape.closeSubpath()

        // Room tone, the parts cut away, and the part kept, each in its own ink.
        let earliestX = x(earliest, size.width)
        func fill(_ rect: CGRect, _ color: Color) {
            guard rect.width > 0 else { return }
            var layer = context
            layer.clip(to: Path(rect))
            layer.fill(shape, with: .color(color))
        }
        fill(CGRect(x: 0, y: 0, width: earliestX, height: size.height), Color.flatInk3.opacity(0.22))
        fill(CGRect(x: earliestX, y: 0, width: max(0, startX - earliestX), height: size.height), Color.flatInk3.opacity(0.38))
        fill(CGRect(x: startX, y: 0, width: endX - startX, height: size.height), Color.flatInk.opacity(0.82))
        fill(CGRect(x: endX, y: 0, width: size.width - endX, height: size.height), Color.flatInk3.opacity(0.38))

        // One-off sounds: a fine mark along the bottom, stronger if it will be removed.
        for sound in take.sounds ?? [] {
            let left = x(sound.startSeconds, size.width)
            let right = max(left + 2, x(sound.endSeconds, size.width))
            let mark = CGRect(x: left, y: size.height - 2.5, width: right - left, height: 1.5)
            context.fill(Path(mark), with: .color(sound.remove ? Color.flatWarn : Color.flatInk3.opacity(0.5)))
        }
        // Veil what's cut.
        let veil = Color.flatWindow.opacity(0.45)
        if startX > 0 { context.fill(Path(CGRect(x: 0, y: 0, width: startX, height: size.height)), with: .color(veil)) }
        if endX < size.width {
            context.fill(Path(CGRect(x: endX, y: 0, width: size.width - endX, height: size.height)), with: .color(veil))
        }
    }

    /// A hairline at the exact point, with a small tab at the top that faces
    /// into the part kept.
    private func handle(at position: CGFloat, isEnd: Bool, width: CGFloat) -> some View {
        let line: CGFloat = 1
        let tab = CGSize(width: 7, height: 9)
        let x = min(max(position, line / 2), width - line / 2)
        return ZStack(alignment: isEnd ? .topTrailing : .topLeading) {
            Rectangle()
                .fill(Color.flatInk)
                .frame(width: line)
                .frame(maxWidth: .infinity, alignment: isEnd ? .trailing : .leading)
            UnevenRoundedRectangle(
                bottomLeadingRadius: isEnd ? 3 : 0,
                bottomTrailingRadius: isEnd ? 0 : 3
            )
            .fill(Color.flatInk)
            .frame(width: tab.width, height: tab.height)
        }
        .frame(width: tab.width)
        .offset(x: isEnd ? x + line / 2 - tab.width : x - line / 2)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(isEnd ? "Trim end" : "Trim start")
        .accessibilityValue(Self.exact(isEnd ? kept.upperBound : kept.lowerBound))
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

    /// The handle's exact time while dragging, beside it on the side kept.
    private func timecode(_ time: Double, at position: CGFloat, isEnd: Bool, active: Bool, width: CGFloat) -> some View {
        let label = Self.exact(time)
        let labelWidth: CGFloat = 66
        let gap: CGFloat = 10
        let wanted = isEnd ? position - gap - labelWidth : position + gap
        return Text(label)
            .font(.system(size: 10.5, weight: active ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(active ? Color.flatInk : Color.flatInk2)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Color.flatWindow.opacity(0.92), in: .rect(cornerRadius: 3))
            .frame(width: labelWidth, alignment: isEnd ? .trailing : .leading)
            .offset(x: min(max(wanted, 2), width - labelWidth - 2), y: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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

    /// "0:04.3", for labels elsewhere.
    static func format(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }

    /// "0:04.327", to the millisecond, for the trim.
    static func exact(_ seconds: Double) -> String {
        let ms = Int((max(0, seconds) * 1000).rounded())
        return String(format: "%d:%02d.%03d", ms / 60_000, (ms / 1000) % 60, ms % 1000)
    }
}
