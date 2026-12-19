import Foundation

/// The stretch of room tone at the start of a take.
///
/// Every take begins with a few seconds of silence so later cleaning stages
/// can learn the room's noise. The recorder notes where that stretch ends.
public struct RoomTone: Codable, Sendable, Equatable {
    /// How long the app asks the person to stay quiet.
    public static let targetSeconds: Double = 3

    public var startFrame: Int64
    public var frameCount: Int64
    public var sampleRate: Double

    public init(startFrame: Int64 = 0, frameCount: Int64, sampleRate: Double) {
        self.startFrame = startFrame
        self.frameCount = max(0, frameCount)
        self.sampleRate = sampleRate
    }

    public var startSeconds: Double { sampleRate > 0 ? Double(startFrame) / sampleRate : 0 }
    public var durationSeconds: Double { sampleRate > 0 ? Double(frameCount) / sampleRate : 0 }
    public var endFrame: Int64 { startFrame + frameCount }

    /// True if enough silence was captured to be useful as a noise profile.
    /// Allows a little slack for the countdown timer.
    public var isUsable: Bool { durationSeconds >= Self.targetSeconds * 0.8 }
}

/// One recording in the takes folder.
public struct Take: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    /// What the person sees, e.g. "Take 3" or "Thank you, Margaret".
    public var name: String
    /// File name inside the takes folder, e.g. "2026-12-19 11.42.03 Take 3.wav".
    public var fileName: String
    public var createdAt: Date
    /// Length in seconds, if known.
    public var duration: Double?
    public var roomTone: RoomTone?

    public init(
        id: UUID = UUID(),
        name: String,
        fileName: String,
        createdAt: Date,
        duration: Double? = nil,
        roomTone: RoomTone? = nil
    ) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.createdAt = createdAt
        self.duration = duration
        self.roomTone = roomTone
    }
}

/// Names and file names for takes.
public enum TakeNaming {
    public static let fileExtension = "wav"
    static let prefix = "Take "

    /// "Take 3".
    public static func defaultName(number: Int) -> String {
        "\(prefix)\(number)"
    }

    /// One more than the highest "Take N" among `existingNames`, or 1.
    public static func nextNumber(existingNames: some Sequence<String>) -> Int {
        var highest = 0
        for name in existingNames where name.hasPrefix(prefix) {
            if let number = Int(name.dropFirst(prefix.count)), number > highest {
                highest = number
            }
        }
        return highest + 1
    }

    /// "2026-12-19 11.42.03", sortable and safe in Finder (no colons).
    public static func dateStamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02d %02d.%02d.%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }

    /// "2026-12-19 11.42.03 Take 3.wav".
    public static func fileName(name: String, createdAt: Date, timeZone: TimeZone = .current) -> String {
        "\(dateStamp(createdAt, timeZone: timeZone)) \(name).\(fileExtension)"
    }

    /// Cleans a name typed by the person so it is safe as part of a file name.
    /// Returns nil if nothing usable is left.
    public static func sanitize(_ raw: String) -> String? {
        var cleaned = String(raw.unicodeScalars.map { scalar -> Character in
            switch scalar {
            case "/", ":", "\\": "-"
            case _ where CharacterSet.controlCharacters.contains(scalar): " "
            default: Character(scalar)
            }
        })
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
            cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        }
        if cleaned.count > 100 {
            cleaned = String(cleaned.prefix(100)).trimmingCharacters(in: .whitespaces)
        }
        return cleaned.isEmpty ? nil : cleaned
    }
}
