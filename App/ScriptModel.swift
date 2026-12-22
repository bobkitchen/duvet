import Foundation
import Observation
import DuvetCore

/// The teleprompter: the script, the names to read it for, and where the
/// reading is while a take is recorded.
@MainActor
@Observable
final class ScriptModel {
    var script: Script {
        didSet { save(); if script.names != oldValue.names { nameIndex = min(nameIndex, max(0, script.names.count - 1)) } }
    }
    /// Whose take is next, in `script.names`.
    var nameIndex: Int { didSet { UserDefaults.standard.set(nameIndex, forKey: "scriptNameIndex") } }
    var fontSize: Double { didSet { UserDefaults.standard.set(fontSize, forKey: "scriptFontSize") } }
    /// True while the Script window is open: takes then follow the script.
    var isOpen = false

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
        nameIndex = UserDefaults.standard.integer(forKey: "scriptNameIndex")
        let size = UserDefaults.standard.double(forKey: "scriptFontSize")
        fontSize = size > 0 ? size : 36
        let follower = ScriptFollower(lines: script.lines(for: nil))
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

    /// The person the next take is for, if there's a list of names.
    var currentName: String? {
        script.names.isEmpty ? nil : script.names[min(nameIndex, script.names.count - 1)]
    }

    var lines: [ScriptLine] { script.lines(for: currentName) }

    /// The name for the next take, if it's for someone.
    var takeName: String? { currentName.map { script.takeName(for: $0) } }

    func moveName(by delta: Int) {
        guard !script.names.isEmpty else { return }
        nameIndex = max(0, min(script.names.count - 1, nameIndex + delta))
        resetFollower()
    }

    /// After a take is kept: on to the next name.
    func advanceName() {
        guard !script.names.isEmpty, nameIndex < script.names.count - 1 else { return }
        nameIndex += 1
        resetFollower()
    }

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
        do {
            let transcriber = try await LiveTranscriber.start { [weak self] finished, tentative in
                self?.heard(finished: finished, tentative: tentative)
            }
            self.transcriber = transcriber
            recorder.setSpeechListener { transcriber.feed($0) }
            status = .listening
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func stopListening(recorder: AudioRecorder) async {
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
