import AppKit
import DuvetCore
import SwiftUI

/// The recording's waveform, where all its edits are made: grips at each end
/// trim it, and every edit is marked in place. Click an edit to open it, then
/// drag its ends to take out more or less, or its middle to move it. Pinch,
/// or use the buttons, to zoom. The recording is never cut; edits apply to
/// the cleaned copy, Compare and exports.
struct TrimSection: View {
    @Environment(RecorderModel.self) private var model
    @Environment(WaveformStore.self) private var waveforms
    @Environment(TranscriptStore.self) private var transcripts
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let take: Take
    /// How tall the waveform is.
    var height: CGFloat = PaneSize.waveform

    /// The bar under the waveform, and the gap above it.
    static let barHeight: CGFloat = 38

    /// What the pointer has hold of.
    private enum Grab: Equatable {
        case trimStart, trimEnd
        case edit(EditGrip)
        case playhead
        /// A click that opened an edit: nothing moves until the next one.
        case opened
    }

    private enum Hover: Equatable { case edge, middle, edit(String), none }

    @State private var grab: Grab?
    /// The trim or the open edit while it's being dragged, in seconds.
    @State private var trimming: ClosedRange<Double>?
    @State private var shaping: ClosedRange<Double>?
    @State private var hover = Hover.none
    @State private var zoomed: WaveformWindow?
    /// What was shown before an edit was zoomed in on, to go back to.
    @State private var beforeEdit: WaveformWindow?
    @State private var zooming: Task<Void, Never>?
    @State private var pinchStart: WaveformWindow?
    @State private var barStart: WaveformWindow?
    @State private var pointer: CGPoint = .zero
    @State private var width: CGFloat = 1
    @State private var scrollMonitor: Any?
    /// The waveform of the result or the noise, when that's what plays.
    @State private var heard: HeardWaveform?

    /// Everything the waveform of what's heard depends on.
    private struct HeardKey: Equatable {
        var take: UUID
        var hears: RecorderModel.Hearing
        var trim: TakeTrim?
        var cuts: [TakeCut]?
        var cleaned: CleanedInfo?
        var isLoaded: Bool
    }

    private var heardKey: HeardKey {
        HeardKey(take: take.id, hears: model.hears, trim: take.trim, cuts: take.cuts,
                 cleaned: model.cleanedInfo[take.fileName] ?? nil, isLoaded: waveforms.detail(for: url) != nil)
    }

    private func loadHeard() async {
        if heard?.hears != model.hears { heard = nil }
        guard let original = waveforms.detail(for: url) else { return }
        let hears = model.hears
        let new = await model.heardWaveform(of: take, hears: hears, over: original)
        guard !Task.isCancelled else { return }
        heard = new
    }

    private let reach: CGFloat = 10
    private let minimumKept = 0.5
    private let step = 0.1

    private var duration: Double { max(take.duration ?? 0, 0.01) }
    private var rate: Double { CleanRenderer.sampleRate }
    /// Where the voice can start: after a recorded take's room tone, which is
    /// kept for cleaning but never shown.
    private var origin: Double { min(Double(take.contentStartFrame) / rate, duration) }
    private var saved: ClosedRange<Double> {
        guard let trim = take.trim else { return origin...duration }
        let lower = max(origin, min(trim.startSeconds, duration))
        return lower...max(lower, min(trim.endSeconds, duration))
    }
    private var kept: ClosedRange<Double> { trimming ?? saved }
    private var url: URL { model.url(for: take) }
    private var window: WaveformWindow {
        let whole = origin...max(duration, origin + 0.01)
        if let zoomed, zoomed.whole == whole { return zoomed }
        return WaveformWindow(whole: whole)
    }
    private var shown: ClosedRange<Double> { window.shown }

