import SwiftUI
import DuvetCore

/// The editor beside the takes, all on one page: the waveform, the words to
/// edit, how the take sounds, and playing and exporting it. Drawn like
/// WhoNext's detail column.
struct CleaningPanel: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        if let take = model.selectedTake {
            TakeCleaningPanel(take: take)
                .id(take.id)
        } else {
            ContentUnavailableView(
                "No recording selected",
                systemImage: "wand.and.sparkles",
                description: Text("Record something, then choose here how it's cleaned.")
            )
            .foregroundStyle(Color.flatInk2)
        }
    }
}

private struct TakeCleaningPanel: View {
    @Environment(RecorderModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(TranscriptStore.self) private var transcripts
    let take: Take

    private var options: Binding<CleanOptions> {
        Binding(get: { model.options(for: take) }, set: { model.setOptions($0, for: take) })
    }

    /// Room for the words and the sound side by side.
    private var isWide: Bool { panel.width >= Self.wideWidth }
    private static let wideWidth: CGFloat = 660

    @State private var panel = CGSize(width: 700, height: 650)
    /// The height of everything around the waveform and the page below it.
    @State private var headerHeight: CGFloat = 60
    @State private var footerHeight: CGFloat = 80
    @AppStorage("waveformHeight") private var waveformHeight = Double(PaneSize.waveform)
    @AppStorage("soundWidth") private var soundWidth = Double(PaneSize.sound)

    private var soundRange: ClosedRange<CGFloat> {
        PaneSize.range(from: PaneSize.soundMin, in: panel.width, leaving: PaneSize.wordsMin + 1)
    }

    /// The waveform's own ruler, padding and hairlines come to about 60.
    private var waveformRange: ClosedRange<CGFloat> {
        PaneSize.range(
            from: PaneSize.waveformMin, in: panel.height,
            leaving: headerHeight + footerHeight + 60 + PaneSize.pageMin
        )
    }

    var body: some View {
        let waveform = PaneSize.fit(waveformHeight, waveformRange)
        let soundColumn = PaneSize.fit(soundWidth, soundRange)
        VStack(spacing: 0) {
            // Stays put while the page below scrolls.
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.bottom, 14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                TrimSection(take: take, showsControls: false, showsWords: false, height: waveform)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            DragDivider(
                direction: .upDown, label: "Height of the waveform",
                size: waveform, range: waveformRange,
                onChange: { waveformHeight = Double($0) },
                onReset: { waveformHeight = Double(PaneSize.waveform) }
            )
            HStack(spacing: 0) {
                main
                if isWide {
                    DragDivider(
                        direction: .leftRight, label: "Width of the sound settings",
                        size: soundColumn, range: soundRange, resizesNext: true,
                        onChange: { soundWidth = Double($0) },
                        onReset: { soundWidth = Double(PaneSize.sound) }
                    )
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) { sound }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 12)
                    }
                    .frame(width: soundColumn)
                }
            }

            Hairline()
            ResultFooter(take: take, compare: compare)
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 16)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { panel = $0 }
        // The model just arrived: move on to Best quality.
        .onChange(of: model.cleanModel.isReady) { model.updateResult(for: take) }
    }

    /// The edits and the words, then the sound when there's no room beside
    /// them, then how the recording came out.
    private var main: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    EditSection(take: take)
                    if !isWide {
                        Hairline().padding(.top, 16)
                        sound
                    }
                    DetailsSection(take: take, compare: compare)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            // A change opened from the waveform may be out of sight below.
            .onChange(of: transcripts.focused) { _, focused in
                guard focused != nil else { return }
                Task { withAnimation { scroll.scrollTo(EditSection.changeEditorID) } }
            }
        }
    }

    private var sound: some View {
        SoundSection(take: take, options: options)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(take.name)
                .font(.flatTitle)
                .foregroundStyle(Color.flatInk)
                .lineLimit(1)
            Text(meta)
                .font(.flatMeta)
                .foregroundStyle(Color.flatInk2)
        }
    }

    private var meta: String {
        var parts = [take.createdAt.formatted(date: .abbreviated, time: .shortened)]
        if let duration = take.shownDuration { parts.append(RecordPrompt.format(duration)) }
        if let source = take.importedFrom {
            parts.append("Imported from “\(source)”")
            if take.roomTone == nil { parts.append("no quiet moment found, so noise is judged from the voice") }
        }
        parts.append("Settings for this recording only")
        return parts.joined(separator: " · ")
    }

    private func compare() {
        model.openComparison(take)
        openWindow(id: CompareWindow.id)
    }
}

