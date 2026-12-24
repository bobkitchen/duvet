import AVFoundation
import DuvetCore

/// Writes a take's export files (cleaned copy, original, unmastered clean) in
/// the chosen format into a folder the person picked. Runs off the main
/// actor; nothing it reads is changed.
enum Exporter {
    struct Job: Sendable {
        var takeName: String
        var createdAt: Date
        /// The take as recorded, room tone included.
        var original: URL
        /// For an unmastered clean: where the voice is, and its trim.
        var take: Take
        /// The cleaned copy's WAV and its settings, if the take is cleaned.
        var cleaned: (wav: URL, info: CleanedInfo?)?
        /// Settings for an unmastered clean: the take's applied settings.
        var options: CleanOptions
        var settings: ExportSettings
        var folder: URL
    }

    enum ExportError: LocalizedError {
        case noResult(String?)
        case nothingChosen
        case takeGone

        var errorDescription: String? {
            switch self {
            case .noResult(let reason):
                "The recording couldn\u{2019}t be cleaned" + (reason.map { ": \($0)" } ?? ".")
                    + " You can still export the original recording, under Options."
            case .takeGone: "This recording isn\u{2019}t there any more."
            case .nothingChosen: "Choose at least one file to export."
            }
        }
    }

    /// The names the files will get, for the sheet to show before exporting.
    static func plannedNames(takeName: String, settings: ExportSettings) -> [String] {
        let ext = settings.format.fileExtension
        return settings.parts.flatMap { part -> [String] in
            if part == .stems {
                return ExportStem.allCases.map { ExportNaming.stemFileName(takeName: takeName, stem: $0) }
            }
            let name = ExportNaming.fileName(takeName: takeName, part: part, fileExtension: ext)
            let json = (name as NSString).deletingPathExtension + ".json"
            return settings.choices.settingsFile && part != .original ? [name, json] : [name]
        }
    }

    /// Writes every chosen file and returns them, in order. Existing files
    /// are never overwritten: a number is added instead.
    static func run(_ job: Job) throws -> [URL] {
        let parts = job.settings.parts
        guard !parts.isEmpty else { throw ExportError.nothingChosen }
        if parts.contains(.cleaned), job.cleaned == nil { throw ExportError.noResult(nil) }

        let format = job.settings.format
        var taken = Set((try? FileManager.default.contentsOfDirectory(atPath: job.folder.path)) ?? [])
        func target(_ part: ExportPart, ext: String) -> URL {
            let name = ExportNaming.fileName(takeName: job.takeName, part: part, fileExtension: ext)
            var unique = ExportNaming.unique(name, existing: taken)
            func json(_ name: String) -> String { (name as NSString).deletingPathExtension + ".json" }
            if job.settings.choices.settingsFile {
                // The settings file takes the same name, so that must be free too.
                var passed = taken
                while taken.contains(where: { $0.caseInsensitiveCompare(json(unique)) == .orderedSame }) {
                    passed.insert(unique)
                    unique = ExportNaming.unique(name, existing: passed)
                }
                taken.insert(json(unique))
            }
            taken.insert(unique)
            return job.folder.appendingPathComponent(unique)
        }

        var written: [URL] = []
        for part in parts {
            if part == .stems {
                written += try writeStems(job: job, taken: &taken)
                continue
            }
            let samples: [Float]
            var info: CleanedInfo?
            switch part {
            case .cleaned:
                guard let cleaned = job.cleaned else { throw ExportError.noResult(nil) }
                (samples, info) = try result(cleaned, at: job.settings.choices.loudness)
            case .original:
                samples = try CleanRenderer.readMono(job.original)
            case .unmastered:
                let result = try CleanRenderer.process(
                    source: job.original, take: job.take, options: job.options, mastering: false
                )
                samples = result.samples
                info = CleanedInfo(options: job.options, report: result.report, trim: job.take.trim)
                info?.cuts = job.take.cuts
            case .stems:
                continue
            }

            let url = target(part, ext: format.fileExtension)
            try write(samples, to: url, format: format, job: job, part: part, info: info)
            written.append(url)

            if job.settings.choices.settingsFile, let info {
                let json = url.deletingPathExtension().appendingPathExtension("json")
                try info.encoded().write(to: json, options: .atomic)
                written.append(json)
            }
        }
        return written
    }

