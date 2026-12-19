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
            .help("Natural cleans with filters and noise removal; your voice isn't re-created. Studio also re-creates your voice as if recorded in a studio.")

            if model.cleanOptions.style == .studio {
                StudioModelRow(studio: model.studioModel)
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
            .help("Removes hum, hiss, traffic and other background sound. High removes the most but can sound processed.")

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
        case .studio: "Studio"
        }
    }
}

/// Explains the Studio style and installs its model.
private struct StudioModelRow: View {
    let studio: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Studio re-creates your voice with an AI model, so it can sound richer than the recording. It can occasionally change a word, so listen before sending.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            switch studio.state {
            case .ready:
                Label("Studio model installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
            case .notInstalled:
                HStack {
                    Text("Needs a one-time \(Self.size) download.")
                        .font(.callout)
                    Spacer()
                    Button("Download") { studio.install() }
                }
            case .downloading(let fraction):
                HStack {
                    ProgressView(value: fraction)
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .font(.callout.monospacedDigit())
                        .frame(width: 40, alignment: .trailing)
                    Button("Cancel") { studio.cancel() }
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
                    Button("Try Again") { studio.install() }
                }
            }
        }
        .padding(.vertical, 2)
    }

    static let size = ByteCountFormatter.string(fromByteCount: StudioModel.totalBytes, countStyle: .file)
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
