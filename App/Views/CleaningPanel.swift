import SwiftUI
import DuvetCore

/// The cleaning panel beside the takes: how the selected take is cleaned,
/// and the button that cleans it. Drawn like WhoNext's detail column.
struct CleaningPanel: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        if let take = model.selectedTake {
            TakeCleaningPanel(take: take)
                .id(take.id)
        } else {
            ContentUnavailableView(
                "No take selected",
                systemImage: "wand.and.sparkles",
                description: Text("Record a take, then choose here how it's cleaned.")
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

    @AppStorage("editorTab") private var tab: EditorTab = .edit

    var body: some View {
        VStack(spacing: 0) {
            // Stays put while the steps below scroll.
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.bottom, 14)

                TrimSection(take: take, showsControls: false, showsWords: false, selectsChanges: tab == .edit)

                FlatSegmentedPicker(label: "Editor", selection: $tab, options: EditorTab.allCases) { $0.title }
                    .frame(maxWidth: 300)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 14)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Hairline()
            ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch tab {
                    case .edit: editTab
                    case .clean: SoundTab(take: take, options: options)
                    case .check: CheckTab(take: take, compare: compare)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            // The model just arrived: move on to Best quality.
            .onChange(of: model.cleanModel.isReady) { model.updateResult(for: take) }
            // A change opened from the waveform may be out of sight below.
            .onChange(of: transcripts.focused) { _, focused in
                guard focused != nil else { return }
                Task { withAnimation { scroll.scrollTo(EditTab.changeEditorID) } }
            }
            }

            Hairline()
            Group {
                if tab == .edit {
                    EditFooter(take: take) { tab = .clean }
                } else {
                    ResultFooter(take: take, compare: compare)
                }
            }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 16)
        }
    }

    // MARK: Tabs

    private var editTab: some View {
        EditTab(take: take)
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
        parts.append("Settings for this take only")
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

/// Under the Sound and Check steps: how the take stands, hearing it with or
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
            PlayControls(take: take, isProminent: true)
            Button {
                model.exporting = take
            } label: {
                Label("Export…", systemImage: "square.and.arrow.down")
                    .frame(minWidth: 96)
            }
            .buttonStyle(.flat)
            .help("Save as M4A, a WAV for an editor, or another format. To send it by Mail or Messages, use Share in the take's … menu.")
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
            return (model.isCleaned(take) ? "Playing the quick version" : "Couldn't clean this take", problem, .flatWarn)
        }
        guard model.isCleaned(take) else { return ("Getting it ready…", nil, .flatInk3.opacity(0.6)) }
        if model.improving[take.id] != nil {
            return ("Ready to play", "better quality \(Self.wait(model.improveSecondsLeft(take, now: now)))", .flatGood)
        }
        if model.checkingWords.contains(take.id) { return ("Ready", "checking the words…", .flatGood) }
        if let check = model.wordCheck(for: take), check.differences.isEmpty { return ("Ready", "words match the recording", .flatGood) }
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
    var isProminent = false

    var body: some View {
        @Bindable var model = model
        FlatSegmentedPicker(label: "Hear", selection: $model.hearsOriginal, options: [false, true]) { $0 ? "Original" : "Result" }
            .frame(width: 170)
            .help("Result: the sound as you've set it. Original: the recording's own sound. Your edits apply to both.")
        if isProminent {
            playButton.buttonStyle(.flatProminent)
        } else {
            playButton.buttonStyle(.flat)
        }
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

/// Step 1's footer: hear the take, then go on to its sound. Edits are kept
/// as they're made.
private struct EditFooter: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    let next: () -> Void

    /// Cuts inside the kept part, and the seconds they take out.
    private var summary: (count: Int, seconds: Double) {
        let lower = take.trim?.startSeconds ?? 0, upper = take.trim?.endSeconds ?? .infinity
        // A cut can lie wholly in the part trimmed off the end.
        let ranges = Cuts.Map(origin: lower, cuts: (take.cuts ?? []).map(\.seconds)).cuts
            .filter { $0.lowerBound < upper }
            .map { $0.lowerBound...min($0.upperBound, upper) }
        return ((take.cuts ?? []).filter { $0.endSeconds > lower && $0.startSeconds < upper }.count,
                ranges.reduce(0) { $0 + $1.upperBound - $1.lowerBound })
    }

    var body: some View {
        let summary = summary
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                status(summary)
                Spacer(minLength: 0)
                buttons
            }
            VStack(alignment: .leading, spacing: 10) {
                status(summary)
                buttons
            }
        }
    }

    private func status(_ summary: (count: Int, seconds: Double)) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(summary.count > 0 ? Color.flatGood : Color.flatInk3.opacity(0.6))
                .frame(width: 7, height: 7)
            if summary.count > 0 {
                Text("\(Text(summary.count == 1 ? "1 edit" : "\(summary.count) edits").fontWeight(.semibold).foregroundStyle(Color.flatInk)) · \(String(format: "%.1f", summary.seconds)) s shorter · saved as you go")
            } else {
                Text("\(Text("No edits yet").fontWeight(.semibold).foregroundStyle(Color.flatInk)) · tidy up above, or select words to remove")
            }
        }
        .font(.flatMeta)
        .foregroundStyle(Color.flatInk2)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            PlayControls(take: take)
            Button(action: next) {
                Label("Next: Sound", systemImage: "arrow.right")
                    .labelStyle(TrailingIconLabelStyle())
                    .frame(minWidth: 110)
            }
            .buttonStyle(.flatProminent)
            .help("Step 2: background noise, room sound and tone")
        }
        .controlSize(.large)
        .disabled(model.isTakeInProgress)
    }
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.title; configuration.icon }
    }
}

