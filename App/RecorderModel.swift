import AppKit
import AVFoundation
import Observation
import VoiceoverCore

/// State and actions for the one Voiceover window.
@MainActor
@Observable
final class RecorderModel {
    enum Phase: Equatable {
        case idle
        /// Recording room tone at the start of the take; seconds left.
        case roomTone(secondsLeft: Int)
        case recording
    }

    enum Permission {
        case undetermined, granted, denied
    }

    // MARK: State the views read

    private(set) var phase: Phase = .idle
    private(set) var permission: Permission = .undetermined
    private(set) var meter = MeterBallistics()
    /// Seconds written to the take in progress.
    private(set) var elapsed: Double = 0
    private(set) var devices: [AudioInputDevice] = []
    private(set) var takes: [Take] = []
    private(set) var voiceIsolationIsOn = false
    /// The person closed the Voice Isolation hint; it stays closed.
    private(set) var voiceIsolationHintDismissed = UserDefaults.standard.bool(forKey: RecorderModel.voiceIsolationHintKey)
    var errorMessage: String?

    var showsVoiceIsolationHint: Bool { voiceIsolationIsOn && !voiceIsolationHintDismissed }

    /// Keep the input open between takes so the meter shows the level.
    var isCheckingLevel = false {
        didSet {
            guard isCheckingLevel != oldValue else { return }
            if isCheckingLevel, permission != .granted {
                Task {
                    if await requestPermission() {
                        updateEngineForIdle()
                    } else {
                        isCheckingLevel = false
                    }
                }
            } else {
                updateEngineForIdle()
            }
        }
    }

    /// The chosen input's UID, or nil for the system default.
    var selectedDeviceUID: String? = nil {
        didSet {
            guard selectedDeviceUID != oldValue else { return }
            UserDefaults.standard.set(selectedDeviceUID, forKey: Self.deviceDefaultsKey)
            if phase == .idle { restartEngineIfRunning() }
        }
    }

    let player = TakePlayer()
    let store: TakeStore

    var isTakeInProgress: Bool { phase != .idle }

    // MARK: Private

    private static let deviceDefaultsKey = "selectedInputDeviceUID"
    private static let voiceIsolationHintKey = "voiceIsolationHintDismissed"
    private let recorder = AudioRecorder()
    /// Set during `--self-test` so it records from the system default input
    /// without changing the saved choice.
    @ObservationIgnored private var usesSystemDefaultInput = false
    @ObservationIgnored private var levelTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var pending: (name: String, url: URL, createdAt: Date)?
    @ObservationIgnored private var roomToneFrames: Int64 = 0

    init() {
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
        store = TakeStore(folder: music.appendingPathComponent("Voiceover", isDirectory: true))
        selectedDeviceUID = UserDefaults.standard.string(forKey: Self.deviceDefaultsKey)

        recorder.onConfigurationChange = { [weak self] in
            self?.inputChangedUnderneath()
        }
        AudioDevices.observeChanges { [weak self] in
            Task { @MainActor in self?.refreshDevices() }
        }
    }

    // MARK: Lifecycle

    /// Call when the window appears and whenever the app becomes active.
    func refresh() {
        refreshPermission()
        refreshDevices()
        refreshMicMode()
        reloadTakes()
    }

    func refreshDevices() {
        devices = AudioDevices.inputDevices()
    }

    func refreshMicMode() {
        // Mic Modes are chosen by the person in Control Centre; apps can only
        // read the active mode and open the system picker.
        voiceIsolationIsOn = AVCaptureDevice.activeMicrophoneMode == .voiceIsolation
    }

    func showMicModePicker() {
        AVCaptureDevice.showSystemUserInterface(.microphoneModes)
    }

    func dismissVoiceIsolationHint() {
        voiceIsolationHintDismissed = true
        UserDefaults.standard.set(true, forKey: Self.voiceIsolationHintKey)
    }

    // MARK: Permission

