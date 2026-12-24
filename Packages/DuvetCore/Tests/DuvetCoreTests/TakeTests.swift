import AVFoundation
import Foundation
import Testing
@testable import DuvetCore

@Suite("Take naming")
struct TakeNamingTests {
    @Test func defaultNames() {
        #expect(TakeNaming.defaultName(number: 1) == "Recording 1")
    }

    @Test func nextNumberIgnoresRenamedTakes() {
        #expect(TakeNaming.nextNumber(existingNames: []) == 1)
        #expect(TakeNaming.nextNumber(existingNames: ["Recording 1", "Recording 4", "Thanks Margaret", "Recording x"]) == 5)
        // Named before "Take N" became "Recording N".
        #expect(TakeNaming.nextNumber(existingNames: ["Recording 1", "Take 6"]) == 7)
    }

    @Test func fileNamesAreDateStampedAndColonFree() {
        let utc = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_797_680_523)  // 2026-12-19 11:42:03 UTC
        #expect(TakeNaming.fileName(name: "Take 3", createdAt: date, timeZone: utc) == "2026-12-19 11.42.03 Take 3.wav")
    }

    @Test(arguments: [
        ("  Thank you, Margaret  ", "Thank you, Margaret"),
        ("a/b:c", "a-b-c"),
        ("..hidden", "hidden"),
        ("line\nbreak", "line break"),
    ])
    func sanitize(raw: String, expected: String) {
        #expect(TakeNaming.sanitize(raw) == expected)
    }

    @Test func sanitizeRejectsEmpty() {
        #expect(TakeNaming.sanitize("   ") == nil)
        #expect(TakeNaming.sanitize("...") == nil)
    }

    @Test func roomTone() {
        let tone = RoomTone(frameCount: 144_000, sampleRate: 48_000)
        #expect(tone.durationSeconds == 3)
        #expect(tone.endFrame == 144_000)
        #expect(tone.isUsable)
        #expect(!RoomTone(frameCount: 48_000, sampleRate: 48_000).isUsable)
    }
}

