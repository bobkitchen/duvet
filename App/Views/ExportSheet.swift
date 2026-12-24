import AppKit
import SwiftUI
import DuvetCore

/// Exports one take. Where it's going decides the rest; everything that can
/// be changed is under Options.
struct ExportSheet: View {
    let take: Take
    @Environment(RecorderModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showsExportOptions") private var showsOptions = false
    @State private var waitsForBest = true
    @State private var export: Task<Void, Never>?
    @State private var error: String?

    private var settings: ExportSettings { model.exportSettings }
    private var includesResult: Bool { settings.choices.parts.contains(.cleaned) }
    private var showsWaitChoice: Bool { includesResult && model.isImproving(take) }

    var body: some View {
        @Bindable var model = model

        VStack(alignment: .leading, spacing: 0) {
            Text("Export \u{201C}\(take.name)\u{201D}").font(.flatTitle).foregroundStyle(Color.flatInk)
                .lineLimit(1)
                .padding(20)
                .task {
                    // Each export starts as the recording plays: a choice for
                    // the last one must not change this one unnoticed.
                    model.exportSettings.choices.loudness = nil
                    model.updateResult(for: take)
                }

            Hairline()

            VStack(alignment: .leading, spacing: 14) {
                FlatSegmentedPicker(
                    label: "Export for", selection: $model.exportSettings.preset,
                    options: ExportSettings.Preset.allCases
                ) { $0.title }
                Text(settings.preset.detail)
                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
                if includesResult { loudness }
                if showsWaitChoice { waitChoice }
                optionsToggle
                if showsOptions {
                    // Scrolls, so the sheet and its buttons still fit the
                    // smallest window, with a second line of names or an error.
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) { options }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: showsWaitChoice ? 152 : 200)
                }
            }
            .padding(20)
            .disabled(export != nil)

            Hairline()

            VStack(alignment: .leading, spacing: 6) {
                if settings.parts.isEmpty {
                    Text("Choose at least one file, under Options.").font(.flatMeta).foregroundStyle(Color.flatInk2)
                } else {
                    let names = Exporter.plannedNames(takeName: take.name, settings: settings)
                    Text(names.count == 1 ? "File" : "\(names.count) files").font(.flatCaption).foregroundStyle(Color.flatInk3)
                    Text(names.joined(separator: ", "))
                        .font(.flatMeta).foregroundStyle(Color.flatInk)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(names.joined(separator: "\n"))
                }
                if let error {
                    Text(error).font(.flatMeta).foregroundStyle(Color.flatRecord)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if export != nil { progress }
                Spacer()
                Button("Cancel") {
                    export?.cancel()
                    dismiss()
                }
                .buttonStyle(.flat)
                .keyboardShortcut(.cancelAction)
                Button("Export…") { chooseFolderAndExport() }
                    .buttonStyle(.flatProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(export != nil || settings.parts.isEmpty)
            }
            .controlSize(.large)
            .padding(.horizontal, 20).padding(.bottom, 20)
        }
        .frame(width: 480)
        .background(Color.flatWindow)
        .tint(.flatInk)
    }

    /// Said when the recording can't get as loud as was asked for.
    private func shortfall(at loudness: CleanOptions.Loudness) -> String {
        guard loudness == model.appliedOptions(for: take).loudness, model.isAsLoudAsItGoes(take),
              let reached = (model.cleanedInfo[take.fileName] ?? nil)?.report.outputLUFS else { return "" }
        return ". This one stays at \u{2212}\(Int((-reached).rounded())), as loud as it goes without distorting"
    }

    private var loudness: some View {
        // Nil is as it plays: Podcast, unless Claude set the recording to another.
        let chosen = settings.choices.loudness ?? model.options(for: take).loudness
        return VStack(alignment: .leading, spacing: 6) {
            LabeledRow("Loudness") {
                FlatSegmentedPicker(
                    label: "Loudness",
                    selection: Binding(get: { chosen }, set: { model.exportSettings.choices.loudness = $0 == model.options(for: take).loudness ? nil : $0 }),
                    options: CleanOptions.Loudness.allCases
                ) { $0.title }
            }
            Text(chosen.detail + shortfall(at: chosen))
                .font(.flatMeta).foregroundStyle(Color.flatInk2)
                .padding(.leading, 82)
        }
    }

    // MARK: Waiting

    private var waitChoice: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            PartToggle(
                title: "Wait for the finishing touches",
                detail: "They take out the room echo, and are still being worked out\(timeLeft(context.date)). Turn this off to export without them now.",
                isOn: $waitsForBest
            )
        }
    }

    private func timeLeft(_ now: Date) -> String {
        guard let seconds = model.improveSecondsLeft(take, now: now) else { return "" }
        if seconds < 10 { return ", almost done" }
        if seconds < 90 { return ", about \(Int((seconds / 10).rounded(.up)) * 10) seconds left" }
        return ", about \(Int((seconds / 60).rounded(.up))) minutes left"
    }

    private var progress: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(waitsForBest && showsWaitChoice
                     ? "Waiting for the finishing touches\(timeLeft(context.date))…"
                     : model.cleaning.contains(take.id) ? "Getting it ready…" : "Exporting…")
                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Options

    private var optionsToggle: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showsOptions.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(showsOptions ? 90 : 0))
                    Text("Options").font(.flatLabel)
                    if !showsOptions {
                        Text(summary).font(.flatMeta).foregroundStyle(Color.flatInk2).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.flatInk)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsOptions ? "Open" : "Closed")
            if settings.isCustomised {
                Button("Reset") { model.exportSettings.resetChoices() }
                    .buttonStyle(.flatQuiet)
                    .font(.system(size: 12, weight: .medium))
                    .help("Go back to what suits \u{201C}\(settings.preset.title)\u{201D}")
            }
        }
        .frame(minHeight: 24)
    }

    /// What the options come to, for when they're closed.
    private var summary: String {
        var parts = [settings.format.title]
        if let encoding = settings.encoding { parts.append(encoding.title) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var options: some View {
        @Bindable var model = model
        LabeledRow("Format") {
            FlatSegmentedPicker(
                label: "Format", selection: $model.exportSettings.choices.format,
                options: ExportFormat.allCases
            ) { $0.title }
        }
        let encodings = settings.format.encodings
        if !encodings.isEmpty {
            LabeledRow("Bit depth") {
                FlatSegmentedPicker(
                    label: "Bit depth",
                    selection: Binding(
                        get: { settings.encoding ?? .int24 },
                        set: { model.exportSettings.choices.encoding = $0 }
                    ),
                    options: encodings
                ) { $0.title }
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("Include").font(.flatCaption).foregroundStyle(Color.flatInk3)
            PartToggle(title: "Result", detail: "With your edits and sound settings", isOn: partBinding(.cleaned))
            PartToggle(title: "Original recording", detail: "Untouched, quiet start included", isOn: partBinding(.original))
            PartToggle(
                title: "Before loudness",
                detail: "Noise and boom removed, with no compression or loudness, for the editor to finish",
                isOn: partBinding(.unmastered)
            )
            PartToggle(
                title: "Stems",
                detail: model.cleanModel.isReady
                    ? "Original, voice, echo and noise as four matching 24-bit WAVs, for the editor to mix"
                    : "Needs the one-time download, under Sound",
                isOn: partBinding(.stems)
            )
            .disabled(!model.cleanModel.isReady)
            PartToggle(
                title: "Settings file (.json)",
                detail: "The sound settings and levels, beside each result file",
                isOn: $model.exportSettings.choices.settingsFile
            )
        }
        .padding(.top, 4)
    }

    private func partBinding(_ part: ExportPart) -> Binding<Bool> {
        Binding(
            get: { model.exportSettings.choices.parts.contains(part) },
            set: { on in
                if on { model.exportSettings.choices.parts.insert(part) } else { model.exportSettings.choices.parts.remove(part) }
            }
        )
    }

    private func chooseFolderAndExport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export Here"
        panel.message = "Choose where to save \(Exporter.plannedNames(takeName: take.name, settings: settings).count == 1 ? "the file" : "the files")."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        error = nil
        export = Task {
            defer { export = nil }
            do {
                let files = try await model.export(take, to: folder, waitingForBest: waitsForBest)
                NSWorkspace.shared.activateFileViewerSelecting(files)
                dismiss()
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct LabeledRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.flatLabel).foregroundStyle(Color.flatInk).frame(width: 70, alignment: .leading)
            content
            Spacer(minLength: 0)
        }
    }
}

private struct PartToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.flatLabel).foregroundStyle(Color.flatInk)
                Text(detail).font(.flatMeta).foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
    }
}

extension ExportSettings.Preset {
    var title: String {
        switch self {
        case .send: "To Send"
        case .editor: "For an Editor"
        }
    }

    var detail: String {
        switch self {
        case .send: "To share by Mail, Messages or WhatsApp."
        case .editor: "For Pro Tools, Premiere, Resolve or Logic."
        }
    }
}

extension ExportFormat {
    var title: String {
        switch self {
        case .wav: "WAV"
        case .aiff: "AIFF"
        case .flac: "FLAC"
        case .alac: "Apple Lossless"
        case .m4a: "M4A"
        }
    }
}

extension PCMEncoding {
    var title: String {
        switch self {
        case .int16: "16-bit"
        case .int24: "24-bit"
        case .float32: "32-bit float"
        }
    }
}

extension CleanOptions.Loudness {
    var detail: String {
        switch self {
        case .broadcast: "\u{2212}23 LUFS. Quieter, to leave room for music"
        case .standard: "\u{2212}16 LUFS, for podcasts and voice messages"
        case .loud: "\u{2212}14 LUFS. Louder, for phones in noisy places"
        }
    }
}
