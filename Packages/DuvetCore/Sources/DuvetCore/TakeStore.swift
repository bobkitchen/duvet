import Foundation

/// Manages the folder of takes: lists, names, renames and deletes them.
///
/// Audio files are the source of truth. Details the file can't hold (display
/// name, room-tone position, a stable id) live in a hidden index file in the
/// same folder. A WAV dropped into the folder by hand still shows up; it just
/// has no room-tone record.
///
/// Not thread-safe. Use it from one actor (the app uses the main actor).
public struct TakeStore: Sendable {
    /// Kept from when the app was called Voiceover, so existing take folders still load.
    public static let indexFileName = ".voiceover-takes.json"

    public enum StoreError: Error, Equatable {
        case invalidName
        case takeNotFound
    }

    public let folder: URL
    private let timeZone: TimeZone

    public init(folder: URL, timeZone: TimeZone = .current) {
        self.folder = folder
        self.timeZone = timeZone
    }

    /// Where a take's audio lives.
    public func url(for take: Take) -> URL {
        folder.appendingPathComponent(take.fileName, isDirectory: false)
    }

    public func ensureFolderExists() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Listing

    /// All takes, newest first. Brings the index up to date with the folder,
    /// fills in lengths that aren't known, and puts right a recording cut
    /// short by a crash. `recording` is the file being recorded now, if any:
    /// it's left alone.
    public func list(recording: URL? = nil) throws -> [Take] {
        try ensureFolderExists()
        var (index, changed) = try loadIndex()
        let fileNames = try audioFileNames()

        var takes: [Take] = []
        for fileName in fileNames {
            var take: Take
            if let known = index[fileName] {
                take = known
            } else {
                let created = creationDate(of: fileName) ?? Date()
                take = Take(
                    id: TakeIndex.stableID(fileName: fileName, createdAt: created),
                    name: (fileName as NSString).deletingPathExtension,
                    fileName: fileName,
                    createdAt: created
                )
                changed = true
            }
            if (take.duration ?? 0) <= 0, fileName != recording?.lastPathComponent, let duration = length(of: fileName) {
                take.duration = duration
                changed = true
            }
            index[fileName] = take
            takes.append(take)
        }

        let present = Set(fileNames)
        for key in index.keys where !present.contains(key) {
            index.removeValue(forKey: key)
            changed = true
        }
        // A full disk must never hide recordings: it's saved next time.
        if changed { try? saveIndex(index) }

        return takes.sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: Creating

    /// Picks a name and an unused file URL for a new take. Nothing is written
    /// until the recorder creates the file and `add` records it.
    public func prepareNewTake(at date: Date = Date()) throws -> (name: String, url: URL) {
        try ensureFolderExists()
        let names = try list().map(\.name)
        let name = TakeNaming.defaultName(number: TakeNaming.nextNumber(existingNames: names))
        let fileName = uniqueFileName(TakeNaming.fileName(name: name, createdAt: date, timeZone: timeZone))
        return (name, folder.appendingPathComponent(fileName, isDirectory: false))
    }

    /// An unused file URL for a file imported as a take called `name`.
    public func prepareImport(name: String, at date: Date = Date()) throws -> URL {
        try ensureFolderExists()
        let fileName = uniqueFileName(TakeNaming.fileName(name: name, createdAt: date, timeZone: timeZone))
        return folder.appendingPathComponent(fileName, isDirectory: false)
    }

    /// Records a finished take whose audio is already at `url` in the folder.
    @discardableResult
    public func add(
        name: String,
        url: URL,
        createdAt: Date,
        duration: Double?,
        roomTone: RoomTone?,
        importedFrom: String? = nil
    ) throws -> Take {
        var index = try loadIndex().takes
        let take = Take(
            name: name,
            fileName: url.lastPathComponent,
            createdAt: createdAt,
            duration: duration,
            roomTone: roomTone,
            importedFrom: importedFrom
        )
        index[take.fileName] = take
        try saveIndex(index)
        return take
    }

    // MARK: Trimming

    /// Sets or clears (nil) a take's trim. The file is untouched.
    @discardableResult
    public func setTrim(_ take: Take, to trim: TakeTrim?) throws -> Take {
        var index = try loadIndex().takes
        guard var current = index[take.fileName] else { throw StoreError.takeNotFound }
        current.trim = trim
        index[current.fileName] = current
        try saveIndex(index)
        return current
    }

    /// Sets a take's cuts (nil or empty for none). The file is untouched.
    @discardableResult
    public func setCuts(_ take: Take, to cuts: [TakeCut]?) throws -> Take {
        var index = try loadIndex().takes
        guard var current = index[take.fileName] else { throw StoreError.takeNotFound }
        current.cuts = (cuts?.isEmpty ?? true) ? nil : cuts?.sorted { $0.startFrame < $1.startFrame }
        index[current.fileName] = current
        try saveIndex(index)
        return current
    }

    /// Saves which suggested cuts the person chose to keep.
    @discardableResult
    public func setKeptSuggestions(_ take: Take, to ids: [String]?) throws -> Take {
        var index = try loadIndex().takes
        guard var current = index[take.fileName] else { throw StoreError.takeNotFound }
        current.keptSuggestions = (ids?.isEmpty ?? true) ? nil : ids
        index[current.fileName] = current
        try saveIndex(index)
        return current
    }

    /// Saves the sounds found in a take and their Keep/Remove choices.
    @discardableResult
    public func setSounds(_ take: Take, to sounds: [SoundEvent]?) throws -> Take {
        var index = try loadIndex().takes
        guard var current = index[take.fileName] else { throw StoreError.takeNotFound }
        current.sounds = sounds
        index[current.fileName] = current
        try saveIndex(index)
        return current
    }

    /// Saves how a take compared with its script.
    @discardableResult
    public func setScriptCheck(_ take: Take, to check: ScriptCheck.Result?) throws -> Take {
        var index = try loadIndex().takes
        guard var current = index[take.fileName] else { throw StoreError.takeNotFound }
        current.scriptCheck = check
        index[current.fileName] = current
        try saveIndex(index)
        return current
    }

    // MARK: Renaming and deleting

    /// Renames a take and its file. The file keeps its date stamp, so Finder
    /// still sorts takes by when they were recorded.
    @discardableResult
    public func rename(_ take: Take, to rawName: String) throws -> Take {
        guard let name = TakeNaming.sanitize(rawName) else { throw StoreError.invalidName }
        var index = try loadIndex().takes
        guard var current = index[take.fileName] else { throw StoreError.takeNotFound }
        if current.name == name { return current }

        let desired = TakeNaming.fileName(name: name, createdAt: current.createdAt, timeZone: timeZone)
        // A change of case only is the same file on a case-insensitive volume.
        let sameFile = desired.lowercased() == current.fileName.lowercased()
        let newFileName = sameFile ? desired : uniqueFileName(desired)
        if newFileName != current.fileName {
            try FileManager.default.moveItem(
                at: folder.appendingPathComponent(current.fileName),
                to: folder.appendingPathComponent(newFileName)
            )
        }

        index.removeValue(forKey: current.fileName)
        current.name = name
        current.fileName = newFileName
        index[newFileName] = current
        try saveIndex(index)
        return current
    }

    /// Puts a deleted take back in the list, with everything known about it,
    /// once its file is back in the folder (Undo after Move to Trash).
    public func restore(_ take: Take) throws {
        var index = try loadIndex().takes
        index[take.fileName] = take
        try saveIndex(index)
    }

    /// Removes a take. `discard` does the file operation, so the app can move
    /// the file to the Trash while tests delete it outright.
    public func delete(_ take: Take, discard: (URL) throws -> Void) throws {
        let fileURL = url(for: take)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try discard(fileURL)
        }
        var index = try loadIndex().takes
        index.removeValue(forKey: take.fileName)
        try saveIndex(index)
    }

