import SwiftUI
import VoiceoverCore

/// The Compare window: the take chosen with Compare, or a hint.
struct CompareWindow: View {
    static let id = "compare"
    @Environment(RecorderModel.self) private var model

    var body: some View {
        Group {
            if let take = model.comparing {
                CompareView(take: take)
                    .id(take.id)
            } else {
                ContentUnavailableView(
                    "Nothing to Compare",
                    systemImage: "square.split.2x1",
                    description: Text("Clean a take, then choose Compare.")
                )
                .frame(width: 480, height: 260)
            }
        }
        .onDisappear { model.comparing = nil }
    }
}

/// Before and after, at matched loudness, with a waveform of each.
struct CompareView: View {
    @Environment(RecorderModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    let take: Take
    @State private var player = ComparePlayer()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(take.name)
                    .font(.headline)
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            switch player.state {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 150)
            case .failed(let message):
                ContentUnavailableView("Couldn't Load the Take", systemImage: "exclamationmark.triangle", description: Text(message))
                    .frame(minHeight: 150)
            case .ready:
                waveforms
            }

            HStack(spacing: 12) {
                Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                    player.togglePlayback()
                }
                .keyboardShortcut(.space, modifiers: [])
                .frame(minWidth: 76, alignment: .leading)

                ControlGroup {
                    Button("Back 5 Seconds", systemImage: "gobackward.5") { player.skip(seconds: -5) }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .help("Back 5 seconds (←)")
                    Button("Forward 5 Seconds", systemImage: "goforward.5") { player.skip(seconds: 5) }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .help("Forward 5 seconds (→)")
                }
                .labelStyle(.iconOnly)
                .fixedSize()

                Text("\(Self.format(player.position)) / \(Self.format(player.duration))")
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(.secondary)

                Spacer()

                Picker("Listen to", selection: $player.showsBefore) {
                    Text("Before").tag(true)
                    Text("After").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Switch between the original and the cleaned copy without losing your place (B or A)")

                // Hidden shortcuts for the toggle.
                Button("Before") { player.showsBefore = true }
                    .keyboardShortcut("b", modifiers: [])
                    .hidden()
                    .frame(width: 0)
                Button("After") { player.showsBefore = false }
                    .keyboardShortcut("a", modifiers: [])
                    .hidden()
                    .frame(width: 0)

            }
            .disabled(player.state != .ready)

            wordSection

            HStack {
                Spacer()
                Button("Done") { dismissWindow(id: CompareWindow.id) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .task {
            player.outputDeviceID = model.activeOutputDevice?.id
            await player.load(model.comparisonSource(for: take))
        }
        .onChange(of: model.activeOutputDevice?.id) { _, id in player.outputDeviceID = id }
        .onDisappear { player.close() }
    }

    private var waveforms: some View {
        VStack(spacing: 6) {
            lane("Before", peaks: player.beforePeaks, active: player.showsBefore) { player.showsBefore = true }
            lane("After", peaks: player.afterPeaks, active: !player.showsBefore) { player.showsBefore = false }
        }
    }

    private func lane(_ title: String, peaks: [(min: Float, max: Float)], active: Bool, select: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Button(title, action: select)
                .buttonStyle(.plain)
                .font(.caption.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? .primary : .secondary)
                .frame(width: 44, alignment: .leading)
            WaveformView(
                peaks: peaks,
                progress: player.duration > 0 ? player.position / player.duration : 0,
                tint: active ? .accentColor : .secondary,
                onSeek: { player.seek(toFraction: $0) }
            )
            .frame(height: 70)
            .opacity(active ? 1 : 0.55)
            .accessibilityLabel("\(title) waveform")
        }
    }

    private var subtitle: String {
        guard player.state == .ready else { return "Original and cleaned, at the same loudness" }
        let db = abs(player.matchDB).formatted(.number.precision(.fractionLength(0)))
        if abs(player.matchDB) < 0.5 { return "Original and cleaned, at the same loudness" }
        // matchDB > 0: the cleaned copy was the louder one and is turned down.
        return player.matchDB > 0
            ? "Cleaning made it \(db) dB louder; it plays turned down here to match"
            : "The original is \(db) dB louder; it plays turned down here to match"
    }

