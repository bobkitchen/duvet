import Foundation
import Testing
@testable import DuvetCore

private let audio = SyncedAudio(byteCount: 40, sha256: "abc", pieceSize: 16)

private func recording(_ name: String = "Recording 1", id: UUID = UUID()) -> SyncedRecording {
    SyncedRecording(id: id, name: name, createdAt: Date(timeIntervalSince1970: 1_797_680_523), audio: audio)
}

private func cut(_ start: Int64, _ end: Int64) -> TakeCut {
    TakeCut(startFrame: start, endFrame: end, sampleRate: 48_000, kind: .pause)
}

/// iCloud, as far as the ledger can tell: it refuses a save that isn't based
/// on its latest version, and hands out changes in order.
private final class FakeCloud {
    enum Change { case recording(SyncedRecording), piece(UUID, Int), deleted(UUID), script(SyncedScript) }
    var recordings: [UUID: (value: SyncedRecording, version: Int)] = [:]
    var pieces: Set<SyncItem> = []
    var script: (value: SyncedScript, version: Int)?
    var log: [Change] = []
    var version = 0
    func next() -> Int { version += 1; return version }
}

private final class Device {
    let cloud: FakeCloud
    var ledger = SyncLedger()
    var local: [UUID: SyncedRecording] = [:]
    var trash: Set<UUID> = []
    var script = SyncedScript(text: "", modifiedAt: .distantPast)
    var lostScript: String?
    var seen = 0

    init(_ cloud: FakeCloud) { self.cloud = cloud }

    func record(_ recording: SyncedRecording) {
        local[recording.id] = recording
        ledger.add(recording.id, audio: recording.audio)
    }

    func delete(_ id: UUID) {
        local[id] = nil
        ledger.delete(id)
    }

    static func data(_ version: Int) -> Data { Data("\(version)".utf8) }

    func take(_ remote: SyncedRecording, _ version: Int) {
        switch ledger.received(remote, systemFields: Self.data(version), local: local[remote.id]) {
        case .nothing: break
        case .update(let merged): local[remote.id] = merged
        case .new(let new):
            for piece in new.audio.pieces where cloud.pieces.contains(.audio(new.id, piece: piece)) {
                ledger.receivedAudio(new.id, piece: piece)
            }
            // Details never arrive before their audio.
            #expect(ledger.entries[new.id]?.hasAllPieces == true)
            local[new.id] = new
            ledger.clearPieces(new.id)
        }
    }

    func take(_ remote: SyncedScript, _ version: Int) {
        switch ledger.received(remote, systemFields: Self.data(version), local: script) {
        case .nothing: break
        case .use(let new): script = new
        case .conflict(let use, let other): script = use; lostScript = other.text
        }
    }

    func fetch() {
        while seen < cloud.log.count {
            defer { seen += 1 }
            switch cloud.log[seen] {
            case .recording(let sent):
                if let now = cloud.recordings[sent.id] { take(now.value, now.version) }
            case .piece: break  // Fetched when its details come.
            case .deleted(let id):
                if ledger.receivedDeletion(id, local: local[id]) { local[id] = nil; trash.insert(id) }
            case .script:
                if let now = cloud.script { take(now.value, now.version) }
            }
        }
    }

