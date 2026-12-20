import SwiftUI
import VoiceoverCore

/// The Clean style's mixer: Voice, Room echo and Background noise, each
/// with a level, Mute and Solo, and a preview that plays the changes as the
/// faders move.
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
            Toggle(isOn: $mix.linked) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Link echo and noise")
                        .font(.flatLabel)
                        .foregroundStyle(Color.flatInk)
                    Text("Moving one moves the other by as much")
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                }
            }
            .toggleStyle(.flatSwitch)
            .padding(.vertical, 10)
            .help("Like Link on a mixer: Room echo and Background noise keep their difference as you move either.")
            Hairline()
            preview
                .padding(.vertical, 10)
        }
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
        case .idle: return "Hear the mix before cleaning"
        case .preparing: return "Splitting voice, echo and noise…"
        case .playing:
            return "\(RecordPrompt.format(player.position)) of \(RecordPrompt.format(player.duration)) · move a fader to hear it"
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

    private var muted: Binding<Bool> {
        Binding(get: { mix[part].muted }, set: { mix[part].muted = $0 })
    }

    private var solo: Binding<Bool> {
        Binding(get: { mix[part].solo }, set: { mix[part].solo = $0 })
    }

    /// Dimmed while another part is soloed or this one is muted.
    private var silenced: Bool { mix.gain(part) == 0 && fader.levelDB > CleanOptions.Mix.offDB }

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
                ToggleChip(title: "M", isOn: muted)
                    .help("Mute \(part.title.lowercased())")
                    .accessibilityLabel("Mute \(part.title)")
                ToggleChip(title: "S", isOn: solo)
                    .help("Solo: hear only the soloed parts")
                    .accessibilityLabel("Solo \(part.title)")
            }
            Slider(value: level, in: CleanOptions.Mix.offDB...0)
                .controlSize(.small)
                .accessibilityLabel(part.title)
                .accessibilityValue(valueText)
                .opacity(silenced ? 0.45 : 1)
        }
        .padding(.vertical, 10)
        .help(part.help)
    }

    private var valueText: String {
        if fader.muted { return "Muted" }
        if fader.levelDB <= CleanOptions.Mix.offDB { return "Off" }
        let db = Int(fader.levelDB.rounded())
        return db == 0 ? "0 dB" : "−\(-db) dB"
    }
}

/// A small square toggle like a mixer's M and S buttons.
private struct ToggleChip: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 20)
                .foregroundStyle(isOn ? Color.flatPrimaryText : Color.flatInk2)
                .background(isOn ? Color.flatPrimary : Color.flatFill, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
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
        case .voice: "You, with the room and noise taken away"
        case .echo: "The room's reflections after each word"
        case .noise: "Hum, hiss, fans and traffic"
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
