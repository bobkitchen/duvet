import SwiftUI
import DuvetCore

/// How the take sounds: Background and Tone for everyone, one-off sounds
/// when there are any, and the exact settings behind them under Advanced.
/// Every change is heard as it's made.
struct SoundSection: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    @Binding var options: CleanOptions
    @AppStorage("showsAdvancedSound") private var showsAdvanced = false

    var body: some View {
        SectionHeader("Sound") {
            SoundMenu(take: take)
        }
        SoundSlider(
            title: "Background", detail: backgroundDetail,
            help: "How much of everything that isn't your voice is taken out. All the way can sound processed.",
            value: reduction($options.backgroundDB), range: Self.reductionRange, ends: ("Leave", "Remove"),
            valueText: options.backgroundIsAdjusted ? "Adjusted" : Self.amountText(options.backgroundDB)
        )
        if options.style == .natural, model.quality == .clean { useBest }
        if options.style == .clean, !model.cleanModel.isReady {
            ModelRow(model: model.cleanModel)
                .padding(.bottom, 10)
        }
        Hairline()
        SoundSlider(
            title: "Tone", detail: "How your voice sounds",
            help: "The middle suits most voices, and already takes the edge off a harsh one. Go softer if it still sounds harsh or sharp.",
            value: tone, range: -1...1, neutral: 0, ends: ("Softer", "Crisper"),
            valueText: toneText
        )
        if take.sounds?.isEmpty == false {
            Hairline()
            FoundSounds(take: take)
        }
        Hairline()
        advancedHeader
        if showsAdvanced { advanced }
    }

    // MARK: Background

    private static let reductionRange = 0...(-CleanOptions.Mix.offDB)

    /// A level in dB as how much is taken out.
    private func reduction(_ level: Binding<Double>) -> Binding<Double> {
        Binding(get: { -level.wrappedValue }, set: { level.wrappedValue = -$0 })
    }

    private func level(_ part: VoiceSplit.Part) -> Binding<Double> {
        Binding(get: { options.mix[part].levelDB }, set: { options.mix.setLevel($0, for: part) })
    }

    private static func amountText(_ level: Double) -> String {
        switch -level {
        case ..<0.5: "None"
        case ..<15: "Some"
        case ..<40: "Most"
        case ..<(-CleanOptions.Mix.offDB): "Nearly all"
        default: "All"
        }
    }

    private static func exactText(_ level: Double) -> String {
        if level <= CleanOptions.Mix.offDB { return "All" }
        let db = Int(level.rounded())
        return db == 0 ? "None" : "−\(-db) dB"
    }

    private var backgroundDetail: String {
        if options.style == .natural {
            return model.quality == .natural ? "Hiss, hum and traffic. Room echo needs Best quality, in Settings." : "Hiss, hum and traffic"
        }
        if model.isWaitingForBest(take) { return "Hiss, hum, traffic and room echo. You'll hear the echo go once the better quality is ready." }
        return "Hiss, hum, traffic and room echo"
    }

    /// For a recording from before Best, or made while Settings said Fast.
    private var useBest: some View {
        HStack(spacing: 8) {
            Text("Cleaned the Fast way, which leaves room echo in.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Use Best") { options.style = .clean }
                .buttonStyle(.flat)
                .controlSize(.small)
        }
        .font(.flatMeta)
        .foregroundStyle(Color.flatInk2)
        .padding(.bottom, 10)
    }

    // MARK: Tone

    /// Settles on the middle when it's let go near it.
    private var tone: Binding<Double> {
        Binding(get: { options.tone }, set: { options.setTone(abs($0) < 0.06 ? 0 : $0) })
    }

    private var toneText: String {
        if options.toneIsAdjusted { return "Adjusted" }
        let amount = Int((abs(options.tone) * 100).rounded())
        return amount == 0 ? "Natural" : "\(amount)% \(options.tone < 0 ? "softer" : "crisper")"
    }

    // MARK: Advanced

    private var advancedHeader: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showsAdvanced.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(showsAdvanced ? 90 : 0))
                    Text("Advanced").font(.flatLabel)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.flatInk)
                .padding(.vertical, 12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsAdvanced ? "Open" : "Closed")
            .help("The exact settings behind Background and Tone, and loudness")
            if showsAdvanced {
                Button("Reset") { model.resetOptions(for: take) }
                    .buttonStyle(.flatQuiet)
                    .font(.flatMeta)
                    .disabled(options == CleanOptions(style: options.style))
                    .help("Put every sound setting back to Standard")
            }
        }
    }

    @ViewBuilder
    private var advanced: some View {
        group("Background")
        SoundSlider(
            title: "Noise", detail: "Hiss, hum, fans and traffic",
            help: "How far background noise is turned down.",
            value: reduction(level(.noise)), range: Self.reductionRange, ends: ("Leave", "Remove"),
            valueText: Self.exactText(options.mix.noise.levelDB), isSmall: true
        )
        Hairline()
        SoundSlider(
            title: "Room echo", detail: options.style == .clean ? "Echo off the walls" : "Echo off the walls. Needs Best quality.",
            help: "How far echo off the walls is turned down, so you sound closer to the mic.",
            value: reduction(level(.echo)), range: Self.reductionRange, ends: ("Leave", "Remove"),
            valueText: Self.exactText(options.mix.echo.levelDB), isSmall: true
        )
        .disabled(!canReduceRoom)
        .opacity(canReduceRoom ? 1 : 0.5)
        Hairline()
        Toggle(isOn: $options.removeClicks) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Mouth clicks")
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                Text("Softens lip smacks and tongue clicks")
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
            }
        }
        .toggleStyle(.flatSwitch)
        .padding(.vertical, 10)
        .help("Finds short, sharp clicks and takes out their high frequencies, leaving the voice under them.")
        Hairline()
        FindSoundsRow(take: take)

        group("Tone")
        SoundSlider(
            title: "Harshness", detail: "Softens a hard edge. Up to 50% only if the voice has one; past that, any voice.",
            help: "Turns down 3–6 kHz. Up to 50% it measures the voice and takes out only what's sharper than usual, by at most 8 dB.",
            value: $options.harshness, ends: ("Off", "Most"), valueText: Self.percent(options.harshness), isSmall: true
        )
        Hairline()
        SoundSlider(
            title: "“S” sounds", detail: "Softens sharp “s” and “sh” sounds. Too far and they start to lisp.",
            help: "A de-esser: turns down 5–9 kHz only while an “s” sounds, by up to 12 dB. 50% is the usual amount.",
            value: $options.esses, ends: ("Off", "Most"), valueText: Self.percent(options.esses), isSmall: true
        )
        Hairline()
        SoundSlider(
            title: "Clarity", detail: "Brings words forward. Too far and the voice gets hard.",
            help: "Lifts the voice near 2.5 kHz, by up to 4 dB.",
            value: $options.clarity, ends: ("Off", "Most"), valueText: Self.percent(options.clarity), isSmall: true
        )
        Hairline()
        Setting(
            "Boominess",
            detail: "Turns down a hollow, muddy sound from a small room or a close mic",
            help: "Cuts the low-mid frequencies (about 150–250 Hz) that make a voice sound boomy."
        ) {
            FlatSegmentedPicker(label: "Boominess", selection: $options.reduceBoom, options: CleanOptions.Amount.allCases) { $0.title }
        }

        group("Level")
        Setting(
            "Evenness",
            detail: "How strongly quiet and loud words are brought together",
            help: "Sets the compression."
        ) {
            FlatSegmentedPicker(label: "Evenness", selection: $options.strength, options: CleanOptions.Strength.allCases) { $0.title }
        }
        Hairline()
        Setting(
            "Loudness",
            detail: "How loud the recording plays, and is when you send it. Loud suits phones in noisy places.",
            help: "Broadcast is −23 LUFS (EBU R128), Standard −16 LUFS, Loud −14 LUFS. Peaks stay below −1 dBTP in every case."
        ) {
            FlatSegmentedPicker(label: "Loudness", selection: $options.loudness, options: CleanOptions.Loudness.allCases) { $0.title }
        }
    }

    /// Only Best can tell a voice from its echo.
    private var canReduceRoom: Bool { options.style == .clean && model.cleanModel.isReady }

    private static func percent(_ amount: Double) -> String {
        amount <= 0 ? "Off" : "\(Int((amount * 100).rounded()))%"
    }

    private func group(_ title: String) -> some View {
        Text(title)
            .font(.flatMeta.weight(.semibold))
            .foregroundStyle(Color.flatInk2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14)
            .accessibilityAddTraits(.isHeader)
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
    var isSmall = false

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
                Text(valueText)
                    .font(.flatMeta)
                    .monospacedDigit()
                    .foregroundStyle(Color.flatInk2)
                    .lineLimit(1)
                    .fixedSize()
            }
            HStack(spacing: 8) {
                end(ends.low)
                Slider(value: $value, in: range, neutralValue: neutral) { Text(title) }
                    .labelsHidden()
                    .controlSize(isSmall ? .small : .regular)
                    .accessibilityLabel(title)
                    .accessibilityValue(valueText)
                end(ends.high)
            }
        }
        .padding(.vertical, isSmall ? 10 : 12)
        .help(help)
    }

    private func end(_ text: String) -> some View {
        Text(text).font(.flatMeta).foregroundStyle(Color.flatInk3).accessibilityHidden(true)
    }
}