/// The three steps under the waveform.
enum EditorTab: String, CaseIterable {
    case edit, clean, check

    var title: String {
        switch self {
        case .edit: "1  Edit"
        case .clean: "2  Sound"
        case .check: "3  Check"
        }
    }
}

/// Check: how the recording came out (level, clipping, room noise, pace),
/// the cleaned copy's loudness, the word check and the script check.
private struct CheckTab: View {
    @Environment(RecorderModel.self) private var model
    @Environment(TranscriptStore.self) private var transcripts
    let take: Take
    let compare: () -> Void

    @State private var report: RecordingReport?

    private var info: CleanedInfo? { model.cleanedInfo[take.fileName] ?? nil }

    var body: some View {
        SectionHeader("Recording")
        recording
            .task(id: take.fileName) { await analyze() }

        SectionHeader("Result")
        loudness

        if take.scriptCheck != nil || model.checkingScript.contains(take.id) {
            SectionHeader("Script")
            ScriptCheckSection(take: take)
        }

        SectionHeader("Words") {
            if model.isCleaned(take) {
                Button(model.wordCheck(for: take) == nil ? "Check Words" : "Check Again") {
                    Task { await model.checkWords(take) }
                }
                .buttonStyle(.flatQuiet)
                .font(.system(size: 12, weight: .medium))
                .disabled(model.checkingWords.contains(take.id))
                .help("Transcribe the recording and the result and compare the words")
            }
        }
        words
    }

    private func analyze() async {
        let url = model.url(for: take)
        let take = take
        report = await Task.detached(priority: .utility) { () -> RecordingReport? in
            guard let samples = try? CleanRenderer.readMono(url) else { return nil }
            let region = take.region(totalFrames: samples.count)
            let tone = region.roomToneFrames > 0 ? region.roomToneStart..<(region.roomToneStart + region.roomToneFrames) : nil
            return RecordingReport.analyze(samples, sampleRate: CleanRenderer.sampleRate, voice: region.start..<region.end, roomTone: tone)
        }.value
    }

