import AppKit
import AVFoundation
import DuvetCore
import DuvetSync

/// Two pretend devices sync a made-up recording and script through real
/// iCloud, then delete them. Uses the Development environment, and only if it
/// holds nothing of Duvet's yet. It is a program of its own so that Duvet
/// needn't be opened and nobody's recordings are near it.
@MainActor
enum SyncTest {
    private struct Failure: Error { var message: String }

    static func run() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("duvet-sync-test-\(UUID().uuidString)", isDirectory: true)
        var result = "SYNC-TEST OK"
        do { try await check(in: root) } catch let failure as Failure {
            result = "SYNC-TEST FAILED \(failure.message)"
        } catch { result = "SYNC-TEST FAILED \(error)" }
        try? FileManager.default.removeItem(at: root)
        report(result)
        exit(result == "SYNC-TEST OK" ? 0 : 1)
    }

    private static func check(in root: URL) async throws {
        guard var setup = AppSync.setup() else { throw Failure(message: "this copy isn't signed for iCloud") }
        guard setup.folder.lastPathComponent == "Development" else { throw Failure(message: "only for development copies") }
        func device(_ name: String) throws -> (FolderHost, CloudSync) {
            let folder = root.appendingPathComponent(name)
            let host = try FolderHost(folder: folder.appendingPathComponent("Duvet"), trash: folder.appendingPathComponent("Trash"))
            setup.folder = folder.appendingPathComponent("Notes")
            return (host, CloudSync(setup: setup, host: host))
        }
        let (a, syncA) = try device("A"), (b, syncB) = try device("B")

        func until(_ what: String, _ done: () throws -> Bool) async throws {
            let start = ContinuousClock.now
            while try !done() {
                guard start.duration(to: .now) < .seconds(45) else {
                    throw Failure(message: "\(what): timed out (A: \(syncA.status), B: \(syncB.status))")
                }
                syncA.syncNow()
                syncB.syncNow()
                try await Task.sleep(for: .seconds(2))
            }
            report("ok \(what)")
        }
        func isUpToDate(_ sync: CloudSync) -> Bool { if case .upToDate = sync.status { true } else { false } }

        syncA.turnOn()
        syncB.turnOn()
        try await until("both connected") { isUpToDate(syncA) && isUpToDate(syncB) }
        // What an earlier check left when it was cut short: known by the audio's
        // fingerprint and the script's words, so nothing else is ever deleted.
        let scratch = root.appendingPathComponent("made-up.wav")
        try makeAudio(at: scratch)
        let madeUp = try SyncedAudio(of: scratch).sha256
        let leftovers = syncA.elsewhere.filter { $0.audio.sha256 == madeUp }
        if !leftovers.isEmpty || a.script.text == madeUpScript {
            report("removing \(leftovers.count) left by an earlier check")
            leftovers.forEach { syncA.deleted($0.id) }
            if a.script.text == madeUpScript { a.write("") }
            try await until("earlier check cleared away") {
                isUpToDate(syncA) && isUpToDate(syncB) && syncB.elsewhere.isEmpty && b.script.text.isEmpty
            }
        }
        guard syncA.elsewhere.isEmpty, try a.syncedTakes().isEmpty, a.script.text.isEmpty else {
            throw Failure(message: "iCloud already holds recordings or a script; leaving them alone")
        }

        let (name, url) = try a.store.prepareNewTake(at: .now)
        try FileManager.default.copyItem(at: scratch, to: url)
        let made = try a.store.add(name: name, url: url, createdAt: .now, duration: 100, roomTone: nil, importedFrom: nil)
        a.write(madeUpScript)
        do {
            try await until("recording and script reach the other device") {
                try b.syncedTakes().contains { $0.id == made.id } && b.script.text == madeUpScript
            }
            guard let there = try b.syncedTakes().first,
                  try Data(contentsOf: b.audioURL(for: there)) == Data(contentsOf: url) else { throw Failure(message: "the audio is different") }
            report("ok audio is identical, byte for byte")

            _ = try a.store.rename(made, to: "Renamed on A")
            _ = try b.store.setTrim(there, to: TakeTrim(startFrame: 48_000, endFrame: 96_000, sampleRate: 48_000))
            syncA.localChanged()
            syncB.localChanged()
            try await until("edits made on both at once are combined") {
                try [a, b].allSatisfy { host in
                    try host.syncedTakes().first.map { $0.name == "Renamed on A" && $0.trim?.startFrame == 48_000 } ?? false
                }
            }
        } catch {
            await cleanUp(a, syncA, made)
            throw error
        }
        await cleanUp(a, syncA, made)
        try await until("deleting moves the other copy to the Trash") { try b.syncedTakes().isEmpty }
        guard try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("B/Trash").path).count == 1 else {
            throw Failure(message: "the deleted recording isn't in the Trash")
        }
        try await until("nothing left to send") { isUpToDate(syncA) && isUpToDate(syncB) }
    }

    private static let madeUpScript = "A made-up script"

    /// Two pieces' worth: 100 seconds of quiet tone, the same every time.
    private static func makeAudio(at url: URL) throws {
        let count = 4_800_000
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<count { buffer.floatChannelData![0][index] = Float(sin(Double(index) * 0.05)) * 0.01 }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    private static func cleanUp(_ host: FolderHost, _ sync: CloudSync, _ take: Take) async {
        if let now = try? host.syncedTakes().first(where: { $0.id == take.id }) { try? host.moveToTrash(now) }
        sync.deleted(take.id)
        host.write("")
        sync.syncNow()
        try? await Task.sleep(for: .seconds(4))
    }

    private static func report(_ line: String) {
        print(line)
        fflush(stdout)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { await SyncTest.run() }
app.run()
