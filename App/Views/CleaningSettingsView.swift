import SwiftUI
import VoiceoverCore

/// The cleaning panel. Choices are remembered on this Mac and apply the next
/// time a take is cleaned.
struct CleaningSettingsView: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Picker("Style", selection: $model.cleanOptions.style) {
                ForEach(CleanOptions.Style.allCases, id: \.self) { style in
                    Text(style.title).tag(style)
                }
            }
            .help("Natural cleans with filters and noise removal; your voice isn't re-created. Clean removes noise with a newer AI model, still without re-creating your voice. Studio also re-creates your voice as if recorded in a studio.")

            if let downloaded = model.model(for: model.cleanOptions.style) {
                ModelRow(style: model.cleanOptions.style, model: downloaded)
            }

            Picker("Strength", selection: $model.cleanOptions.strength) {
                ForEach(CleanOptions.Strength.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help(model.cleanOptions.style == .studio
                  ? "How much of the re-created voice is used, and how much the level is evened out."
                  : "How much the level is evened out and harsh sounds held back.")

            Picker("Reduce boom", selection: $model.cleanOptions.reduceBoom) {
                ForEach(CleanOptions.Amount.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("Thins out a boomy, muddy low end, as from a small room or a mic held close.")

            Picker("Reduce noise", selection: $model.cleanOptions.reduceNoise) {
                ForEach(CleanOptions.Amount.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help(model.cleanOptions.style == .clean
                  ? "How far background sound is pulled down. Clean's model also tidies up echo; Off leaves the recording as it is."
                  : "Removes hum, hiss, traffic and other background sound. High removes the most but can sound processed.")

            Toggle("Tame “s” sounds", isOn: $model.cleanOptions.tameEsses)
                .help("Softens sharp “s” and “sh” sounds.")

            Picker("Loudness", selection: $model.cleanOptions.loudness) {
                ForEach(CleanOptions.Loudness.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("Standard suits most messages. Loud is better for phones in noisy places.")
        }
        .pickerStyle(.segmented)
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("Applies the next time you clean a take.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset") { model.cleanOptions = CleanOptions() }
                    .controlSize(.small)
                    .disabled(model.cleanOptions == CleanOptions())
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
        }
        .frame(width: 430)
        .fixedSize(horizontal: false, vertical: true)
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
}

/// Explains a style that needs a downloaded model, and installs it.
private struct ModelRow: View {
    let style: CleanOptions.Style
    let model: DownloadedModel
    @Environment(\.openURL) private var openURL

    var explanation: String {
        switch style {
        case .studio:
            "Studio re-creates your voice with an AI model, so it can sound richer than the recording. It can occasionally change a word, so listen before sending."
        default:
            "Clean removes background sound and echo with NVIDIA’s RE-USE model. It works on the recording itself, so your words stay as you said them."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            switch model.state {
            case .ready:
                HStack {
                    Label("\(style.fileLabel) model installed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout)
                    Spacer()
                    licenseLink
                }
            case .notInstalled:
                HStack {
                    Text("Needs a one-time \(ByteCountFormatter.string(fromByteCount: model.spec.totalBytes, countStyle: .file)) download.")
                        .font(.callout)
                    Spacer()
                    licenseLink
                    Button("Download") { model.install() }
                }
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
            Button("Licence") { openURL(url) }
                .buttonStyle(.link)
                .font(.callout)
                .help("The NVIDIA RE-USE weights are used under the OpenMDW 1.1 licence.")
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
        case .standard: "Standard (−16)"
        case .loud: "Loud (−14)"
        }
    }
}
