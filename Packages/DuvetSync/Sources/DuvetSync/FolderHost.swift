import DuvetCore
import Foundation

/// The plainest app there could be: a folder of recordings and a script. The
/// checks use it to be two devices at once, and an iPhone app can start here.
@MainActor
public final class FolderHost: SyncHost {
    public let store: TakeStore
    public private(set) var options: [UUID: CleanOptions] = [:]
    public private(set) var script = SyncedScript(text: "", modifiedAt: .distantPast)
    public private(set) var replacedScript: SyncedScript?
    private let trash: URL

    /// `trash` is where recordings deleted on another device go.
    public init(folder: URL, trash: URL) throws {
        store = TakeStore(folder: folder)
        self.trash = trash
        try store.ensureFolderExists()
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    public func write(_ text: String, at date: Date = .now) { script = SyncedScript(text: text, modifiedAt: date) }
    public func setOptions(_ new: CleanOptions, for id: UUID) { options[id] = new }

    public func syncedTakes() throws -> [Take] { try store.list().filter { ($0.duration ?? 0) > 0 } }
    public func audioURL(for take: Take) -> URL { store.url(for: take) }
    public func soundOptions(for take: Take) -> CleanOptions? { options[take.id] }

    public func update(_ take: Take, from recording: SyncedRecording) throws {
        let current = take.name == recording.name ? take : try store.rename(take, to: recording.name)
        try store.update(current, from: recording)
        if let new = recording.options { options[take.id] = new }
    }

    public func add(_ recording: SyncedRecording, movingAudioFrom audio: URL) throws {
        try store.insert(recording, movingAudioFrom: audio)
        if let new = recording.options { options[recording.id] = new }
    }

    public func moveToTrash(_ take: Take) throws {
        try store.delete(take) { url in
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent("\(UUID().uuidString) \(url.lastPathComponent)"))
        }
    }

    public var syncedScript: SyncedScript { script }
    public func use(_ script: SyncedScript, insteadOf other: SyncedScript?) {
        self.script = script
        if let other { replacedScript = other }
    }
}