    private func refreshPermission() {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: permission = .granted
        case .denied: permission = .denied
        case .undetermined: permission = .undetermined
        @unknown default: permission = .undetermined
        }
    }

    /// Asks for microphone access if we haven't yet. Returns true if granted.
    @discardableResult
    func requestPermission() async -> Bool {
        refreshPermission()
        if permission == .undetermined {
            let granted = await AVAudioApplication.requestRecordPermission()
            permission = granted ? .granted : .denied
        }
        return permission == .granted
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Recording

    /// Record button: starts a take, or stops the one in progress.
    func recordButtonPressed() async {
        if isTakeInProgress {
            stopTake()
        } else {
            await startTake()
        }
    }

    private func startTake() async {
        errorMessage = nil
        guard await requestPermission(), phase == .idle else { return }
        player.stop()
        refreshMicMode()

        do {
            let now = Date()
            let prepared = try store.prepareNewTake(at: now)
            if !recorder.isRunning { try startEngine() }
            try recorder.beginWriting(to: prepared.url)
            pending = (prepared.name, prepared.url, now)
            meter.resetClip()
            elapsed = 0
            roomToneFrames = 0
        } catch {
            fail(error)
            updateEngineForIdle()
            return
        }

        let seconds = Int(RoomTone.targetSeconds)
        phase = .roomTone(secondsLeft: seconds)
        countdownTask = Task { [weak self] in
            for left in stride(from: seconds, to: 0, by: -1) {
                self?.phase = .roomTone(secondsLeft: left)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            guard let self else { return }
            // Exact position where room tone ends, from the writer itself.
            self.roomToneFrames = self.recorder.framesWritten
            self.phase = .recording
        }
    }

    private func stopTake() {
        countdownTask?.cancel()
        countdownTask = nil
        guard let pending else { phase = .idle; return }
        self.pending = nil

        if case .roomTone = phase {
            // Stopped before speaking: nothing worth keeping.
            _ = try? recorder.finishWriting()
            try? FileManager.default.removeItem(at: pending.url)
            phase = .idle
            updateEngineForIdle()
            return
        }

        phase = .idle
        do {
            let frames = try recorder.finishWriting()
            let rate = AudioRecorder.fileSampleRate
            try store.add(
                name: pending.name,
                url: pending.url,
                createdAt: pending.createdAt,
                duration: Double(frames) / rate,
                roomTone: RoomTone(frameCount: roomToneFrames, sampleRate: rate)
            )
        } catch {
            fail(error)
        }
        reloadTakes()
        updateEngineForIdle()
    }

    private func inputChangedUnderneath() {
        let wasRecording = phase == .recording
        if isTakeInProgress { stopTake() }
        recorder.stop()
        levelTask?.cancel()
        meter.reset()
        refreshDevices()
        if wasRecording {
            errorMessage = "The microphone changed, so recording stopped. The take so far has been saved."
        }
        updateEngineForIdle()
    }

    // MARK: Engine

    private func startEngine() throws {
        let uid = usesSystemDefaultInput ? nil : selectedDeviceUID
        let deviceID = uid.flatMap { uid in devices.first { $0.uid == uid }?.id }
        let stream = try recorder.start(deviceID: deviceID)
        meter.reset()
        levelTask?.cancel()
        levelTask = Task { [weak self] in
            for await sample in stream {
                self?.ingest(sample)
            }
            self?.meter.reset()
        }
    }

    private func ingest(_ sample: LevelSample) {
        meter.update(peak: sample.peak, rms: sample.rms, seconds: sample.seconds)
        if isTakeInProgress {
            elapsed = Double(sample.framesWritten) / AudioRecorder.fileSampleRate
        }
    }

    /// Between takes the input runs only while "Check level" is on, so the
    /// mic indicator isn't lit for no reason.
    private func updateEngineForIdle() {
        guard phase == .idle else { return }
        if isCheckingLevel, permission == .granted {
            if !recorder.isRunning {
                do { try startEngine() } catch { fail(error); isCheckingLevel = false }
            }
        } else if recorder.isRunning {
            recorder.stop()
        }
    }

    private func restartEngineIfRunning() {
        guard recorder.isRunning else { return }
        recorder.stop()
        do { try startEngine() } catch { fail(error) }
    }

    // MARK: Takes

    func reloadTakes() {
        do {
            // Leave out the file of a take still being recorded.
            let inProgress = pending?.url.lastPathComponent
            takes = try store.list().filter { $0.fileName != inProgress }
        } catch {
            fail(error)
        }
    }

    func url(for take: Take) -> URL {
        store.url(for: take)
    }

    func togglePlayback(_ take: Take) {
        do {
            try player.toggle(id: take.id, url: store.url(for: take))
        } catch {
            fail(error)
        }
    }

    func rename(_ take: Take, to name: String) {
        do {
            if player.playingID == take.id { player.stop() }
            try store.rename(take, to: name)
        } catch TakeStore.StoreError.invalidName {
            errorMessage = "A take needs a name."
        } catch {
            fail(error)
        }
        reloadTakes()
    }

    func moveToTrash(_ take: Take) {
        if player.playingID == take.id { player.stop() }
        do {
            try store.delete(take) { url in
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
        } catch {
            fail(error)
        }
        reloadTakes()
    }

    func revealInFinder(_ take: Take) {
        NSWorkspace.shared.activateFileViewerSelecting([store.url(for: take).resolvingSymlinksInPath()])
    }

    func openTakesFolder() {
        try? store.ensureFolderExists()
        NSWorkspace.shared.open(store.folder.resolvingSymlinksInPath())
    }

    // MARK: Quitting and self-test

    /// Saves a take still in progress and closes the input. Call on quit.
    func finishForQuit() {
        if isTakeInProgress { stopTake() }
        player.stop()
        recorder.stop()
        levelTask?.cancel()
    }

    struct SelfTestError: LocalizedError {
        let errorDescription: String?
    }

    /// Records one take of `seconds` in all (room tone included) from the
    /// system default input, saves it like any other take and returns its
    /// file. Used by `--self-test`.
    func recordSelfTestTake(seconds: Double) async throws -> URL {
        usesSystemDefaultInput = true
        defer { usesSystemDefaultInput = false }
        refreshDevices()

        await startTake()
        guard let url = pending?.url else {
            let reason = permission == .granted ? errorMessage : "Microphone access was not granted."
            throw SelfTestError(errorDescription: reason ?? "The take did not start.")
        }
        try? await Task.sleep(for: .seconds(seconds))
        stopTake()

        if let errorMessage { throw SelfTestError(errorDescription: errorMessage) }
        guard takes.contains(where: { $0.fileName == url.lastPathComponent }) else {
            throw SelfTestError(errorDescription: "The take was not saved.")
        }
        return url.resolvingSymlinksInPath()
    }

    private func fail(_ error: Error) {
        errorMessage = error.localizedDescription
    }
}
