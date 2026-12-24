import Foundation
import Observation
import DuvetCore

/// The words of each take with their times, for the words in the editor
/// and Tidy Up. Transcribed on this Mac the first time a take is shown, then
/// kept on disk: by Parakeet (whose word times follow the audio), or by
/// Apple's SpeechAnalyzer when Parakeet can't be used, e.g. offline before
/// its model has been downloaded. Words Apple transcribed are redone by
/// Parakeet when it's available.
@MainActor
@Observable
final class TranscriptStore {
    enum State: Equatable {
        case transcribing
        case ready([WordCheck.Word])
        /// No words: the language isn't supported or transcription failed.
        case unavailable
    }

    private(set) var states: [UUID: State] = [:]
    /// One transcription at a time, newest request first.
    @ObservationIgnored private var queue: [(id: UUID, url: URL)] = []
    @ObservationIgnored private var running = false
    /// How far the first-time download of Parakeet's model has got, while
    /// it's downloading.
    private(set) var preparing: Double?
    /// Parakeet failed this session (no network for the first download, say):
    /// use Apple's transcriber until the app is opened again.
    @ObservationIgnored private var parakeetFailed = false

    private static let folder = URL.applicationSupportDirectory.appending(path: "Transcripts", directoryHint: .isDirectory)

    func state(for id: UUID) -> State? { states[id] }

    /// What Tidy Up found in each take, and the settings it was found with.
    private(set) var tidied: [UUID: (key: String, found: [EditSuggestions.Suggestion])] = [:]
    private(set) var tidying: Set<UUID> = []
    /// The change open in the editor (an item id): outlined in the
    /// waveform and the words, and shown up close to adjust.
    var focused: String?
    /// Takes the person has run Tidy Up on this session; it reruns itself for
    /// them when the trim or words change.
    private(set) var requested: Set<UUID> = []
    /// Found things whose edges were dragged, by take and suggestion id.
    private(set) var adjustments: [UUID: [String: ClosedRange<Double>]] = [:]

    func adjust(_ id: String, in take: Take, to range: ClosedRange<Double>) {
        adjustments[take.id, default: [:]][id] = range
    }

    func request(_ take: Take) { requested.insert(take.id) }

    /// One pass over the take, inside its trim: retakes and fillers in the
    /// words; pauses, wordless sounds and breaths in the audio. Runs once the
    /// words are in (or known to be unavailable).
    func tidyUp(_ take: Take, url: URL, force: Bool = false) async {
        let words: [WordCheck.Word]
        switch states[take.id] {
        case .ready(let ready): words = ready
        case .unavailable: words = []
        case .transcribing, nil: return
        }
        let range = Self.keptRange(of: take)
        let key = "\(range.lowerBound)-\(range.upperBound)-\(Self.signature(words))"
        guard force || tidied[take.id]?.key != key, !tidying.contains(take.id) else { return }
        tidying.insert(take.id)
        defer { tidying.remove(take.id) }
        // Corrections the word patterns can't see, from reading the words.
        // Its own task: moving to another take mustn't cancel the reading.
        let inRange = words.filter { $0.end > range.lowerBound && $0.start < range.upperBound }
        let corrections = await Task { await CorrectionReader.find(in: inRange) }.value
        let found = await Task.detached(priority: .userInitiated) { () -> [EditSuggestions.Suggestion] in
            guard let samples = try? CleanRenderer.readMono(url) else { return [] }
            let found = Tidy.find(samples, sampleRate: CleanRenderer.sampleRate, within: range,
                             roomTone: take.roomToneFrames(in: samples.count), words: words, corrections: corrections)
            return await ParakeetTranscriber.shared.checkJoins(found, in: samples, sampleRate: CleanRenderer.sampleRate)
        }.value
        // Breaths are usually best left in: only Thorough offers them.
        tidied[take.id] = (key, found.filter { $0.kind != .breath })
    }

    /// The part of a take that's kept: after its room tone, inside its trim.
    static func keptRange(of take: Take) -> ClosedRange<Double> {
        let rate = CleanRenderer.sampleRate
        let duration = take.duration ?? .infinity
        let lower = max(Double(take.contentStartFrame) / rate, take.trim?.startSeconds ?? 0)
        let upper = min(duration, take.trim?.endSeconds ?? duration)
        return lower...max(lower, upper)
    }

    /// Changes when the words or their times do (e.g. Parakeet redoing
    /// Apple's words), so Tidy Up runs again.
    static func signature(_ words: [WordCheck.Word]) -> String {
        "\(words.count)-\(Int(words.reduce(0) { $0 + $1.start + $1.end } * 100))"
    }

