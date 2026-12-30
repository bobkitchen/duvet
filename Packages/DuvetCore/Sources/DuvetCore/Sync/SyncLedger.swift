import Foundation

/// One thing kept in iCloud.
public enum SyncItem: Hashable, Sendable {
    case script
    case recording(UUID)
    case audio(UUID, piece: Int)

    /// Its name in iCloud. Fixed for good: other devices look for it.
    public var name: String {
        switch self {
        case .script: "script-current"
        case .recording(let id): "recording-\(id.uuidString)"
        case .audio(let id, let piece): "audio-\(id.uuidString)-\(piece)"
        }
    }

    public init?(name: String) {
        if name == "script-current" { self = .script; return }
        if name.hasPrefix("recording-"), let id = UUID(uuidString: String(name.dropFirst(10))) {
            self = .recording(id)
            return
        }
        guard name.hasPrefix("audio-") else { return nil }
        let rest = name.dropFirst(6)
        guard rest.count > 37, let id = UUID(uuidString: String(rest.prefix(36))),
              let piece = Int(rest.dropFirst(37)), piece >= 0 else { return nil }
        self = .audio(id, piece: piece)
    }
}

/// What this device and iCloud last agreed on, and the rules for what happens
/// next. It knows nothing of CloudKit, so the rules can be tested without it.
///
/// Two rules matter more than the rest. A recording that isn't on this device
/// is never taken to mean "delete it everywhere": only `delete` does that.
/// And nothing here says to erase audio: a deletion made elsewhere moves the
/// file to the Trash.
public struct SyncLedger: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var audio: SyncedAudio
        /// The version last known to be in iCloud; nil if it isn't there yet.
        public var base: SyncedRecording?
        /// CloudKit's own notes about that version, passed back unread.
        public var systemFields: Data?
        public var piecesInCloud: Set<Int> = []
        /// Pieces downloaded, waiting for the others.
        public var piecesHere: Set<Int> = []

        public var hasAllPieces: Bool { piecesHere == audio.pieces }
    }

    public private(set) var entries: [UUID: Entry] = [:]
    /// Deleted here, and not yet gone from iCloud.
    public private(set) var deleted: [UUID: Entry] = [:]
    public private(set) var scriptBase: SyncedScript?
    public private(set) var scriptSystemFields: Data?
    /// Whose iCloud this is, so another person's never gets these recordings.
    public var account: String?
    /// Changed in iCloud, but the change couldn't be used here (a full disk,
    /// or made by a newer Duvet). Asked for again later.
    public var stale: Set<UUID> = []

    public init() {}

    // MARK: Sending

    /// Recordings that need their audio measured before they can be sent.
    public func unmeasured(in local: [Take]) -> [Take] {
        local.filter { entries[$0.id] == nil && deleted[$0.id] == nil }
    }

    public mutating func add(_ id: UUID, audio: SyncedAudio) {
        if entries[id] == nil { entries[id] = Entry(audio: audio) }
    }

    /// A deleted recording that is back (Undo).
    /// Returns whether it was one.
    @discardableResult
    public mutating func putBack(_ id: UUID) -> Bool {
        guard let entry = deleted.removeValue(forKey: id) else { return false }
        entries[id] = entry
        return true
    }

    public mutating func delete(_ id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        // Even one that seems unsent: it may be on its way.
        deleted[id] = entry
    }

    /// Everything to save to iCloud. A recording's details wait until all its
    /// audio is there, so another device that sees it can always fetch it.
    public func toSave(local: [SyncedRecording], script: SyncedScript?) -> [SyncItem] {
        var details: [SyncItem] = [], audio: [SyncItem] = []
        if let script, needsSaving(script) { details.append(.script) }
        for recording in local {
            guard let entry = entries[recording.id] else { continue }
            // Nothing can be sent over a version not yet seen here: it would
            // be refused each time.
            let missing = entry.audio.pieces.subtracting(entry.piecesInCloud)
            audio += missing.sorted().map { .audio(recording.id, piece: $0) }
            if missing.isEmpty, !stale.contains(recording.id), hasChanges(recording, since: entry) {
                details.append(.recording(recording.id))
            }
        }
        return details + audio
    }

    public func toDelete() -> [SyncItem] {
        deleted.sorted { $0.key.uuidString < $1.key.uuidString }.flatMap { id, entry in
            [.recording(id)] + entry.audio.pieces.sorted().map { .audio(id, piece: $0) }
        }
    }

    private func hasChanges(_ local: SyncedRecording, since entry: Entry) -> Bool {
        guard let base = entry.base else { return true }
        return local.comparable(with: base) != base
    }

    private func needsSaving(_ script: SyncedScript) -> Bool {
        guard let scriptBase else { return !script.text.isEmpty }
        return script.text != scriptBase.text
    }

    /// What to send for a recording: this device's version, with the parts
    /// only iCloud knows.
    public func outgoing(_ local: SyncedRecording) -> SyncedRecording {
        guard let entry = entries[local.id] else { return local }
        if let base = entry.base { return local.comparable(with: base) }
        var local = local
        local.audio = entry.audio
        return local
    }

    public mutating func sent(_ recording: SyncedRecording, systemFields: Data) {
        if entries[recording.id] != nil {
            entries[recording.id]?.base = recording
            entries[recording.id]?.systemFields = systemFields
        } else if deleted[recording.id] != nil {
            deleted[recording.id]?.base = recording
            deleted[recording.id]?.systemFields = systemFields
        }
    }

    public mutating func sentAudio(_ id: UUID, piece: Int) {
        entries[id]?.piecesInCloud.insert(piece)
        deleted[id]?.piecesInCloud.insert(piece)
    }

    public mutating func sent(_ script: SyncedScript, systemFields: Data) {
        scriptBase = script
        scriptSystemFields = systemFields
    }

    /// iCloud no longer has it.
    public mutating func sentDeletion(_ item: SyncItem) {
        switch item {
        case .script:
            scriptBase = nil
            scriptSystemFields = nil
        case .recording(let id):
            forgetCloudCopy(of: id)
            dropIfGone(id)
        case .audio(let id, let piece):
            deleted[id]?.piecesInCloud.remove(piece)
            entries[id]?.piecesInCloud.remove(piece)
            dropIfGone(id)
        }
    }

    /// iCloud says it has no such record, though it did: send it as new.
    public mutating func forgetCloudCopy(of id: UUID) {
        // Its audio went with it.
        if let entry = entries[id] { entries[id] = Entry(audio: entry.audio) }
        deleted[id]?.base = nil
        deleted[id]?.systemFields = nil
    }

    private mutating func dropIfGone(_ id: UUID) {
        if let entry = deleted[id], entry.base == nil, entry.piecesInCloud.isEmpty { deleted[id] = nil }
    }

    // MARK: Receiving

    public enum Arrival: Sendable, Equatable {
        /// Nothing to do here.
        case nothing
        /// Change this device's copy to this.
        case update(SyncedRecording)
        /// Not on this device yet.
        case new(SyncedRecording)
    }

    public mutating func received(_ remote: SyncedRecording, systemFields: Data, local: SyncedRecording?) -> Arrival {
        guard deleted[remote.id] == nil else {
            deleted[remote.id]?.systemFields = systemFields
            return .nothing
        }
        let known = entries[remote.id]
        var entry = known ?? Entry(audio: remote.audio)
        if entry.audio != remote.audio { entry.piecesHere = [] }
        entry.audio = remote.audio
        entry.piecesInCloud = remote.audio.pieces  // Sent before the details.
        let base = entry.base
        entry.base = remote
        entry.systemFields = systemFields
        entries[remote.id] = entry
        guard let local else { return .new(remote) }
        let merged = SyncedRecording.merge(base: base, local: local, remote: remote)
        return merged == local.comparable(with: remote) && local.options == merged.options ? .nothing : .update(merged)
    }

    /// A piece of audio has been downloaded. Audio can arrive before the
    /// details, so pieces of unknown recordings are the caller's to keep.
    public mutating func receivedAudio(_ id: UUID, piece: Int) {
        entries[id]?.piecesHere.insert(piece)
        entries[id]?.piecesInCloud.insert(piece)
    }

    /// The recording is complete here (or its pieces were no good).
    public mutating func clearPieces(_ id: UUID) {
        entries[id]?.piecesHere = []
    }

    /// Deleted on another device. Returns whether to move this device's copy
    /// to the Trash: no if it has changes nobody else has seen, which are sent
    /// again instead.
    public mutating func receivedDeletion(_ id: UUID, local: SyncedRecording?) -> Bool {
        if deleted[id] != nil {
            sentDeletion(.recording(id))
            return false
        }
        guard let entry = entries[id] else { return false }
        if let local, entry.base == nil || hasChanges(local, since: entry) {
            entries[id] = Entry(audio: entry.audio)
            return false
        }
        entries[id] = nil
        return local != nil
    }

    public enum ScriptArrival: Sendable, Equatable {
        case nothing
        case use(SyncedScript)
        /// Both devices changed it. `use` is the later one; `other` would
        /// be lost if nobody were told.
        case conflict(use: SyncedScript, other: SyncedScript)
    }

    public mutating func received(_ remote: SyncedScript, systemFields: Data, local: SyncedScript) -> ScriptArrival {
        let base = scriptBase
        scriptBase = remote
        scriptSystemFields = systemFields
        if remote.text == local.text { return .nothing }
        let changedHere = base.map { $0.text != local.text } ?? !local.text.isEmpty
        guard changedHere else { return .use(remote) }
        if base?.text == remote.text || remote.text.isEmpty { return .nothing }
        return remote.modifiedAt > local.modifiedAt
            ? .conflict(use: remote, other: local)
            : .conflict(use: local, other: remote)
    }

    // MARK: Looking after itself

    /// Recordings in iCloud that aren't on this device.
    public func notHere(local: Set<UUID>) -> [SyncedRecording] {
        entries.filter { !local.contains($0.key) }.compactMap(\.value.base).sorted { $0.createdAt > $1.createdAt }
    }

    /// Which pieces are waiting on disk.
    public mutating func setPiecesHere(_ id: UUID, _ pieces: Set<Int>) {
        guard let entry = entries[id] else { return }
        entries[id]?.piecesHere = pieces.intersection(entry.audio.pieces)
    }

    /// Forgets what iCloud has, for starting again. Touches no recordings.
    public mutating func reset() {
        self = SyncLedger()
    }
}