    func send() {
        for item in ledger.toDelete() {
            switch item {
            case .recording(let id):
                cloud.recordings[id] = nil
                cloud.log.append(.deleted(id))
            case .audio: cloud.pieces.remove(item)
            case .script: break
            }
            ledger.sentDeletion(item)
        }
        for item in ledger.toSave(local: Array(local.values), script: script) {
            switch item {
            case .recording(let id):
                if let there = cloud.recordings[id], ledger.entries[id]?.systemFields != Self.data(there.version) {
                    take(there.value, there.version)  // "server record changed"
                    guard ledger.toSave(local: Array(local.values), script: nil).contains(item) else { continue }
                }
                let out = ledger.outgoing(local[id]!)
                let version = cloud.next()
                cloud.recordings[id] = (out, version)
                cloud.log.append(.recording(out))
                ledger.sent(out, systemFields: Self.data(version))
            case .audio(let id, let piece):
                cloud.pieces.insert(item)
                cloud.log.append(.piece(id, piece))
                ledger.sentAudio(id, piece: piece)
            case .script:
                if let there = cloud.script, ledger.scriptSystemFields != Self.data(there.version) {
                    take(there.value, there.version)
                    guard ledger.toSave(local: [], script: script).contains(.script) else { continue }
                }
                let version = cloud.next()
                cloud.script = (script, version)
                cloud.log.append(.script(script))
                ledger.sent(script, systemFields: Self.data(version))
            }
        }
    }

    func sync() { fetch(); send() }
}

@Suite("Sync rules")
struct SyncRuleTests {
    private let cloud = FakeCloud()
    private func pair() -> (Device, Device) { (Device(cloud), Device(cloud)) }
    private func settle(_ devices: Device...) { for _ in 0..<4 { devices.forEach { $0.sync() } } }

    @Test func itemNamesRoundTrip() {
        let id = UUID()
        for item in [SyncItem.script, .recording(id), .audio(id, piece: 0), .audio(id, piece: 217)] {
            #expect(SyncItem(name: item.name) == item)
        }
        #expect(SyncItem(name: "audio-\(id.uuidString)") == nil)
        #expect(SyncItem(name: "recording-nope") == nil)
    }

    @Test func aRecordingReachesTheOtherDevice() {
        let (a, b) = pair()
        let one = recording()
        a.record(one)
        settle(a, b)
        #expect(b.local[one.id] == one)
        #expect(a.ledger.toSave(local: Array(a.local.values), script: nil).isEmpty)
        #expect(b.ledger.toSave(local: Array(b.local.values), script: nil).isEmpty)
    }

    @Test func detailsWaitForAllTheAudio() {
        var ledger = SyncLedger()
        let one = recording()
        ledger.add(one.id, audio: one.audio)
        #expect(ledger.toSave(local: [one], script: nil) == (0..<3).map { .audio(one.id, piece: $0) })
        ledger.sentAudio(one.id, piece: 0)
        ledger.sentAudio(one.id, piece: 2)
        #expect(ledger.toSave(local: [one], script: nil) == [.audio(one.id, piece: 1)])
        ledger.sentAudio(one.id, piece: 1)
        #expect(ledger.toSave(local: [one], script: nil) == [.recording(one.id)])
    }

    @Test func differentEditsBothSurvive() {
        let (a, b) = pair()
        let one = recording()
        a.record(one)
        settle(a, b)
        a.local[one.id]!.name = "Intro"
        a.local[one.id]!.cuts = [cut(0, 100)]
        b.local[one.id]!.trim = TakeTrim(startFrame: 5, endFrame: 900, sampleRate: 48_000)
        b.local[one.id]!.cuts = [cut(500, 600)]
        settle(a, b)
        #expect(a.local[one.id] == b.local[one.id])
        #expect(a.local[one.id]!.name == "Intro")
        #expect(a.local[one.id]!.trim?.endFrame == 900)
        #expect(a.local[one.id]!.cuts == [cut(0, 100), cut(500, 600)])
    }

    @Test func theSameFieldSettlesOnOneValue() {
        let (a, b) = pair()
        let one = recording()
        a.record(one)
        settle(a, b)
        a.local[one.id]!.name = "From A"
        b.local[one.id]!.name = "From B"
        settle(a, b)
        #expect(a.local[one.id]!.name == b.local[one.id]!.name)
        #expect(["From A", "From B"].contains(a.local[one.id]!.name))
    }

