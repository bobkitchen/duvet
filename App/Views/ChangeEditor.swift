import SwiftUI
import DuvetCore

/// One change up close: the waveform a moment either side, the part taken
/// out marked, with a handle on each edge to drag it longer or shorter.
/// Original plays the recording; Edited plays it as it will sound.
struct ChangeEditor: View {
    @Environment(RecorderModel.self) private var model
    @Environment(WaveformStore.self) private var waveforms
    @Environment(TranscriptStore.self) private var transcripts
    @Environment(\.displayScale) private var displayScale
    let take: Take
    let item: TidyItem
    /// The words around it, as in the list.
    let context: Text
    var remove: () -> Void
    var putBack: () -> Void

    /// The stretch of the take shown: fixed while the change is open, so the
    /// handles don't move under the pointer.
    @State private var window: ClosedRange<Double>?
    /// The edges while being dragged.
    @State private var dragging: ClosedRange<Double>?
    @State private var draggingEnd: Bool?
    @State private var nearEdge = false

    private let reach: CGFloat = 10
    private let shortest = 0.03
    private var duration: Double { max(take.duration ?? 0, 0.01) }
    private var range: ClosedRange<Double> { dragging ?? item.range }
    private var shown: ClosedRange<Double> { window ?? Self.window(around: item.range, duration: duration, from: take.hiddenLeadSeconds) }
    private var url: URL { model.url(for: take) }

