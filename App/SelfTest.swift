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

    /// Hidden `--split-test` launch argument: splits "Split Test/in.wav"
    /// beside the takes into voice, echo and noise, times the first clean
    /// and a fader change, checks the stems add back up to the original,
    /// exports them into "Split Test/out" and quits. The takes list is not
    /// touched.
    static let splitArgument = "--split-test"

    static func runSplit(model: RecorderModel) async {
        let root = model.cleanedFolder.deletingLastPathComponent().appendingPathComponent("Split Test", isDirectory: true)
        let source = root.appendingPathComponent("in.wav")
        let output = root.appendingPathComponent("out", isDirectory: true)
        do {
            let result = try await Task.detached(priority: .userInitiated) { () throws -> [String] in
                var lines: [String] = []
                func time<T>(_ body: () throws -> T) rethrows -> (T, Double) {
                    let start = Date()
                    let value = try body()
                    return (value, Date().timeIntervalSince(start))
                }
                let samples = try CleanRenderer.readMono(source)
                let rate = CleanRenderer.sampleRate
                var take = Take(name: "Split Test", fileName: "in.wav", createdAt: .now)
                take.importedFrom = "in.wav"
                take.roomTone = Silence.quietestStretch(samples, sampleRate: rate)
                lines.append(String(format: "SOURCE %.2f s, quiet stretch %@", Double(samples.count) / rate,
                                    take.roomTone.map { String(format: "%.2f s", $0.durationSeconds) } ?? "none"))

                var options = CleanOptions(style: .clean)
                let (first, firstSeconds) = try time { try CleanRenderer.process(source: source, take: take, options: options) }
                lines.append(String(format: "FIRST CLEAN %.2f s (split and mix), %.1f LUFS", firstSeconds, first.report.outputLUFS))
                lines.append("SPLIT STEPS " + VoiceSplitter.shared.lastTimings)
                for (label, change) in [
                    ("echo -40 linked", { (o: inout CleanOptions) in o.mix.setLevel(-40, for: .echo) }),
                    ("noise muted", { (o: inout CleanOptions) in o.mix.noise.muted = true }),
                    ("voice solo", { (o: inout CleanOptions) in o.mix.voice.solo = true }),
                ] {
                    change(&options)
                    let (again, seconds) = try time { try CleanRenderer.process(source: source, take: take, options: options) }
                    lines.append(String(format: "FADER %@ re-render %.3f s, %.1f LUFS", label, seconds, again.report.outputLUFS))
                }
                let preview = try CleanRenderer.preparePreview(source: source, take: take, options: options)
                for (label, change) in [
                    ("echo -10", { (o: inout CleanOptions) in o.mix.voice.solo = false; o.mix.setLevel(-10, for: .echo) }),
                    ("noise off", { (o: inout CleanOptions) in o.mix.noise.muted = false; o.mix.setLevel(-60, for: .noise) }),
                ] {
                    change(&options)
                    let (fast, seconds) = try time { try CleanRenderer.renderPreview(preview, options: options) }
                    let (full, _) = try time { try CleanRenderer.process(source: source, take: take, options: options) }
                    let diff = zip(fast, full.samples).map { abs($0 - $1) }.max() ?? 0
                    lines.append(String(format: "PREVIEW %@ re-mix %.3f s, max difference from a full clean %.2e, lengths %d %d",
                                        label, seconds, diff, fast.count, full.samples.count))
                }
                let region = take.region(totalFrames: samples.count)
                if let input = NaturalChain.denoiserInput(region.chainInput(samples), sampleRate: rate, startFrame: region.roomToneFrames) {
                    let analysis = try VoiceSplitter.shared.analysis(for: input)
                    let (_, mixSeconds) = time { VoiceSplit.mix(analysis, gains: CleanOptions.Mix().gains) }
                    lines.append(String(format: "MIX ONLY %.3f s", mixSeconds))
                }

                let (stems, stemSeconds) = try time { try CleanRenderer.stems(source: source, take: take, options: options) }
                let counts = ExportStem.allCases.map { $0.samples(in: stems).count }
                var worst: Float = 0, peak: Float = 0
                for i in stems.original.indices {
                    worst = max(worst, abs(stems.original[i] - stems.voice[i] - stems.echo[i] - stems.noise[i]))
                    peak = max(peak, abs(stems.original[i]))
                }
                lines.append(String(format: "STEMS %.2f s, lengths %@, sum error %.1f dB below peak", stemSeconds,
                                    "\(counts)", 20 * log10(Double(peak) / Double(max(worst, 1e-30)))))
                for stem in ExportStem.allCases {
                    let x = stem.samples(in: stems)
                    let rms = (x.reduce(0) { $0 + Double($1 * $1) } / Double(max(x.count, 1))).squareRoot()
                    lines.append(String(format: "STEM %@ rms %.1f dBFS", stem.rawValue, 20 * log10(rms + 1e-30)))
                }

                try? FileManager.default.removeItem(at: output)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                var settings = ExportSettings(); settings.preset = .editor; settings.parts = [.stems, .unmastered]
                let job = Exporter.Job(
                    takeName: "Split Test", createdAt: .now, original: source, take: take, cleaned: nil,
                    style: .clean, options: CleanOptions(style: .clean), settings: settings, folder: output
                )
                for url in try Exporter.run(job) { lines.append("EXPORTED \(url.lastPathComponent)") }
                return lines
            }.value
            result.forEach(report)
            report("SPLIT-TEST OK")
            NSApp.terminate(nil)
        } catch {
            report("SPLIT-TEST FAILED \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func report(_ line: String) {
        print(line)
        fflush(stdout)
    }
}
