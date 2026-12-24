import AVFoundation
import AppKit
import DuvetCore

/// Hidden `--self-test` launch argument: records one short take from the
/// system default input (room-tone countdown included), saves it to the takes
/// folder like any other take, prints the file's path and quits.
///
/// Launch through Launch Services so macOS asks for the microphone on
/// Duvet's behalf, not the terminal's:
///
///     open -W --stdout /tmp/duvet-self-test.txt Duvet.app --args --self-test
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

    /// Hidden `--signin-test` launch argument: whether this build can keep a
    /// ChatGPT sign-in between launches.
    static let signInArgument = "--signin-test"

    static func runSignIn() {
        report(ChatGPTAccount.keychainWorks() ? "SIGN-IN TEST OK" : "SIGN-IN TEST FAILED: couldn't save")
        NSApp.terminate(nil)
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
        var editor = ExportSettings(); editor.preset = .editor; editor.choices.parts = Set(ExportPart.allCases)
        cases.append(("editor", editor))
        for format in ExportFormat.allCases {
            for encoding in format.encodings.isEmpty ? [PCMEncoding.int24] : format.encodings {
                var custom = ExportSettings(); custom.preset = .editor
                custom.choices.format = format; custom.choices.encoding = encoding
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
            // Quitting doesn't run the defer.
            model.exportSettings = saved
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
        model.exportSettings = saved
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

                // Fast: the noise remover runs once, then a slider only re-mixes.
                var quick = CleanOptions()
                let (whole, prepareSeconds) = try time { try CleanRenderer.prepare(source: source, take: take) }
                for level in [-24.0, -40, -10] {
                    quick.mix.setLevel(level, for: .noise)
                    let (result, seconds) = try time { try CleanRenderer.process(whole, take: take, options: quick) }
                    lines.append(String(format: "FAST noise %.0f dB: %.3f s (prepared in %.3f s), %.1f LUFS", level, seconds, prepareSeconds, result.report.outputLUFS))
                }
                if let input = whole.chain.samples, let denoise = NoiseRemover.makeDenoiser() {
                    let direct = try denoise(input, 10), blended = try VoiceSplitter.shared.denoiser(options: quick)(input, 10)
                    let worst = zip(direct, blended).map { abs($0 - $1) }.max() ?? 0
                    lines.append(String(format: "FAST blend against the network's own limit: max difference %.2e", worst))
                }
                guard CleanModel.isInstalled else { return lines + ["BEST skipped: its model isn't installed"] }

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
                let preview = try CleanRenderer.prepare(source: source, take: take)
                for (label, change) in [
                    ("echo -10", { (o: inout CleanOptions) in o.mix.voice.solo = false; o.mix.setLevel(-10, for: .echo) }),
                    ("noise off", { (o: inout CleanOptions) in o.mix.noise.muted = false; o.mix.setLevel(-60, for: .noise) }),
                ] {
                    change(&options)
                    let (fast, seconds) = try time { try CleanRenderer.process(preview, take: take, options: options).samples }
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
                var settings = ExportSettings(); settings.preset = .editor; settings.choices.parts = [.stems, .unmastered]
                let job = Exporter.Job(
                    takeName: "Split Test", createdAt: .now, original: source, take: take, cleaned: nil,
                    options: CleanOptions(style: .clean), settings: settings, folder: output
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

    /// Hidden `--sounds-test` launch argument: mixes the recordings in
    /// "Sounds Test" (dog.wav, horn.wav, knock.wav, phone.wav) into
    /// "Sounds Test/voice.wav" at set times, finds them with the sound
    /// classifier, cleans with each removed, listens again, checks the words
    /// and quits. The takes list is not touched.
    static let soundsArgument = "--sounds-test"

    static func runSounds(model: RecorderModel) async {
        let root = model.cleanedFolder.deletingLastPathComponent().appendingPathComponent("Sounds Test", isDirectory: true)
        let rate = CleanRenderer.sampleRate
        do {
            let mixed = root.appendingPathComponent("in.wav")
            let (take, placed) = try await Task.detached(priority: .userInitiated) { () throws -> (Take, [(String, Double)]) in
                var voice = try CleanRenderer.readMono(root.appendingPathComponent("voice.wav"))
                // Sound, where it goes (seconds), and its gain.
                let plan: [(String, Double, Float)] = [("dog", 1.5, 0.5), ("horn", 4.5, 0.35), ("knock", 8.5, 0.6), ("phone", 12.5, 0.3)]
                var placed: [(String, Double)] = []
                for (name, at, gain) in plan {
                    let sound = try CleanRenderer.readMono(root.appendingPathComponent(name + ".wav"))
                    let peak = sound.map(abs).max() ?? 1
                    let onset = sound.firstIndex { abs($0) > 0.1 * peak } ?? 0
                    let start = Int(at * rate)
                    for (k, v) in sound.enumerated() where start + k < voice.count { voice[start + k] += v / peak * gain }
                    placed.append((name, Double(start + onset) / rate))
                }
                try CleanRenderer.write(voice, to: mixed, settings: CleanRenderer.wavSettings)
                var take = Take(name: "Sounds Test", fileName: "in.wav", createdAt: .now, duration: Double(voice.count) / rate)
                take.importedFrom = "in.wav"
                take.roomTone = Silence.quietestStretch(voice, sampleRate: rate)
                return (take, placed)
            }.value
            for (name, at) in placed { report(String(format: "PLACED %@ onset %.3f s", name, at)) }

            let started = Date()
            let found = try await Task.detached(priority: .userInitiated) { try SoundDetector.find(in: mixed, take: take) }.value
            report(String(format: "FOUND %d in %.2f s", found.count, Date().timeIntervalSince(started)))
            for event in found {
                let nearest = placed.min { abs($0.1 - event.startSeconds) < abs($1.1 - event.startSeconds) }
                let error = nearest.map { (event.startSeconds - $0.1) * 1000 } ?? .nan
                report(String(format: "  %@ %.3f–%.3f s conf %.2f remove %@ · nearest %@ off by %.0f ms",
                              event.title, event.startSeconds, event.endSeconds, event.confidence, event.remove ? "yes" : "no",
                              nearest?.0 ?? "-", error))
            }

            let withSounds = { var t = take; t.sounds = found; return t }()
            for style in [CleanOptions.Style.natural, .clean] {
                if style == .clean && !CleanModel.isInstalled { continue }
                let options = CleanOptions(style: style)
                let out = root.appendingPathComponent("out-\(style.rawValue).wav")
                let lines = try await Task.detached(priority: .userInitiated) { () throws -> [String] in
                    var lines: [String] = []
                    let start = Date()
                    let outcomes = SoundOutcomes()
                    let cleaned = try CleanRenderer.process(source: mixed, take: withSounds, options: options, soundOutcomes: outcomes).samples
                    let seconds = Date().timeIntervalSince(start)
                    try CleanRenderer.write(cleaned, to: out, settings: CleanRenderer.wavSettings)
                    // Unmastered, so the levels compare: the mix with and
                    // without removals, and the voice alone.
                    let removed = try CleanRenderer.process(source: mixed, take: withSounds, options: options, mastering: false).samples
                    let plain = try CleanRenderer.process(source: mixed, take: take, options: options, mastering: false).samples
                    let voiceOnly = try CleanRenderer.process(source: root.appendingPathComponent("voice.wav"), take: take, options: options, mastering: false).samples
                    lines.append(String(format: "%@ CLEAN with removals %.2f s", style.rawValue.uppercased(), seconds))
                    let region = take.region(totalFrames: Int(take.duration! * rate))
                    for event in withSounds.soundsToRemove {
                        let lo = max(0, Int(event.startFrame) - region.start), hi = min(cleaned.count, Int(event.endFrame) - region.start)
                        guard hi > lo else { continue }
                        func rms(_ x: [Float]) -> Double { (x[lo..<hi].reduce(0.0) { $0 + Double($1) * Double($1) } / Double(hi - lo)).squareRoot() }
                        // What's left of the sound: the cleaned mix minus the cleaned voice alone.
                        let soundBefore = rms(zip(plain, voiceOnly).map { $0 - $1 })
                        let soundAfter = rms(zip(removed, voiceOnly).map { $0 - $1 })
                        let outcome = outcomes.value.first { $0.id == event.id }
                        lines.append(String(format: "  %@ at %.2f: %@ (says %.1f dB), sound itself %.1f dB quieter, now %.1f dB under the voice",
                                            event.title, event.startSeconds, outcome?.method.rawValue ?? "-", outcome?.reductionDB ?? .nan,
                                            20 * log10(soundBefore / max(1e-9, soundAfter)),
                                            20 * log10(rms(voiceOnly) / max(1e-9, soundAfter))))
                    }
                    let still = try SoundDetector.stillAudible(withSounds.soundsToRemove, cleaned: cleaned, map: Cuts.Map(origin: Double(region.start) / rate, cuts: []), sampleRate: rate)
                    let names = withSounds.soundsToRemove.filter { still.contains($0.id) }.map(\.title)
                    lines.append("  STILL AUDIBLE: " + (names.isEmpty ? "none" : names.joined(separator: ", ")))
                    return lines
                }.value
                lines.forEach(report)
                let region = take.region(totalFrames: Int(take.duration! * rate))
                let words = try await WordChecker.check(
                    original: mixed, startSeconds: Double(region.start) / rate,
                    lengthSeconds: Double(region.voiceFrames) / rate, cleaned: out
                )
                report("  WORDS \(words.wordCount), differences \(words.differences.count)")
            }
            report("SOUNDS-TEST OK")
            NSApp.terminate(nil)
        } catch {
            report("SOUNDS-TEST FAILED \(error.localizedDescription)")
            exit(1)
        }
    }

    /// Hidden `--script-test` launch argument: reads the first take's own
    /// words back as a script, with a line that was never said in the
    /// middle, plays the take into live transcription in real time, and
    /// reports when the teleprompter reaches each row and how long after the
    /// row before was said, then the script check.
    static let scriptArgument = "--script-test"

    static func runScript(model: RecorderModel) async {
        do {
            guard let take = model.takes.last else { throw CocoaError(.fileNoSuchFile) }
            let url = model.url(for: take)
            let timed = try await WordChecker.transcribe(url)
            let words = timed.map(\.text)
            report("TAKE SAYS: " + words.joined(separator: " "))
            let half = words.count / 2
            let text = words[..<half].joined(separator: " ") + "\nThis line was never read aloud at all.\n" + words[half...].joined(separator: " ")
            let lines = Script(text: text).lines
            // About as many letters to a row as the window at its usual size.
            let rows = ScriptRow.rows(of: lines, width: 36) { Double($0.count) }
            // When the last word before each row was said.
            var saidBefore: [Int: Double] = [:]
            var token = 0
            for (index, row) in rows.enumerated() {
                if row.line != 1, token > 0 { saidBefore[index] = timed[token - 1].end }
                if row.line != 1 { token += row.text.split(separator: " ").count }
            }
            let ends = saidBefore
            nonisolated(unsafe) var lags: [Double] = []
            nonisolated(unsafe) var backward = 0
            var follower = ScriptFollower(lines: lines)
            nonisolated(unsafe) var settled = follower
            nonisolated(unsafe) var heardCount = 0
            nonisolated(unsafe) var lastLine = -1
            nonisolated(unsafe) var allFinished: [String] = []
            nonisolated(unsafe) var started = Date()
            let transcriber = try await LiveTranscriber.start { finished, tentative in
                if finished.count > heardCount { settled.hear(Array(finished[heardCount...])); heardCount = finished.count }
                allFinished = finished
                var shown = settled
                shown.hear(tentative)
                follower = shown.steadied(from: follower)
                let row = follower.currentRow(in: rows)
                if row != lastLine {
                    let now = Date().timeIntervalSince(started)
                    if row < lastLine { backward += 1 }
                    let lag = ends[row].map { now - $0 }
                    if let lag, row == lastLine + 1 { lags.append(lag) }
                    lastLine = row
                    report(String(format: "%.1f s  row %d of %d, %@ after  “%@”", now, row + 1, rows.count,
                                  lag.map { String(format: "%.1f s", $0) } ?? "-", rows[row].text))
                }
            }
            let samples = try CleanRenderer.readMono(url)
            let format = AVAudioFormat(standardFormatWithSampleRate: CleanRenderer.sampleRate, channels: 1)!
            // The clock starts with the sound.
            started = Date()
            var position = 0
            while position < samples.count {
                let count = min(2048, samples.count - position)
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
                buffer.frameLength = AVAudioFrameCount(count)
                samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress! + position, count: count) }
                transcriber.feed(buffer)
                position += count
                try await Task.sleep(for: .seconds(Double(count) / CleanRenderer.sampleRate))
            }
            await transcriber.finish()
            report("FOLLOWER finished: \(settled.isFinished), row \(settled.currentRow(in: rows) + 1) of \(rows.count), \(backward) steps back, "
                   + String(format: "%.1f s behind in the middle, %.1f s at most", lags.sorted().dropFirst(lags.count / 2).first ?? 0, lags.max() ?? 0))
            let check = ScriptCheck.compare(lines: lines, heard: allFinished)
            report("LIVE CHECK: " + check.issues.map { "line \($0.line + 1) \($0.kind.rawValue)" }.joined(separator: ", "))
            let offline = ScriptCheck.compare(lines: lines, heard: words)
            report("FILE CHECK: " + offline.issues.map { "line \($0.line + 1) \($0.kind.rawValue) missing \($0.missing)" }.joined(separator: ", "))
            report("SCRIPT-TEST OK")
            NSApp.terminate(nil)
        } catch {
            report("SCRIPT-TEST FAILED \(error.localizedDescription)")
            exit(1)
        }
    }

    /// Hidden `--listen-test` launch argument: renders the newest recording
    /// into "Listening Test" beside the recordings as it's set now ("now.wav")
    /// and as Duvet would edit and clean it afresh ("fresh.wav"), for
    /// tools/listening-check. Changes nothing about the recording.
    static let listenArgument = "--listen-test"

    static func runListen(model: RecorderModel) async {
        guard let take = model.takes.first else {
            report("LISTEN-TEST FAILED no recordings")
            exit(1)
        }
        let url = model.url(for: take)
        let root = model.cleanedFolder.deletingLastPathComponent().appendingPathComponent("Listening Test", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let store = TranscriptStore()
            store.load(id: take.id, url: url)
            while store.words(for: take.id).isEmpty, store.states[take.id] != .unavailable { try await Task.sleep(for: .milliseconds(200)) }
            let words = store.words(for: take.id), now = model.options(for: take)
            let samples = try CleanRenderer.readMono(url)
            let placed = Tidy.find(samples, sampleRate: CleanRenderer.sampleRate, within: TranscriptStore.keptRange(of: take),
                                  roomTone: take.roomToneFrames(in: samples.count), words: words)
            let found = await ParakeetTranscriber.shared.checkJoins(placed, in: samples, sampleRate: CleanRenderer.sampleRate)
            for word in words { report("WORD \(word.start) \(word.end) \(word.text)") }
            for check in placed.compactMap(\.check) { report("PLACES \(check.places)") }
            var edited = take
            edited.cuts = found.filter { $0.kind != .breath && !$0.rough }.map {
                TakeCut(start: $0.start, end: $0.end, sampleRate: CleanRenderer.sampleRate, kind: $0.kind)
            }
            for cut in edited.cuts ?? [] { report("CUT \(cut.kind.rawValue) \(cut.startSeconds) \(cut.endSeconds)") }
            var fresh = now
            fresh.softenTone = true
            var versions = [("now", take, now), ("fresh", edited, fresh)]
            for (name, tone) in [("softest", -1.0), ("softer", -0.5), ("crisper", 0.5), ("crispest", 1)] {
                var options = fresh
                options.setTone(tone)
                versions.append((name, edited, options))
            }
            for (name, version, options) in versions {
                let result = try await Task.detached { try CleanRenderer.process(source: url, take: version, options: options) }.value
                try WAVFile.write(result.samples, sampleRate: CleanRenderer.sampleRate, to: root.appendingPathComponent("\(name).wav"))
                report("RENDERED \(name) \(result.report.outputLUFS) LUFS")
            }
            report("LISTEN-TEST OK")
            NSApp.terminate(nil)
        } catch {
            report("LISTEN-TEST FAILED \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func report(_ line: String) {
        print(line)
        fflush(stdout)
    }
}