    static func format(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}

/// A min/max waveform with a playhead. Click or drag to seek.
struct WaveformView: View {
    let peaks: [(min: Float, max: Float)]
    let progress: Double
    let tint: Color
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                guard !peaks.isEmpty else { return }
                let mid = size.height / 2
                let step = size.width / CGFloat(peaks.count)
                var played = Path(), rest = Path()
                let playedUpTo = CGFloat(progress) * size.width
                for (i, p) in peaks.enumerated() {
                    let x = CGFloat(i) * step
                    // At least a hairline, so silence still shows.
                    let top = mid - max(CGFloat(p.max), 0) * mid
                    let bottom = mid - min(CGFloat(p.min), 0) * mid
                    let bar = CGRect(x: x, y: min(top, mid - 0.5), width: max(step - 0.5, 0.5), height: max(bottom - top, 1))
                    if x < playedUpTo { played.addRect(bar) } else { rest.addRect(bar) }
                }
                context.fill(played, with: .color(tint))
                context.fill(rest, with: .color(tint.opacity(0.45)))
                let line = Path(CGRect(x: playedUpTo - 0.75, y: 0, width: 1.5, height: size.height))
                context.fill(line, with: .color(.primary))
            }
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
            .onTapGesture { location in
                onSeek(location.x / max(geo.size.width, 1))
            }
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onEnded { onSeek($0.location.x / max(geo.size.width, 1)) }
            )
            .accessibilityElement()
            .accessibilityValue("\(Int((progress * 100).rounded())) percent")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: onSeek(min(progress + 0.05, 1))
                case .decrement: onSeek(max(progress - 0.05, 0))
                @unknown default: break
                }
            }
        }
    }
}

// MARK: Word check

extension CompareView {
    /// The word check: a button to run it, or what it found. Each difference
    /// jumps to where it happens and plays the cleaned copy from just before.
    @ViewBuilder
    var wordSection: some View {
        if model.checkingWords.contains(take.id) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking the words…").foregroundStyle(.secondary)
            }
            .font(.callout)
        } else if let check = model.wordCheck(for: take) {
            if check.differences.isEmpty {
                Label(check.wordCount == 1 ? "The word matches the original." : "All \(check.wordCount) words match the original.",
                      systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Label(check.differences.count == 1 ? "One place where the words may differ:" : "\(check.differences.count) places where the words may differ:",
                          systemImage: "exclamationmark.bubble")
                        .font(.callout)
                        .foregroundStyle(.orange)
                    ForEach(Array(check.differences.enumerated()), id: \.offset) { _, d in
                        Button { listen(at: d.start) } label: {
                            HStack(spacing: 8) {
                                Text(Self.format(max(d.start, 0)))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Text(Self.describe(d))
                                Spacer()
                                Image(systemName: "play.circle")
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .font(.callout)
                        .help("Listen from here")
                    }
                    Text("Speech recognition can mishear too, so listen before deciding.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            HStack {
                Text("Check that cleaning didn't change any words.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Check Words") { Task { await model.checkWords(take) } }
                    .controlSize(.small)
            }
        }
    }

    private func listen(at seconds: Double) {
        guard player.duration > 0 else { return }
        player.showsBefore = false
        player.seek(toFraction: max(seconds - 1, 0) / player.duration)
        if !player.isPlaying { player.togglePlayback() }
    }

    static func describe(_ d: WordCheck.Difference) -> String {
        let before = d.original.joined(separator: " "), after = d.cleaned.joined(separator: " ")
        switch d.kind {
        case .changed: return "“\(before)” became “\(after)”"
        case .missing: return "“\(before)” is missing"
        case .added: return "“\(after)” was added"
        }
    }
}
