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

    private var style: CleanOptions.Style { options.wrappedValue.style }

    /// Wide enough to put two columns side by side.
    @State private var isWide = false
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
            .disabled(model.cleaning.contains(take.id))

            Hairline()
            ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch tab {
                    case .edit: editTab
                    case .clean: cleanTab
                    case .check: CheckTab(take: take, compare: compare)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .disabled(model.cleaning.contains(take.id))
                .onGeometryChange(for: Bool.self) { $0.size.width >= 720 } action: { isWide = $0 }
            }
            .onChange(of: options.wrappedValue) { model.updateMixPreview(take) }
            .onChange(of: take.trim) { model.updateMixPreview(take) }
            .onDisappear { model.stopMixPreview(take) }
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
                    ActionArea(take: take, compare: compare)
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

    @ViewBuilder
    private var cleanTab: some View {
        if isWide {
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 0) { styleAndMix }
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) { adjust; sounds }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            styleAndMix
            adjust
            sounds
        }
    }

    @ViewBuilder
    private var sounds: some View {
        SectionHeader("Sounds")
        SoundsSection(take: take, removeClicks: options.removeClicks)
    }

    @ViewBuilder
    private var styleAndMix: some View {
                    SectionHeader("Style")
                    VStack(spacing: 2) {
                        ForEach(CleanOptions.Style.allCases, id: \.self) { choice in
                            StyleChoice(style: choice, isSelected: style == choice) {
                                options.wrappedValue.style = choice
                            }
                        }
                    }
                    .padding(.horizontal, -10)
                    if let downloaded = model.model(for: style), !downloaded.isReady {
                        ModelRow(style: style, model: downloaded)
                            .padding(.top, 8)
                    }

                    if style == .clean, model.cleanModel.isReady {
                        SectionHeader("Mix") {
                            Button("Defaults") { options.wrappedValue.mix = CleanOptions.Mix() }
                                .buttonStyle(.flatQuiet)
                                .font(.system(size: 12, weight: .medium))
                                .disabled(options.wrappedValue.mix == CleanOptions.Mix())
                                .help("Voice all the way up, Room echo and Background noise at −24 dB")
                        }
                        MixSection(take: take, mix: options.mix)
                    }
    }

    @ViewBuilder
    private var adjust: some View {
                    SectionHeader("Adjust") {
                        Button("Defaults") { options.wrappedValue = adjustDefaults }
                            .buttonStyle(.flatQuiet)
                            .font(.system(size: 12, weight: .medium))
                            .disabled(options.wrappedValue == adjustDefaults)
                            .help(style == .clean
                                ? "Put Strength, Room boom, “s” sounds and Loudness back to how they start"
                                : "Put Strength, Background noise, Room boom, “s” sounds and Loudness back to how they start")
                    }
                    adjustments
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

    @ViewBuilder
    private var adjustments: some View {
        VStack(alignment: .leading, spacing: 0) {
            Setting(
                "Strength",
                detail: "How strongly the level is evened out",
                help: "Sets the compression and how hard harsh sounds are held back."
            ) {
                FlatSegmentedPicker(label: "Strength", selection: options.strength, options: CleanOptions.Strength.allCases) { $0.title }
            }
            if style != .clean {
                Hairline()
                backgroundNoise
            }
            Hairline()
            Setting(
                "Room boom",
                detail: "A hollow, muddy sound from a small room or a close mic",
                help: "Cuts the low-mid frequencies (about 150–250 Hz) that make a voice sound boomy."
            ) {
                FlatSegmentedPicker(label: "Room boom", selection: options.reduceBoom, options: CleanOptions.Amount.allCases) { $0.title }
            }
            Hairline()
            EssesRow(amount: options.esses)
            Hairline()
            Setting(
                "Loudness",
                detail: "Loud suits phones in noisy places; Broadcast suits an editor mixing with music",
                help: "Broadcast is −23 LUFS (EBU R128), Standard −16 LUFS, Loud −14 LUFS. Peaks stay below −1 dBTP in every case."
            ) {
                FlatSegmentedPicker(label: "Loudness", selection: options.loudness, options: CleanOptions.Loudness.allCases) { $0.title }
            }
        }
    }

    /// The starting settings for this style, keeping the Clean style's mix
    /// (which has its own Defaults button) and the Sounds section's switch.
    private var adjustDefaults: CleanOptions {
        var defaults = CleanOptions(style: style)
        defaults.mix = options.wrappedValue.mix
        defaults.removeClicks = options.wrappedValue.removeClicks
        return defaults
    }

    private var backgroundNoise: some View {
        Setting(
            "Background noise",
            detail: "Hum, hiss, fans and traffic",
            help: "How far background sound is pulled down: Low by 12 dB, Medium by 24 dB, High removes all it can but can sound processed. Off leaves it."
        ) {
            FlatSegmentedPicker(label: "Background noise", selection: options.reduceNoise, options: CleanOptions.Amount.allCases) { $0.title }
        }
    }

    private func compare() {
        model.openComparison(take)
        openWindow(id: CompareWindow.id)
    }
}