/// A section title, with an optional control at its right.
struct SectionHeader<Accessory: View>: View {
    let title: String
    @ViewBuilder let accessory: Accessory

    init(_ title: String, @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .center) {
            Text(title)
                .font(.flatHeading)
                .foregroundStyle(Color.flatInk)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            accessory
        }
        .frame(minHeight: 26)
        .padding(.top, 16)
        .padding(.bottom, 4)
    }
}

/// A labelled choice: the name, a plain line about what it changes, then
/// the control on its own line so every option stays visible.
struct Setting<Control: View>: View {
    let title: String
    let detail: String
    let help: String
    @ViewBuilder let control: Control

    init(_ title: String, detail: String, help: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.help = help
        self.control = control()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                Text(detail)
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            control
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .help(help)
    }
}

/// Under the page: how the take stands, hearing it with or
/// without the changes, and exporting it. The cleaned copy keeps itself up
/// to date, so there's nothing to apply.
private struct ResultFooter: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    let compare: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                status
                Spacer(minLength: 0)
                buttons
            }
            VStack(alignment: .leading, spacing: 10) {
                status
                buttons
            }
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 6) {
            ResultStatus(take: take)
            wordCheckAction
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            PlayControls(take: take)
            Button {
                model.exporting = take
            } label: {
                Label("Export…", systemImage: "square.and.arrow.down")
                    .frame(minWidth: 96)
            }
            .buttonStyle(.flat)
            .help("Save as M4A, a WAV for an editor, or another format. To send it by Mail or Messages, use Share in the recording's … menu.")
        }
        .controlSize(.large)
        .disabled(model.isTakeInProgress)
    }

    @ViewBuilder
    private var wordCheckAction: some View {
        if !model.checkingWords.contains(take.id), let check = model.wordCheck(for: take), !check.differences.isEmpty {
            Button(action: compare) {
                Label(check.differences.count == 1
                      ? "1 word may differ. Compare to listen."
                      : "\(check.differences.count) words may differ. Compare to listen.",
                      systemImage: "exclamationmark.bubble")
                    .foregroundStyle(Color.flatWarn)
            }
            .buttonStyle(.plain)
            .font(.flatMeta)
        }
    }
}

/// How the take's cleaned copy stands, in a line.
private struct ResultStatus: View {
    @Environment(RecorderModel.self) private var model
    let take: Take

