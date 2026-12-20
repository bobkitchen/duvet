import SwiftUI
import VoiceoverCore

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
    let take: Take

    private var options: Binding<CleanOptions> {
        Binding(get: { model.options(for: take) }, set: { model.setOptions($0, for: take) })
    }

    private var style: CleanOptions.Style { options.wrappedValue.style }

    /// Wide enough to put Style and Mix beside Sounds and Adjust.
    @State private var isWide = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header

                    if take.scriptCheck != nil || model.checkingScript.contains(take.id) {
                        SectionHeader("Script")
                        ScriptCheckSection(take: take)
                    }

                    SectionHeader("Trim") {
                        Button("Whole Take") { model.setTrim(nil, for: take) }
                            .buttonStyle(.flatQuiet)
                            .font(.system(size: 12, weight: .medium))
                            .disabled(take.trim == nil)
                            .help("Keep all of the take again")
                    }
                    TrimSection(take: take)

                    if isWide {
                        HStack(alignment: .top, spacing: 32) {
                            VStack(alignment: .leading, spacing: 0) { styleAndMix }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .leading, spacing: 0) { soundsAndAdjust }
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        styleAndMix
                        soundsAndAdjust
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 12)
                .disabled(model.cleaning.contains(take.id))
                .onGeometryChange(for: Bool.self) { $0.size.width >= 720 } action: { isWide = $0 }
            }
            .onChange(of: options.wrappedValue) { model.updateMixPreview(take) }
            .onChange(of: take.trim) { model.updateMixPreview(take) }
            .onDisappear { model.stopMixPreview(take) }

            Hairline()
            ActionArea(take: take, compare: compare)
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 16)
        }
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
    private var soundsAndAdjust: some View {
                    SectionHeader("Sounds")
                    SoundsSection(take: take, removeClicks: options.removeClicks)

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
        if let duration = take.duration { parts.append(RecordPrompt.format(duration)) }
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
                detail: style == .studio ? "How much of the rebuilt voice you hear" : "How strongly the level is evened out",
                help: style == .studio
                    ? "Light, Medium and Strong blend in 50 %, 70 % and 85 % of the rebuilt voice, and even out the level more."
                    : "Sets the compression and how hard harsh sounds are held back."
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
            Toggle(isOn: options.tameEsses) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Soften “s” sounds")
                        .font(.flatLabel)
                        .foregroundStyle(Color.flatInk)
                    Text("Sharp “s” and “sh” sounds")
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                }
            }
            .toggleStyle(.flatSwitch)
            .padding(.vertical, 10)
            .help("A de-esser: turns down 5–9 kHz only while an “s” sounds.")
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
                    status(Text("Not cleaned yet").fontWeight(.semibold).foregroundStyle(Color.flatInk), dot: .flatInk3.opacity(0.6))
                } buttons: {
                    cleanButton("Clean Take")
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
                    Text("\(Text(model.changeLabel(take)).fontWeight(.semibold).foregroundStyle(Color.flatInk)) since it was cleaned as \(style.fileLabel)"),
                    dot: .flatWarn
                )
            } buttons: {
                Button("Undo Changes") { model.revertOptions(for: take) }
                    .buttonStyle(.flatQuiet)
                    .font(.system(size: 12, weight: .medium))
                cleanButton("Clean Again")
            }
        } else {
            actionRow {
                VStack(alignment: .leading, spacing: 6) {
                    status(Text("\(Text("Cleaned as \(style.fileLabel)").fontWeight(.semibold).foregroundStyle(Color.flatInk))\(wordCheckText)"), dot: .flatGood)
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
        .help("Make a cleaned copy with these settings (⌘↩). The recording itself is kept as it is.")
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
        case .clean: "Clean"
        case .studio: "Studio"
        }
    }

    /// What the style does, in plain words.
    var summary: String {
        switch self {
        case .natural: "Removes noise and boom with filters. Quick, and your voice stays as recorded."
        case .clean: "A stronger AI noise and echo remover. Your voice stays as recorded; slower."
        case .studio: "Rebuilds your voice to sound studio-recorded, then checks the words. Slowest."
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
