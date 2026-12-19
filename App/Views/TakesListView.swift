import SwiftUI
import VoiceoverCore

/// The list of takes, newest first.
struct TakesListView: View {
    @Environment(RecorderModel.self) private var model
    @State private var renaming: Take?
    @State private var newName = ""
    @State private var showsSettings = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Takes")
                    .font(.headline)
                Spacer()
                Button("Cleaning Settings", systemImage: "slider.horizontal.3") { showsSettings.toggle() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Cleaning settings: noise, boom, strength and loudness")
                    .popover(isPresented: $showsSettings, arrowEdge: .bottom) {
                        CleaningSettingsView()
                    }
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
    @Environment(\.openWindow) private var openWindow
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

            cleanControl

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

    private func compare() {
        model.openComparison(take)
        openWindow(id: CompareWindow.id)
    }

    private var isCleaning: Bool { model.cleaning.contains(take.id) }
    private var isPlayingCleaned: Bool { model.player.playingID == take.cleanedPlaybackID }

    /// Clean, a spinner while cleaning, then a button that plays the result.
    @ViewBuilder
    private var cleanControl: some View {
        if isCleaning {
            ProgressView()
                .controlSize(.small)
                .help("Cleaning…")
                .accessibilityLabel("Cleaning \(take.name)")
        } else if model.isCleaned(take) {
            HStack(spacing: 6) {
                if model.cleanedWithOtherSettings(take) {
                    Button("Clean Again", systemImage: "arrow.clockwise") {
                        Task { await model.clean(take) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.orange)
                    .disabled(model.isTakeInProgress)
                    .help("Cleaned with other settings. Click to clean again with the current ones.")
                }
                if model.checkingWords.contains(take.id) {
                    ProgressView()
                        .controlSize(.mini)
                        .help("Checking the words…")
                        .accessibilityLabel("Checking the words of \(take.name)")
                } else if let check = model.wordCheck(for: take), !check.differences.isEmpty {
                    Button("Words Differ", systemImage: "exclamationmark.bubble") { compare() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.orange)
                        .help(check.differences.count == 1
                              ? "One place where the cleaned copy's words may differ. Click to compare."
                              : "\(check.differences.count) places where the cleaned copy's words may differ. Click to compare.")
                }
                Button("Compare", systemImage: "square.split.2x1") { compare() }
                .labelStyle(.iconOnly)
                .controlSize(.small)
                .disabled(model.isTakeInProgress)
                .help("Compare before and after, at the same loudness")
                Button {
                    model.toggleCleanedPlayback(take)
                } label: {
                    Label("Cleaned", systemImage: isPlayingCleaned ? "stop.fill" : "play.fill")
                }
                .controlSize(.small)
                .disabled(model.isTakeInProgress)
                .help(isPlayingCleaned ? "Stop" : "Play the cleaned version")
                .accessibilityLabel(isPlayingCleaned ? "Stop" : "Play cleaned \(take.name)")
            }
        } else {
            Button("Clean", systemImage: "wand.and.sparkles") {
                Task { await model.clean(take) }
            }
            .controlSize(.small)
            .help("Make a cleaned copy: boom and rumble reduced, level set, ready to send")
        }
    }

    @ViewBuilder
    private var actions: some View {
        Button("Rename…", systemImage: "pencil") { onRename() }
        Button("Show in Finder", systemImage: "folder") { model.revealInFinder(take) }
        if model.isCleaned(take) {
            Button("Compare Before and After", systemImage: "square.split.2x1") { compare() }
                .disabled(model.isTakeInProgress)
            Button("Check Words", systemImage: "text.badge.checkmark") { Task { await model.checkWords(take) } }
                .disabled(model.checkingWords.contains(take.id))
            Button("Show Cleaned File in Finder", systemImage: "wand.and.sparkles") { model.revealCleaned(take) }
            Button("Clean Again", systemImage: "arrow.clockwise") { Task { await model.clean(take) } }
                .disabled(isCleaning)
        } else {
            Button("Clean", systemImage: "wand.and.sparkles") { Task { await model.clean(take) } }
                .disabled(isCleaning)
        }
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
