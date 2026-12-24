import CryptoKit
import Foundation

/// The list of recordings as saved, read so that one entry, or one part of
/// an entry, that can't be read (from a newer Duvet, say) costs only itself.
struct TakeIndex: Decodable {
    var takes: [Take] = []
    /// Something in it couldn't be read, and is lost once it's saved again.
    var isDamaged = false

    init(from decoder: any Decoder) throws {
        for entry in try decoder.singleValueContainer().decode([Entry].self) {
            if let take = entry.take { takes.append(take) }
            if entry.isDamaged { isDamaged = true }
        }
    }

    /// Decodes what it can and never fails, so the rest of a list goes on.
    private struct Lossy<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: any Decoder) { value = try? Value(from: decoder) }
    }

    private struct Entry: Decodable {
        var take: Take?
        var isDamaged = false

        enum Key: String, CodingKey {
            case id, name, fileName, createdAt, duration, roomTone, importedFrom, trim, sounds, scriptCheck, cuts, keptSuggestions
        }

        init(from decoder: any Decoder) {
            if let whole = try? Take(from: decoder) {
                take = whole
                return
            }
            isDamaged = true
            // Field by field. Without a file name there's nothing to keep.
            guard let c = try? decoder.container(keyedBy: Key.self),
                  let fileName = try? c.decode(String.self, forKey: .fileName) else { return }
            func read<Value: Decodable>(_ key: Key, as: Value.Type = Value.self) -> Value? {
                (try? c.decodeIfPresent(Value.self, forKey: key)) ?? nil
            }
            func readList<Value: Decodable>(_ key: Key, of: Value.Type = Value.self) -> [Value]? {
                read(key, as: [Lossy<Value>].self)?.compactMap(\.value)
            }
            let created: Date = read(.createdAt) ?? .now
            var salvaged = Take(
                id: read(.id) ?? TakeIndex.stableID(fileName: fileName, createdAt: created),
                name: read(.name) ?? (fileName as NSString).deletingPathExtension,
                fileName: fileName, createdAt: created, duration: read(.duration), roomTone: read(.roomTone),
                importedFrom: read(.importedFrom), trim: read(.trim), sounds: readList(.sounds)
            )
            salvaged.scriptCheck = read(.scriptCheck)
            salvaged.cuts = readList(.cuts)
            salvaged.keptSuggestions = readList(.keptSuggestions)
            take = salvaged
        }
    }

    /// The same id each time for the same file, so a recording found in the
    /// folder stays the same one even when the list can't be saved.
    static func stableID(fileName: String, createdAt: Date) -> UUID {
        let digest = Array(SHA256.hash(data: Data("\(fileName)|\(createdAt.timeIntervalSince1970)".utf8)).prefix(16))
        return NSUUID(uuidBytes: digest) as UUID
    }
}