    private var items: [TidyItem] { transcripts.items(for: take) }
    private var open: TidyItem? {
        guard let id = transcripts.focused else { return nil }
        return items.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            strip
            ruler.padding(.top, 3)
            bar
                .frame(height: Self.barHeight - 8)
                .padding(.top, 8)
        }
        .task(id: url) { await waveforms.loadDetail(url) }
        .task(id: heardKey) { await loadHeard() }
        .task(id: take.id) { transcripts.load(id: take.id, url: url) }
        .onChange(of: take.id) { heard = nil; stopZooming(); watchScrolling(false); zoomed = nil; beforeEdit = nil }
        .onChange(of: transcripts.focused) { _, _ in reveal() }
        .onDisappear { stopZooming(); watchScrolling(false) }
    }

    // MARK: Strip

    private var strip: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let open = open
            ZStack(alignment: .topLeading) {
                Canvas { context, size in draw(context, size: size) }
                Playhead(take: take, shown: shown) { follow($0) }
                trimGrip(isEnd: false, width: width)
                trimGrip(isEnd: true, width: width)
                if let open {
                    editGrip(open, .start, width: width)
                    editGrip(open, .end, width: width)
                }
                if grab == .trimStart { timecode(kept.lowerBound, width: width) }
                if grab == .trimEnd { timecode(kept.upperBound, width: width) }
                if let shaping {
                    if grab != .edit(.end) { timecode(shaping.lowerBound, width: width) }
                    if grab != .edit(.start), grab == .edit(.end) || x(shaping.upperBound, width) - x(shaping.lowerBound, width) > 70 { timecode(shaping.upperBound, width: width) }
                }
                if window.isZoomed { scroller(width: width) }
            }
            .contentShape(.rect)
            .gesture(drag(width: width))
            .simultaneousGesture(pinch(width: width))
            .onContinuousHover { phase in
                if case .active(let point) = phase {
                    pointer = point
                    hover = whatIsAt(point.x, width: width)
                    watchScrolling(true)
                } else {
                    hover = .none
                    watchScrolling(false)
                }
            }
            .pointerStyle(pointerStyle)
            .help(help)
            .onChange(of: width, initial: true) { _, new in self.width = new }
        }
        .frame(height: height)
        .background(Color.flatInk.opacity(0.035), in: .rect(cornerRadius: 6))
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Waveform")
    }

    private var pointerStyle: PointerStyle? {
        switch grab {
        case .trimStart, .trimEnd, .edit(.start), .edit(.end): return .columnResize
        case .edit(.all): return .grabActive
        case .playhead, .opened: return nil
        case nil: break
        }
        return switch hover {
        case .edge: .columnResize
        case .middle: .grabIdle
        case .edit: .link
        case .none: nil
        }
    }

    private var help: String {
        switch hover {
        case .edge: "Drag to take out more or less"
        case .middle: "Drag to move this edit, or click to hear the recording from here"
        case .edit: "Click to change this edit"
        case .none: "Click to play from here"
        }
    }

    /// Seconds along the recording, under the waveform: a labelled tick at a
    /// round step that leaves room for its label, and a small tick halfway.
    private var ruler: some View {
        Canvas { context, size in
            let length = shown.upperBound - shown.lowerBound
            let perSecond = size.width / length
            let steps: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
            let step = steps.first { $0 * perSecond >= 56 } ?? 600
            let from = shown.lowerBound - origin
            var i = Int((from / (step / 2)).rounded(.up))
            while Double(i) * step / 2 <= from + length + 1e-9 {
                let time = Double(i) * step / 2
                let x = min(CGFloat(time - from) * perSecond, size.width - 0.5)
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
    private func draw(_ context: GraphicsContext, size: CGSize) {
        let middle = size.height / 2
        let reach = middle - 4
        context.fill(Path(CGRect(x: 0, y: middle - 0.25, width: size.width, height: 0.5)),
                     with: .color(Color.flatInk.opacity(0.12)))
        guard let wave = heard?.wave ?? waveforms.detail(for: url), wave.count > 0, size.width > 0 else { return }
        // Until the noise is worked out, the recording stands in for it, faint.
        let ink = switch model.hears {
        case .result: Color.flatInk.opacity(0.82)
        case .original: Color.flatInk2.opacity(0.7)
        case .removed: heard == nil ? Color.flatInk3.opacity(0.22) : Color.flatGood
        }

        let gain = CGFloat(gain(of: wave))
        let column = 1 / max(displayScale, 1)
        let columns = Int((size.width / column).rounded(.up))
        var shape = Path()
        var bottoms: [CGPoint] = []
        bottoms.reserveCapacity(columns + 1)
        for i in 0...columns {
            let px = min(CGFloat(i) * column, size.width)
            let from = seconds(px - column / 2, size.width)
            let to = max(from + wave.secondsPerBucket, seconds(px + column / 2, size.width))
            let (low, high) = wave.range(from: from, to: to) ?? (0, 0)
            // Keep at least a hairline so silence still reads as the line.
            let top = CGPoint(x: px, y: middle - min(max(CGFloat(high) * gain * reach, column / 2), reach))
            bottoms.append(CGPoint(x: px, y: middle - max(min(CGFloat(low) * gain * reach, -column / 2), -reach)))
            if i == 0 { shape.move(to: top) } else { shape.addLine(to: top) }
        }
        for point in bottoms.reversed() { shape.addLine(to: point) }
        shape.closeSubpath()

        func area(_ range: ClosedRange<Double>, atLeast least: CGFloat = 1) -> CGRect {
            let left = x(range.lowerBound, size.width)
            return CGRect(x: left, y: 0, width: max(least, x(range.upperBound, size.width) - left), height: size.height)
        }
        func fill(_ rect: CGRect, _ color: Color) {
            guard rect.width > 0 else { return }
            var layer = context
            layer.clip(to: Path(rect))
            layer.fill(shape, with: .color(color))
        }

        // What's trimmed off, faint; what's kept, in ink.
        let start = x(kept.lowerBound, size.width), end = x(kept.upperBound, size.width)
        fill(CGRect(x: 0, y: 0, width: start, height: size.height), Color.flatInk3.opacity(0.22))
        fill(CGRect(x: end, y: 0, width: size.width - end, height: size.height), Color.flatInk3.opacity(0.22))

        // The kept part around the edits, then each edit in its own colours:
        // amber for something found, faint and hatched once it's removed.
        let open = transcripts.focused
        let marked = items.map { item in
            (item: item, range: item.id == open ? shaping ?? item.range : item.range)
        }
        var plain = Path(CGRect(x: start, y: 0, width: max(0, end - start), height: size.height))
        for (_, range) in marked { plain = plain.subtracting(Path(area(range))) }
        var layer = context
        layer.clip(to: plain)
        layer.fill(shape, with: .color(ink))

        for (item, range) in marked {
            let rect = area(range)
            guard rect.maxX > 0, rect.minX < size.width else { continue }
            let isOpen = item.id == open, isHovered = hover == .edit(item.id)
            switch item.state {
            case .found:
                context.fill(Path(rect), with: .color(Color.flatWarn.opacity(isOpen || isHovered ? 0.24 : 0.13)))
                fill(rect, Color.flatWarn)
            case .removed:
                context.fill(Path(rect), with: .color(Color.flatInk.opacity(isOpen || isHovered ? 0.12 : 0.04)))
                fill(rect, Color.flatInk3.opacity(model.hears == .removed && heard == nil ? 0.22 : 0.5))
                hatch(context, rect: rect.intersection(CGRect(origin: .zero, size: size)))
            }
        }
        if let selection = model.wordSelection, selection.takeID == take.id {
            context.fill(Path(area(selection.cut)), with: .color(Color.flatInk.opacity(0.16)))
        }
        // One-off sounds: a fine mark along the bottom, stronger if it will be removed.
        // The ones in the Tidy Up list, so nothing is marked that isn't there.
        for case .sound(let sound) in model.tidyLines(for: take, transcripts: transcripts) {
            var mark = area(sound.startSeconds...max(sound.startSeconds, sound.endSeconds), atLeast: 2)
            mark.origin.y = size.height - 2.5
            mark.size.height = 1.5
            context.fill(Path(mark), with: .color(sound.remove ? Color.flatWarn : Color.flatInk3.opacity(0.5)))
        }
    }

    private func hatch(_ context: GraphicsContext, rect: CGRect) {
        guard rect.width > 0 else { return }
        var lines = Path()
        // From a fixed point, so the lines stay still while an edge moves.
        var x = ((rect.minX - rect.height) / 7).rounded(.down) * 7
        while x < rect.maxX {
            lines.move(to: CGPoint(x: x, y: rect.maxY))
            lines.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += 7
        }
        var layer = context
        layer.clip(to: Path(rect))
        layer.stroke(lines, with: .color(Color.flatInk3.opacity(0.35)), lineWidth: 0.75)
    }

    /// Zoomed in on an edit, quiet sounds (breaths, pauses) are drawn taller
    /// so there's something to aim at.
    private func gain(of wave: DetailedWaveform) -> Float {
        guard window.isZoomed, let open else { return 1 }
        var near = window
        near.show(edit: open.range)
        guard let (low, high) = wave.range(from: near.shown.lowerBound, to: near.shown.upperBound) else { return 1 }
        return min(6, max(1, 1 / max(abs(low), abs(high), 0.02)))
    }

    // MARK: Grips

    private func trimGrip(isEnd: Bool, width: CGFloat) -> some View {
        let time = isEnd ? kept.upperBound : kept.lowerBound
        return Grip(color: .flatInk, pointsRight: !isEnd, position: x(time, width), width: width)
            .accessibilityElement()
            .accessibilityLabel(isEnd ? "Trim end" : "Trim start")
            .accessibilityValue(Self.exact(time - origin))
            .accessibilityAdjustableAction { direction in
                let delta = direction == .increment ? step : -step
                let range = saved
                commit(trim: isEnd
                    ? range.lowerBound...clampEnd(range.upperBound + delta, start: range.lowerBound)
                    : clampStart(range.lowerBound + delta, end: range.upperBound)...range.upperBound)
            }
    }

    /// On the outside of the edit, so the two don't collide on a short one.
    private func editGrip(_ item: TidyItem, _ grip: EditGrip, width: CGFloat) -> some View {
        let range = shaping ?? item.range
        let time = grip == .end ? range.upperBound : range.lowerBound
        return Grip(color: item.state == .found ? .flatWarn : .flatInk, pointsRight: grip == .end,
                    position: x(time, width), width: width)
            .accessibilityElement()
            .accessibilityLabel(grip == .end ? "End of the edit" : "Start of the edit")
            .accessibilityValue(Self.exact(time - origin))
            .accessibilityAdjustableAction { direction in
                commit(grip.move(item.range, by: direction == .increment ? 0.02 : -0.02, within: limits(of: item)), of: item)
            }
    }

    /// The exact time while dragging, beside the edge.
    private func timecode(_ time: Double, width: CGFloat) -> some View {
        let labelWidth: CGFloat = 62
        return Text(Self.exact(time - origin))
            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(Color.flatInk)
            .padding(.vertical, 1.5)
            .frame(width: labelWidth)
            .background(Color.flatWindow.opacity(0.92), in: .rect(cornerRadius: 3))
            .offset(x: min(max(x(time, width) - labelWidth / 2, 2), width - labelWidth - 2), y: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Where the part shown sits in the recording; drag it to move along.
    private func scroller(width: CGFloat) -> some View {
        let whole = window.wholeLength
        let thumb = max(28, width * window.length / whole)
        let room = max(whole - window.length, 0.001)
        let left = (width - thumb) * (shown.lowerBound - window.whole.lowerBound) / room
        return ZStack(alignment: .leading) {
            Color.clear
            Capsule()
                .fill(Color.flatInk.opacity(barStart == nil ? 0.35 : 0.6))
                .frame(width: thumb, height: 5)
                .offset(x: left)
        }
        .frame(width: width, height: 11)
        .contentShape(.rect)
        .pointerStyle(.default)
        .highPriorityGesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                stopZooming()
                let start = barStart ?? window
                barStart = start
                var moved = start
                moved.pan(by: value.translation.width / max(width - thumb, 1) * room)
                zoomed = moved
            }
            .onEnded { _ in barStart = nil })
        .offset(y: height - 11)
        .accessibilityHidden(true)
    }

    // MARK: Bar

    @ViewBuilder
    private var bar: some View {
        if let open {
            ViewThatFits(in: .horizontal) {
                editBar(open, showsZoom: true)
                editBar(open, showsZoom: false)
            }
        } else {
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    Text("\(showing) \(items.isEmpty ? "Drag the ends to trim." : "Drag the ends to trim. Click a marked part to change it.")")
                    showing
                }
                .font(.flatMeta)
                .foregroundStyle(Color.flatInk2)
                .lineLimit(1)
                Spacer(minLength: 8)
                zoomButtons
            }
        }
    }

    /// What the waveform shows, and so what Play plays.
    private var showing: Text {
        let detail = switch model.hears {
        case .result: model.isCleaned(take) ? "with your edits and sound settings." : "getting it ready…"
        case .original: "the sound as recorded, with your edits."
        case .removed:
            if !model.isCleaned(take) { "getting it ready…" }
            else if let heard {
                heard.isSilent ? "nothing is taken out. Turn Background noise up to remove some."
                    : heard.enlarged > 1.5 ? "only what Background noise takes out, drawn larger to show it."
                    : "only what Background noise takes out."
            } else { "working out what Background noise takes out…" }
        }
        return Text("\(Text(model.hears.title).fontWeight(.semibold).foregroundStyle(Color.flatInk)): \(detail)")
    }

    private func editBar(_ item: TidyItem, showsZoom: Bool) -> some View {
        let range = shaping ?? item.range
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                item.context(in: transcripts.words(for: take.id))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(Text(item.state == .found ? item.kind.tag : "Removed").foregroundStyle(item.state == .found ? Color.flatWarn : Color.flatInk2)) · \(Self.format(range.lowerBound - origin)) – \(Self.format(range.upperBound - origin)) · \(String(format: "%.2f s", range.upperBound - range.lowerBound))")
                    .font(.flatMeta)
                    .monospacedDigit()
                    .foregroundStyle(Color.flatInk2)
                    .lineLimit(1)
            }
            .frame(minWidth: showsZoom ? 200 : 60, maxWidth: .infinity, alignment: .leading)
            Group {
                Button { model.previewCut(take, start: range.lowerBound, end: range.upperBound) } label: {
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
                if item.state == .found {
                    Button("Remove") { model.remove([item], from: take, transcripts: transcripts, keepOpen: true) }
                        .buttonStyle(.flatProminent)
                        .keyboardShortcut(.defaultAction)
                        .help("Take this out (Return)")
                } else {
                    Button("Put Back") { model.putBack(item, in: take, transcripts: transcripts) }
                        .buttonStyle(.flat)
                        .help("Put this back in")
                }
                if showsZoom { zoomButtons }
                Button { transcripts.focused = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.flatQuiet)
                    .keyboardShortcut(.cancelAction)
                    .help("Close (Esc)")
                    .accessibilityLabel("Close")
            }
            .fixedSize()
        }
    }

    private var zoomButtons: some View {
        HStack(spacing: 2) {
            Button { zoom(by: 0.5) } label: { Image(systemName: "minus.magnifyingglass") }
                .keyboardShortcut("-")
                .disabled(!window.isZoomed)
                .help("Zoom out (⌘−)")
                .accessibilityLabel("Zoom out")
            Button { zoom(by: 2) } label: { Image(systemName: "plus.magnifyingglass") }
                .keyboardShortcut("+")
                .disabled(!window.canZoomIn)
                .help("Zoom in (⌘+), or pinch on the waveform")
                .accessibilityLabel("Zoom in")
            // Always there, so the buttons beside it never move.
            Button("Show All") {
                beforeEdit = nil
                glide(to: WaveformWindow(whole: window.whole))
            }
            .font(.system(size: 12, weight: .medium))
            .keyboardShortcut("0")
            .disabled(!window.isZoomed)
            .help("Show the whole recording (⌘0)")
        }
        .buttonStyle(.flatQuiet)
    }

    // MARK: Zoom

    /// Zooms around the open edit, or the middle.
    private func zoom(by factor: Double) {
        var wanted = window
        let middle = open.map { ($0.range.lowerBound + $0.range.upperBound) / 2 }
        wanted.zoom(by: factor, around: middle.flatMap { shown.contains($0) ? $0 : nil }
                    ?? (shown.lowerBound + shown.upperBound) / 2)
        glide(to: wanted)
    }

    /// Brings an edit that was just opened into view, closer if it's too
    /// small to take hold of, and goes back when it's closed.
    private func reveal() {
        guard grab == nil || grab == .opened else { return }
        guard let open else {
            if let beforeEdit { glide(to: beforeEdit) }
            beforeEdit = nil
            return
        }
        let across = x(open.range.upperBound, width) - x(open.range.lowerBound, width)
        let inView = shown.lowerBound <= open.range.lowerBound && open.range.upperBound <= shown.upperBound
        guard across < 44 || !inView else { return }
        if beforeEdit == nil { beforeEdit = window }
        var wanted = window
        wanted.show(edit: open.range)
        glide(to: wanted)
    }

    /// Moves to `target` in a few quick steps, so it's clear where it went.
    private func glide(to target: WaveformWindow) {
        stopZooming()
        let from = window
        guard !reduceMotion, from.whole == target.whole else { zoomed = target; return }
        zooming = Task {
            let start = ContinuousClock.now
            while !Task.isCancelled {
                let part = min(1, (ContinuousClock.now - start) / .seconds(0.22))
                let eased = 1 - pow(1 - part, 3)
                var next = target
                if part < 1 {
                    next.show((from.shown.lowerBound + (target.shown.lowerBound - from.shown.lowerBound) * eased)
                        ... (from.shown.upperBound + (target.shown.upperBound - from.shown.upperBound) * eased))
                }
                zoomed = next
                if part >= 1 { return }
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
    }

    private func stopZooming() {
        zooming?.cancel()
        zooming = nil
    }

    /// Playing past the edge of what's shown: turn the page.
    private func follow(_ time: Double) {
        guard window.isZoomed, grab == nil else { return }
        var next = window
        next.pan(by: time - shown.lowerBound - window.length * 0.05)
        glide(to: next)
    }

    private func pinch(width: CGFloat) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                stopZooming()
                let start = pinchStart ?? window
                pinchStart = start
                var next = start
                next.zoom(by: value.magnification,
                          around: start.shown.lowerBound + Double(value.startAnchor.x) * start.length)
                zoomed = next
            }
            .onEnded { _ in pinchStart = nil }
    }

    /// Two fingers sideways move along; with ⌘ or ⌥ held, up and down zooms.
    private func watchScrolling(_ on: Bool) {
        if !on {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            scrollMonitor = nil
            return
        }
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            let zooms = !event.modifierFlags.isDisjoint(with: [.command, .option])
            return MainActor.assumeIsolated {
                var next = window
                if zooms, dy != 0 {
                    next.zoom(by: exp(Double(dy) * 0.01), around: seconds(pointer.x, width))
                } else if window.isZoomed, abs(dx) > abs(dy) {
                    next.pan(by: -Double(dx / max(width, 1)) * window.length)
                } else {
                    return false
                }
                stopZooming()
                zoomed = next
                return true
            } ? nil : event
        }
    }

    // MARK: Dragging

    /// The edge of the open edit, or of any wide enough to aim at.
    private func edge(at px: CGFloat, width: CGFloat) -> (TidyItem, EditGrip)? {
        func grip(_ range: ClosedRange<Double>, _ outside: CGFloat, _ inside: CGFloat) -> EditGrip? {
            let left = px - x(range.lowerBound, width), right = px - x(range.upperBound, width)
            let within = min(inside, (x(range.upperBound, width) - x(range.lowerBound, width)) / 3)
            if left >= -outside, left <= within { return .start }
            if right <= outside, right >= -within { return .end }
            return nil
        }
        if let open, let found = grip(open.range, 14, reach) { return (open, found) }
        for item in items where x(item.range.upperBound, width) - x(item.range.lowerBound, width) >= 44 {
            if let found = grip(item.range, 4, 6) { return (item, found) }
        }
        return nil
    }

    private func trimEdge(at px: CGFloat, width: CGFloat) -> Grab? {
        let toStart = abs(px - x(saved.lowerBound, width)), toEnd = abs(px - x(saved.upperBound, width))
        guard min(toStart, toEnd) <= reach else { return nil }
        return toEnd < toStart ? .trimEnd : .trimStart
    }

    private func item(at px: CGFloat, width: CGFloat) -> TidyItem? {
        let time = seconds(px, width)
        return items.first { $0.range.contains(time) }
    }

    /// An open edit comes first, then the trim, then the other edits.
    private func whatIsAt(_ px: CGFloat, width: CGFloat) -> Hover {
        let edge = edge(at: px, width: width)
        if edge != nil || trimEdge(at: px, width: width) != nil { return .edge }
        guard let item = item(at: px, width: width) else { return .none }
        return item.id == transcripts.focused ? .middle : .edit(item.id)
    }

    private func takeHold(at px: CGFloat, width: CGFloat) -> Grab {
        let edge = edge(at: px, width: width)
        if let (item, grip) = edge, item.id == transcripts.focused { return .edit(grip) }
        if let trim = trimEdge(at: px, width: width) { return trim }
        if let (item, grip) = edge {
            grab = .edit(grip)      // before it opens, so the view stays put
            transcripts.focused = item.id
            return .edit(grip)
        }
        guard let item = item(at: px, width: width) else { return .playhead }
        if item.id == transcripts.focused { return .edit(.all) }
        transcripts.focused = item.id
        return .opened
    }

    private func limits(of item: TidyItem) -> ClosedRange<Double> {
        EditGrip.limits(of: item.range, among: items.filter { $0.id != item.id }.map(\.range), kept: saved)
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let hold: Grab
                if let grab { hold = grab } else {
                    stopZooming()
                    hold = takeHold(at: value.startLocation.x, width: width)
                    grab = hold
                }
                let time = seconds(value.location.x, width)
                let moved = abs(value.translation.width) >= 2
                switch hold {
                case .opened: break
                case .playhead: model.play(take, at: time)
                case .trimStart:
                    guard moved || trimming != nil else { return }
                    trimming = clampStart(time, end: saved.upperBound)...saved.upperBound
                case .trimEnd:
                    guard moved || trimming != nil else { return }
                    trimming = saved.lowerBound...clampEnd(time, start: saved.lowerBound)
                case .edit(let grip):
                    guard let open, moved || shaping != nil else { return }
                    let delta = Double(value.translation.width / max(width, 1)) * window.length
                    shaping = grip.move(open.range, by: delta, within: limits(of: open))
                }
            }
            .onEnded { value in
                if let trimming { commit(trim: trimming) }
                if let shaping, let open {
                    commit(shaping, of: open)
                } else if grab == .edit(.all) {
                    model.play(take, at: seconds(value.location.x, width), original: true)
                }
                trimming = nil
                shaping = nil
                grab = nil
            }
    }

    private func clampStart(_ time: Double, end: Double) -> Double {
        min(max(time, origin), max(origin, end - minimumKept))
    }

    private func clampEnd(_ time: Double, start: Double) -> Double {
        max(min(time, duration), min(duration, start + minimumKept))
    }

    /// Saves the trim, or clears it if it keeps the whole recording.
    private func commit(trim range: ClosedRange<Double>) {
        let whole = range.lowerBound <= origin + 0.01 && range.upperBound >= duration - 0.01
        let trim = whole ? nil : TakeTrim(
            startFrame: Int64((range.lowerBound * rate).rounded()),
            endFrame: Int64((range.upperBound * rate).rounded()),
            sampleRate: rate
        )
        if trim != take.trim { model.setTrim(trim, for: take) }
    }

    private func commit(_ range: ClosedRange<Double>, of item: TidyItem) {
        guard range != item.range else { return }
        switch item.state {
        case .found:
            transcripts.adjust(item.id, in: take, to: range)
        case .removed:
            guard let old = item.cut else { return }
            let cut = TakeCut(start: range.lowerBound, end: range.upperBound, sampleRate: old.sampleRate, kind: old.kind)
            model.replaceCut(old, with: cut, for: take)
            transcripts.focused = cut.itemID
        }
    }

    private func x(_ seconds: Double, _ width: CGFloat) -> CGFloat {
        CGFloat((seconds - shown.lowerBound) / max(window.length, 0.001)) * width
    }

    private func seconds(_ x: CGFloat, _ width: CGFloat) -> Double {
        guard width > 0 else { return shown.lowerBound }
        return shown.lowerBound + Double(min(max(x, 0), width) / width) * window.length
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

/// A line at the exact point with a tab to take hold of, beside it.
private struct Grip: View {
    let color: Color
    /// Which side of the line the tab is on.
    let pointsRight: Bool
    let position: CGFloat
    let width: CGFloat

    private let tab: CGFloat = 11
    private let line: CGFloat = 2

    var body: some View {
        // The tab moves to the other side of the line at the very edge.
        let right = position < tab ? true : position > width - tab ? false : pointsRight
        let x = min(max(position, line / 2), width - line / 2)
        if position > -1, position < width + 1 {
            ZStack(alignment: right ? .leading : .trailing) {
                Rectangle().fill(color).frame(width: line)
                UnevenRoundedRectangle(
                    topLeadingRadius: right ? 0 : 4, bottomLeadingRadius: right ? 0 : 4,
                    bottomTrailingRadius: right ? 4 : 0, topTrailingRadius: right ? 4 : 0
                )
                .fill(color)
                .frame(width: tab, height: 30)
                .overlay {
                    HStack(spacing: 2) {
                        ForEach(0..<2, id: \.self) { _ in
                            Capsule().fill(Color.flatWindow.opacity(0.75)).frame(width: 1, height: 12)
                        }
                    }
                }
            }
            .frame(width: tab)
            .frame(maxHeight: .infinity)
            .offset(x: right ? x - line / 2 : x + line / 2 - tab)
            .allowsHitTesting(false)
        }
    }
}

/// The playhead over the waveform while the take plays, with the part still
/// to come dimmed. Its own view, so only it redraws as the take plays.
private struct Playhead: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    /// The part of the recording the waveform shows, in seconds.
    let shown: ClosedRange<Double>
    /// Called when it plays past the end of what's shown.
    let leaves: (Double) -> Void

    var body: some View {
        let time = model.playhead(for: take)
        GeometryReader { geometry in
            if let time {
                let width = geometry.size.width
                let x = min(max(CGFloat((time - shown.lowerBound) / max(shown.upperBound - shown.lowerBound, 0.001)) * width, 0), width)
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(Color.flatWindow.opacity(0.45))
                        .frame(width: max(0, width - x))
                        .offset(x: x)
                    if shown.contains(time) {
                        Rectangle()
                            .fill(Color.flatRecord)
                            .frame(width: 1.5)
                            .offset(x: x - 0.75)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: time) { old, new in
            if let old, let new, shown.contains(old), new > shown.upperBound, new - old < 1 { leaves(new) }
        }
    }
}

/// The take's words under the waveform, as text that reads in order. While
/// it plays, the words already said turn dark and the word being said is
/// bold; click a word to play from it.
struct WordLane: View {
    @Environment(RecorderModel.self) private var model
    @Environment(TranscriptStore.self) private var transcripts
    let take: Take
    let duration: Double
    let kept: ClosedRange<Double>
    /// The editor: words can be selected and removed, and Tidy Up's
    /// wordless finds (pauses, fumbles, breaths) appear as markers.
    var editing = false

    @State private var width: CGFloat = 0
    /// The word a drag started on.
    @State private var anchor: Int?

    /// Bigger in the editor, where the words are what you edit.
    private var size: CGFloat { editing ? 15 : 12 }
    private var font: NSFont { NSFont.systemFont(ofSize: size) }
    private var rowHeight: CGFloat { editing ? 26 : 17 }

    struct Placed {
        var word: WordCheck.Word
        var rect: CGRect
    }

    var body: some View {
        switch transcripts.state(for: take.id) {
        case .ready(let words) where !words.isEmpty:
            lane(words)
        case .transcribing:
            Text("Transcribing…")
                .font(.system(size: 12))
                .foregroundStyle(Color.flatInk3)
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
        default:
            EmptyView()
        }
    }

    /// A word, or (in the editor) a marker for something found between
    /// the words: a long pause, a wordless fumble, a breath.
    struct Token {
        var word: WordCheck.Word
        var wordIndex: Int?
        var pause: EditSuggestions.Suggestion?
    }

    private func tokens(_ words: [WordCheck.Word]) -> [Token] {
        var tokens = words.enumerated().map { Token(word: $0.element, wordIndex: $0.offset) }
        guard editing else { return tokens }
        let kept = Set(take.keptSuggestions ?? [])
        for found in transcripts.suggestions(for: take)
        where [.pause, .fumble, .breath].contains(found.kind) && !kept.contains(found.id) {
            let label = switch found.kind {
            case .pause: String(format: "‖ %.1f s", found.span)
            case .fumble: "um?"
            default: "breath"
            }
            let marker = Token(word: WordCheck.Word(text: label, start: found.start, end: found.end), pause: found)
            // Before the word it comes before: the first word ending after
            // it (a stretched word can start before it).
            let at = tokens.firstIndex { $0.wordIndex != nil && $0.word.end > found.end - 0.05 } ?? tokens.count
            tokens.insert(marker, at: at)
        }
        return tokens
    }

    private func lane(_ words: [WordCheck.Word]) -> some View {
        let tokens = tokens(words)
        let placed = Self.layout(tokens.map(\.word), width: width, font: font, rowHeight: rowHeight)
        let height = (placed.map(\.rect.maxY).max() ?? rowHeight)
        let cuts = (take.cuts ?? []).map(\.seconds)
        let suggested = transcripts.pendingSuggestions(for: take).map(\.range)
        let focused = editing ? transcripts.items(for: take).first { $0.id == transcripts.focused }?.range : nil
        let selected = model.wordSelection.flatMap { $0.takeID == take.id ? $0.words : nil }
        /// The word a token stands for (a pause: the word after it, or before at the end).
        func wordIndex(_ token: Int) -> Int {
            if let index = tokens[token].wordIndex { return index }
            return tokens[token...].compactMap(\.wordIndex).first ?? tokens[..<token].compactMap(\.wordIndex).last ?? 0
        }
        return LaneWords(take: take, drawing: LaneDrawing(
            tokens: tokens, placed: placed, cuts: cuts, suggested: suggested, focused: focused,
            selected: selected, kept: kept, editing: editing, size: size
        ))
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                if anchor == nil { anchor = Self.index(at: value.startLocation, in: placed).map(wordIndex) }
                guard editing, let anchor, hypot(value.translation.width, value.translation.height) > 3,
                      let current = Self.index(at: value.location, in: placed, nearest: true).map(wordIndex) else { return }
                select(min(anchor, current)...max(anchor, current), of: words)
            }
            .onEnded { value in
                defer { anchor = nil }
                guard hypot(value.translation.width, value.translation.height) <= 3 else { return }
                guard let hit = Self.index(at: value.location, in: placed) else {
                    if editing { model.wordSelection = nil }
                    return
                }
                let token = tokens[hit]
                let middle = (token.word.start + token.word.end) / 2
                guard editing else { return model.play(take, at: token.word.start) }
                let covering = token.pause == nil ? cuts.first { Self.covers($0, token.word) } : cuts.first { $0.contains(middle) }
                if let covering {
                    model.restoreCut(at: (covering.lowerBound + covering.upperBound) / 2, for: take)
                } else if let pause = token.pause {
                    model.wordSelection = nil
                    model.setCuts((take.cuts ?? []) + [pause.cut(sampleRate: CleanRenderer.sampleRate)], for: take)
                } else if let index = token.wordIndex {
                    if NSEvent.modifierFlags.contains(.shift), let selected {
                        select(min(selected.lowerBound, index)...max(selected.upperBound, index), of: words)
                    } else {
                        select(index...index, of: words)
                    }
                }
            })
        .padding(.top, 4)
        .accessibilityElement()
        .accessibilityLabel("Words")
        .accessibilityValue(words.map(\.text).joined(separator: " "))
        .help(editing
              ? "Click or drag across words to select them, then press Delete to remove them. Click a marker (a pause, “um?”, a breath) to cut it. Click anything crossed out to put it back."
              : "Click a word to play from it")
    }

    private func select(_ range: ClosedRange<Int>, of words: [WordCheck.Word]) {
        model.wordSelection = RecorderModel.WordSelection(
            takeID: take.id, words: range,
            cut: EditSuggestions.cutRange(removing: range, of: words),
            text: words[range].map(\.text).joined(separator: " "))
    }

    /// Whether `range` takes out `word`: most of it, not just its middle,
    /// since the transcriber can stretch a word over a pause or an "uhhh".
    nonisolated static func covers(_ range: ClosedRange<Double>, _ word: WordCheck.Word) -> Bool {
        let length = max(word.end - word.start, 0.001)
        return (min(range.upperBound, word.end) - max(range.lowerBound, word.start)) / length >= 0.6
    }

    /// The word under `point`; with `nearest`, the closest word on that line
    /// (or the nearest line), for drags that run past the words.
    static func index(at point: CGPoint, in placed: [Placed], nearest: Bool = false) -> Int? {
        if let hit = placed.firstIndex(where: { $0.rect.insetBy(dx: -3, dy: 0).contains(point) }) { return hit }
        guard nearest, !placed.isEmpty else { return nil }
        let rows = Set(placed.map(\.rect.midY))
        let row = rows.min { abs($0 - point.y) < abs($1 - point.y) }!
        return placed.indices.filter { placed[$0].rect.midY == row }
            .min { abs(placed[$0].rect.midX - point.x) < abs(placed[$1].rect.midX - point.x) }
    }

    /// Wraps the words into lines across the full width, like a paragraph.
    static func layout(_ words: [WordCheck.Word], width: CGFloat, font: NSFont, rowHeight: CGFloat) -> [Placed] {
        guard width > 0 else { return [] }
        let space = ceil((" " as NSString).size(withAttributes: [.font: font]).width) + 1
        var placed: [Placed] = []
        var x: CGFloat = 0
        var line = 0
        for word in words {
            let w = ceil((word.text as NSString).size(withAttributes: [.font: font]).width)
            if x > 0, x + w > width {
                line += 1
                x = 0
            }
            placed.append(Placed(word: word, rect: CGRect(x: x, y: CGFloat(line) * rowHeight, width: w, height: rowHeight)))
            x += w + space
        }
        return placed
    }
}