    // MARK: From other devices

    /// Saves changes made on another device. The name is `rename`'s to change,
    /// as the file follows it.
    @discardableResult
    public func update(_ take: Take, from synced: SyncedRecording) throws -> Take {
        var index = try loadIndex().takes
        guard let current = index[take.fileName] else { throw StoreError.takeNotFound }
        var updated = synced.applied(to: current)
        updated.name = current.name
        index[take.fileName] = updated
        try saveIndex(index)
        return updated
    }

    /// Adds a recording made on another device, moving its audio in. The
    /// details are saved first, so the file is never listed as a new one.
    @discardableResult
    public func insert(_ synced: SyncedRecording, movingAudioFrom audio: URL) throws -> Take {
        var index = try loadIndex().takes
        if let known = index.values.first(where: { $0.id == synced.id }),
           FileManager.default.fileExists(atPath: url(for: known).path) { return known }
        // The name came from elsewhere, so make sure it can only be a name.
        let name = TakeNaming.sanitize(synced.name) ?? "Recording"
        let fileName = uniqueFileName(TakeNaming.fileName(name: name, createdAt: synced.createdAt, timeZone: timeZone))
        var take = synced.applied(to: Take(id: synced.id, name: name, fileName: fileName, createdAt: synced.createdAt))
        take.name = name
        index = index.filter { $0.value.id != synced.id }
        index[fileName] = take
        try? FileManager.default.setAttributes([.creationDate: synced.createdAt], ofItemAtPath: audio.path)
        try saveIndex(index)
        // By way of a hidden name: across disks a move is a copy, and one cut
        // short must not pass for the whole recording.
        let arriving = folder.appendingPathComponent(".arriving-\(synced.id.uuidString)")
        do {
            try? FileManager.default.removeItem(at: arriving)
            try FileManager.default.moveItem(at: audio, to: arriving)
            try FileManager.default.moveItem(at: arriving, to: folder.appendingPathComponent(fileName))
        } catch {
            try? FileManager.default.removeItem(at: arriving)
            index[fileName] = nil
            try? saveIndex(index)
            throw error
        }
        return take
    }

