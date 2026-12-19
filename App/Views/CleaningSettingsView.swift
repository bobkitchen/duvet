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
            .help("Natural cleans with filters and noise removal; your voice isn't re-created.")

            Picker("Strength", selection: $model.cleanOptions.strength) {
                ForEach(CleanOptions.Strength.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("How much the level is evened out and harsh sounds held back.")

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
