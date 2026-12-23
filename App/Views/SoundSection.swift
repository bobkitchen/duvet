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
            valueText: showsAdvanced ? Self.exactText(options.backgroundDB) : Self.amountText(options.backgroundDB)
        )
        .environment(\.applying, progress(.background))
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
        .environment(\.applying, progress(.tone))
        if take.sounds?.isEmpty == false {
            Hairline()
            FoundSounds(take: take)
        }
        Hairline()
        advancedHeader
        if showsAdvanced { advanced }
    }

    private func progress(_ change: SoundChange) -> ApplyProgress? { model.progress(of: change, for: take) }

    // MARK: Background

    private static let reductionRange = 0...(-CleanOptions.Mix.offDB)

    /// A level in dB as how much is taken out.
    private func reduction(_ level: Binding<Double>) -> Binding<Double> {
        Binding(get: { -level.wrappedValue }, set: { level.wrappedValue = -$0 })
    }

    /// Settles level with Background when it's let go near it.
    private var roomEcho: Binding<Double> {
        Binding(get: { -options.roomEchoDB }, set: { value in
            options.roomEchoDB = abs(-value - options.backgroundDB) < 2 ? options.backgroundDB : -value
        })
    }

    private var echoDetail: String {
        if options.style != .clean { return "Echo off the walls. Needs Best quality." }
        return options.echoIsSeparate ? "Echo off the walls. Set by itself." : "Echo off the walls. Follows Background."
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
        // Echo has its own setting, so this one is only noise.
        if options.style == .clean, options.echoIsSeparate { return "Hiss, hum and traffic, not room echo" }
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

    /// Settles where Tone has it when it's let go near it.
    private var esses: Binding<Double> {
        Binding(get: { options.esses }, set: { value in
            options.esses = abs(value - options.essesForTone) < 0.03 ? options.essesForTone : value
        })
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
            .help("What Background and Tone don't cover, and loudness")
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
            title: "Room echo", detail: echoDetail,
            help: "How far echo off the walls is turned down, so you sound closer to the mic. It moves with Background until you set it here; put it back level with Background and it follows again.",
            value: roomEcho, range: Self.reductionRange, ends: ("Leave", "Remove"),
            valueText: Self.exactText(options.roomEchoDB), isSmall: true
        )
        .environment(\.applying, progress(.echo))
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
        .environment(\.applying, progress(.clicks))
        .padding(.vertical, 10)
        .help("Finds short, sharp clicks and takes out their high frequencies, leaving the voice under them.")
        Hairline()
        FindSoundsRow(take: take)

        group("Tone")
        SoundSlider(
            title: "“S” sounds", detail: options.essesAreSeparate ? "Sharp “s” and “sh” sounds. Set by itself." : "Sharp “s” and “sh” sounds. Follows Tone.",
            help: "A de-esser: turns down 5–9 kHz only while an “s” sounds, by up to 12 dB. Too far and they start to lisp. It moves with Tone until you set it here; put it back where Tone has it and it follows again.",
            value: esses, ends: ("Leave", "Soften"), valueText: Self.percent(options.esses), isSmall: true
        )
        .environment(\.applying, progress(.esses))
        Hairline()
        Toggle(isOn: $options.softenTone) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Soften harsh voices")
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                Text("Only when a recording measures harsher than usual")
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.flatSwitch)
        .environment(\.applying, progress(.harshness))
        .padding(.vertical, 10)
        .help("Measures the voice at 3–6 kHz and takes out only what's sharper than usual, by at most 8 dB. Tone goes on top of it.")
        Hairline()
        Setting(
            "Boominess",
            detail: "Turns down a heavy, booming low end from a small room or a close mic",
            help: "Finds where the low end (90–280 Hz) stands out from a typical voice and cuts there. A voice that doesn't boom is left as it is."
        ) {
            FlatSegmentedPicker(label: "Boominess", selection: $options.reduceBoom, options: CleanOptions.Amount.allCases) { $0.title }
        }
        .environment(\.applying, progress(.boom))

        group("Level")
        Setting(
            "Evenness",
            detail: "How strongly quiet and loud words are brought together",
            help: "Sets the compression."
        ) {
            FlatSegmentedPicker(label: "Evenness", selection: $options.strength, options: CleanOptions.Strength.allCases) { $0.title }
        }
        .environment(\.applying, progress(.evenness))
        Hairline()
        Setting(
            "Loudness",
            detail: "How loud the recording plays, and is when you send it. Loud suits phones in noisy places.",
            help: "Broadcast is −23 LUFS (EBU R128), Standard −16 LUFS, Loud −14 LUFS. Peaks stay below −1 dBTP in every case."
        ) {
            FlatSegmentedPicker(label: "Loudness", selection: $options.loudness, options: CleanOptions.Loudness.allCases) { $0.title }
        }
        .environment(\.applying, progress(.loudness))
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
