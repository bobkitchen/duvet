import SwiftUI
import DuvetCore

/// How the recording sounds, in four sliders named so they need no
/// explaining. Left alone, the voice keeps the tone it was recorded with. The
/// volume is worked out from the recording. Every change is heard as it's made.
struct SoundSection: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    @Binding var options: CleanOptions

    var body: some View {
        SectionHeader("Sound") { EmptyView() }
        SoundSlider(
            title: "Noise and echo",
            help: "How much of everything that isn't your voice is taken out: hiss, hum, traffic and room echo. All the way can sound processed.",
            value: noise, range: 0...(-CleanOptions.Mix.offDB), ends: ("Keep", "Remove"),
            valueText: options.backgroundText
        )
        .environment(\.applying, model.progress(of: .background, for: take))
        if options.style == .clean, !model.cleanModel.isReady {
            ModelRow(model: model.cleanModel)
                .padding(.bottom, 10)
        }
        Hairline()
        SoundSlider(
            title: "Bass",
            help: "The low part of your voice. Less helps if it sounds boomy, more if it sounds thin.",
            value: centred($options.bass), range: -1...1, neutral: 0, ends: ("Less", "More"),
            valueText: options.bassText
        )
        .environment(\.applying, model.progress(of: .bass, for: take))
        Hairline()
        SoundSlider(
            title: "Treble",
            help: "The high part of your voice. Less helps if it sounds sharp, more if it sounds dull.",
            value: centred(Binding(get: { options.tone }, set: { options.setTone($0) })),
            range: -1...1, neutral: 0, ends: ("Less", "More"),
            valueText: options.trebleText
        )
        .environment(\.applying, model.progress(of: .tone, for: take))
        Hairline()
        SoundSlider(
            title: "Even out volume",
            help: "Brings quiet and loud words closer together. Helps if you moved around or your voice rose and fell.",
            value: evenness, ends: ("Off", "Strong"),
            valueText: options.evennessText
        )
        .environment(\.applying, model.progress(of: .evenness, for: take))
        byHand
    }

    /// The noise slider goes up as more is taken out.
    private var noise: Binding<Double> {
        Binding(get: { -options.backgroundDB }, set: { options.backgroundDB = -$0 })
    }

    /// Settles on the middle when it's let go near it.
    private func centred(_ value: Binding<Double>) -> Binding<Double> {
        Binding(get: { value.wrappedValue }, set: { value.wrappedValue = abs($0) < 0.06 ? 0 : $0 })
    }

    /// Settles on Off when it's let go near it.
    private var evenness: Binding<Double> {
        Binding(get: { options.evenness }, set: { options.evenness = $0 < 0.04 ? 0 : $0 })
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
                    .help("Let Duvet work these out from the recording. The sliders stay where they are.")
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
                Text(title)
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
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