@Suite("Take store")
struct TakeStoreTests {
    let folder: URL
    let store: TakeStore

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuvetCoreTests-\(UUID().uuidString)", isDirectory: true)
        store = TakeStore(folder: folder, timeZone: TimeZone(identifier: "UTC")!)
        try store.ensureFolderExists()
    }

    private func record(at date: Date, seconds: Double = 5) throws -> Take {
        let prepared = try store.prepareNewTake(at: date)
        try Data([0, 1, 2, 3]).write(to: prepared.url)
        return try store.add(
            name: prepared.name,
            url: prepared.url,
            createdAt: date,
            duration: seconds,
            roomTone: RoomTone(frameCount: 144_000, sampleRate: 48_000)
        )
    }

    @Test func emptyFolderListsNothing() throws {
        #expect(try store.list().isEmpty)
    }

    @Test func takesAreNumberedAndListedNewestFirst() throws {
        let first = try record(at: Date(timeIntervalSince1970: 1_000_000))
        let second = try record(at: Date(timeIntervalSince1970: 2_000_000))
        #expect(first.name == "Recording 1")
        #expect(second.name == "Recording 2")
        let listed = try store.list()
        #expect(listed.map(\.name) == ["Recording 2", "Recording 1"])
        #expect(listed.first?.roomTone?.frameCount == 144_000)
        #expect(listed.first?.duration == 5)
    }

    @Test func renameMovesTheFileAndKeepsTheDate() throws {
        let take = try record(at: Date(timeIntervalSince1970: 1_797_680_523))
        let renamed = try store.rename(take, to: "Thank you: Margaret")
        #expect(renamed.name == "Thank you- Margaret")
        #expect(renamed.fileName == "2026-12-19 11.42.03 Thank you- Margaret.wav")
        #expect(renamed.id == take.id)
        #expect(FileManager.default.fileExists(atPath: store.url(for: renamed).path))
        #expect(!FileManager.default.fileExists(atPath: store.url(for: take).path))
        #expect(try store.list().map(\.name) == ["Thank you- Margaret"])
    }

    @Test func renameToAnExistingNameDoesNotOverwrite() throws {
        let date = Date(timeIntervalSince1970: 1_797_680_523)
        let a = try record(at: date)
        let b = try record(at: date)
        _ = try store.rename(a, to: "Donor")
        let renamedB = try store.rename(b, to: "Donor")
        #expect(renamedB.fileName == "2026-12-19 11.42.03 Donor 2.wav")
        #expect(try store.list().count == 2)
    }

    @Test func renameRejectsEmptyNames() throws {
        let take = try record(at: Date())
        #expect(throws: TakeStore.StoreError.invalidName) { try store.rename(take, to: "  ") }
    }

    @Test func deleteUsesTheDiscardHandler() throws {
        let take = try record(at: Date())
        var discarded: [URL] = []
        try store.delete(take) { url in
            discarded.append(url)
            try FileManager.default.removeItem(at: url)
        }
        #expect(discarded.map(\.lastPathComponent) == [take.fileName])
        #expect(try store.list().isEmpty)
    }

    @Test func filesDroppedInByHandAreListed() throws {
        try Data([0]).write(to: folder.appendingPathComponent("Imported.WAV"))
        try Data([0]).write(to: folder.appendingPathComponent("notes.txt"))
        let listed = try store.list()
        #expect(listed.map(\.name) == ["Imported"])
        #expect(listed.first?.roomTone == nil)
        // The id sticks between listings.
        #expect(try store.list().first?.id == listed.first?.id)
    }

    @Test func filesRemovedByHandDropOutOfTheIndex() throws {
        let take = try record(at: Date())
        try FileManager.default.removeItem(at: store.url(for: take))
        #expect(try store.list().isEmpty)
    }

    @Test func aDamagedIndexDoesNotHideRecordings() throws {
        _ = try record(at: Date())
        try Data("not json".utf8).write(to: folder.appendingPathComponent(TakeStore.indexFileName))
        #expect(try store.list().count == 1)
    }

    // MARK: Damaged lists

    private var indexURL: URL { folder.appendingPathComponent(TakeStore.indexFileName) }
    private var damagedURL: URL { folder.appendingPathComponent(".voiceover-takes.damaged.json") }

    @Test func oneUnreadableValueCostsOnlyItself() throws {
        let a = try store.rename(try record(at: Date(timeIntervalSince1970: 1_000_000)), to: "Donor")
        let b = try store.rename(try record(at: Date(timeIntervalSince1970: 2_000_000)), to: "Margaret")
        for take in [a, b] {
            try store.setCuts(take, to: [TakeCut(start: 1, end: 2, sampleRate: 48_000, kind: .pause), TakeCut(start: 3, end: 4, sampleRate: 48_000, kind: .filler)])
        }
        // A kind of cut only a newer Duvet knows.
        let text = try String(contentsOf: indexURL, encoding: .utf8)
        let at = try #require(text.range(of: "\"filler\""))
        let newer = text.replacingCharacters(in: at, with: "\"hiccup\"")
        try Data(newer.utf8).write(to: indexURL)

        let listed = try store.list()
        #expect(listed.map(\.name) == ["Margaret", "Donor"])
        #expect(listed.map(\.id) == [b.id, a.id])
        #expect(listed.map(\.duration) == [5, 5] && listed.allSatisfy { $0.roomTone?.frameCount == 144_000 })
        #expect(listed.map { $0.cuts?.count ?? 0 }.sorted() == [1, 2])
        // What it couldn't read is still there, aside.
        #expect(try String(contentsOf: damagedURL, encoding: .utf8) == newer)
        #expect(try store.list() == listed)
    }

    @Test func earlierDamagedCopiesAreKept() throws {
        _ = try record(at: Date())
        for text in ["not json", "not json either"] {
            try Data(text.utf8).write(to: indexURL)
            #expect(try store.list().count == 1)
        }
        #expect(try String(contentsOf: damagedURL, encoding: .utf8) == "not json")
        #expect(try String(contentsOf: folder.appendingPathComponent(".voiceover-takes.damaged 2.json"), encoding: .utf8) == "not json either")
    }

    @Test func recordingsShowEvenWhenTheListCannotBeSaved() throws {
        try Data([0]).write(to: folder.appendingPathComponent("New.wav"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let listed = try store.list()
        #expect(listed.map(\.name) == ["New"])
        #expect(!FileManager.default.fileExists(atPath: indexURL.path))
        // And it stays the same recording from one listing to the next.
        #expect(try store.list().map(\.id) == listed.map(\.id))
    }

    // MARK: Unfinished recordings

    /// A recording as the app makes one, copied while still being written:
    /// what a crash leaves.
    private func unfinishedRecording(seconds: Double, named name: String) throws -> URL {
        let live = folder.appendingPathComponent(".live.wav"), url = folder.appendingPathComponent(name)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        let file = try AVAudioFile(forWriting: live, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        for i in 0..<4_800 { buffer.floatChannelData![0][i] = Float(i) / 4_800 }
        for _ in 0..<Int(seconds * 10) { try file.write(from: buffer) }
        try FileManager.default.copyItem(at: live, to: url)
        try withExtendedLifetime(file) { try FileManager.default.removeItem(at: live) }
        return url
    }

    private func age(_ url: URL, by seconds: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -seconds)], ofItemAtPath: url.path)
    }

    @Test func aRecordingCutShortByACrashIsPutRight() throws {
        let url = try unfinishedRecording(seconds: 2, named: "Crash.wav")
        let before = try Data(contentsOf: url)
        #expect(try AVAudioFile(forReading: url).length == 0)
        // Just written: it may still be being recorded.
        #expect(try store.list().first?.duration == nil)
        #expect(try Data(contentsOf: url) == before)
        try age(url, by: 60)
        #expect(try store.list(recording: url).first?.duration == nil)
        #expect(try Data(contentsOf: url) == before)

        let take = try #require(try store.list().first)
        #expect(abs((take.duration ?? 0) - 2) < 0.2)
        let file = try AVAudioFile(forReading: url)
        #expect(abs(Double(file.length) / 48_000 - 2) < 0.2)
        // Only the two sizes changed.
        let after = try Data(contentsOf: url)
        #expect(after.count == before.count)
        #expect(zip(before, after).filter { $0 != $1 }.count <= 8)
        #expect(try store.list().first == take)
    }

    @Test func aFinishedFileIsNeverChanged() throws {
        let samples = [Float](repeating: 0.25, count: 48_000)
        let plain = folder.appendingPathComponent("Plain.wav"), noted = folder.appendingPathComponent("Noted.wav")
        try WAVFile.write(samples, sampleRate: 48_000, to: plain)
        // An empty file with a note after its audio: not a crash.
        var data = WAVFile.encode([], sampleRate: 48_000)
        data += Data("LIST".utf8) + Data([4, 0, 0, 0]) + Data("INFO".utf8)
        try data.write(to: noted)
        for url in [plain, noted] { try age(url, by: 60) }
        let before = try Data(contentsOf: plain)
        let listed = try store.list()
        #expect(listed.first { $0.name == "Plain" }?.duration == 1)
        #expect(listed.first { $0.name == "Noted" }?.duration == nil)
        #expect(try Data(contentsOf: plain) == before && Data(contentsOf: noted) == data)
    }

    @Test func aLengthSavedAsNothingIsFilledIn() throws {
        let url = folder.appendingPathComponent("Unplugged.wav")
        try WAVFile.write([Float](repeating: 0.25, count: 24_000), sampleRate: 48_000, to: url)
        _ = try store.add(name: "Unplugged", url: url, createdAt: .now, duration: 0, roomTone: nil)
        #expect(try store.list().first?.duration == 0.5)
    }
}