    // MARK: Private

    private var indexURL: URL {
        folder.appendingPathComponent(Self.indexFileName, isDirectory: false)
    }

    private func audioFileNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { name in
            !name.hasPrefix(".") && (name as NSString).pathExtension.lowercased() == TakeNaming.fileExtension
        }
    }

    private func creationDate(of fileName: String) -> Date? {
        let path = folder.appendingPathComponent(fileName).path
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return (attributes?[.creationDate] ?? attributes?[.modificationDate]) as? Date
    }

    /// Appends " 2", " 3"… before the extension until the name is free.
    private func uniqueFileName(_ fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = fileName
        var counter = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate).path) {
            candidate = "\(base) \(counter).\(ext)"
            counter += 1
        }
        return candidate
    }

    /// The saved details, and whether some couldn't be read. If so, the file
    /// is copied aside first, as it's about to be saved over.
    private func loadIndex() throws -> (takes: [String: Take], damaged: Bool) {
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return ([:], false) }
        let data = try Data(contentsOf: indexURL)
        guard !data.isEmpty else { return ([:], false) }
        // A damaged index must never hide recordings: what can't be read is
        // started again from the files.
        let index = try? Self.decoder.decode(TakeIndex.self, from: data)
        let damaged = index?.isDamaged ?? true
        if damaged { keepDamaged(data) }
        return (Dictionary((index?.takes ?? []).map { ($0.fileName, $0) }, uniquingKeysWith: { first, _ in first }), damaged)
    }

    /// Copies an index that can't all be read to `.voiceover-takes.damaged.json`
    /// (or "… 2", "… 3"), never over an earlier one, unless it's there already.
    private func keepDamaged(_ data: Data) {
        let base = (Self.indexFileName as NSString).deletingPathExtension + ".damaged"
        for number in 1...20 {
            let url = folder.appendingPathComponent(number == 1 ? "\(base).json" : "\(base) \(number).json")
            if FileManager.default.fileExists(atPath: url.path) {
                if (try? Data(contentsOf: url)) == data { return }
                continue
            }
            try? data.write(to: url, options: .atomic)
            return
        }
    }

    /// How long the file is, in seconds; first putting right a header left
    /// unfinished by a crash, unless the file was written to just now (it
    /// may be being recorded, by another copy of the app). Nil if unknown.
    private func length(of fileName: String) -> Double? {
        let url = folder.appendingPathComponent(fileName)
        guard let header = WAVRepair.header(of: url) else { return nil }
        let end = header.dataStart + header.dataSize
        if header.dataSize > 0, end <= header.fileSize, header.riffSize + 8 >= end { return header.duration }
        // Unfinished, or still being written or copied in.
        let written = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard let written, abs(written.timeIntervalSinceNow) > Self.settledSeconds else { return nil }
        let repaired = WAVRepair.repair(url) ? WAVRepair.header(of: url) : header
        return repaired.flatMap { $0.duration > 0 ? $0.duration : nil }
    }

    /// A file untouched for this long isn't being recorded.
    static let settledSeconds = 10.0

    private func saveIndex(_ index: [String: Take]) throws {
        let takes = index.values.sorted { $0.createdAt < $1.createdAt }
        let data = try Self.encoder.encode(takes)
        try data.write(to: indexURL, options: .atomic)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
