import CloudKit
import DuvetCore
import Foundation

/// How things are written in iCloud. Once an app has shipped, names and types
/// here can be added to but never changed: older copies still read them.
enum Records {
    /// Details and scripts: small, wanted by every device.
    static let library = CKRecordZone.ID(zoneName: "Library")
    /// Audio, apart so that a phone can leave it in iCloud.
    static let audio = CKRecordZone.ID(zoneName: "Audio")
    static let zones = [library, audio]

    static let recordingType = "Recording"
    static let audioType = "AudioPiece"
    static let scriptType = "Script"

    /// Something here was written by a newer Duvet than this one.
    struct Unreadable: Error {}

    static func id(_ item: SyncItem) -> CKRecord.ID {
        if case .audio = item { return CKRecord.ID(recordName: item.name, zoneID: audio) }
        return CKRecord.ID(recordName: item.name, zoneID: library)
    }

    // MARK: CloudKit's own notes

    static func systemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    private static func record(_ type: String, _ item: SyncItem, systemFields: Data?) -> CKRecord {
        if let systemFields, let coder = try? NSKeyedUnarchiver(forReadingFrom: systemFields) {
            coder.requiresSecureCoding = true
            defer { coder.finishDecoding() }
            if let record = CKRecord(coder: coder), record.recordID == id(item) { return record }
        }
        return CKRecord(recordType: type, recordID: id(item))
    }

    // MARK: Recordings

    static func record(for recording: SyncedRecording, systemFields: Data?) throws -> CKRecord {
        let record = record(recordingType, .recording(recording.id), systemFields: systemFields)
        record["createdAt"] = recording.createdAt
        record["audioBytes"] = recording.audio.byteCount
        record["audioHash"] = recording.audio.sha256
        record["audioPieceSize"] = recording.audio.pieceSize
        // What people said and named is encrypted.
        let values = record.encryptedValues
        values["name"] = recording.name
        // Written even when there is none ("null"), so taking away the last
        // cut is a change like any other.
        values["duration"] = try json(recording.duration)
        values["roomTone"] = try json(recording.roomTone)
        values["importedFrom"] = try json(recording.importedFrom)
        values["trim"] = try json(recording.trim)
        values["cuts"] = try json(recording.cuts)
        values["sounds"] = try json(recording.sounds)
        values["scriptCheck"] = try json(recording.scriptCheck)
        values["keptSuggestions"] = try json(recording.keptSuggestions)
        values["options"] = try json(recording.options)
        return record
    }

    static func recording(from record: CKRecord) throws -> SyncedRecording {
        guard case .recording(let id)? = SyncItem(name: record.recordID.recordName),
              let createdAt = record["createdAt"] as? Date,
              let bytes = record["audioBytes"] as? Int, bytes > 0,
              let hash = record["audioHash"] as? String,
              let pieceSize = record["audioPieceSize"] as? Int, pieceSize > 0,
              let name = record.encryptedValues["name"] as? String
        else { throw Unreadable() }
        var recording = SyncedRecording(id: id, name: name, createdAt: createdAt,
                                        audio: SyncedAudio(byteCount: bytes, sha256: hash, pieceSize: pieceSize))
        recording.duration = try value("duration", of: record)
        recording.roomTone = try value("roomTone", of: record)
        recording.importedFrom = try value("importedFrom", of: record)
        recording.trim = try value("trim", of: record)
        recording.cuts = try value("cuts", of: record)
        recording.sounds = try value("sounds", of: record)
        recording.scriptCheck = try value("scriptCheck", of: record)
        recording.keptSuggestions = try value("keptSuggestions", of: record)
        recording.options = try value("options", of: record)
        return recording
    }

    private static func json<T: Encodable>(_ value: T?) throws -> Data {
        guard let value else { return Data("null".utf8) }
        return try JSONEncoder().encode(value)
    }

    private static func value<T: Decodable>(_ key: String, of record: CKRecord) throws -> T? {
        guard let data = record.encryptedValues[key] as? Data else { return nil }
        // Unreadable must not become "none": it would be saved over.
        do { return try JSONDecoder().decode(T?.self, from: data) } catch { throw Unreadable() }
    }

    // MARK: Audio and scripts

    static func audioPiece(_ id: UUID, _ piece: Int, file: URL) -> CKRecord {
        let record = CKRecord(recordType: audioType, recordID: self.id(.audio(id, piece: piece)))
        record["data"] = CKAsset(fileURL: file)
        return record
    }

    static func record(for script: SyncedScript, systemFields: Data?) -> CKRecord {
        let record = record(scriptType, .script, systemFields: systemFields)
        record["modifiedAt"] = script.modifiedAt
        record.encryptedValues["text"] = script.text
        return record
    }

    static func script(from record: CKRecord) throws -> SyncedScript {
        guard let text = record.encryptedValues["text"] as? String,
              let modifiedAt = record["modifiedAt"] as? Date else { throw Unreadable() }
        return SyncedScript(text: text, modifiedAt: modifiedAt)
    }
}