    private var times: String {
        String(format: "%@ – %@ · %.2f s", TrimSection.format(range.lowerBound - take.hiddenLeadSeconds),
               TrimSection.format(range.upperBound - take.hiddenLeadSeconds), range.upperBound - range.lowerBound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    context
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(Text(item.kind.tag).foregroundStyle(item.state == .found ? Color.flatWarn : Color.flatInk2)) · \(times)")
                        .font(.flatMeta)
                        .monospacedDigit()
                        .foregroundStyle(Color.flatInk2)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button {
                    transcripts.focused = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.flatQuiet)
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
                .accessibilityLabel("Close")
            }
            strip
                .frame(height: 112)
            Text("Drag the edges to take out more or less.")
                .font(.flatMeta)
                .foregroundStyle(Color.flatInk2)
            HStack(spacing: 8) {
                Button {
                    model.previewCut(take, start: range.lowerBound, end: range.upperBound)
                } label: {
                    Label("Original", systemImage: "play.fill")
                }
                .buttonStyle(.flat)
                .help("Hear the recording here as it is, with a moment either side")
                Button {
                    model.previewEdited(take, around: range, removing: item.state == .found ? range : nil)
                } label: {
                    Label("Edited", systemImage: "play.fill")
                }
                .buttonStyle(.flat)
                .help("Hear it with this taken out, with a moment either side")
                Spacer(minLength: 8)
                if item.state == .found {
                    Button("Remove", action: remove)
                        .buttonStyle(.flatProminent)
                        .keyboardShortcut(.defaultAction)
                        .help("Take this out (Return)")
                } else {
                    Button("Put Back", action: putBack)
                        .buttonStyle(.flat)
                        .help("Put this back in")
                }
            }
        }
        .padding(12)
        .background(Color.flatWindow, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.flatLine))
        .onChange(of: item.range, initial: true) { _, new in
            // A new change, or edges moved near the sides: show it afresh.
            if let window, new.lowerBound > window.lowerBound + 0.15, new.upperBound < window.upperBound - 0.15 { return }
            window = Self.window(around: new, duration: duration, from: take.hiddenLeadSeconds)
        }
        .task(id: url) { await waveforms.loadDetail(url) }
    }

    static func window(around range: ClosedRange<Double>, duration: Double, from start: Double = 0) -> ClosedRange<Double> {
        let pad = max(1.0, (range.upperBound - range.lowerBound) * 0.6)
        let lower = max(start, range.lowerBound - pad)
        return lower...max(lower + 0.1, min(duration, range.upperBound + pad))
    }

    // MARK: Strip

    private var strip: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let left = x(range.lowerBound, width), right = x(range.upperBound, width)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in draw(context, size: size, left: left, right: right) }
                playhead(width: width)
                edge(at: left, isEnd: false, width: width)
                edge(at: right, isEnd: true, width: width)
            }
            .contentShape(.rect)
            .gesture(drag(width: width))
            .onContinuousHover { phase in
                if case .active(let point) = phase {
                    nearEdge = min(abs(point.x - left), abs(point.x - right)) <= reach
                } else {
                    nearEdge = false
                }
            }
            .pointerStyle(nearEdge || dragging != nil ? .columnResize : nil)
            .help("Drag an edge to take out more or less. Click anywhere else to play from there.")
        }
        .background(Color.flatInk.opacity(0.035), in: .rect(cornerRadius: 6))
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Change up close")
    }

    private func draw(_ context: GraphicsContext, size: CGSize, left: CGFloat, right: CGFloat) {
        let middle = size.height / 2
        let reach = middle - 6
        context.fill(Path(CGRect(x: 0, y: middle - 0.25, width: size.width, height: 0.5)), with: .color(Color.flatInk.opacity(0.12)))
        let tint = item.state == .found ? Color.flatWarn : Color.flatInk3
        context.fill(Path(CGRect(x: left, y: 0, width: max(1, right - left), height: size.height)), with: .color(tint.opacity(0.14)))
        guard let wave = waveforms.detail(for: url), wave.count > 0, size.width > 0 else { return }
        // Scale to the loudest moment shown, so quiet sounds are visible.
        let column = 1 / max(displayScale, 1)
        let columns = Int((size.width / column).rounded(.up))
        var spans: [(CGFloat, Float, Float)] = []
        var loudest: Float = 0.02
        for i in 0...columns {
            let px = min(CGFloat(i) * column, size.width)
            let from = seconds(px - column / 2, size.width)
            let to = max(from + wave.secondsPerBucket, seconds(px + column / 2, size.width))
            let (low, high) = wave.range(from: from, to: to) ?? (0, 0)
            loudest = max(loudest, abs(low), abs(high))
            spans.append((px, low, high))
        }
        let scale = CGFloat(1 / loudest)
        var shape = Path()
        shape.move(to: CGPoint(x: spans[0].0, y: middle - max(CGFloat(spans[0].2) * scale * reach, column / 2)))
        for span in spans.dropFirst() { shape.addLine(to: CGPoint(x: span.0, y: middle - max(CGFloat(span.2) * scale * reach, column / 2))) }
        for span in spans.reversed() { shape.addLine(to: CGPoint(x: span.0, y: middle - min(CGFloat(span.1) * scale * reach, -column / 2))) }
        shape.closeSubpath()
        func fill(_ rect: CGRect, _ color: Color) {
            guard rect.width > 0 else { return }
            var layer = context
            layer.clip(to: Path(rect))
            layer.fill(shape, with: .color(color))
        }
        fill(CGRect(x: 0, y: 0, width: left, height: size.height), Color.flatInk.opacity(0.82))
        fill(CGRect(x: left, y: 0, width: right - left, height: size.height),
             item.state == .found ? Color.flatWarn : Color.flatInk3.opacity(0.45))
        fill(CGRect(x: right, y: 0, width: size.width - right, height: size.height), Color.flatInk.opacity(0.82))
        // Other cuts nearby, veiled.
        for cut in take.cuts ?? [] where cut != item.cut {
            let a = x(cut.startSeconds, size.width), b = x(cut.endSeconds, size.width)
            guard b > 0, a < size.width else { continue }
            context.fill(Path(CGRect(x: a, y: 0, width: max(1, b - a), height: size.height)), with: .color(Color.flatWindow.opacity(0.55)))
        }
    }

    /// A line at the edge with a tab at top and bottom to grab, and the exact
    /// time beside it while dragging.
    private func edge(at position: CGFloat, isEnd: Bool, width: CGFloat) -> some View {
        let color = item.state == .found ? Color.flatWarn : Color.flatInk
        let x = min(max(position, 1), width - 1)
        let time = isEnd ? range.upperBound : range.lowerBound
        return ZStack(alignment: .top) {
            Rectangle().fill(color).frame(width: 2)
            VStack {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 14)
                Spacer()
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 14)
            }
            if draggingEnd == isEnd {
                Text(TrimSection.exact(time - take.hiddenLeadSeconds))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.flatInk)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.flatWindow.opacity(0.92), in: .rect(cornerRadius: 3))
                    .fixedSize()
                    .offset(x: isEnd ? -44 : 44, y: 18)
            }
        }
        .frame(width: 8)
        .offset(x: x - 4)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(isEnd ? "End of the change" : "Start of the change")
        .accessibilityValue(TrimSection.exact(time - take.hiddenLeadSeconds))
        .accessibilityAdjustableAction { direction in
            let delta = direction == .increment ? 0.02 : -0.02
            var new = item.range
            if isEnd {
                new = new.lowerBound...min(shown.upperBound, max(new.lowerBound + shortest, new.upperBound + delta))
            } else {
                new = max(shown.lowerBound, min(new.upperBound - shortest, new.lowerBound + delta))...new.upperBound
            }
            commit(new)
        }
    }

    @ViewBuilder
    private func playhead(width: CGFloat) -> some View {
        if let time = model.playhead(for: take), shown.contains(time) {
            Rectangle()
                .fill(Color.flatRecord)
                .frame(width: 1.5)
                .offset(x: x(time, width) - 0.75)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: Dragging

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let current = dragging ?? item.range
                if draggingEnd == nil {
                    let toStart = abs(value.startLocation.x - x(current.lowerBound, width))
                    let toEnd = abs(value.startLocation.x - x(current.upperBound, width))
                    guard min(toStart, toEnd) <= reach else { return }
                    draggingEnd = toEnd < toStart
                }
                let time = seconds(value.location.x, width)
                if draggingEnd == true {
                    dragging = current.lowerBound...max(current.lowerBound + shortest, min(time, shown.upperBound))
                } else {
                    dragging = max(shown.lowerBound, min(time, current.upperBound - shortest))...current.upperBound
                }
            }
            .onEnded { value in
                if let range = dragging {
                    commit(range)
                } else if abs(value.translation.width) < 3 {
                    model.play(take, at: seconds(value.location.x, width), original: true)
                }
                dragging = nil
                draggingEnd = nil
            }
    }

    private func commit(_ new: ClosedRange<Double>) {
        guard new != item.range else { return }
        switch item.state {
        case .found:
            transcripts.adjust(item.id, in: take, to: new)
        case .removed:
            guard let old = item.cut else { return }
            let cut = TakeCut(start: new.lowerBound, end: new.upperBound, sampleRate: old.sampleRate, kind: old.kind)
            model.replaceCut(old, with: cut, for: take)
            transcripts.focused = cut.itemID
        }
    }

    private func x(_ time: Double, _ width: CGFloat) -> CGFloat {
        let span = shown.upperBound - shown.lowerBound
        return CGFloat((time - shown.lowerBound) / max(span, 0.001)) * width
    }

    private func seconds(_ x: CGFloat, _ width: CGFloat) -> Double {
        guard width > 0 else { return shown.lowerBound }
        return shown.lowerBound + Double(min(max(x, 0), width) / width) * (shown.upperBound - shown.lowerBound)
    }
}
