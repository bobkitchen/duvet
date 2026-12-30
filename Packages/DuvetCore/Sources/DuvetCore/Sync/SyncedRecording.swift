import CryptoKit
import Foundation

/// What a recording's audio file is, so another device can tell it has all of
/// it. Audio never changes once recorded, so it is sent once, in pieces.
public struct SyncedAudio: Codable, Sendable, Equatable {
    /// Bytes in each piece but the last. Small, so that little is lost when a
    /// connection drops, and several can go at once: one file at a time is far
    /// slower. (Apple documents no size limit for a file in a native CloudKit
    /// record, only an old 50 MB one for the web API.)
    public static let pieceSize = 4 * 1024 * 1024

    public var byteCount: Int
    public var sha256: String
    public var pieceSize: Int

    public init(byteCount: Int, sha256: String, pieceSize: Int = SyncedAudio.pieceSize) {
        self.byteCount = byteCount
        self.sha256 = sha256
        self.pieceSize = pieceSize
    }

    public var pieceCount: Int {
        guard byteCount > 0, pieceSize > 0 else { return 0 }
        return (byteCount - 1) / pieceSize + 1
    }

    public var pieces: Set<Int> { Set(0..<pieceCount) }

    public enum FileError: Error, Equatable { case empty, wrongPiece, damaged }

    /// Reads the file through once, a piece at a time.
    public init(of url: URL, pieceSize: Int = SyncedAudio.pieceSize) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var count = 0
        while let data = try file.read(upToCount: 4 * 1024 * 1024), !data.isEmpty {
            hash.update(data: data)
            count += data.count
        }
        guard count > 0 else { throw FileError.empty }
        self.init(byteCount: count, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(), pieceSize: pieceSize)
    }

    /// Copies one piece of `source` to a file of its own.
    public func writePiece(_ index: Int, of source: URL, to target: URL) throws {
        guard pieces.contains(index) else { throw FileError.wrongPiece }
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(index) * UInt64(pieceSize))
        let wanted = min(pieceSize, byteCount - index * pieceSize)
        guard let data = try file.read(upToCount: wanted), data.count == wanted else { throw FileError.damaged }
        try data.write(to: target, options: .atomic)
    }

    /// Joins the pieces into `target`, and checks that it is the same file
    /// that was sent. Nothing is left at `target` if it isn't.
    public func join(_ piece: (Int) -> URL, to target: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: target)
        do {
            guard fm.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            for index in 0..<pieceCount {
                try output.write(contentsOf: Data(contentsOf: piece(index)))
            }
            try output.synchronize()
            let joined = try SyncedAudio(of: target, pieceSize: pieceSize)
            guard joined == self else { throw FileError.damaged }
        } catch {
            try? fm.removeItem(at: target)
            throw error
        }
    }
}

/// A recording as every device sees it. It has no file name: each device
/// names its own copy.
public struct SyncedRecording: Codable, Sendable, Equatable, Identifiable {
    // Set when it's made.
    public var id: UUID
    public var createdAt: Date
    public var audio: SyncedAudio
    public var duration: Double?
    public var roomTone: RoomTone?
    public var importedFrom: String?

    // What people change.
    public var name: String
    public var trim: TakeTrim?
    public var cuts: [TakeCut]?
    public var sounds: [SoundEvent]?
    public var scriptCheck: ScriptCheck.Result?
    public var keptSuggestions: [String]?
    /// The sound settings; nil if none were chosen on this device.
    public var options: CleanOptions?

    public init(_ take: Take, options: CleanOptions?, audio: SyncedAudio) {
        id = take.id
        createdAt = take.createdAt
        self.audio = audio
        duration = take.duration
        roomTone = take.roomTone
        importedFrom = take.importedFrom
        name = take.name
        trim = take.trim
        cuts = take.cuts
        sounds = take.sounds
        scriptCheck = take.scriptCheck
        keptSuggestions = take.keptSuggestions
        self.options = options
    }

