import SwiftUI
import VoiceoverCore

/// The cleaning panel beside the takes: how the selected take is cleaned,
/// and the button that cleans it.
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

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent {
                        EmptyView()
                    } label: {
                        Text(take.name)
                            .font(.headline)
                            .lineLimit(1)
                        Text("Settings for this take only")
                    }
                }
                Section {
                    ForEach(CleanOptions.Style.allCases, id: \.self) { choice in
                        StyleChoice(style: choice, isSelected: style == choice) {
                            options.wrappedValue.style = choice
                        }
                    }
                    if let downloaded = model.model(for: style), !downloaded.isReady {
                        ModelRow(style: style, model: downloaded)
                    }
                } header: {
                    Text("Style")
                }

                Section {
                    adjustments
                } header: {
                    HStack {
                        Text("Adjust")
                        Spacer()
                        Button("Defaults") { options.wrappedValue = CleanOptions(style: style) }
                            .buttonStyle(.link)
                            .font(.callout)
                            .disabled(options.wrappedValue == CleanOptions(style: style))
                            .help("Put Strength, Background noise, Room boom, “s” sounds and Loudness back to how they start")
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(model.cleaning.contains(take.id))

            Divider()
            ActionArea(take: take, compare: compare)
                .padding(16)
        }
    }

    @ViewBuilder
    private var adjustments: some View {
        Setting(
            "Strength",
            detail: style == .studio ? "How much of the rebuilt voice you hear" : "How strongly the level is evened out",
            help: style == .studio
                ? "Light, Medium and Strong blend in 50 %, 70 % and 85 % of the rebuilt voice, and even out the level more."
                : "Sets the compression and how hard harsh sounds are held back."
        ) {
            Picker("Strength", selection: options.strength) {
                ForEach(CleanOptions.Strength.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        Setting(
            "Background noise",
            detail: style == .clean ? "Hum, hiss, traffic and echo" : "Hum, hiss, fans and traffic",
            help: "How far background sound is pulled down: Low by 12 dB, Medium by 24 dB, High removes all it can but can sound processed. Off leaves it."
        ) {
            Picker("Background noise", selection: options.reduceNoise) {
                ForEach(CleanOptions.Amount.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        Setting(
            "Room boom",
            detail: "A hollow, muddy sound from a small room or a close mic",
            help: "Cuts the low-mid frequencies (about 150–250 Hz) that make a voice sound boomy."
        ) {
            Picker("Room boom", selection: options.reduceBoom) {
                ForEach(CleanOptions.Amount.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        Toggle(isOn: options.tameEsses) {
            Text("Soften “s” sounds")
            Text("Sharp “s” and “sh” sounds")
        }
        .help("A de-esser: turns down 5–9 kHz only while an “s” sounds.")
        Setting(
            "Loudness",
            detail: "Loud suits phones in noisy places",
            help: "Standard is −16 LUFS, Loud −14 LUFS. Peaks stay below −1 dBTP either way."
        ) {
            Picker("Loudness", selection: options.loudness) {
                ForEach(CleanOptions.Loudness.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
    }

    private func compare() {
        model.openComparison(take)
        openWindow(id: CompareWindow.id)
    }
}

/// One style: a radio choice with a line saying what it does.
private struct StyleChoice: View {
    let style: CleanOptions.Style
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .imageScale(.medium)
                VStack(alignment: .leading, spacing: 2) {
                    Text(style.title)
                        .fontWeight(isSelected ? .semibold : .regular)
                    Text(style.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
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
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            control
                .pickerStyle(.segmented)
                .labelsHidden()
        }
        .padding(.vertical, 2)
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
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            } else if model.isCleaned(take) {
                cleanedState
            } else {
                status("Not cleaned yet", systemImage: "circle.dashed", tint: .secondary)
                cleanButton("Clean Take")
            }
            if modelMissing, !model.cleaning.contains(take.id) {
                Text("Download the \(options.style.fileLabel) model above to clean with this style.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var cleanedState: some View {
        let style = model.cleanedStyles[take.fileName] ?? .natural
        if model.cleanedWithOtherSettings(take) {
            status("Settings changed since it was cleaned as \(style.fileLabel)", systemImage: "arrow.triangle.2.circlepath", tint: .orange)
            cleanButton("Clean Again")
            Button("Undo Changes") { model.revertOptions(for: take) }
                .buttonStyle(.link)
                .font(.callout)
        } else {
            status("Cleaned as \(style.fileLabel)", systemImage: "checkmark.circle.fill", tint: .green)
            wordCheckStatus
            HStack {
                Button {
                    model.toggleCleanedPlayback(take)
                } label: {
                    Label(isPlayingCleaned ? "Stop" : "Play Cleaned", systemImage: isPlayingCleaned ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                Button {
                    compare()
                } label: {
                    Label("Compare", systemImage: "square.split.2x1")
                        .frame(maxWidth: .infinity)
                }
                .help("Switch between before and after, at the same loudness")
            }
            .controlSize(.large)
            .disabled(model.isTakeInProgress)
        }
    }

    @ViewBuilder
    private var wordCheckStatus: some View {
        if model.checkingWords.contains(take.id) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Checking the words…").font(.callout).foregroundStyle(.secondary)
            }
        } else if let check = model.wordCheck(for: take) {
            if check.differences.isEmpty {
                Label("Words match the recording", systemImage: "text.badge.checkmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Button(action: compare) {
                    Label(check.differences.count == 1
                          ? "1 word may differ. Compare to listen."
                          : "\(check.differences.count) words may differ. Compare to listen.",
                          systemImage: "exclamationmark.bubble")
                }
                .buttonStyle(.link)
                .font(.callout)
                .foregroundStyle(.orange)
            }
        }
    }

    private func status(_ text: String, systemImage: String, tint: Color) -> some View {
        Label {
            Text(text).foregroundStyle(.primary)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(tint)
        }
        .font(.callout)
    }

    private func cleanButton(_ title: String) -> some View {
        Button {
            Task { await model.clean(take) }
        } label: {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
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
        VStack(alignment: .leading, spacing: 6) {
            switch model.state {
            case .ready:
                EmptyView()
            case .notInstalled:
                HStack {
                    Text("\(style.fileLabel) needs a one-time \(size) download.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Download") { model.install() }
                }
                licenseLink
            case .downloading(let fraction):
                HStack {
                    ProgressView(value: fraction)
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .font(.callout.monospacedDigit())
                        .frame(width: 40, alignment: .trailing)
                    Button("Cancel") { model.cancel() }
                        .controlSize(.small)
                }
            case .installing:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Preparing the model for this Mac…").font(.callout)
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 4) {
                    Text(message).font(.callout).foregroundStyle(.red)
                    Button("Try Again") { model.install() }
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// The RE-USE weights' licence (OpenMDW-1.1), shipped with the app.
    @ViewBuilder var licenseLink: some View {
        if style == .clean, let url = CleanModel.licenseURL {
            Button("NVIDIA RE-USE licence (OpenMDW 1.1)") { openURL(url) }
                .buttonStyle(.link)
                .font(.callout)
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
        case .standard: "Standard"
        case .loud: "Loud"
        }
    }
}
