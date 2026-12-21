import SwiftUI
import VoiceoverCore

/// Trim: the take's waveform with a handle at each end of the part that's
/// kept, a playhead while it plays and its words underneath. The recording
/// is never cut; the trim applies to the cleaned copy, Compare and exports.
/// Drag a handle to trim; click or drag anywhere else to play from there.
struct TrimSection: View {
    @Environment(RecorderModel.self) private var model
    @Environment(WaveformStore.self) private var waveforms
    @Environment(TranscriptStore.self) private var transcripts
    let take: Take
    /// The kept range, Trim Silence and so on underneath; off when the Edit
    /// tab shows them (`TrimControls`).
    var showsControls = true
    /// The line of words under the waveform; off in the editor, where the
    /// Edit tab shows the words itself.
    var showsWords = true
    /// Clicking a marked change opens it in the Edit tab instead of playing.
    var selectsChanges = false

    /// The handles while being dragged, in seconds; nil when not dragging.
    @State private var dragging: ClosedRange<Double>?
    @State private var draggingEnd: Bool?
    /// True while a click or drag away from the handles moves the playhead.
    @State private var scrubbing = false
    @State private var nearHandle = false
    /// True while a click on a marked change opens it.
    @State private var picked = false
    /// How close to a handle, in points, a drag must start to move it.
    private let handleReach: CGFloat = 8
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
    /// The waveform starts where the voice can: a recorded take's room tone
    /// is kept for cleaning but never shown.
    private var origin: Double { earliest }
    private var span: Double { max(duration - origin, 0.01) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 3) {
                strip
                ruler
                if showsWords {
                    WordLane(take: take, duration: duration, kept: kept)
                }
            }
            if showsControls {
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
        }
        .task(id: url) { await waveforms.loadDetail(url) }
        .task(id: take.id) { transcripts.load(id: take.id, url: url) }
    }

    private var summary: String {
        let range = kept
        let length = range.upperBound - range.lowerBound
        if take.trim == nil && dragging == nil {
            return "Whole take · \(Self.exact(length))"
        }
        return "\(Self.exact(range.lowerBound - origin)) – \(Self.exact(range.upperBound - origin)) · \(String(format: "%.3f", length)) s"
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
                Playhead(take: take, origin: origin, span: span)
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
                    nearHandle = min(abs(point.x - startX), abs(point.x - endX)) <= handleReach
                } else {
                    nearHandle = false
                }
            }
            .pointerStyle(nearHandle || dragging != nil ? .columnResize : nil)
            .help(selectsChanges ? "Drag a handle to trim. Click a marked change to open it, or anywhere else to play from there."
                                 : "Drag a handle to trim. Click anywhere else to play from there.")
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
            let perSecond = size.width / span
            let steps: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
            let step = steps.first { $0 * perSecond >= 56 } ?? 600
            var i = 0
            while Double(i) * step / 2 <= span + 1e-9 {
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
        // Cuts: veiled like the trim; suggestions not yet cut: a band along the top.
        let cuts = take.cuts ?? []
        for cut in cuts {
            let left = x(cut.startSeconds, size.width), right = max(left + 1, x(cut.endSeconds, size.width))
            context.fill(Path(CGRect(x: left, y: 0, width: right - left, height: size.height)), with: .color(veil))
            context.fill(Path(CGRect(x: left, y: 0, width: right - left, height: 2)), with: .color(Color.flatWarn))
        }
        if let selection = model.wordSelection, selection.takeID == take.id {
            let left = x(selection.cut.lowerBound, size.width), right = max(left + 1, x(selection.cut.upperBound, size.width))
            context.fill(Path(CGRect(x: left, y: 0, width: right - left, height: size.height)), with: .color(Color.flatInk.opacity(0.12)))
        }
        for item in transcripts.pendingSuggestions(for: take) {
            let left = x(item.range.lowerBound, size.width), right = max(left + 1, x(item.range.upperBound, size.width))
            context.fill(Path(CGRect(x: left, y: 0, width: right - left, height: size.height)), with: .color(Color.flatWarn.opacity(0.14)))
            context.fill(Path(CGRect(x: left, y: 0, width: right - left, height: 3)), with: .color(Color.flatWarn))
        }
        // The change open in the Edit tab.
        if selectsChanges, let id = transcripts.focused, let item = transcripts.items(for: take).first(where: { $0.id == id }) {
            let left = x(item.range.lowerBound, size.width), right = max(left + 2, x(item.range.upperBound, size.width))
            context.stroke(Path(roundedRect: CGRect(x: left - 1, y: 1, width: right - left + 2, height: size.height - 2), cornerRadius: 3),
                           with: .color(Color.flatInk), lineWidth: 1.5)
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
        .accessibilityValue(Self.exact((isEnd ? kept.upperBound : kept.lowerBound) - origin))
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
        let label = Self.exact(time - origin)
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
                if picked { return }
                if draggingEnd == nil, !scrubbing, selectsChanges,
                   let item = transcripts.items(for: take).first(where: { $0.range.contains(seconds(value.startLocation.x, width)) }) {
                    transcripts.focused = item.id
                    picked = true
                    return
                }
                if draggingEnd == nil, !scrubbing {
                    // Near a handle: move it. Anywhere else: play from there.
                    let toStart = abs(value.startLocation.x - x(current.lowerBound, width))
                    let toEnd = abs(value.startLocation.x - x(current.upperBound, width))
                    if min(toStart, toEnd) <= handleReach {
                        draggingEnd = toEnd < toStart
                    } else {
                        scrubbing = true
                    }
                }
                if scrubbing {
                    model.play(take, at: time)
                    return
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
                scrubbing = false
                picked = false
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
        CGFloat((seconds - origin) / span) * width
    }

    private func seconds(_ x: CGFloat, _ width: CGFloat) -> Double {
        guard width > 0 else { return origin }
        return origin + Double(min(max(x, 0), width) / width) * span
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

/// The playhead over the waveform while the take plays, with the part still
/// to come dimmed. Its own view, so only it redraws as the take plays.
private struct Playhead: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    /// Where the waveform starts, and how long it is, in seconds of the take.
    let origin: Double
    let span: Double

    var body: some View {
        if let time = model.playhead(for: take) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let x = min(max(CGFloat((time - origin) / span) * width, 0), width)
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(Color.flatWindow.opacity(0.45))
                        .frame(width: max(0, width - x))
                        .offset(x: x)
                    Rectangle()
                        .fill(Color.flatRecord)
                        .frame(width: 1.5)
                        .offset(x: x - 0.75)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
    /// The Edit tab: words can be selected and removed, and Tidy Up's
    /// wordless finds (pauses, fumbles, breaths) appear as markers.
    var editing = false

    @State private var width: CGFloat = 0
    /// The word a drag started on.
    @State private var anchor: Int?

    /// Bigger in the Edit tab, where the words are what you edit.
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

    /// A word, or (in the Edit tab) a marker for something found between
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
        let time = model.playhead(for: take)
        let cuts = (take.cuts ?? []).map(\.seconds)
        let suggested = transcripts.pendingSuggestions(for: take).map(\.range)
        let focused = editing ? transcripts.items(for: take).first { $0.id == transcripts.focused }?.range : nil
        func outline(_ rect: CGRect, _ context: GraphicsContext) {
            context.stroke(Path(roundedRect: rect.insetBy(dx: -3, dy: 3), cornerRadius: 5),
                           with: .color(Color.flatWarn), lineWidth: 1.5)
        }
        let selected = model.wordSelection.flatMap { $0.takeID == take.id ? $0.words : nil }
        /// The word a token stands for (a pause: the word after it, or before at the end).
        func wordIndex(_ token: Int) -> Int {
            if let index = tokens[token].wordIndex { return index }
            return tokens[token...].compactMap(\.wordIndex).first ?? tokens[..<token].compactMap(\.wordIndex).last ?? 0
        }
        return Canvas { context, _ in
            for (index, item) in placed.enumerated() {
                let token = tokens[index]
                let middle = (item.word.start + item.word.end) / 2
                let isCut = token.pause == nil ? cuts.contains { Self.covers($0, item.word) } : cuts.contains { $0.contains(middle) }
                if let found = token.pause {
                    let off = false
                    let color = isCut || off ? Color.flatInk3 : Color.flatWarn
                    context.fill(Path(roundedRect: item.rect.insetBy(dx: -3, dy: editing ? 4 : 1.5), cornerRadius: 5),
                                 with: .color(color.opacity(isCut || off ? 0.08 : 0.14)))
                    let text = Text(item.word.text)
                        .font(.system(size: size - 2, weight: .medium))
                        .italic(found.kind == .fumble)
                        .strikethrough(isCut)
                        .foregroundStyle(color)
                    context.draw(text, at: CGPoint(x: item.rect.minX, y: item.rect.midY), anchor: .leading)
                    if let focused, focused.overlaps(found.start...found.end) { outline(item.rect, context) }
                    continue
                }
                let isSuggested = !isCut && suggested.contains { Self.covers($0, item.word) }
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
                if let focused, token.pause == nil, Self.covers(focused, item.word) {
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
    static func covers(_ range: ClosedRange<Double>, _ word: WordCheck.Word) -> Bool {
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

/// The trim's kept range, with Whole Take and Trim Silence, as a small menu
/// for the Edit tab. The handles on the waveform do the rest.
struct TrimMenu: View {
    @Environment(RecorderModel.self) private var model
    let take: Take

    private var summary: String {
        let rate = CleanRenderer.sampleRate
        let duration = max(take.duration ?? 0, 0.01)
        let earliest = min(Double(take.contentStartFrame) / rate, duration)
        guard let trim = take.trim else { return "Keeping the whole take" }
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
                Button("Whole Take") { model.setTrim(nil, for: take) }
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
