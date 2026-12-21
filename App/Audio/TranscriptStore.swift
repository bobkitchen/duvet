import Foundation
import Observation
import VoiceoverCore

/// The words of each take with their times, for the line of words under the
/// waveform. Transcribed on this Mac (Apple's SpeechAnalyzer, as the word
/// check uses) the first time a take is shown, then kept on disk.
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

    private static let folder = URL.applicationSupportDirectory.appending(path: "Transcripts", directoryHint: .isDirectory)

    func state(for id: UUID) -> State? { states[id] }

    /// What Tidy Up found in each take, and the settings it was found with.
    private(set) var tidied: [UUID: (key: String, found: [EditSuggestions.Suggestion])] = [:]
    private(set) var tidying: Set<UUID> = []
    /// The suggestion being reviewed in the Edit tab, outlined in the words.
    var reviewing: String?

    /// Kinds of find left out of Tidy Up's suggestions (breaths, by default).
    var offKinds: Set<TakeCut.Kind> = TranscriptStore.savedOffKinds() {
        didSet { UserDefaults.standard.set(offKinds.map(\.rawValue).sorted(), forKey: "tidyOffKinds") }
    }

    private static func savedOffKinds() -> Set<TakeCut.Kind> {
        guard let saved = UserDefaults.standard.stringArray(forKey: "tidyOffKinds") else { return [.breath] }
        return Set(saved.compactMap(TakeCut.Kind.init(rawValue:)))
    }

    /// One pass over the take, inside its trim: retakes and fillers in the
    /// words; pauses, wordless sounds and breaths in the audio. Runs once the
    /// words are in (or known to be unavailable).
    func tidyUp(_ take: Take, url: URL, strength: Tidy.Strength, force: Bool = false) async {
        let words: [WordCheck.Word]
        switch states[take.id] {
        case .ready(let ready): words = ready
        case .unavailable: words = []
        case .transcribing, nil: return
        }
        let range = Self.keptRange(of: take)
        let key = "\(strength.rawValue)-\(range.lowerBound)-\(range.upperBound)-\(words.count)"
        guard force || tidied[take.id]?.key != key, !tidying.contains(take.id) else { return }
        tidying.insert(take.id)
        defer { tidying.remove(take.id) }
        let found = await Task.detached(priority: .userInitiated) { () -> [EditSuggestions.Suggestion] in
            guard let samples = try? CleanRenderer.readMono(url) else { return [] }
            let region = take.region(totalFrames: samples.count)
            let tone = region.roomToneFrames > 0 ? region.roomToneStart..<(region.roomToneStart + region.roomToneFrames) : nil
            return Tidy.find(samples, sampleRate: CleanRenderer.sampleRate, within: range,
                             roomTone: tone, words: words, strength: strength)
        }.value
        tidied[take.id] = (key, found)
    }

    /// The part of a take that's kept: after its room tone, inside its trim.
    static func keptRange(of take: Take) -> ClosedRange<Double> {
        let rate = CleanRenderer.sampleRate
        let duration = take.duration ?? .infinity
        let lower = max(Double(take.contentStartFrame) / rate, take.trim?.startSeconds ?? 0)
        let upper = min(duration, take.trim?.endSeconds ?? duration)
        return lower...max(lower, upper)
    }

    func words(for id: UUID) -> [WordCheck.Word] {
        if case .ready(let words) = states[id] { return words }
        return []
    }

    /// Loads the take's words from disk, or transcribes `url` if there are none.
    func load(id: UUID, url: URL) {
        guard states[id] == nil else { return }
        if let saved = Self.read(id) {
            states[id] = .ready(saved)
            return
        }
        states[id] = .transcribing
        queue.removeAll { $0.id == id }
        queue.insert((id, url), at: 0)
        runNext()
    }

    /// Forgets a take's words, e.g. when it's deleted.
    func forget(_ id: UUID) {
        states[id] = nil
        try? FileManager.default.removeItem(at: Self.file(for: id))
    }

    private func runNext() {
        guard !running, !queue.isEmpty else { return }
        running = true
        let next = queue.removeFirst()
        Task {
            do {
                let words = try await WordChecker.transcribe(next.url)
                states[next.id] = .ready(words)
                Self.write(words, for: next.id)
            } catch {
                states[next.id] = .unavailable
            }
            running = false
            runNext()
        }
    }

    private static func file(for id: UUID) -> URL {
        folder.appending(path: "\(id.uuidString).json")
    }

    private static func read(_ id: UUID) -> [WordCheck.Word]? {
        guard let data = try? Data(contentsOf: file(for: id)) else { return nil }
        return try? JSONDecoder().decode([WordCheck.Word].self, from: data)
    }

    private static func write(_ words: [WordCheck.Word], for id: UUID) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(words) {
            try? data.write(to: file(for: id), options: .atomic)
        }
    }
}