    func words(for id: UUID) -> [WordCheck.Word] {
        if case .ready(let words) = states[id] { return words }
        return []
    }

    /// Loads the take's words from disk, or transcribes `url` if there are none.
    func load(id: UUID, url: URL) {
        guard states[id] == nil else { return }
        if let saved = Self.read(id, engine: .parakeet) {
            states[id] = .ready(WordCheck.splittingNumbers(saved))
            return
        }
        if let saved = Self.read(id, engine: .apple) {
            states[id] = .ready(WordCheck.splittingNumbers(saved))
            // Shown now; redone by Parakeet in the background.
            guard !parakeetFailed else { return }
        } else {
            states[id] = .transcribing
        }
        queue.removeAll { $0.id == id }
        queue.insert((id, url), at: 0)
        runNext()
    }

    /// Where a take's file is now, or nil once it's gone. It may be renamed
    /// or deleted while it waits its turn.
    @ObservationIgnored var locate: ((UUID) -> URL?)?

    /// Deletes a take's saved words, when the take is deleted. Undo has them
    /// worked out again.
    static func forget(_ id: UUID) {
        for engine in Engine.allCases { try? FileManager.default.removeItem(at: file(for: id, engine: engine)) }
    }

    /// Deletes saved words whose take is gone, e.g. deleted in Finder.
    static func forgetAll(except kept: Set<UUID>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names {
            guard let id = name.split(separator: ".").first.flatMap({ UUID(uuidString: String($0)) }), !kept.contains(id) else { continue }
            forget(id)
        }
    }

    private func runNext() {
        guard !running, !queue.isEmpty else { return }
        running = true
        let next = queue.removeFirst()
        func current() -> URL? { locate.map { $0(next.id) } ?? next.url }
        Task {
            var url = current()
            var found: (words: [WordCheck.Word], engine: Engine)?
            if let place = url, !parakeetFailed, let words = await parakeet(place) { found = (words, .parakeet) }
            url = current()
            if found == nil, let place = url {
                if case .ready = states[next.id] {
                    // Keep Apple's words already shown.
                } else if let words = try? await WordChecker.transcribe(place) {
                    found = (words, .apple)
                } else {
                    states[next.id] = .unavailable
                }
            }
            if current() == nil {
                // Deleted meanwhile: its words aren't kept either.
                states[next.id] = nil
            } else if let found {
                states[next.id] = .ready(WordCheck.splittingNumbers(found.words))
                Self.write(found.words, for: next.id, engine: found.engine)
            }
            running = false
            runNext()
        }
    }

    private func parakeet(_ url: URL) async -> [WordCheck.Word]? {
        if !ParakeetTranscriber.isDownloaded { preparing = 0 }
        defer { preparing = nil }
        do {
            try await ParakeetTranscriber.shared.load { [weak self] fraction in
                Task { @MainActor in
                    if self?.preparing != nil { self?.preparing = fraction }
                }
            }
        } catch {
            // Can't be had now, e.g. offline. Not tried again until relaunch.
            parakeetFailed = true
            return nil
        }
        // One file it can't read (empty, or too short) says nothing about the rest.
        return try? await ParakeetTranscriber.shared.transcribe(url)
    }

    /// Which transcriber made a take's saved words.
    private enum Engine: CaseIterable {
        case parakeet, apple
    }

    private static func file(for id: UUID, engine: Engine) -> URL {
        switch engine {
        case .parakeet: folder.appending(path: "\(id.uuidString).parakeet.json")
        case .apple: folder.appending(path: "\(id.uuidString).json")
        }
    }

    private static func read(_ id: UUID, engine: Engine) -> [WordCheck.Word]? {
        guard let data = try? Data(contentsOf: file(for: id, engine: engine)) else { return nil }
        return try? JSONDecoder().decode([WordCheck.Word].self, from: data)
    }

    private static func write(_ words: [WordCheck.Word], for id: UUID, engine: Engine) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(words) {
            try? data.write(to: file(for: id, engine: engine), options: .atomic)
        }
    }
}

extension Take {
    /// Where its room tone is, in frames; nil without any.
    func roomToneFrames(in total: Int) -> Range<Int>? {
        let region = region(totalFrames: total)
        return region.roomToneFrames > 0 ? region.roomToneStart..<(region.roomToneStart + region.roomToneFrames) : nil
    }
}
