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
}
