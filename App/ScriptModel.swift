import Foundation
import Observation
import DuvetCore

/// The teleprompter: the script, and where the reading is while a take is recorded.
@MainActor
@Observable
final class ScriptModel {
    var script: Script {
        didSet {
            if script.text != oldValue.text, !isReceiving {
                modifiedAt = .now
                onEdit?()
            }
            save()
        }
    }
    /// When the script was last changed, here or on another device.
    private(set) var modifiedAt = UserDefaults.standard.object(forKey: "scriptModifiedAt") as? Date ?? .distantPast {
        didSet { UserDefaults.standard.set(modifiedAt, forKey: "scriptModifiedAt") }
    }
    @ObservationIgnored var onEdit: (() -> Void)?
    @ObservationIgnored private var isReceiving = false

    /// Shows a script changed on another device.
    func use(_ text: String, modifiedAt: Date) {
        isReceiving = true
        if script.text != text { script.text = text }
        isReceiving = false
        self.modifiedAt = modifiedAt
    }
    var fontSize: Double { didSet { UserDefaults.standard.set(fontSize, forKey: "scriptFontSize") } }
    var spacing: Spacing { didSet { UserDefaults.standard.set(spacing.rawValue, forKey: "scriptSpacing") } }
    var alignment: Alignment { didSet { UserDefaults.standard.set(alignment.rawValue, forKey: "scriptAlignment") } }
    /// True while the Script window is open: takes then follow the script.
    var isOpen = false

    enum Spacing: String, CaseIterable {
        case tight, normal, wide

        var title: String { rawValue.capitalized }
        /// The gap above a row, in text heights.
        var betweenRows: Double {
            switch self {
            case .tight: 0
            case .normal: 0.2
            case .wide: 0.7
            }
        }
        /// The gap above the first row of a new line of the script.
        var betweenLines: Double {
            switch self {
            case .tight: 0.4
            case .normal: 0.75
            case .wide: 1.4
            }
        }
    }

    enum Alignment: String, CaseIterable {
        case left, center
        var title: String { rawValue.capitalized }
    }

    enum Status: Equatable {
        case idle
        case preparing
        case listening
        case failed(String)
    }
    private(set) var status: Status = .idle

    /// Where the reading is, from finished words plus the latest guess.
    private(set) var follower: ScriptFollower
    /// From finished words only; the latest guess is added on top.
    @ObservationIgnored private var settled: ScriptFollower
    @ObservationIgnored private var heardCount = 0
    /// Finished and guessed words so far, and how many of them came before
    /// the reader last moved by hand. Those don't count again after it.
    @ObservationIgnored private var wordsSoFar = 0
    @ObservationIgnored private var wordsBeforeMove = 0
    @ObservationIgnored private var transcriber: LiveTranscriber?

    static let fontSizes: ClosedRange<Double> = 20...72

    init() {
        let saved = UserDefaults.standard.data(forKey: "script").flatMap { try? JSONDecoder().decode(Script.self, from: $0) }
        let script = saved ?? Script()
        self.script = script
        let size = UserDefaults.standard.double(forKey: "scriptFontSize")
        fontSize = size > 0 ? size : 36
        spacing = UserDefaults.standard.string(forKey: "scriptSpacing").flatMap(Spacing.init) ?? .normal
        alignment = UserDefaults.standard.string(forKey: "scriptAlignment").flatMap(Alignment.init) ?? .left
        let follower = ScriptFollower(lines: script.lines)
        self.follower = follower
        settled = follower
        resetFollower()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(script) { UserDefaults.standard.set(data, forKey: "script") }
        if status != .listening { resetFollower() }
    }

    /// Whether the next take follows the script.
    var isInUse: Bool { isOpen && !script.isEmpty }

    var lines: [ScriptLine] { script.lines }

    func resetFollower() {
        settled = ScriptFollower(lines: lines)
        follower = settled
        heardCount = 0
        wordsSoFar = 0
        wordsBeforeMove = 0
    }

    /// Arrow keys and clicks: rows forward or back.
    func nudge(byRows delta: Int, in rows: [ScriptRow]) {
        settled = follower
        settled.nudge(byRows: delta, in: rows)
        wordsBeforeMove = wordsSoFar
        follower = settled
    }

    // MARK: Listening

    /// Starts following the voice through `recorder`'s microphone.
    func startListening(recorder: AudioRecorder) async {
        resetFollower()
        status = .preparing
        listening += 1
        let mine = listening
        do {
            let transcriber = try await LiveTranscriber.start { [weak self] finished, tentative in
                self?.heard(finished: finished, tentative: tentative)
            }
            // The recording may have ended while this was getting ready.
            guard mine == listening else { return await transcriber.cancel() }
            self.transcriber = transcriber
            recorder.setSpeechListener { transcriber.feed($0) }
            status = .listening
        } catch {
            guard mine == listening else { return }
            status = .failed(error.localizedDescription)
        }
    }

    /// Counts starts and stops, so a start that finishes late knows it's over.
    @ObservationIgnored private var listening = 0

    func stopListening(recorder: AudioRecorder) async {
        listening += 1
        recorder.setSpeechListener(nil)
        guard let transcriber else { if case .preparing = status { status = .idle }; return }
        self.transcriber = nil
        await transcriber.cancel()
        if status == .listening { status = .idle }
    }

    private func heard(finished: [String], tentative: [String]) {
        guard status == .listening else { return }
        if finished.count > heardCount {
            settled.hear(Array(finished.dropFirst(max(heardCount, wordsBeforeMove))))
            heardCount = finished.count
        }
        wordsSoFar = finished.count + tentative.count
        var shown = settled
        shown.hear(Array(tentative.dropFirst(max(0, wordsBeforeMove - finished.count))))
        follower = shown.steadied(from: follower)
    }

    /// Downloads the speech model the first time a script is used.
    func prepareModel() async {
        guard status == .idle || { if case .failed = status { return true } else { return false } }() else { return }
        if await LiveTranscriber.isModelInstalled() { return }
        status = .preparing
        do {
            _ = try await LiveTranscriber.prepare()
            status = .idle
        } catch {
            status = .failed(error.localizedDescription)
        }
    }
}
