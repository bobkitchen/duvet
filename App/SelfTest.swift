import AppKit
import VoiceoverCore

/// Hidden `--self-test` launch argument: records one short take from the
/// system default input (room-tone countdown included), saves it to the takes
/// folder like any other take, prints the file's path and quits.
///
/// Launch through Launch Services so macOS asks for the microphone on
/// Voiceover's behalf, not the terminal's:
///
///     open -W --stdout /tmp/voiceover-self-test.txt Voiceover.app --args --self-test
@MainActor
enum SelfTest {
    static let argument = "--self-test"
    /// Length of the whole take, room tone included.
    static let seconds: Double = 5

    static func run(model: RecorderModel) async {
        do {
            let url = try await model.recordSelfTestTake(seconds: seconds)
            report("SELF-TEST OK \(url.path)")
            NSApp.terminate(nil)
        } catch {
            report("SELF-TEST FAILED \(error.localizedDescription)")
            model.finishForQuit()
            exit(1)
        }
    }

    /// Hidden `--export-test` launch argument: exports the newest take in
    /// every preset and format into "Export Test" beside the takes, prints
    /// each file and quits. Checks the export path inside the sandbox.
    static let exportArgument = "--export-test"

    static func runExport(model: RecorderModel) async {
        guard let take = model.takes.first else {
            report("EXPORT-TEST FAILED no takes")
            exit(1)
        }
        let root = model.cleanedFolder.deletingLastPathComponent().appendingPathComponent("Export Test", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        let saved = model.exportSettings
        defer { model.exportSettings = saved }
        var cases: [(String, ExportSettings)] = []
        var send = ExportSettings(); send.preset = .send
        cases.append(("send", send))
        var editor = ExportSettings(); editor.preset = .editor; editor.parts = Set(ExportPart.allCases)
        cases.append(("editor", editor))
        for format in ExportFormat.allCases {
            for encoding in format.encodings.isEmpty ? [PCMEncoding.int24] : format.encodings {
                var custom = ExportSettings(); custom.preset = .custom
                custom.format = format; custom.encoding = encoding; custom.parts = [.cleaned]; custom.settingsFile = false
                cases.append(("\(format.rawValue)-\(encoding.rawValue)", custom))
            }
        }
        do {
            for (name, settings) in cases {
                let folder = root.appendingPathComponent(name, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                model.exportSettings = settings
                for url in try await model.export(take, to: folder) { report("EXPORTED \(url.path)") }
            }
            report("EXPORT-TEST OK")
            NSApp.terminate(nil)
        } catch {
            report("EXPORT-TEST FAILED \(error.localizedDescription)")
            exit(1)
        }
    }

    /// Hidden `--import-test` launch argument: imports every file in
    /// "Import Test/in" beside the takes, trims each to its voice, cleans it
    /// in the last style used and exports it To Send into "Import Test/out",
    /// printing what it found, then quits. The imported takes are left in
    /// the list.
    static let importArgument = "--import-test"

    static func runImport(model: RecorderModel) async {
        let root = model.cleanedFolder.deletingLastPathComponent().appendingPathComponent("Import Test", isDirectory: true)
        let input = root.appendingPathComponent("in", isDirectory: true)
        let output = root.appendingPathComponent("out", isDirectory: true)
        let files = ((try? FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        report("IMPORTABLE \(files.filter(RecorderModel.canImport).map(\.lastPathComponent))")
        let before = Set(model.takes.map(\.id))
        await model.importFiles(files.filter(RecorderModel.canImport))
        if let message = model.errorMessage { report("IMPORT ERROR \(message)"); model.errorMessage = nil }
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let saved = model.exportSettings
        defer { model.exportSettings = saved }
        var send = ExportSettings(); send.preset = .send
        model.exportSettings = send
        for imported in model.takes.filter({ !before.contains($0.id) }).reversed() {
            let quiet = imported.roomTone.map { String(format: "%.2f s at %.2f s", $0.durationSeconds, $0.startSeconds) } ?? "none"
            report("IMPORTED \(imported.importedFrom ?? "?") -> \(imported.fileName) duration \(String(format: "%.3f", imported.duration ?? 0)) quiet \(quiet)")
            await model.trimSilence(imported)
            if let message = model.errorMessage { report("TRIM ERROR \(message)"); model.errorMessage = nil }
            guard let take = model.takes.first(where: { $0.id == imported.id }) else { continue }
            report("TRIM \(take.trim.map { String(format: "%.2f-%.2f s", $0.startSeconds, $0.endSeconds) } ?? "none")")
            await model.clean(take)
            if let message = model.errorMessage { report("CLEAN ERROR \(message)"); model.errorMessage = nil; continue }
            report("CLEANED changed-since \(model.cleanedWithOtherSettings(take))")
            do {
                for url in try await model.export(take, to: output) { report("EXPORTED \(url.path)") }
            } catch {
                report("EXPORT ERROR \(error.localizedDescription)")
            }
        }
        report("IMPORT-TEST DONE")
        NSApp.terminate(nil)
    }

    private static func report(_ line: String) {
        print(line)
        fflush(stdout)
    }
}