/// A section title, with an optional control at its right.
private struct SectionHeader<Accessory: View>: View {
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

/// One style: a selectable row with a line saying what it does.
private struct StyleChoice: View {
    let style: CleanOptions.Style
    let isSelected: Bool
    let select: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: select) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle()
                    .strokeBorder(isSelected ? Color.flatInk : Color.flatInk3, lineWidth: isSelected ? 4.5 : 1.5)
                    .frame(width: 14, height: 14)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                VStack(alignment: .leading, spacing: 2) {
                    Text(style.title)
                        .font(.flatHeading)
                        .foregroundStyle(Color.flatInk)
                    Text(style.summary)
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isSelected ? Color.flatSelection : (isHovered ? Color.flatFill : .clear),
                in: .rect(cornerRadius: 8)
            )
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityHint(style.summary)
    }
}

/// A labelled choice: the name, a plain line about what it changes, then
/// the control on its own line so every option stays visible.
private struct Setting<Control: View>: View {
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

/// The take's state and the one thing to do next: Clean, Clean Again, or
/// listen to and compare the result.
private struct ActionArea: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    let compare: () -> Void

    private var options: CleanOptions { model.options(for: take) }
    private var neededModel: DownloadedModel? { model.model(for: options.style) }
    private var modelMissing: Bool { neededModel.map { !$0.isReady } ?? false }
    private var isPlayingCleaned: Bool { model.player.playingID == take.cleanedPlaybackID }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.cleaning.contains(take.id) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(options.style == .natural ? "Cleaning…" : "Cleaning… this takes a few seconds")
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                }
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            } else if model.isCleaned(take) {
                cleanedState
            } else {
                actionRow {
                    status(Text("Original only").fontWeight(.semibold).foregroundStyle(Color.flatInk), dot: .flatInk3.opacity(0.6))
                } buttons: {
                    cleanButton("Clean")
                }
            }
            if modelMissing, !model.cleaning.contains(take.id) {
                Text("Download the \(options.style.fileLabel) model above to clean with this style.")
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
            }
        }
    }

    @ViewBuilder
    private var cleanedState: some View {
        let style = model.cleanedStyles[take.fileName] ?? .natural
        if model.cleanedWithOtherSettings(take) {
            actionRow {
                status(
                    Text("\(Text("Changes not applied").fontWeight(.semibold).foregroundStyle(Color.flatInk)) · \(model.changeLabel(take))"),
                    dot: .flatWarn
                )
            } buttons: {
                Button("Revert") { model.revertOptions(for: take) }
                    .buttonStyle(.flatQuiet)
                    .font(.system(size: 12, weight: .medium))
                cleanButton("Apply Changes")
            }
        } else {
            actionRow {
                VStack(alignment: .leading, spacing: 6) {
                    status(Text("\(Text("Cleaned · \(style.fileLabel)").fontWeight(.semibold).foregroundStyle(Color.flatInk))\(wordCheckText)"), dot: .flatGood)
                    wordCheckAction
                }
            } buttons: {
                Group {
                    Button {
                        model.toggleCleanedPlayback(take)
                    } label: {
                        Label(isPlayingCleaned ? "Stop" : "Play Cleaned", systemImage: isPlayingCleaned ? "stop.fill" : "play.fill")
                            .frame(minWidth: 120)
                    }
                    .buttonStyle(.flatProminent)
                    Button {
                        compare()
                    } label: {
                        Label("Compare", systemImage: "arrow.left.arrow.right")
                            .frame(minWidth: 96)
                    }
                    .buttonStyle(.flat)
                    .help("Switch between before and after, at the same loudness")
                }
                .disabled(model.isTakeInProgress)
                Button {
                    model.exporting = take
                } label: {
                    Label("Export…", systemImage: "square.and.arrow.down")
                        .frame(minWidth: 96)
                }
                .buttonStyle(.flat)
                .help("Save as M4A, a WAV for an editor, or another format. To send it by Mail or Messages, use Share in the take's … menu.")
            }
        }
    }

    /// The status on the left and the buttons on the right, on one line when
    /// they fit; otherwise the buttons go under the status.
    private func actionRow<Status: View, Buttons: View>(
        @ViewBuilder status: () -> Status,
        @ViewBuilder buttons: () -> Buttons
    ) -> some View {
        let status = status()
        let buttons = HStack(spacing: 8) { buttons() }.controlSize(.large)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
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

    /// " · Words match the recording", or nothing while unknown.
    private var wordCheckText: Text {
        if model.checkingWords.contains(take.id) { return Text(" · Checking the words…") }
        if let check = model.wordCheck(for: take), check.differences.isEmpty { return Text(" · Words match the recording") }
        return Text("")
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

    private func status(_ text: Text, dot: Color) -> some View {
        HStack(spacing: 7) {
            StatusDot(color: dot)
            text
                .font(.flatMeta)
                .foregroundStyle(Color.flatInk2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func cleanButton(_ title: String) -> some View {
        Button {
            Task { await model.clean(take) }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                Text("⌘↩").opacity(0.55)
            }
            .frame(minWidth: 140)
        }
        .buttonStyle(.flatProminent)
        .controlSize(.large)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(model.isTakeInProgress || modelMissing)
        .help("Clean with these settings (⌘↩). The original is kept as it is.")
    }
}

/// Installs the model a style needs, with its progress.
private struct ModelRow: View {
    let style: CleanOptions.Style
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
                    Text("\(style.fileLabel) needs a one-time \(size) download.")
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
        if style == .clean, let url = CleanModel.licenseURL {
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
        case .natural: "Natural"
        case .clean: "Deep"
        }
    }

    /// What the style does, in plain words.
    var summary: String {
        switch self {
        case .natural: "Removes noise and boom with filters. Quick, and your voice stays as recorded."
        case .clean: "A stronger AI noise and echo remover. Your voice stays as recorded; slower."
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

/// Step 1's footer: hear the whole take as edited, before any cleaning,
/// then go on to cleaning. Edits are kept as they're made.
private struct EditFooter: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    let next: () -> Void

    private var isPlaying: Bool { model.isPlaying(take) }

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
            Button {
                model.toggleCurrentPlayback(take)
            } label: {
                Label(isPlaying ? "Stop" : "Play", systemImage: isPlaying ? "stop.fill" : "play.fill")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.flat)
            .help(isPlaying ? "Stop" : "\(model.currentVersion(of: take).playHelp) (Space pauses)")
            Button(action: next) {
                Label("Next: Clean", systemImage: "arrow.right")
                    .labelStyle(TrailingIconLabelStyle())
                    .frame(minWidth: 110)
            }
            .buttonStyle(.flatProminent)
            .help("Step 2: choose how the take is cleaned")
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
        case .clean: "2  Clean"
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

        SectionHeader("Cleaned")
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
                .help("Transcribe the recording and the cleaned copy and compare the words")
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
            note("Clean the take, then check that every word came through.")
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
                row("Cleaned", lufs(report.outputLUFS) + (report.reachedTarget ? "" : " · under the target, so it isn't squashed"))
                Hairline()
                row("Loudest peak", String(format: "%.1f dBTP", report.outputTruePeakDB))
                Hairline()
                row("Raised by", String(format: "%.1f dB", report.gainDB))
                Hairline()
                row("Peaks limited by", String(format: "%.1f dB", report.limitedDB))
            }
        } else {
            note("Clean the take to see how loud it comes out.")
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
private struct EssesRow: View {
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