    @Test func aCutTakenOutStaysOut() {
        let (a, b) = pair()
        var one = recording()
        one.cuts = [cut(0, 100), cut(500, 600)]
        a.record(one)
        settle(a, b)
        a.local[one.id]!.cuts = [cut(500, 600)]
        b.local[one.id]!.cuts = [cut(0, 100), cut(500, 600), cut(550, 700)]
        settle(a, b)
        #expect(a.local[one.id]!.cuts == [cut(500, 700)])
        #expect(b.local[one.id]!.cuts == [cut(500, 700)])
    }

    @Test func deletingMovesTheOtherCopyToTheTrash() {
        let (a, b) = pair()
        let one = recording()
        a.record(one)
        settle(a, b)
        a.delete(one.id)
        settle(a, b)
        #expect(b.local.isEmpty)
        #expect(b.trash == [one.id])
        #expect(cloud.recordings.isEmpty)
        #expect(cloud.pieces.isEmpty)
        #expect(a.ledger.deleted.isEmpty)
    }

    @Test func undoAfterDeletingBringsItBackEverywhere() {
        let (a, b) = pair()
        let one = recording()
        a.record(one)
        settle(a, b)
        a.delete(one.id)
        settle(a, b)
        a.record(one)
        settle(a, b)
        #expect(b.local[one.id] == one)
    }

    @Test func undoBeforeTheDeletionIsSentChangesNothing() {
        let (a, b) = pair()
        let one = recording()
        a.record(one)
        settle(a, b)
        a.delete(one.id)
        a.local[one.id] = one
        let wasDeleted = a.ledger.putBack(one.id)
        #expect(wasDeleted)
        settle(a, b)
        #expect(b.local[one.id] == one)
        #expect(b.trash.isEmpty)
    }

    @Test func unsentEditsOutliveADeletionElsewhere() {
        let (a, b) = pair()
        let one = recording()
        a.record(one)
        settle(a, b)
        b.local[one.id]!.name = "Keep me"
        a.delete(one.id)
        a.sync()
        settle(b, a)
        #expect(b.trash.isEmpty)
        #expect(a.local[one.id]?.name == "Keep me")
        #expect(cloud.pieces.count == 3)  // Sent again: they were deleted too.
    }

    /// The most dangerous mistake a sync could make.
    @Test func aMissingFileIsNeverADeletion() {
        let (a, b) = pair()
        let one = recording()
        a.record(one)
        settle(a, b)
        a.local = [:]  // the folder was emptied, or the list lost
        settle(a, b)
        #expect(a.ledger.toDelete().isEmpty)
        #expect(cloud.recordings.count == 1)
        #expect(b.local[one.id] == one)
        #expect(a.ledger.notHere(local: []) == [one])
    }

    @Test func aVersionNotYetSeenIsNotSentOver() {
        let (a, b) = pair()
        let one = recording()
        a.record(one)
        settle(a, b)
        b.local[one.id]!.name = "Changed"
        b.ledger.stale = [one.id]
        #expect(b.ledger.toSave(local: Array(b.local.values), script: nil).isEmpty)
        b.ledger.stale = []
        #expect(b.ledger.toSave(local: Array(b.local.values), script: nil) == [.recording(one.id)])
    }

    @Test func bothAlreadyHadTheRecording() {
        let (a, b) = pair()
        let one = recording()
        var edited = one
        edited.cuts = [cut(1, 2)]
        a.record(one)
        b.record(edited)
        settle(a, b)
        #expect(cloud.recordings.count == 1)
        #expect(a.local[one.id] == b.local[one.id])
        #expect(a.local[one.id]!.cuts == [cut(1, 2)])
    }

    @Test func havingNoSoundSettingsIsNotAChange() {
        let (a, b) = pair()
        var one = recording()
        var options = CleanOptions()
        options.backgroundDB = -20
        one.options = options
        a.record(one)
        settle(a, b)
        b.local[one.id]!.options = nil
        #expect(b.ledger.toSave(local: Array(b.local.values), script: nil).isEmpty)
        settle(a, b)
        #expect(a.local[one.id]!.options == options)
    }

