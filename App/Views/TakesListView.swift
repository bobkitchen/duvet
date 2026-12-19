import SwiftUI
import VoiceoverCore

/// The list of takes, newest first.
struct TakesListView: View {
    @Environment(RecorderModel.self) private var model
    @State private var renaming: Take?
    @State private var newName = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Takes")
                    .font(.headline)
                Spacer()
                Button("Show in Finder", systemImage: "folder") { model.openTakesFolder() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Open the takes folder (~/Music/Voiceover)")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if model.takes.isEmpty {
                ContentUnavailableView(
                    "No takes yet",
                    systemImage: "waveform",
                    description: Text("Your recordings will appear here and in Music ▸ Voiceover.")
                )
                .frame(maxHeight: .infinity)
            } else {
                List(model.takes) { take in
                    TakeRow(take: take, onRename: { startRenaming(take) })
                }
                .listStyle(.inset)
            }
        }
        .alert("Rename Take", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let take = renaming { model.rename(take, to: newName) }
                renaming = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private func startRenaming(_ take: Take) {
        newName = take.name
        renaming = take
    }
}

private struct TakeRow: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    let onRename: () -> Void

    private var isPlaying: Bool { model.player.playingID == take.id }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                model.togglePlayback(take)
            } label: {
                Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill")
                    .font(.title)
                    .foregroundStyle(isPlaying ? Color.red : Color.accentColor)
            }
            .buttonStyle(.plain)
            .disabled(model.isTakeInProgress)
            .accessibilityLabel(isPlaying ? "Stop" : "Play \(take.name)")

            VStack(alignment: .leading, spacing: 2) {
                Text(take.name)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer()

            Menu {
                actions
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More actions for \(take.name)")
        }
        .padding(.vertical, 4)
        .contextMenu { actions }
    }

    @ViewBuilder
    private var actions: some View {
        Button("Rename…", systemImage: "pencil") { onRename() }
        Button("Show in Finder", systemImage: "folder") { model.revealInFinder(take) }
        Divider()
        Button("Move to Trash", systemImage: "trash", role: .destructive) { model.moveToTrash(take) }
    }

    private var subtitle: String {
        var parts = [take.createdAt.formatted(date: .abbreviated, time: .shortened)]
        if let duration = take.duration {
            parts.append(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
        }
        if take.roomTone?.isUsable == false {
            parts.append("no room tone")
        }
        return parts.joined(separator: " · ")
    }
}