    var body: some View {
        // Counts down while Best quality is worked out.
        TimelineView(.periodic(from: .now, by: model.improving[take.id] == nil ? 3600 : 5)) { context in
            let (title, detail, dot) = parts(now: context.date)
            HStack(spacing: 7) {
                StatusDot(color: dot)
                Text("\(Text(title).fontWeight(.semibold).foregroundStyle(Color.flatInk))\(Text(detail.map { " · \($0)" } ?? ""))")
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func parts(now: Date) -> (String, String?, Color) {
        if let problem = model.resultProblem[take.id] {
            return (model.isCleaned(take) ? "Playing the quick version" : "Couldn't clean this recording", problem, .flatWarn)
        }
        guard model.isCleaned(take) else { return ("Getting it ready…", nil, .flatInk3.opacity(0.6)) }
        if model.improving[take.id] != nil {
            return ("Ready to play", "better quality \(Self.wait(model.improveSecondsLeft(take, now: now)))", .flatGood)
        }
        if model.checkingWords.contains(take.id) { return ("Ready", "checking the words…", .flatGood) }
        if let check = model.wordCheck(for: take), check.differences.isEmpty { return ("Ready", "words match the original", .flatGood) }
        return ("Ready", "changes are saved as you make them", .flatGood)
    }

    static func wait(_ seconds: Double?) -> String {
        guard let seconds, seconds > 5 else { return "in a moment" }
        if seconds < 55 { return "in about \(Int((seconds / 10).rounded(.up)) * 10) s" }
        let minutes = Int((seconds / 60).rounded())
        return minutes <= 1 ? "in about a minute" : "in about \(minutes) minutes"
    }
}

/// Play, and whether it plays the result or the recording as it was made.
/// The switch works while playing, at the same place.
private struct PlayControls: View {
    @Environment(RecorderModel.self) private var model
    let take: Take

    var body: some View {
        @Bindable var model = model
        FlatSegmentedPicker(label: "Hear", selection: $model.hearsOriginal, options: [false, true]) { $0 ? "Original" : "Result" }
            .frame(width: 170)
            .help("Result: the sound as you've set it. Original: the sound as recorded. Your edits apply to both.")
        playButton.buttonStyle(.flatProminent)
    }

    private var playButton: some View {
        let isPlaying = model.isPlaying(take)
        return Button {
            model.toggleCurrentPlayback(take)
        } label: {
            Label(isPlaying ? "Stop" : "Play", systemImage: isPlaying ? "stop.fill" : "play.fill")
                .frame(minWidth: 80)
        }
        .help(isPlaying ? "Stop" : "\(model.currentVersion(of: take).playHelp) (Space pauses)")
    }
}

/// Installs the model a style needs, with its progress.
struct ModelRow: View {
    let model: DownloadedModel
    @Environment(\.openURL) private var openURL

    private var size: String { ByteCountFormatter.string(fromByteCount: model.spec.totalBytes, countStyle: .file) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.state {
            case .ready:
                EmptyView()
            case .notInstalled:
                HStack(spacing: 10) {
                    Text("Best quality and Room sound need a one-time \(size) download.")
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Download") { model.install() }
                        .buttonStyle(.flat)
                        .controlSize(.small)
                }
                licenseLink
            case .downloading(let fraction):
                HStack(spacing: 10) {
                    ProgressView(value: fraction)
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .font(.flatMeta.monospacedDigit())
                        .foregroundStyle(Color.flatInk2)
                        .frame(width: 36, alignment: .trailing)
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(.flat)
                        .controlSize(.small)
                }
            case .installing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Preparing the model for this Mac…")
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 6) {
                    Text(message)
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatRecord)
                    Button("Try Again") { model.install() }
                        .buttonStyle(.flat)
                        .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(Color.flatFill, in: .rect(cornerRadius: 8))
    }

    /// The RE-USE weights' licence (OpenMDW-1.1), shipped with the app.
    @ViewBuilder var licenseLink: some View {
        if let url = CleanModel.licenseURL {
            Button("NVIDIA RE-USE licence (OpenMDW 1.1)") { openURL(url) }
                .buttonStyle(.plain)
                .font(.flatMeta)
                .foregroundStyle(Color.flatInk2)
                .underline()
        }
    }
}

extension CleanOptions {
    /// The starting settings with `style` chosen.
    init(style: Style) {
        self.init()
        self.style = style
    }
}

extension CleanOptions.Style {
    var title: String {
        switch self {
        case .natural: "Fast"
        case .clean: "Best"
        }
    }
}

extension CleanOptions.Strength {
    var title: String {
        switch self {
        case .light: "Light"
        case .medium: "Medium"
        case .strong: "Strong"
        }
    }
}

extension CleanOptions.Amount {
    var title: String {
        switch self {
        case .off: "Off"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }
}

extension CleanOptions.Loudness {
    var title: String {
        switch self {
        case .broadcast: "Broadcast"
        case .standard: "Standard"
        case .loud: "Loud"
        }
    }
}

/// How much to soften sharp "s" sounds, from off to the most.
struct EssesRow: View {
    @Binding var amount: Double

    private var valueText: String {
        amount <= 0 ? "Off" : "\(Int((amount * 100).rounded()))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Soften “s” sounds")
                        .font(.flatLabel)
                        .foregroundStyle(Color.flatInk)
                    Text("Takes the edge off sharp “s” and “sh” sounds. Too far and they start to lisp.")
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Text(valueText)
                    .font(.flatMeta)
                    .monospacedDigit()
                    .foregroundStyle(Color.flatInk2)
                    .frame(minWidth: 40, alignment: .trailing)
            }
            HStack(spacing: 8) {
                Text("Off").font(.flatMeta).foregroundStyle(Color.flatInk3).accessibilityHidden(true)
                Slider(value: $amount, in: 0...1)
                    .controlSize(.small)
                    .accessibilityLabel("Soften “s” sounds")
                    .accessibilityValue(valueText)
                Text("Most").font(.flatMeta).foregroundStyle(Color.flatInk3).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 10)
        .help("A de-esser: turns down 5–9 kHz only while an “s” sounds, by up to 12 dB. 50% is the usual amount.")
    }
}