    @ViewBuilder
    private var recording: some View {
        if let report {
            VStack(alignment: .leading, spacing: 0) {
                adviceRow(report)
                Hairline()
                row("Loudness", lufs(report.loudnessLUFS))
                Hairline()
                row("Loudest peak", String(format: "%.1f dBFS", report.peakDB))
                if let tone = report.roomToneDB {
                    Hairline()
                    row("Room noise", String(format: "%.0f dBFS", tone) + roomVerdict(tone))
                }
                if let pace = SpeechPace(words: transcripts.words(for: take.id), within: keptRange) {
                    Hairline()
                    row("Pace", String(format: "%.0f words a minute", pace.wordsPerMinute) + paceVerdict(pace.wordsPerMinute))
                    Hairline()
                    row("Longest pause", String(format: "%.1f s at %@", pace.longestPause, TrimSection.format(pace.longestPauseAt - take.hiddenLeadSeconds)))
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                note("Measuring the recording…")
            }
        }
    }

    private var keptRange: ClosedRange<Double> {
        let rate = CleanRenderer.sampleRate
        let duration = take.duration ?? .infinity
        let lower = max(Double(take.contentStartFrame) / rate, take.trim?.startSeconds ?? 0)
        return lower...max(lower, min(duration, take.trim?.endSeconds ?? duration))
    }

    private func adviceRow(_ report: RecordingReport) -> some View {
        let (icon, color, text): (String, Color, String) = switch report.advice {
        case .clipped(let places):
            ("exclamationmark.triangle.fill", .flatRecord,
             "Clipped in \(places == 1 ? "1 place" : "\(places) places"). Lower your mic gain; cleaning can't undo clipping.")
        case .hot:
            ("exclamationmark.triangle.fill", .flatWarn, "Very close to clipping. Lower your mic gain a little.")
        case .quiet(let raise):
            ("speaker.wave.1.fill", .flatWarn,
             "Recorded quietly. Raise your mic gain by about \(raise) dB, so cleaning needs less boost.")
        case .good:
            ("checkmark.circle.fill", .flatGood, "Good level: loud, with room to spare.")
        }
        return Label {
            Text(text).font(.flatMeta).foregroundStyle(Color.flatInk)
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
        .padding(.vertical, 8)
    }

    private func roomVerdict(_ db: Double) -> String {
        db < -60 ? " · quiet" : db < -48 ? " · some noise" : " · noisy"
    }

    private func paceVerdict(_ wpm: Double) -> String {
        wpm < 120 ? " · unhurried" : wpm <= 170 ? " · conversational" : " · fast"
    }

    @ViewBuilder
    private var words: some View {
        if !model.isCleaned(take) {
            note("You can check the words once the take is ready to play.")
        } else if model.checkingWords.contains(take.id) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                note("Checking the words…")
            }
        } else if let check = model.wordCheck(for: take) {
            if check.differences.isEmpty {
                note("All \(check.wordCount) words match the recording.")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(check.differences.enumerated()), id: \.offset) { index, difference in
                        if index > 0 { Hairline() }
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(TrimSection.format(difference.start))
                                .font(.flatMeta)
                                .monospacedDigit()
                                .foregroundStyle(Color.flatInk3)
                            Text(describe(difference))
                                .font(.flatMeta)
                                .foregroundStyle(Color.flatInk)
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    }
                    Button("Compare to listen", systemImage: "arrow.left.arrow.right", action: compare)
                        .buttonStyle(.flatQuiet)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.top, 6)
                }
            }
        } else {
            note("Not checked yet.")
        }
    }

    private func describe(_ d: WordCheck.Difference) -> String {
        let before = d.original.joined(separator: " ")
        let after = d.cleaned.joined(separator: " ")
        switch d.kind {
        case .changed: return "“\(before)” came out as “\(after)”"
        case .missing: return "“\(before)” is missing"
        case .added: return "“\(after)” was added"
        }
    }

    @ViewBuilder
    private var loudness: some View {
        if let report = info?.report {
            VStack(alignment: .leading, spacing: 0) {
                row("Recording", lufs(report.inputLUFS))
                Hairline()
                row("Result", lufs(report.outputLUFS) + (report.reachedTarget ? "" : " · under the target, so it isn't squashed"))
                Hairline()
                row("Loudest peak", String(format: "%.1f dBTP", report.outputTruePeakDB))
                Hairline()
                row("Raised by", String(format: "%.1f dB", report.gainDB))
                Hairline()
                row("Peaks limited by", String(format: "%.1f dB", report.limitedDB))
            }
        } else {
            note("You'll see how loud it comes out once the take is ready to play.")
        }
    }

    private func lufs(_ value: Double) -> String {
        value.isFinite ? String(format: "%.1f LUFS", value) : "Silent"
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.flatLabel).foregroundStyle(Color.flatInk)
            Spacer()
            Text(value).font(.flatMeta).monospacedDigit().foregroundStyle(Color.flatInk2)
        }
        .padding(.vertical, 8)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.flatMeta)
            .foregroundStyle(Color.flatInk2)
            .padding(.vertical, 6)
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
