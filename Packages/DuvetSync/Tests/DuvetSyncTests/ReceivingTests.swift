import CloudKit
import DuvetCore
import Foundation
import Testing
@testable import DuvetSync

/// What happens to files here when changes arrive, with records made by hand
/// in place of iCloud's.
@Suite("Receiving") @MainActor
struct ReceivingTests {
    let root: URL
    let host: FolderHost
    let sync: CloudSync
    let source: URL
    let audio: SyncedAudio

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("DuvetSync-\(UUID().uuidString)", isDirectory: true)
        host = try FolderHost(folder: root.appendingPathComponent("Duvet"), trash: root.appendingPathComponent("Trash"))
        sync = CloudSync(setup: .init(containerID: "none", folder: root.appendingPathComponent("Notes"), bringsAudio: true), host: host)
        source = root.appendingPathComponent("source.wav")
        try Self.wav(seconds: 1).write(to: source)
        audio = try SyncedAudio(of: source, pieceSize: 50_000)
    }

    static func wav(seconds: Int) -> Data {
        let bytes = seconds * 48_000 * 4
        func u32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
        func u16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).littleEndian) { Data($0) } }
        var data = Data("RIFF".utf8) + u32(36 + bytes) + Data("WAVEfmt ".utf8)
        data += u32(16) + u16(3) + u16(1) + u32(48_000) + u32(192_000) + u16(4) + u16(32)
        data += Data("data".utf8) + u32(bytes) + Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 / 7) })
        return data
    }

    private func recording(_ name: String = "Intro") -> SyncedRecording {
        var one = SyncedRecording(id: UUID(), name: name, createdAt: Date(timeIntervalSince1970: 1_797_680_523), audio: audio)
        one.duration = 1
        return one
    }

    private func arrive(_ recording: SyncedRecording) throws {
        try sync.receive([Records.record(for: recording, systemFields: nil)])
    }

    private func arriveAudio(_ id: UUID, _ pieces: some Sequence<Int>) throws {
        for piece in pieces {
            let file = root.appendingPathComponent("piece-\(piece)")
            try audio.writePiece(piece, of: source, to: file)
            sync.receive([Records.audioPiece(id, piece, file: file)])
            try FileManager.default.removeItem(at: file)  // As CloudKit does.
        }
    }

    private func settled() async throws {
        for _ in 0..<200 where sync.isAssembling { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func finish() { try? FileManager.default.removeItem(at: root) }

    @Test func detailsThenAudioMakeTheSameRecording() async throws {
        defer { finish() }
        let one = recording()
        try arrive(one)
        try arriveAudio(one.id, [1, 0])
        try await settled()
        #expect(try host.syncedTakes().isEmpty)  // Not until it's all here.
        try arriveAudio(one.id, audio.pieces.subtracting([0, 1]))
        try await settled()
        let takes = try host.syncedTakes()
        #expect(takes.map(\.id) == [one.id])
        #expect(try Data(contentsOf: host.audioURL(for: takes[0])) == Data(contentsOf: source))
    }

    @Test func audioBeforeDetailsWorksToo() async throws {
        defer { finish() }
        let one = recording()
        try arriveAudio(one.id, audio.pieces)
        try arrive(one)
        try await settled()
        #expect(try host.syncedTakes().map(\.name) == ["Intro"])
    }

    @Test func aRenameElsewhereRenamesTheFile() async throws {
        defer { finish() }
        var one = recording()
        try arrive(one)
        try arriveAudio(one.id, audio.pieces)
        try await settled()
        one.name = "Closing"
        one.cuts = [TakeCut(startFrame: 2, endFrame: 3, sampleRate: 48_000, kind: .pause)]
        try arrive(one)
        let take = try #require(try host.syncedTakes().first)
        #expect(take.name == "Closing")
        #expect(take.fileName.hasSuffix("Closing.wav"))
        #expect(take.cuts == one.cuts)
        #expect(try Data(contentsOf: host.audioURL(for: take)) == Data(contentsOf: source))
    }

    @Test func aDeletionElsewhereGoesToTheTrash() async throws {
        defer { finish() }
        let one = recording()
        try arrive(one)
        try arriveAudio(one.id, audio.pieces)
        try await settled()
        sync.receiveDeletion(of: Records.id(.recording(one.id)))
        #expect(try host.syncedTakes().isEmpty)
        let trash = root.appendingPathComponent("Trash")
        let file = try #require(try FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil).first)
        #expect(try Data(contentsOf: file) == Data(contentsOf: source))
    }

    /// If a change can't be written here, this device's older version must not
    /// then be sent as though it were newer.
    @Test func aFailedWriteIsNotMistakenForAnEdit() async throws {
        defer { finish() }
        var one = recording()
        try arrive(one)
        try arriveAudio(one.id, audio.pieces)
        try await settled()
        let folder = host.store.folder.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        one.name = "Closing"
        try arrive(one)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        #expect(try host.syncedTakes().map(\.name) == ["Intro"])
        #expect(sync.unsentItems.isEmpty)
        try arrive(one)
        #expect(try host.syncedTakes().map(\.name) == ["Closing"])
    }

    @Test func aRecordFromANewerDuvetIsLeftAlone() async throws {
        defer { finish() }
        let one = recording()
        try arrive(one)
        try arriveAudio(one.id, audio.pieces)
        try await settled()
        let record = try Records.record(for: one, systemFields: nil)
        record.encryptedValues["cuts"] = Data(#"[{"kind":"hologram"}]"#.utf8)
        sync.receive([record])
        #expect(try host.syncedTakes().count == 1)
        #expect(sync.unsentItems.isEmpty)
    }

    @Test func aScriptChangedInTwoPlacesKeepsBoth() {
        defer { finish() }
        host.write("Mine", at: Date(timeIntervalSince1970: 10))
        sync.receive([Records.record(for: SyncedScript(text: "Theirs", modifiedAt: Date(timeIntervalSince1970: 20)), systemFields: nil)])
        #expect(host.script.text == "Theirs")
        #expect(host.replacedScript?.text == "Mine")
    }
}
