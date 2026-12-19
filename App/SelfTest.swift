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

    private static func report(_ line: String) {
        print(line)
        fflush(stdout)
    }
}