    /// The cleaned copy, brought to `loudness` if that's not how it was made.
    private static func result(
        _ cleaned: (wav: URL, info: CleanedInfo?), at loudness: CleanOptions.Loudness?
    ) throws -> (samples: [Float], info: CleanedInfo?) {
        var samples = try CleanRenderer.readMono(cleaned.wav)
        var info = cleaned.info
        guard let loudness, loudness != info?.options.loudness else { return (samples, info) }
        var options = info?.options ?? CleanOptions()
        options.loudness = loudness
        let settings = options.chainSettings
        let step = LoudnessStep(
            targetLUFS: settings.targetLUFS, ceilingDB: settings.truePeakCeilingDB,
            maxGainDB: settings.maxGainDB - (info?.report.gainDB ?? 0), maxLimitingDB: settings.maxLimitingDB, maxSpikeDB: settings.maxSpikeDB
        ).process(&samples, sampleRate: CleanRenderer.sampleRate)
        if var changed = info {
            changed.options = options
            changed.report.gainDB += step.gainDB
            changed.report.limitedDB = max(changed.report.limitedDB, step.limitedDB)
            changed.report.reachedTarget = step.reachedTarget
            changed.report.roomToneBeforeDB? += step.gainDB
            changed.report.roomToneAfterDB? += step.gainDB
            changed.report.outputLUFS = Loudness.integratedLUFS(samples, sampleRate: CleanRenderer.sampleRate)
            changed.report.outputTruePeakDB = Loudness.truePeakDB(samples)
            info = changed
        }
        return (samples, info)
    }

    /// Original, Voice, Echo and Noise as 48 kHz 24-bit WAVs, whatever
    /// format was chosen for the rest, so any editor lines them up.
    private static func writeStems(job: Job, taken: inout Set<String>) throws -> [URL] {
        let stems = try CleanRenderer.stems(source: job.original, take: job.take, options: job.options)
        return try ExportStem.allCases.map { stem in
            let name = ExportNaming.unique(ExportNaming.stemFileName(takeName: job.takeName, stem: stem), existing: taken)
            taken.insert(name)
            let url = job.folder.appendingPathComponent(name)
            let rate = Int(CleanRenderer.sampleRate)
            var history = "A=PCM,F=\(rate),W=32F,M=mono,T=Duvet recording\r\n"
            if stem != .original {
                history += "A=PCM,F=\(rate),W=24,M=mono,T=Duvet voice, echo and noise split: \(stem.rawValue)\r\n"
            }
            let broadcast = BroadcastInfo(
                description: "\(job.takeName) - \(stem.label)",
                originatorReference: String(job.original.deletingPathExtension().lastPathComponent.prefix(32)),
                date: job.createdAt,
                codingHistory: history
            )
            try WAVFile.encode(stem.samples(in: stems), sampleRate: CleanRenderer.sampleRate, encoding: ExportStem.encoding, broadcast: broadcast)
                .write(to: url, options: .atomic)
            return url
        }
    }

    private static func write(
        _ samples: [Float], to url: URL, format: ExportFormat, job: Job, part: ExportPart, info: CleanedInfo?
    ) throws {
        let rate = CleanRenderer.sampleRate
        let encoding = job.settings.encoding ?? .int24
        switch format {
        case .wav:
            let broadcast = job.settings.broadcastMetadata
                ? broadcastInfo(job: job, part: part, info: info, encoding: encoding)
                : nil
            try WAVFile.encode(samples, sampleRate: rate, encoding: encoding, broadcast: broadcast)
                .write(to: url, options: .atomic)
        case .aiff:
            try AIFFFile.encode(samples, sampleRate: rate, encoding: encoding).write(to: url, options: .atomic)
        case .flac:
            try CleanRenderer.write(samples, to: url, settings: [
                AVFormatIDKey: kAudioFormatFLAC,
                AVSampleRateKey: rate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitDepthHintKey: encoding.bits,
            ])
        case .alac:
            try CleanRenderer.write(samples, to: url, settings: [
                AVFormatIDKey: kAudioFormatAppleLossless,
                AVSampleRateKey: rate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitDepthHintKey: encoding.bits,
            ])
        case .m4a:
            try CleanRenderer.write(samples, to: url, settings: CleanRenderer.aacSettings)
        }
    }

    /// Name, date and processing, as editing programs show them.
    private static func broadcastInfo(job: Job, part: ExportPart, info: CleanedInfo?, encoding: PCMEncoding) -> BroadcastInfo {
        let rate = Int(CleanRenderer.sampleRate)
        let width = encoding.isFloat ? "32F" : "\(encoding.bits)"
        var history = "A=PCM,F=\(rate),W=32F,M=mono,T=Duvet recording\r\n"
        switch part {
        case .original:
            break
        case .cleaned:
            let summary = info?.options.summary ?? job.options.summary
            history += "A=PCM,F=\(rate),W=\(width),M=mono,T=Duvet clean: \(summary)\r\n"
        case .unmastered:
            history += "A=PCM,F=\(rate),W=\(width),M=mono,T=Duvet clean, unmastered: \(job.options.summary)\r\n"
        case .stems:
            break
        }
        if part == .original { history += "A=PCM,F=\(rate),W=\(width),M=mono,T=Duvet export\r\n" }
        return BroadcastInfo(
            description: "\(job.takeName)\(part.label.map { " - \($0)" } ?? "")",
            originatorReference: String(job.original.deletingPathExtension().lastPathComponent.prefix(32)),
            date: job.createdAt,
            codingHistory: history
        )
    }
}