/// Everything the words are drawn from but the playhead: worked out only
/// when the words, the edits or the width change, not while it plays.
private struct LaneDrawing {
    let version = UUID()
    let tokens: [WordLane.Token]
    let placed: [WordLane.Placed]
    let cuts: [ClosedRange<Double>]
    let suggested: [ClosedRange<Double>]
    let focused: ClosedRange<Double>?
    let selected: ClosedRange<Int>?
    let kept: ClosedRange<Double>
    let editing: Bool
    let size: CGFloat
}

/// Follows the playhead, and has the words drawn again only when it gets to
/// another one.
private struct LaneWords: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    let drawing: LaneDrawing

    var body: some View {
        LaneCanvas(drawing: drawing, time: model.playhead(for: take)).equatable()
    }
}

private struct LaneCanvas: View, Equatable {
    let drawing: LaneDrawing
    let time: Double?

    /// What of `time` shows: how many words have begun, and how many ended.
    private nonisolated var place: [Int] {
        guard let time else { return [] }
        return [drawing.placed.count { $0.word.start <= time }, drawing.placed.count { $0.word.end <= time }]
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.drawing.version == b.drawing.version && (a.time == b.time || a.place == b.place)
    }

    var body: some View {
        let (tokens, placed, cuts) = (drawing.tokens, drawing.placed, drawing.cuts)
        let (suggested, focused, selected) = (drawing.suggested, drawing.focused, drawing.selected)
        let (kept, editing, size) = (drawing.kept, drawing.editing, drawing.size)
        func outline(_ rect: CGRect, _ context: GraphicsContext) {
            context.stroke(Path(roundedRect: rect.insetBy(dx: -3, dy: 3), cornerRadius: 5),
                           with: .color(Color.flatWarn), lineWidth: 1.5)
        }
        return Canvas { context, _ in
            for (index, item) in placed.enumerated() {
                let token = tokens[index]
                let middle = (item.word.start + item.word.end) / 2
                let isCut = token.pause == nil ? cuts.contains { WordLane.covers($0, item.word) } : cuts.contains { $0.contains(middle) }
                if let found = token.pause {
                    let color = isCut ? Color.flatInk3 : Color.flatWarn
                    context.fill(Path(roundedRect: item.rect.insetBy(dx: -3, dy: editing ? 4 : 1.5), cornerRadius: 5),
                                 with: .color(color.opacity(isCut ? 0.08 : 0.14)))
                    let text = Text(item.word.text)
                        .font(.system(size: size - 2, weight: .medium))
                        .italic(found.kind == .fumble)
                        .strikethrough(isCut)
                        .foregroundStyle(color)
                    context.draw(text, at: CGPoint(x: item.rect.minX, y: item.rect.midY), anchor: .leading)
                    if let focused, focused.overlaps(found.start...found.end) { outline(item.rect, context) }
                    continue
                }
                let isSuggested = !isCut && suggested.contains { WordLane.covers($0, item.word) }
                let cut = !kept.contains(middle) || isCut
                var color = Color.flatInk2
                if let time { color = item.word.start <= time ? .flatInk : .flatInk3 }
                let current = time.map { item.word.start <= $0 && $0 < item.word.end } ?? false
                if current {
                    context.fill(Path(roundedRect: item.rect.insetBy(dx: -3, dy: editing ? 2 : 0), cornerRadius: 4),
                                 with: .color(Color.flatInk.opacity(0.1)))
                }
                if isSuggested {
                    color = .flatWarn
                    if editing {
                        context.fill(Path(roundedRect: item.rect.insetBy(dx: -2, dy: 3), cornerRadius: 4),
                                     with: .color(Color.flatWarn.opacity(0.14)))
                    }
                }
                if let focused, token.pause == nil, WordLane.covers(focused, item.word) {
                    outline(item.rect, context)
                }
                if let selected, let w = token.wordIndex, selected.contains(w) {
                    context.fill(Path(roundedRect: item.rect.insetBy(dx: -3, dy: editing ? 2 : 0), cornerRadius: 4),
                                 with: .color(Color.flatInk.opacity(0.16)))
                }
                let text = Text(item.word.text)
                    .font(.system(size: size))
                    .strikethrough(isCut)
                    .foregroundStyle(cut ? color.opacity(0.45) : color)
                context.draw(text, at: CGPoint(x: item.rect.minX, y: item.rect.midY), anchor: .leading)
            }
        }
    }
}