    public init(id: UUID, name: String, createdAt: Date, audio: SyncedAudio) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.audio = audio
    }

    /// `take` with everything this knows; its file name stays its own.
    public func applied(to take: Take) -> Take {
        var take = take
        take.name = name
        take.duration = take.duration ?? duration
        take.roomTone = roomTone
        take.importedFrom = importedFrom
        take.trim = trim
        take.cuts = cuts
        take.sounds = sounds
        take.scriptCheck = scriptCheck
        take.keptSuggestions = keptSuggestions
        return take
    }

    /// This device's version, for comparing with what iCloud has: what's set
    /// once is taken from there (dates lose their fractions when saved), and
    /// having no sound settings here isn't a change.
    func comparable(with base: SyncedRecording) -> SyncedRecording {
        var local = self
        local.createdAt = base.createdAt
        local.audio = base.audio
        local.duration = base.duration
        local.roomTone = base.roomTone
        local.importedFrom = base.importedFrom
        local.options = options ?? base.options
        return local
    }

    /// Puts changes made here and elsewhere together, field by field. `base`
    /// is what both started from. Where both changed the same field, cuts and
    /// kept suggestions are combined and otherwise this device's change wins:
    /// it is the later to reach iCloud.
    public static func merge(base: SyncedRecording?, local: SyncedRecording, remote: SyncedRecording) -> SyncedRecording {
        let local = local.comparable(with: remote)
        var merged = remote
        func pick<T: Equatable>(_ field: WritableKeyPath<SyncedRecording, T>) {
            if let base {
                if local[keyPath: field] != base[keyPath: field] { merged[keyPath: field] = local[keyPath: field] }
            }
        }
        /// Never synced before, so there's no telling which is newer: keep
        /// what iCloud has, and fill in what it doesn't.
        func pickOptional<T: Equatable>(_ field: WritableKeyPath<SyncedRecording, T?>) {
            if base != nil { pick(field) } else { merged[keyPath: field] = remote[keyPath: field] ?? local[keyPath: field] }
        }
        pick(\.name)
        pickOptional(\.trim)
        pickOptional(\.sounds)
        pickOptional(\.scriptCheck)
        if let options = local.options, base == nil || options != base?.options {
            merged.options = base == nil ? (remote.options ?? options) : options
        }

        let cuts = combine(base: base?.cuts, local: local.cuts, remote: remote.cuts)
        merged.cuts = joined(cuts)
        let kept = combine(base: base?.keptSuggestions, local: local.keptSuggestions, remote: remote.keptSuggestions)
        merged.keptSuggestions = kept.isEmpty ? nil : kept
        return merged
    }

    /// Everything added on either side, less everything taken out on either.
    private static func combine<T: Hashable>(base: [T]?, local: [T]?, remote: [T]?) -> [T] {
        let base = Set(base ?? []), local = local ?? [], remote = remote ?? []
        let gone = base.subtracting(local)
        let kept = remote.filter { !gone.contains($0) }
        let known = Set(remote).union(base)
        return kept + local.filter { !known.contains($0) }
    }

    /// In order, with cuts that overlap made one.
    private static func joined(_ cuts: [TakeCut]) -> [TakeCut]? {
        var result: [TakeCut] = []
        for cut in cuts.sorted(by: { ($0.startFrame, $0.endFrame) < ($1.startFrame, $1.endFrame) }) {
            if let last = result.last, last.sampleRate == cut.sampleRate, cut.startFrame < last.endFrame {
                result[result.count - 1].endFrame = max(last.endFrame, cut.endFrame)
            } else {
                result.append(cut)
            }
        }
        return result.isEmpty ? nil : result
    }
}

/// The teleprompter's script, as every device sees it.
public struct SyncedScript: Codable, Sendable, Equatable {
    public var text: String
    public var modifiedAt: Date

    public init(text: String, modifiedAt: Date) {
        self.text = text
        self.modifiedAt = modifiedAt
    }
}
