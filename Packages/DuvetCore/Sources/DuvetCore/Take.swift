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
    /// For a recorded take, the silence at its start. For an imported file,
    /// the quietest stretch found in it (anywhere), if there was one.
    public var roomTone: RoomTone?
    /// The name of the file this take was imported from; nil if recorded.
    public var importedFrom: String?
    /// The part of the take that's kept, if trimmed. The recording itself
    /// is never cut: the trim is applied to the cleaned copy and exports.
    public var trim: TakeTrim?
    /// One-off sounds found in it, with Keep/Remove choices; nil until it
    /// has been checked. Removals apply to the cleaned copy and exports.
    public var sounds: [SoundEvent]?
    /// Read from a script: which lines were skipped or changed, once checked.
    public var scriptCheck: ScriptCheck.Result?
    /// Stretches taken out (pauses, retakes, fillers), in frames of the
    /// file; nil if none. Like the trim, they apply to the cleaned copy and
    /// exports, never the recording.
    public var cuts: [TakeCut]?
    /// Suggested cuts the person chose to keep (`EditSuggestions.Suggestion.id`),
    /// so they aren't suggested again.
    public var keptSuggestions: [String]?

    /// The sounds set to Remove.
    public var soundsToRemove: [SoundEvent] { (sounds ?? []).filter(\.remove) }

    public init(
        id: UUID = UUID(),
        name: String,
        fileName: String,
        createdAt: Date,
        duration: Double? = nil,
        roomTone: RoomTone? = nil,
        importedFrom: String? = nil,
        trim: TakeTrim? = nil,
        sounds: [SoundEvent]? = nil
    ) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.createdAt = createdAt
        self.duration = duration
        self.roomTone = roomTone
        self.importedFrom = importedFrom
        self.trim = trim
        self.sounds = sounds
    }

    public var isImported: Bool { importedFrom != nil }

    /// Where the voice can start: after the recorded room tone, or the very
    /// start of an imported file.
    public var contentStartFrame: Int {
        isImported ? 0 : Int(roomTone?.endFrame ?? 0)
    }

    /// Seconds of room tone at the start of a recorded take. The app keeps
    /// it out of sight: times, lengths and the waveform start after it.
    /// 0 for an import.
    public var hiddenLeadSeconds: Double {
        guard !isImported, let roomTone, roomTone.sampleRate > 0 else { return 0 }
        return Double(roomTone.endFrame) / roomTone.sampleRate
    }

    /// The take's length as shown: without the hidden room tone.
    public var shownDuration: Double? {
        duration.map { max(0, $0 - hiddenLeadSeconds) }
    }

    /// The frames to clean in a file of `totalFrames`: room tone in front
    /// for the cleaning stages to learn from (the recorded silence at the
    /// start, or an import's quietest stretch, copied from wherever it is),
    /// then the voice: the trimmed part, or everything after the room tone.
    public func region(totalFrames: Int) -> TakeRegion {
        let contentStart = min(contentStartFrame, totalFrames)
        var start = contentStart
        var end = totalFrames
        if let trim {
            start = min(max(start, Int(trim.startFrame)), totalFrames)
            end = max(start, min(end, Int(trim.endFrame)))
        }
        if isImported, let quiet = roomTone {
            let toneStart = min(max(0, Int(quiet.startFrame)), totalFrames)
            let toneEnd = min(toneStart + max(0, Int(quiet.frameCount)), totalFrames)
            return TakeRegion(roomToneStart: toneStart, roomToneFrames: toneEnd - toneStart, start: start, end: end)
        }
        return TakeRegion(roomToneFrames: contentStart, start: start, end: end)
    }
}

/// The kept part of a take, in frames of its file.
public struct TakeTrim: Codable, Sendable, Equatable {
    public var startFrame: Int64
    public var endFrame: Int64
    public var sampleRate: Double

    public init(startFrame: Int64, endFrame: Int64, sampleRate: Double) {
        self.startFrame = max(0, startFrame)
        self.endFrame = max(self.startFrame, endFrame)
        self.sampleRate = sampleRate
    }

    public var startSeconds: Double { sampleRate > 0 ? Double(startFrame) / sampleRate : 0 }
    public var endSeconds: Double { sampleRate > 0 ? Double(endFrame) / sampleRate : 0 }
}

/// What to clean from one file: the room tone at its start (kept as
/// context, left out of the result) and the stretch of voice to keep.
public struct TakeRegion: Sendable, Equatable {
    /// Where the room tone is in the file: the start for a recording, the
    /// quietest stretch for an import.
    public var roomToneStart: Int
    /// Frames of room tone; 0 if there is none.
    public var roomToneFrames: Int
    /// The voice: frames `start..<end` of the file.
    public var start: Int
    public var end: Int

    public init(roomToneStart: Int = 0, roomToneFrames: Int, start: Int, end: Int) {
        self.roomToneStart = roomToneStart
        self.roomToneFrames = roomToneFrames
        self.start = start
        self.end = end
    }

    /// The whole file after `roomToneFrames`, untrimmed.
    public static func untrimmed(roomToneFrames: Int, totalFrames: Int) -> TakeRegion {
        TakeRegion(roomToneFrames: roomToneFrames, start: roomToneFrames, end: totalFrames)
    }

    public var voiceFrames: Int { max(0, end - start) }

    /// The chain's input: the room tone, then the voice. The chain leaves
    /// out the first `roomToneFrames` frames of its output.
    public func chainInput(_ samples: [Float]) -> [Float] {
        let toneStart = min(roomToneStart, samples.count)
        let toneEnd = min(toneStart + roomToneFrames, samples.count)
        return Array(samples[toneStart..<toneEnd]) + voice(samples)
    }

    /// The voice alone, as in the file.
    public func voice(_ samples: [Float]) -> [Float] {
        let lower = min(start, samples.count)
        return Array(samples[lower..<min(max(end, lower), samples.count)])
    }
}

/// Names and file names for takes.
public enum TakeNaming {
    /// A take's name from an imported file's name: "Margaret thank you.m4a"
    /// gives "Margaret thank you".
    public static func importedName(fileName: String) -> String {
        sanitize((fileName as NSString).deletingPathExtension) ?? "Imported"
    }

    public static let fileExtension = "wav"
    static let prefix = "Recording "
    /// What they were called before. Still counted, so numbers carry on.
    private static let oldPrefix = "Take "

    /// "Recording 3".
    public static func defaultName(number: Int) -> String {
        "\(prefix)\(number)"
    }

    /// One more than the highest "Recording N" among `existingNames`, or 1.
    public static func nextNumber(existingNames: some Sequence<String>) -> Int {
        var highest = 0
        for name in existingNames {
            guard let used = [prefix, oldPrefix].first(where: name.hasPrefix) else { continue }
            if let number = Int(name.dropFirst(used.count)) { highest = max(highest, number) }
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
