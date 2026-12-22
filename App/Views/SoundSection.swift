import SwiftUI
import DuvetCore

/// How the take sounds: two sliders for what most takes need, and the rest
/// under Fine-tune. Every change is heard as it's made.
struct SoundSection: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    @Binding var options: CleanOptions
    @AppStorage("showsFineTune") private var showsFineTune = false

    var body: some View {
        SectionHeader("Sound") {
            SoundMenu(take: take)
        }
        ReductionSlider(
            title: "Background noise", detail: "Hum, hiss, fans and traffic",
            help: "How far background sound is turned down. All the way can sound processed.",
            level: level(.noise)
        )
        Hairline()
        ReductionSlider(
            title: "Room sound", detail: roomDetail,
            help: "How far echo off the walls is turned down, so you sound closer to the mic.",
            level: level(.echo)
        )
        .disabled(!canReduceRoom)
        .opacity(canReduceRoom ? 1 : 0.5)
        if !model.cleanModel.isReady {
            ModelRow(model: model.cleanModel)
                .padding(.vertical, 8)
        }
        Hairline()
        fineTuneToggle
        if showsFineTune { fineTune }
    }

    private func level(_ part: VoiceSplit.Part) -> Binding<Double> {
        Binding(get: { options.mix[part].levelDB }, set: { options.mix.setLevel($0, for: part) })
    }

    // MARK: Room sound

    /// Only Best can tell a voice from its echo.
    private var canReduceRoom: Bool { options.style == .clean && model.cleanModel.isReady }

    private var roomDetail: String {
        if !model.cleanModel.isReady { return "Echo off the walls" }
        if options.style != .clean { return "Echo off the walls. Needs Best quality, under Fine-tune." }
        if model.isWaitingForBest(take) { return "Echo off the walls. You'll hear this once the better quality is ready." }
        return "Echo off the walls"
    }

    // MARK: Fine-tune

    private var fineTuneToggle: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { showsFineTune.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(showsFineTune ? 90 : 0))
                Text("Fine-tune").font(.flatLabel)
                if !showsFineTune {
                    Text(fineTuneSummary).font(.flatMeta).foregroundStyle(Color.flatInk2)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.flatInk)
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(showsFineTune ? "Open" : "Closed")
    }

    private var fineTuneSummary: String {
        let count = take.sounds?.count ?? 0
        let sounds = count == 0 ? "" : count == 1 ? " · 1 sound found" : " · \(count) sounds found"
        return "Quality, tone, loudness and one-off sounds" + sounds
    }

    @ViewBuilder
    private var fineTune: some View {
        Setting(
            "Quality",
            detail: "Best also takes out room sound. It plays the Fast way until it's ready.",
            help: "Best uses a stronger AI noise and echo remover, which takes about a minute or two for each minute recorded the first time. After that, changes are as quick as with Fast."
        ) {
            FlatSegmentedPicker(label: "Quality", selection: $options.style, options: CleanOptions.Style.allCases) { $0.title }
        }
        Hairline()
        Setting(
            "Evenness",
            detail: "How strongly quiet and loud words are brought together",
            help: "Sets the compression."
        ) {
            FlatSegmentedPicker(label: "Evenness", selection: $options.strength, options: CleanOptions.Strength.allCases) { $0.title }
        }
        Hairline()
        Setting(
            "Boominess",
            detail: "Turns down a hollow, muddy sound from a small room or a close mic",
            help: "Cuts the low-mid frequencies (about 150–250 Hz) that make a voice sound boomy."
        ) {
            FlatSegmentedPicker(label: "Boominess", selection: $options.reduceBoom, options: CleanOptions.Amount.allCases) { $0.title }
        }
        Hairline()
        EssesRow(amount: $options.esses)
        Hairline()
        Toggle(isOn: $options.softenTone) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Soften a harsh tone")
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                Text("Takes the hard edge off a voice, if it has one")
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
            }
        }
        .toggleStyle(.flatSwitch)
        .padding(.vertical, 10)
        .help("Measures the sharp 3–6 kHz part of the voice and turns it down only as far as this recording needs. A voice that isn't harsh stays as it is.")
        Hairline()
        Setting(
            "Loudness",
            detail: "How loud the recording plays, and is when you send it. Loud suits phones in noisy places.",
            help: "Broadcast is −23 LUFS (EBU R128), Standard −16 LUFS, Loud −14 LUFS. Peaks stay below −1 dBTP in every case."
        ) {
            FlatSegmentedPicker(label: "Loudness", selection: $options.loudness, options: CleanOptions.Loudness.allCases) { $0.title }
        }
        Hairline()
        removed
        SectionHeader("One-off sounds")
        SoundsSection(take: take, removeClicks: $options.removeClicks)
    }

    private var removed: some View {
        let isPlaying = model.isPlayingRemoved(take)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("What's taken out")
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                Text("Listen to only the noise and room sound being removed. If you hear words, ease a slider back.")
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(isPlaying ? "Stop" : "Listen", systemImage: isPlaying ? "stop.fill" : "ear") {
                model.toggleRemovedPlayback(take)
            }
            .buttonStyle(.flat)
            .disabled(!model.isCleaned(take) || model.isTakeInProgress)
        }
        .padding(.vertical, 10)
    }
}

/// How much of something to take out: none on the left, all on the right.
private struct ReductionSlider: View {
    let title: String
    let detail: String
    let help: String
    /// The level it's left at, in dB.
    @Binding var level: Double

    private var reduction: Binding<Double> {
        Binding(get: { -level }, set: { level = -$0 })
    }

    private var valueText: String {
        if level <= CleanOptions.Mix.offDB { return "All" }
        let db = Int(level.rounded())
        return db == 0 ? "None" : "−\(-db) dB"
    }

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
                    .frame(minWidth: 48, alignment: .trailing)
            }
            HStack(spacing: 8) {
                Text("Leave").font(.flatMeta).foregroundStyle(Color.flatInk3).accessibilityHidden(true)
                Slider(value: reduction, in: 0...(-CleanOptions.Mix.offDB))
                    .accessibilityLabel("Reduce \(title.lowercased())")
                    .accessibilityValue(valueText)
                Text("Remove").font(.flatMeta).foregroundStyle(Color.flatInk3).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 12)
        .help(help)
    }
}