    @Test func aScriptWrittenOnOneDeviceShowsOnTheOther() {
        let (a, b) = pair()
        a.script = SyncedScript(text: "Hello", modifiedAt: Date(timeIntervalSince1970: 10))
        settle(a, b)
        #expect(b.script.text == "Hello")
        b.script = SyncedScript(text: "Hello there", modifiedAt: Date(timeIntervalSince1970: 20))
        settle(a, b)
        #expect(a.script.text == "Hello there")
        #expect(a.lostScript == nil && b.lostScript == nil)
    }

    @Test func aScriptChangedOnBothIsNeverSilentlyLost() {
        let (a, b) = pair()
        a.script = SyncedScript(text: "Start", modifiedAt: Date(timeIntervalSince1970: 10))
        settle(a, b)
        a.script = SyncedScript(text: "From A", modifiedAt: Date(timeIntervalSince1970: 30))
        b.script = SyncedScript(text: "From B", modifiedAt: Date(timeIntervalSince1970: 20))
        settle(a, b)
        #expect(a.script.text == "From A")
        #expect(b.script.text == "From A")
        #expect([a.lostScript, b.lostScript].contains("From B"))
    }

    @Test func theLedgerSurvivesSaving() throws {
        let (a, b) = pair()
        a.record(recording())
        settle(a, b)
        let data = try JSONEncoder().encode(b.ledger)
        #expect(try JSONDecoder().decode(SyncLedger.self, from: data) == b.ledger)
    }

    @Test func soundSettingsSurviveSaving() throws {
        var options = CleanOptions()
        options.backgroundDB = -17.3
        options.setTone(0.37)
        let data = try JSONEncoder().encode(options)
        #expect(try JSONDecoder().decode(CleanOptions.self, from: data) == options)
    }
}

@Suite("Synced audio")
struct SyncedAudioTests {
    private let folder: URL
    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("DuvetSync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @Test(arguments: [1, 15, 16, 17, 32, 100])
    func piecesJoinToTheSameFile(size: Int) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("a.wav"), target = folder.appendingPathComponent("b.wav")
        try Data((0..<size).map { UInt8($0 % 251) }).write(to: source)
        let audio = try SyncedAudio(of: source, pieceSize: 16)
        #expect(audio.pieceCount == (size + 15) / 16)
        let piece = { (index: Int) in folder.appendingPathComponent("\(index)") }
        for index in audio.pieces { try audio.writePiece(index, of: source, to: piece(index)) }
        try audio.join(piece, to: target)
        #expect(try Data(contentsOf: source) == Data(contentsOf: target))
    }

    @Test func aDamagedDownloadLeavesNothing() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("a.wav"), target = folder.appendingPathComponent("b.wav")
        try Data(repeating: 1, count: 40).write(to: source)
        let audio = try SyncedAudio(of: source, pieceSize: 40)
        let piece = folder.appendingPathComponent("0")
        try Data(repeating: 2, count: 40).write(to: piece)
        #expect(throws: SyncedAudio.FileError.damaged) { try audio.join({ _ in piece }, to: target) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func aRecordingFromElsewhereJoinsTheList() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TakeStore(folder: folder.appendingPathComponent("Duvet"), timeZone: TimeZone(identifier: "UTC")!)
        try store.ensureFolderExists()
        let incoming = folder.appendingPathComponent("incoming")
        try Data(repeating: 1, count: 40).write(to: incoming)
        var remote = recording("../../Escape")
        remote.duration = 3
        remote.cuts = [cut(1, 2)]
        let take = try store.insert(remote, movingAudioFrom: incoming)
        #expect(!take.fileName.contains("/"))
        let listed = try store.list()
        #expect(listed.map(\.id) == [remote.id])
        #expect(listed.first?.cuts == [cut(1, 2)])
        remote.keptSuggestions = ["x"]
        #expect(try store.update(take, from: remote).keptSuggestions == ["x"])
        #expect(try store.list().first?.name == take.name)
    }
}
