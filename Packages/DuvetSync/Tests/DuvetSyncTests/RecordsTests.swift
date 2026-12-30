import CloudKit
import DuvetCore
import Foundation
import Testing
@testable import DuvetSync

@Suite("iCloud records")
struct RecordsTests {
    private func full() -> SyncedRecording {
        var one = SyncedRecording(id: UUID(), name: "Thanks, Margaret", createdAt: Date(timeIntervalSince1970: 1_797_680_523),
                                  audio: SyncedAudio(byteCount: 99, sha256: "ab"))
        one.duration = 12.5
        one.roomTone = RoomTone(frameCount: 144_000, sampleRate: 48_000)
        one.importedFrom = "voice.m4a"
        one.trim = TakeTrim(startFrame: 1, endFrame: 9, sampleRate: 48_000)
        one.cuts = [TakeCut(startFrame: 2, endFrame: 3, sampleRate: 48_000, kind: .pause)]
        one.sounds = [SoundEvent(kind: "breath", startFrame: 1, endFrame: 2, sampleRate: 48_000, confidence: 0.918, remove: true)]
        one.keptSuggestions = ["pause-1-2"]
        var options = CleanOptions()
        options.backgroundDB = -17.3
        one.options = options
        return one
    }

    @Test func recordingsRoundTrip() throws {
        let one = full()
        #expect(try Records.recording(from: Records.record(for: one, systemFields: nil)) == one)
    }

    @Test func nothingIsWrittenAsNothing() throws {
        var one = full()
        one.cuts = nil
        one.trim = nil
        let record = try Records.record(for: one, systemFields: nil)
        #expect(record.encryptedValues["cuts"] as? Data == Data("null".utf8))
        #expect(try Records.recording(from: record) == one)
    }

    @Test func namesAndWordsAreEncrypted() throws {
        let record = try Records.record(for: full(), systemFields: nil)
        #expect(record.object(forKey: "name") == nil)
        #expect(record.encryptedValues["name"] as? String == "Thanks, Margaret")
        let script = Records.record(for: SyncedScript(text: "Secret", modifiedAt: .now), systemFields: nil)
        #expect(script.object(forKey: "text") == nil)
        #expect(try Records.script(from: script).text == "Secret")
    }

    /// Reading it as "no cuts" would erase them from iCloud.
    @Test func somethingNewerIsRefusedNotEmptied() throws {
        let record = try Records.record(for: full(), systemFields: nil)
        record.encryptedValues["cuts"] = Data(#"[{"kind":"hologram"}]"#.utf8)
        #expect(throws: Records.Unreadable.self) { try Records.recording(from: record) }
    }

    @Test func systemFieldsBringBackTheSameRecord() throws {
        let one = full()
        let record = try Records.record(for: one, systemFields: nil)
        let again = try Records.record(for: one, systemFields: Records.systemFields(of: record))
        #expect(again.recordID == record.recordID)
        #expect(again.recordType == record.recordType)
    }

    @Test func audioAndDetailsAreInDifferentZones() {
        let id = UUID()
        #expect(Records.id(.recording(id)).zoneID == Records.library)
        #expect(Records.id(.script).zoneID == Records.library)
        #expect(Records.id(.audio(id, piece: 3)).zoneID == Records.audio)
    }
}
