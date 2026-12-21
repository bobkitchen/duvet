import AppKit
import SwiftUI
import VoiceoverCore

/// Exports one take: an M4A to send, a Broadcast WAV for an editor, or any
/// format and set of files.
struct ExportSheet: View {
    let take: Take
    @Environment(RecorderModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        @Bindable var model = model
        let settings = model.exportSettings
        let cleaned = model.isCleaned(take)
        let cleaning = model.cleaning.contains(take.id)
        let style = model.exportJob(for: take, to: model.cleanedFolder).style
        let needsClean = settings.resolvedParts.contains(.cleaned) && !cleaned

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Export “\(take.name)”").font(.flatTitle).foregroundStyle(Color.flatInk)
                Text(cleaned ? "Cleaned · \(style.fileLabel)" : "Original only")
                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
            }
            .padding(20)

            Hairline()

            VStack(alignment: .leading, spacing: 14) {
                FlatSegmentedPicker(
                    label: "Export for", selection: $model.exportSettings.preset,
                    options: ExportSettings.Preset.allCases
                ) { $0.title }
                Text(settings.preset.detail)
                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)

                if settings.preset == .custom {
                    LabeledRow("Format") {
                        FlatSegmentedPicker(
                            label: "Format", selection: $model.exportSettings.format,
                            options: ExportFormat.allCases
                        ) { $0.title }
                    }
                    let encodings = settings.format.encodings
                    if !encodings.isEmpty {
                        LabeledRow("Bit depth") {
                            FlatSegmentedPicker(
                                label: "Bit depth",
                                selection: Binding(
                                    get: { settings.format.supported(model.exportSettings.encoding) ?? .int24 },
                                    set: { model.exportSettings.encoding = $0 }
                                ),
                                options: encodings
                            ) { $0.title }
                        }
                    }
                }

                if settings.preset != .send {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Include").font(.flatCaption).foregroundStyle(Color.flatInk3)
                        PartToggle(
                            title: "Cleaned (\(style.fileLabel))",
                            detail: cleaned ? "As cleaned in the app" : "Clean the take first",
                            isOn: partBinding(.cleaned)
                        )
                        .disabled(!cleaned)
                        PartToggle(title: "Original recording", detail: "Untouched, quiet start included", isOn: partBinding(.original))
                        PartToggle(
                            title: "Cleaned, before loudness",
                            detail: "Noise and boom removed, with no compression or loudness, for the editor to finish",
                            isOn: partBinding(.unmastered)
                        )
                        PartToggle(
                            title: "Stems",
                            detail: model.cleanModel.isReady
                                ? "Original, voice, echo and noise as four matching 24-bit WAVs, for the editor to mix"
                                : "Needs the Deep model: download it in the Deep style",
                            isOn: partBinding(.stems)
                        )
                        .disabled(!model.cleanModel.isReady)
                        PartToggle(
                            title: "Settings file (.json)",
                            detail: "The cleaning settings and levels, beside each cleaned file",
                            isOn: $model.exportSettings.settingsFile
                        )
                    }
                    .padding(.top, 4)
                }
            }
            .padding(20)

            Hairline()

            VStack(alignment: .leading, spacing: 6) {
                if needsClean {
                    Text("This take isn't cleaned yet. Clean it first, or choose the original under For an Editor or Custom.")
                        .font(.flatMeta).foregroundStyle(Color.flatInk2)
                        .fixedSize(horizontal: false, vertical: true)
                } else if settings.resolvedParts.isEmpty {
                    Text("Choose at least one file.").font(.flatMeta).foregroundStyle(Color.flatInk2)
                } else {
                    Text("Files").font(.flatCaption).foregroundStyle(Color.flatInk3)
                    ForEach(Exporter.plannedNames(takeName: take.name, style: style, settings: settings), id: \.self) { name in
                        Text(name).font(.flatMeta).foregroundStyle(Color.flatInk).lineLimit(1).truncationMode(.middle)
                    }
                }
                if let error {
                    Text(error).font(.flatMeta).foregroundStyle(Color.flatRecord)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if busy || cleaning {
                    ProgressView().controlSize(.small)
                    Text(cleaning ? "Cleaning…" : "Exporting…").font(.flatMeta).foregroundStyle(Color.flatInk2)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.flat)
                    .keyboardShortcut(.cancelAction)
                if needsClean {
                    Button("Clean Take") { Task { await model.clean(take) } }
                        .buttonStyle(.flatProminent)
                        .disabled(cleaning)
                } else {
                    Button("Export…") { chooseFolderAndExport() }
                        .buttonStyle(.flatProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy || settings.resolvedParts.isEmpty)
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 20).padding(.bottom, 20)
        }
        .frame(width: 480)
        .background(Color.flatWindow)
        .tint(.flatInk)
    }

    private func partBinding(_ part: ExportPart) -> Binding<Bool> {
        Binding(
            get: { model.exportSettings.parts.contains(part) },
            set: { on in
                if on { model.exportSettings.parts.insert(part) } else { model.exportSettings.parts.remove(part) }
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
        panel.message = "Choose where to save the exported files."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let files = try await model.export(take, to: folder)
                NSWorkspace.shared.activateFileViewerSelecting(files)
                dismiss()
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
        case .custom: "Custom"
        }
    }

    var detail: String {
        switch self {
        case .send: "An M4A (AAC, 256 kbps) of the cleaned take. It plays everywhere: Mail, Messages, WhatsApp."
        case .editor: "A 48 kHz, 24-bit WAV with the take's name, date and cleaning settings inside (Broadcast WAV). Pro Tools, Premiere, Resolve and Logic all read it."
        case .custom: "Lossless formats keep every detail; M4A is the smallest file."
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
