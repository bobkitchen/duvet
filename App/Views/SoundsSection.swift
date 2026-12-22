import SwiftUI
import DuvetCore

/// One-off sounds found in the take ("Dog bark · 0:04"), each with Play and
/// a Remove/Keep switch. Nothing at all when there are none. Removals apply
/// to the cleaned copy and exports; the recording is never changed.
struct FoundSounds: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    @State private var showsAll = false

    /// More than this and the rest wait behind a button.
    private static let few = 4

    var body: some View {
        let sounds = take.sounds ?? []
        if !sounds.isEmpty {
            let shown = showsAll || sounds.count <= Self.few + 1 ? sounds : Array(sounds.prefix(Self.few))
            VStack(alignment: .leading, spacing: 0) {
                Text("One-off sounds")
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                    .padding(.top, 12)
                    .padding(.bottom, 2)
                ForEach(shown) { SoundRow(take: take, sound: $0) }
                if shown.count < sounds.count {
                    Button("Show All \(sounds.count)") { showsAll = true }
                        .buttonStyle(.flatQuiet)
                        .font(.flatMeta)
                }
                if !model.stillAudible(in: take).isEmpty {
                    warning
                        .padding(.vertical, 8)
                }
            }
            .help("A loud sound right on top of a word can be turned down, but not always erased.")
        }
    }

    private var warning: some View {
        let heard = model.stillAudible(in: take)
        let names = heard.map { "the \($0.title.lowercased()) at \(TrimSection.format($0.startSeconds - take.hiddenLeadSeconds))" }
        let list = ListFormatter.localizedString(byJoining: names)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.flatWarn)
            Text("\(list.prefix(1).uppercased() + list.dropFirst()) \(heard.count == 1 ? "is" : "are") over your words and still audible. Recording it again may be best.")
                .foregroundStyle(Color.flatInk)
        }
        .font(.flatMeta)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Looking for one-off sounds, now or again.
struct FindSoundsRow: View {
    @Environment(RecorderModel.self) private var model
    let take: Take

    private var sounds: [SoundEvent] { take.sounds ?? [] }
    private var checking: Bool { model.checkingSounds.contains(take.id) }

    var body: some View { status }

    @ViewBuilder
    private var status: some View {
        HStack(spacing: 8) {
            if checking {
                ProgressView().controlSize(.mini)
                Text("Listening for barks, horns, coughs and knocks…")
            } else if take.sounds == nil {
                Text("Not checked for one-off sounds yet")
            } else if sounds.isEmpty {
                Text("No one-off sounds found")
            } else {
                Text(summary)
            }
            Spacer()
            if !checking {
                Button(take.sounds == nil ? "Find Sounds" : "Check Again") { Task { await model.findSounds(take) } }
                    .buttonStyle(.flatQuiet)
                    .font(.system(size: 12, weight: .medium))
                    .help("Listen through the recording for dog barks, horns, sirens, coughs, knocks, phones and the like")
            }
        }
        .font(.flatMeta)
        .foregroundStyle(Color.flatInk2)
        .padding(.vertical, 8)
    }

    private var summary: String {
        let removing = sounds.filter(\.remove).count
        let found = sounds.count == 1 ? "1 sound found" : "\(sounds.count) sounds found"
        return "\(found) · \(removing) to remove"
    }
}

private struct SoundRow: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    let sound: SoundEvent

    private var playing: Bool { model.player.playingID == sound.id }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.playSound(sound, in: take)
            } label: {
                Image(systemName: playing ? "stop.fill" : "play.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .background(Color.flatFill, in: .circle)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.flatInk)
            .help(playing ? "Stop" : "Play this sound in the original")
            .accessibilityLabel(playing ? "Stop \(sound.title)" : "Play \(sound.title)")

            VStack(alignment: .leading, spacing: 1) {
                Text("\(sound.title) · \(TrimSection.format(sound.startSeconds - take.hiddenLeadSeconds))")
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                    .monospacedDigit()
                Text(detail)
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
            }
            Spacer(minLength: 8)
            FlatSegmentedPicker(
                label: sound.title,
                selection: Binding(get: { sound.remove }, set: { model.setRemove($0, sound: sound, in: take) }),
                options: [true, false]
            ) { $0 ? "Remove" : "Keep" }
            .frame(width: 130)
        }
        .padding(.vertical, 8)
    }

    private var detail: String {
        if let trim = take.trim, sound.endSeconds <= trim.startSeconds || sound.startSeconds >= trim.endSeconds {
            return "Outside the trim"
        }
        if sound.remove, !model.soundsChangedSinceCleaning(take), let outcome = model.soundOutcome(sound, in: take) {
            switch outcome.method {
            case .roomTone: return "Replaced with room tone"
            case .reduced:
                let db = outcome.reductionDB.formatted(.number.precision(.fractionLength(0)))
                return "Over words: turned down \(db) dB"
            }
        }
        let length = sound.endSeconds - sound.startSeconds
        return "\(String(format: "%.1f", length)) s · \(sound.remove ? "removed when cleaned" : "kept")"
    }
}
