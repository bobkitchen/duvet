import SwiftUI
import VoiceoverCore

/// The Clean style's mix: how much of Voice, Room echo and Background noise
/// to keep, one slider each, and a preview that plays changes as you make
/// them, or only what's being taken away.
struct MixSection: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    @Binding var mix: CleanOptions.Mix

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(VoiceSplit.Part.allCases, id: \.self) { part in
                FaderRow(part: part, mix: $mix)
                Hairline()
            }
            preview
                .padding(.top, 10)
            Toggle(isOn: hearRemoved) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Hear what's removed")
                        .font(.flatLabel)
                        .foregroundStyle(Color.flatInk)
                    Text("The preview plays only the echo and noise being taken out")
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                }
            }
            .toggleStyle(.flatSwitch)
            .padding(.vertical, 10)
            .help("Check you're only removing room and noise, not parts of your voice. Doesn't change the cleaned take.")
        }
    }

    private var hearRemoved: Binding<Bool> {
        Binding(
            get: { model.hearRemoved },
            set: { on in
                model.hearRemoved = on
                let player = model.mixPreview
                if on, !(player.takeID == take.id && player.state != .idle) { model.toggleMixPreview(take) }
            })
    }

    private var preview: some View {
        let player = model.mixPreview
        let active = player.takeID == take.id && player.state != .idle
        return HStack(spacing: 10) {
            Button {
                model.toggleMixPreview(take)
            } label: {
                Label(active ? "Stop" : "Preview", systemImage: active ? "stop.fill" : "play.fill")
                    .frame(minWidth: 80)
            }
            .buttonStyle(.flat)
            .help("Play the take cleaned with these levels. Changes are heard as you make them.")

            Text(previewStatus(active: active))
                .font(.flatMeta)
                .foregroundStyle(player.errorMessage == nil ? Color.flatInk2 : Color.flatWarn)
                .monospacedDigit()
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func previewStatus(active: Bool) -> String {
        let player = model.mixPreview
        if !active, let error = player.errorMessage { return error }
        switch active ? player.state : .idle {
        case .idle: return model.hearRemoved ? "Hear what the sliders take out" : "Hear the mix before cleaning"
        case .preparing: return "Splitting voice, echo and noise…"
        case .playing:
            return "\(RecordPrompt.format(player.position)) of \(RecordPrompt.format(player.duration))"
                + (model.hearRemoved ? " · what's removed" : " · move a slider to hear it")
        }
    }
}

private struct FaderRow: View {
    let part: VoiceSplit.Part
    @Binding var mix: CleanOptions.Mix

    private var fader: CleanOptions.Mix.Fader { mix[part] }

    private var level: Binding<Double> {
        Binding(get: { mix[part].levelDB }, set: { mix.setLevel($0, for: part) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(part.title)
                        .font(.flatLabel)
                        .foregroundStyle(Color.flatInk)
                    Text(part.detail)
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Text(valueText)
                    .font(.flatMeta)
                    .monospacedDigit()
                    .foregroundStyle(Color.flatInk2)
                    .frame(minWidth: 48, alignment: .trailing)
            }
            Slider(value: level, in: CleanOptions.Mix.offDB...0)
                .controlSize(.small)
                .accessibilityLabel(part.title)
                .accessibilityValue(valueText)
        }
        .padding(.vertical, 10)
        .help(part.help)
    }

    private var valueText: String {
        if fader.levelDB <= CleanOptions.Mix.offDB { return "Off" }
        let db = Int(fader.levelDB.rounded())
        return db == 0 ? "0 dB" : "−\(-db) dB"
    }
}

extension VoiceSplit.Part {
    var title: String {
        switch self {
        case .voice: "Voice"
        case .echo: "Room echo"
        case .noise: "Background noise"
        }
    }

    var detail: String {
        switch self {
        case .voice: "You, with the room and noise taken away. Usually all the way up."
        case .echo: "The room's reflections after each word. Left removes it."
        case .noise: "Hum, hiss, fans and traffic. Left removes it."
        }
    }

    var help: String {
        switch self {
        case .voice:
            "What NVIDIA RE-USE keeps: the direct voice, without noise or reverberation."
        case .echo:
            "Reverberation: what DeepFilterNet keeps beyond the direct voice. Turning it down makes the voice drier and closer."
        case .noise:
            "Steady and passing background sound: what both models remove. The bottom of the fader removes all of it."
        }
    }
}
