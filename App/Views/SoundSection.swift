import SwiftUI
import DuvetCore

/// How the recording sounds: how much background noise is left, and how the
/// voice sounds. Boom, harshness, loudness and the rest are worked out from
/// the recording. Every change is heard as it's made.
struct SoundSection: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    @Binding var options: CleanOptions

    var body: some View {
        SectionHeader("Sound") { EmptyView() }
        SoundSlider(
            title: "Background noise", detail: noiseDetail,
            help: "How much of everything that isn't your voice is taken out. All the way can sound processed.",
            value: noise, range: 0...(-CleanOptions.Mix.offDB), ends: ("Leave", "Remove"),
            valueText: options.backgroundText
        )
        .environment(\.applying, model.progress(of: .background, for: take))
        if options.style == .clean, !model.cleanModel.isReady {
            ModelRow(model: model.cleanModel)
                .padding(.bottom, 10)
        }
        Hairline()
        SoundSlider(
            title: "Voice", detail: "How your voice sounds",
            help: "The middle suits most voices, and already takes the edge off a harsh one. Go softer if it still sounds sharp, or clearer if it sounds dull.",
            value: voice, range: -1...1, neutral: 0, ends: ("Softer", "Clearer"),
            valueText: options.voiceText
        )
        .environment(\.applying, model.progress(of: .tone, for: take))
        byHand
    }

    /// The noise slider goes up as more is taken out.
    private var noise: Binding<Double> {
        Binding(get: { -options.backgroundDB }, set: { options.backgroundDB = -$0 })
    }

    /// Settles on the middle when it's let go near it.
    private var voice: Binding<Double> {
        Binding(get: { options.tone }, set: { options.setTone(abs($0) < 0.06 ? 0 : $0) })
    }

    private var noiseDetail: String {
        model.isWaitingForBest(take) && model.cleanModel.isReady
            ? "Hiss, hum, traffic and room echo. You'll hear the echo go once the finishing touches are done."
            : "Hiss, hum, traffic and room echo"
    }

    /// Everything without a control is automatic, unless Claude or an older
    /// version set some of it, which is said here so nothing is hidden.
    @ViewBuilder
    private var byHand: some View {
        let names = options.setByHand
        if !names.isEmpty {
            Hairline()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Set by hand: \(ListFormatter.localizedString(byJoining: names)).")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("Use Automatic") { options = options.automatic }
                    .buttonStyle(.flat)
                    .controlSize(.small)
                    .help("Let Duvet work these out from the recording. The two sliders stay where they are.")
            }
            .font(.flatMeta)
            .foregroundStyle(Color.flatInk2)
            .padding(.vertical, 12)
        }
    }
}

/// A setting on a scale, with what each end means and where it is now.
private struct SoundSlider: View {
    let title: String
    let detail: String
    let help: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    /// Where the bar fills from, when that isn't the left.
    var neutral: Double?
    let ends: (low: String, high: String)
    let valueText: String
    @Environment(\.applying) private var applying

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.flatLabel)
                        .foregroundStyle(Color.flatInk)
                    Text(detail)
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                ApplyLook(progress: applying) { look in
                    Text(valueText)
                        .font(.flatMeta)
                        .monospacedDigit()
                        .foregroundStyle(look.opacity > 0 ? Color.flatInk : Color.flatInk2)
                        .opacity(1 - look.tick)
                        .lineLimit(1)
                        .fixedSize()
                        .background {
                            ApplyFill(look: look)
                                .clipShape(.rect(cornerRadius: 6))
                                .padding(.horizontal, -7)
                                .padding(.vertical, -3)
                        }
                        .overlay { ApplyTick(look: look) }
                }
            }
            HStack(spacing: 8) {
                end(ends.low)
                Slider(value: $value, in: range, neutralValue: neutral) { Text(title) }
                    .labelsHidden()
                    .accessibilityLabel(title)
                    .accessibilityValue(valueText)
                end(ends.high)
            }
        }
        .padding(.vertical, 12)
        .help(help)
    }

    private func end(_ text: String) -> some View {
        Text(text).font(.flatMeta).foregroundStyle(Color.flatInk3).accessibilityHidden(true)
    }
}
