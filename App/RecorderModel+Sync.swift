import AppKit
import DuvetCore
import DuvetSync
import Foundation

extension RecorderModel: SyncHost {
    func startSync() {
        guard sync == nil, let setup = AppSync.setup() else { return }
        let sync = CloudSync(setup: setup, host: self)
        sync.onStopped = { UserDefaults.standard.set(false, forKey: AppSync.defaultsKey) }
        self.sync = sync
        // For iCloud to say when another device has changed something. These
        // are silent, so there's nothing to allow.
        NSApplication.shared.registerForRemoteNotifications()
        scriptModel.onEdit = { [weak sync] in sync?.localChanged() }
        if UserDefaults.standard.bool(forKey: AppSync.defaultsKey) { sync.turnOn() }
    }

    func setSync(_ on: Bool) {
        guard let sync else { return }
        UserDefaults.standard.set(on, forKey: AppSync.defaultsKey)
        guard on else { return sync.turnOff() }
        // After it stopped for a reason, what it knew no longer holds.
        if case .stopped = sync.status { sync.turnOn(afresh: true) } else { sync.turnOn() }
    }

    // MARK: SyncHost

    func audioURL(for take: Take) -> URL { store.url(for: take) }

    /// The style is left out: which one a copy was made with is this Mac's
    /// business, and changes while the best one is being worked out.
    func soundOptions(for take: Take) -> CleanOptions? {
        guard var options = pendingOptions[take.fileName] ?? (cleanedInfo[take.fileName] ?? nil)?.options else { return nil }
        options.style = .clean
        return options
    }

    func add(_ recording: SyncedRecording, movingAudioFrom audio: URL) throws {
        try store.insert(recording, movingAudioFrom: audio)
        // It wasn't made here, so it doesn't take over the editor.
        let selected = selectedTakeID
        reloadTakes()
        if let selected, takes.contains(where: { $0.id == selected }) { selectedTakeID = selected }
        if let options = recording.options, let take = takes.first(where: { $0.id == recording.id }) {
            useOptions(options, for: take)
        }
    }

    func update(_ take: Take, from recording: SyncedRecording) throws {
        let current = take.name == recording.name ? take : try renameFiles(of: take, to: recording.name)
        let updated = try store.update(current, from: recording)
        reloadTakes()
        if let options = recording.options { useOptions(options, for: updated) }
    }

    func moveToTrash(_ take: Take) throws {
        try trash(take, title: "\u{201C}\(take.name)\u{201D} was deleted on another device", detail: "It's in the Trash on this Mac.")
    }

    var syncedScript: SyncedScript {
        SyncedScript(text: scriptModel.script.text, modifiedAt: scriptModel.modifiedAt)
    }

    func use(_ script: SyncedScript, insteadOf other: SyncedScript?) {
        scriptModel.use(script.text, modifiedAt: script.modifiedAt)
        guard let other else { return }
        notice = Notice(
            title: "The script was changed on two devices",
            detail: "This is the later version.",
            kind: .info,
            actionTitle: "Use the Other",
            action: { [weak self] in self?.scriptModel.script.text = other.text }
        )
    }
}