/// The trim's kept range, with Whole Take and Trim Silence, as a small menu
/// for the editor. The handles on the waveform do the rest.
struct TrimMenu: View {
    @Environment(RecorderModel.self) private var model
    let take: Take

    private var summary: String {
        let rate = CleanRenderer.sampleRate
        let duration = max(take.duration ?? 0, 0.01)
        let earliest = min(Double(take.contentStartFrame) / rate, duration)
        guard let trim = take.trim else { return "Keeping the whole recording" }
        let lower = max(earliest, min(trim.startSeconds, duration))
        let upper = max(lower, min(trim.endSeconds, duration))
        return "Keeping \(TrimSection.format(lower - earliest)) – \(TrimSection.format(upper - earliest))"
    }

    var body: some View {
        HStack(spacing: 6) {
            if model.trimming.contains(take.id) {
                ProgressView().controlSize(.mini)
            }
            Menu {
                Text(summary)
                Divider()
                Button("Trim Silence") { Task { await model.trimSilence(take) } }
                    .disabled(model.trimming.contains(take.id))
                Button("Whole Recording") { model.setTrim(nil, for: take) }
                    .disabled(take.trim == nil)
            } label: {
                Text(take.trim == nil ? "Trim" : "Trimmed")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(.system(size: 12, weight: .medium))
            .help("\(summary). Drag the handles at either end of the waveform, or trim the silence for you.")
        }
    }
}
