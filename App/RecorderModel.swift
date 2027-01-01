import CoreAudio
import AppKit
import AVFoundation
import Observation
import UniformTypeIdentifiers
import DuvetCore
import DuvetSync

/// State and actions for the one Duvet window.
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
    private(set) var takes: [Take] = [] {
        didSet { if takes != oldValue { sync?.localChanged() } }
    }
    /// Nil if this copy of the app can't use iCloud.
    var sync: CloudSync?
    /// What to tell the person, shown as a card floating over the window.
    var notice: Notice?
    /// The notice as one line, for the assistant tools and the self-test.
    /// Setting it shows a plain problem notice.
    var errorMessage: String? {
        get { notice.map { [$0.title, $0.detail].compactMap { $0 }.joined(separator: " ") } }
        set { notice = newValue.map { Notice(title: $0) } }
    }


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
            refreshMicVolume()
            if phase == .idle { restartEngineIfRunning() }
        }
    }

    /// Speakers and headphones the takes can play through.
    private(set) var outputDevices: [AudioOutputDevice] = []

    /// The chosen output's UID, or nil for the system default. Kept while the
    /// device is away (AirPods in their case), so playback returns to it when
    /// it comes back; until then it plays through the system default.
    var selectedOutputUID: String? = nil {
        didSet {
            guard selectedOutputUID != oldValue else { return }
            UserDefaults.standard.set(selectedOutputUID, forKey: Self.outputDefaultsKey)
            applyOutputDevice()
        }
    }

    /// The chosen output's name, remembered so the menu can show it while
    /// it's disconnected.
    private(set) var selectedOutputName: String? = UserDefaults.standard.string(forKey: RecorderModel.outputNameDefaultsKey)

    /// The chosen output if it's connected now; nil means the system default.
    var activeOutputDevice: AudioOutputDevice? {
        selectedOutputUID.flatMap { uid in outputDevices.first { $0.uid == uid } }
    }

    let player = TakePlayer()
    /// Plays the Clean style's mix while its faders move.
    let scriptModel = ScriptModel()
    /// Takes being compared with their script.
    private(set) var checkingScript: Set<UUID> = []
    let cleanModel = DownloadedModel(CleanModel.spec)
    let store: TakeStore

    var isTakeInProgress: Bool { phase != .idle }

    // MARK: Private

    private static let deviceDefaultsKey = "selectedInputDeviceUID"
    private static let outputDefaultsKey = "selectedOutputDeviceUID"
    private static let outputNameDefaultsKey = "selectedOutputDeviceName"
    private let recorder = AudioRecorder()
    /// Set during `--self-test` so it records from the system default input
    /// without changing the saved choice.
    @ObservationIgnored private var usesSystemDefaultInput = false
    @ObservationIgnored private var levelTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    /// Times the input was restarted under the current take.
    @ObservationIgnored private var restartsThisTake = 0
    @ObservationIgnored private var pending: (name: String, url: URL, createdAt: Date)?
    /// The script lines the take in progress is read from, if any.
    @ObservationIgnored private var pendingScript: [ScriptLine]?
    @ObservationIgnored private var roomToneFrames: Int64 = 0

    init() {
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
        let folder = music.appendingPathComponent("Duvet", isDirectory: true)
        Self.moveTakesFromOldName(music.appendingPathComponent("Voiceover", isDirectory: true), to: folder)
        store = TakeStore(folder: folder)
        RetiredStudioModel.remove()
        selectedDeviceUID = UserDefaults.standard.string(forKey: Self.deviceDefaultsKey)
        selectedOutputUID = UserDefaults.standard.string(forKey: Self.outputDefaultsKey)

        recorder.onConfigurationChange = { [weak self] in
            self?.inputChangedUnderneath()
        }
        AudioDevices.observeChanges { [weak self] in
            Task { @MainActor in self?.refreshDevices() }
        }
    }

    /// The app was called Voiceover, and kept its takes in Music/Voiceover.
    /// Move that folder to the new name once, so nothing is left behind.
    private static func moveTakesFromOldName(_ old: URL, to new: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return }
        do {
            try fm.moveItem(at: old, to: new)
        } catch {
            NSLog("Duvet: couldn't move %@ to %@: %@", old.path, new.path, error.localizedDescription)
        }
    }

    // MARK: Lifecycle

    /// Call when the window appears and whenever the app becomes active.
    func refresh() {
        refreshPermission()
        refreshDevices()
        reloadTakes()
        sync?.becameActive()
    }

    func refreshDevices() {
        devices = AudioDevices.inputDevices()
        outputDevices = AudioDevices.outputDevices()
        applyOutputDevice()
        refreshMicVolume()
    }

    /// The microphone's input volume (its gain), 0...1, or nil when the
    /// device doesn't let apps change it (many phone and Bluetooth mics).
    private(set) var micVolume: Float?

    /// The input device in use: the one chosen, or the system default.
    private var currentInputID: AudioDeviceID? {
        if let uid = selectedDeviceUID, let id = devices.first(where: { $0.uid == uid })?.id { return id }
        return AudioDevices.defaultInputDeviceID()
    }

    @ObservationIgnored private var volumeObservation: VolumeObservation?

    func refreshMicVolume() {
        let id = currentInputID
        micVolume = id.flatMap(AudioDevices.inputVolume(of:))
        // Follow changes made elsewhere (System Settings, the mic's own app).
        if volumeObservation?.device != id {
            if let old = volumeObservation { AudioDevices.stopObserving(old) }
            volumeObservation = id.map { id in
                AudioDevices.observeInputVolume(of: id) { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        self.micVolume = self.currentInputID.flatMap(AudioDevices.inputVolume(of:))
                    }
                }
            }
        }
    }

    func setMicVolume(_ volume: Float) {
        guard let id = currentInputID else { return }
        AudioDevices.setInputVolume(volume, of: id)
        micVolume = AudioDevices.inputVolume(of: id) ?? volume
    }

    /// Sends take playback to the chosen output, or the system default while
    /// it's missing.
    private func applyOutputDevice() {
        let device = activeOutputDevice
        player.outputDeviceUID = device?.uid
        if let device, device.name != selectedOutputName {
            selectedOutputName = device.name
            UserDefaults.standard.set(device.name, forKey: Self.outputNameDefaultsKey)
        } else if selectedOutputUID == nil, selectedOutputName != nil {
            selectedOutputName = nil
            UserDefaults.standard.removeObject(forKey: Self.outputNameDefaultsKey)
        }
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

        do {
            guard hasSpaceToRecord else {
                notice = Notice(title: "Not enough space to record",
                                detail: "This Mac's disk is almost full. Free up some space, then press Record.")
                updateEngineForIdle()
                return
            }
            let now = Date()
            let prepared = try store.prepareNewTake(at: now)
            if !recorder.isRunning { try startEngine() }
            try recorder.beginWriting(to: prepared.url)
            pending = (prepared.name, prepared.url, now)
            pendingScript = scriptModel.isInUse ? scriptModel.lines : nil
            if pendingScript != nil {
                let recorder = recorder
                Task { await scriptModel.startListening(recorder: recorder) }
            }
            meter.resetClip()
            elapsed = 0
            roomToneFrames = 0
            liveLevels = []
        } catch {
            fail(error)
            updateEngineForIdle()
            return
        }

        restartsThisTake = 0
        takeInputUID = currentInputID.flatMap { id in devices.first { $0.id == id }?.uid }
        lastSpaceCheck = .now
        let target = RoomTone.targetSeconds
        phase = .roomTone(secondsLeft: Int(target))
        countdownTask = Task { [weak self] in
            // Counts the sound actually received, not the clock: a phone or
            // Bluetooth mic can take a moment to start sending, and the
            // cleaning needs the full 3 seconds of room.
            let started = Date()
            while !Task.isCancelled {
                guard let self else { return }
                let heard = Double(self.recorder.framesWritten) / AudioRecorder.fileSampleRate
                if heard >= target {
                    // Exact position where room tone ends, from the writer itself.
                    self.roomToneFrames = self.recorder.framesWritten
                    self.phase = .recording
                    return
                }
                if heard == 0, Date().timeIntervalSince(started) > 8 {
                    self.stopTake()
                    self.notice = Notice(title: "The microphone isn't sending any sound",
                                         detail: "Check it's connected and switched on, or choose another microphone at the top of the window.")
                    return
                }
                let left = max(1, Int((target - heard).rounded(.up)))
                if self.phase != .roomTone(secondsLeft: left) { self.phase = .roomTone(secondsLeft: left) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// The microphone the take started with.
    @ObservationIgnored private var takeInputUID: String?
    @ObservationIgnored private var lastSpaceCheck = Date.distantPast

    /// Enough for a few minutes, so a take is saved properly before the disk
    /// is quite full. An hour takes about 700 MB.
    private static let spaceNeeded: Int64 = 100_000_000

    /// False only when the disk is known to be almost full.
    private var hasSpaceToRecord: Bool {
        let values = try? store.folder.resolvingSymlinksInPath().deletingLastPathComponent().resourceValues(
            forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        let free = [values?.volumeAvailableCapacity.map(Int64.init), values?.volumeAvailableCapacityForImportantUsage].compactMap(\.self)
        guard let most = free.max() else { return true }
        return most > Self.spaceNeeded
    }

    /// Stops the take at once if it can't be written any more, or is about
    /// to fill the disk, instead of listening on and keeping nothing.
    private func checkStillWriting(_ sample: LevelSample) {
        guard isTakeInProgress else { return }
        if sample.writeFailed {
            stopTake()
        } else if Date.now.timeIntervalSince(lastSpaceCheck) > 5 {
            lastSpaceCheck = .now
            guard !hasSpaceToRecord else { return }
            let keeps = phase == .recording
            stopTake()
            notice = Notice(title: "Recording stopped because the disk is almost full",
                            detail: keeps ? "What you recorded up to then is saved. Free up some space to go on." : "Free up some space, then press Record.")
        }
    }

    private func stopTake() {
        countdownTask?.cancel()
        countdownTask = nil
        guard let pending else { phase = .idle; return }
        self.pending = nil
        let script = pendingScript
        pendingScript = nil
        if script != nil {
            let recorder = recorder
            Task { await scriptModel.stopListening(recorder: recorder) }
        }

        if case .roomTone = phase {
            // Stopped before speaking: nothing worth keeping.
            recorder.finishWriting()
            try? FileManager.default.removeItem(at: pending.url)
            phase = .idle
            updateEngineForIdle()
            return
        }

        phase = .idle
        let written = recorder.finishWriting()
        let frames = written.frames
        do {
            // Whatever was recorded before a problem is kept like any other.
            if frames == 0, let error = written.error { throw error }
            let rate = AudioRecorder.fileSampleRate
            let take = try store.add(
                name: pending.name,
                url: pending.url,
                createdAt: pending.createdAt,
                duration: Double(frames) / rate,
                roomTone: RoomTone(frameCount: roomToneFrames, sampleRate: rate)
            )
            Task { await findSounds(take) }
            if let script {
                Task { await checkScript(take, lines: script) }
            }
            if written.error != nil {
                notice = Notice(title: "Recording stopped early",
                                detail: "Duvet couldn\u{2019}t write any more to the disk, which may be full. What you recorded up to then is saved.")
            }
        } catch {
            fail(error)
        }
        reloadTakes()
        updateEngineForIdle()
    }

    private func inputChangedUnderneath() {
        // A phone or Bluetooth mic often reconfigures just after it starts.
        // If the microphone is still there, carry on with the same take. Never
        // with another one: the rest would sound different, without a word.
        if isTakeInProgress, restartsThisTake < 5 {
            restartsThisTake += 1
            refreshDevices()
            let uid = takeInputUID
            let deviceID = uid.flatMap { uid in devices.first { $0.uid == uid }?.id }
            if uid == nil || deviceID != nil {
                do {
                    let stream = try recorder.restart(deviceID: deviceID)
                    levelTask?.cancel()
                    levelTask = Task { [weak self] in
                        for await sample in stream { self?.ingest(sample) }
                        self?.meter.reset()
                    }
                    return
                } catch {
                    // Fall through and stop.
                }
            }
        }
        let wasCountingDown = if case .roomTone = phase { true } else { false }
        let wasRecording = phase == .recording
        if isTakeInProgress { stopTake() }
        recorder.stop()
        levelTask?.cancel()
        meter.reset()
        refreshDevices()
        if wasRecording {
            notice = Notice(title: "Recording stopped because the microphone changed",
                            detail: "What you recorded up to then is saved.")
        } else if wasCountingDown {
            notice = Notice(title: "Recording didn't start because the microphone changed",
                            detail: "Press Record to try again.")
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
            // Counted from when the countdown ends: the room tone is hidden.
            elapsed = max(0, Double(sample.framesWritten - roomToneFrames) / AudioRecorder.fileSampleRate)
        }
        if phase == .recording {
            // The take as it's being recorded, for the live waveform: peak
            // in dB mapped to 0...1, one value per buffer.
            let db = 20 * log10(max(sample.peak, 1e-6))
            liveLevels.append(min(1, max(0, (db + 60) / 60)))
            if liveLevels.count > 4000 { liveLevels.removeFirst(liveLevels.count - 4000) }
        }
        checkStillWriting(sample)
    }

    /// The take being recorded, as levels for the live waveform.
    private(set) var liveLevels: [Float] = []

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

    /// Once a launch, what's left of recordings deleted in Finder goes too.
    @ObservationIgnored private var clearedLeftovers = false

    func reloadTakes() {
        do {
            // Leave out the file of a take still being recorded.
            let inProgress = pending?.url.lastPathComponent
            let known = Set(takes.map(\.id))
            let wasEmpty = takes.isEmpty
            takes = try store.list(recording: pending?.url).filter { $0.fileName != inProgress }
            // Select a newly recorded take, or the newest one at launch.
            if let new = takes.first(where: { !known.contains($0.id) }), !wasEmpty || selectedTakeID == nil {
                selectedTakeID = new.id
            } else if selectedTakeID.map({ id in !takes.contains { $0.id == id } }) ?? true {
                selectedTakeID = takes.first?.id
            }
            if !clearedLeftovers {
                clearedLeftovers = true
                let ids = Set(takes.map(\.id))
                Task.detached(priority: .background) {
                    await TranscriptStore.forgetAll(except: ids)
                    VoiceSplitter.forgetAll(except: ids)
                    Self.clearTemporaryFiles()
                }
                Task { await correctBreaths() }
            }
            let fileNames = Set(takes.map(\.fileName))
            if pendingOptions.keys.contains(where: { !fileNames.contains($0) }) {
                pendingOptions = pendingOptions.filter { fileNames.contains($0.key) }
            }
            var cleaned: [String: CleanedInfo?] = [:]
            var styles: [String: CleanOptions.Style] = [:]
            for take in takes {
                Self.renameLegacyCleanedFiles(forFileName: take.fileName, in: cleanedFolder)
                guard let style = CleanOptions.Style.allCases.first(where: { style in
                    FileManager.default.fileExists(atPath: Self.cleanedURL(forFileName: take.fileName, style: style, in: cleanedFolder, fileExtension: "wav").path)
                }) else { continue }
                styles[take.fileName] = style
                // Copies cleaned before settings were saved have no info.
                let info = try? Data(contentsOf: Self.cleanedURL(forFileName: take.fileName, style: style, in: cleanedFolder, fileExtension: "json"))
                var known = info.flatMap { try? CleanedInfo.decode($0) }
                // Until version 3 people chose between Fast and Best. It's
                // always Best now, made when the recording is next opened.
                if (known?.madeByVersion ?? 1) < 3 { known?.options.style = .clean }
                cleaned[take.fileName] = known
            }
            cleanedStyles = styles
            cleanedInfo = cleaned
            if let selectedTake { updateResult(for: selectedTake) }
        } catch {
            fail(error)
        }
    }

    // MARK: Cleaning

    /// Takes whose cleaned copy is being brought up to date.
    private(set) var cleaning: Set<UUID> = []
    /// Takes whose words are being checked.
    private(set) var checkingWords: Set<UUID> = []
    /// Takes being listened through for one-off sounds.
    private(set) var checkingSounds: Set<UUID> = []
    /// File names of takes that have a cleaned copy.
    /// Takes with a cleaned copy, by file name, with what made it (nil if unknown).
    private(set) var cleanedInfo: [String: CleanedInfo?] = [:]

    /// The take the editor shows.
    var selectedTakeID: UUID? {
        didSet {
            guard selectedTakeID != oldValue, let selectedTake else { return }
            hears = .result
            lastChange.removeAll()
            updateResult(for: selectedTake)
        }
    }

    var selectedTake: Take? { takes.first { $0.id == selectedTakeID } }

    /// Where a new recording's sliders start: as they were last set.
    private(set) var startingOptions: CleanOptions = RecorderModel.savedStartingOptions() {
        didSet { if startingOptions != oldValue { Self.save(startingOptions, key: Self.startingOptionsKey) } }
    }

    /// The settings wanted for a take while its cleaned copy was made with
    /// others, by file name, remembered on this Mac: until the next render
    /// lands, or while Best quality is still being worked out.
    private(set) var pendingOptions: [String: CleanOptions] = RecorderModel.load([String: CleanOptions].self, key: RecorderModel.pendingOptionsKey) ?? [:] {
        didSet {
            Self.save(pendingOptions, key: Self.pendingOptionsKey)
            if pendingOptions != oldValue { sync?.localChanged() }
        }
    }

    private static let startingOptionsKey = "startingOptions"
    private static let pendingOptionsKey = "pendingCleanOptions"

    private static func savedStartingOptions() -> CleanOptions {
        if let saved = load(CleanOptions.self, key: startingOptionsKey) { return saved.startingPoint }
        // Until now sounds were saved by name, and new recordings started
        // with one of them.
        struct NamedSounds: Decodable {
            struct Sound: Decodable { var id: UUID; var options: CleanOptions }
            var sounds: [Sound]
            var startingID: UUID
        }
        let old = load(NamedSounds.self, key: "sounds")
        return (old?.sounds.first { $0.id == old?.startingID }?.options ?? CleanOptions()).startingPoint
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private static func save(_ value: some Encodable, key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// What the take's cleaned copy was made with, or for a take not yet
    /// cleaned, those new takes start with.
    func appliedOptions(for take: Take) -> CleanOptions {
        (cleanedInfo[take.fileName] ?? nil)?.options ?? startingOptions
    }

    /// The take's settings as the panel shows them: changes not yet applied
    /// win over what the cleaned copy was made with.
    func options(for take: Take) -> CleanOptions {
        pendingOptions[take.fileName] ?? appliedOptions(for: take)
    }

    func setOptions(_ options: CleanOptions, for take: Take) {
        let previous = self.options(for: take)
        guard options != previous else { return }
        want(options, for: take)
        // A drag along a slider sets many values; one undo takes it back.
        let now = Date.now
        let isSameDrag = !isUndoingOrRedoing && lastOptionsEdit?.takeID == take.id
            && now.timeIntervalSince(lastOptionsEdit?.at ?? .distantPast) < 0.6
        if !isSameDrag {
            registerUndo("Sound Settings", for: take) { $0.setOptions(previous, for: $1) }
        }
        lastOptionsEdit = isUndoingOrRedoing ? nil : (take.id, now)
        if let change = SoundChange(from: previous, to: options) { showApplying(change, for: take) }
        // Only the slider that moved: the other may have been set for a
        // recording made somewhere else.
        var starting = startingOptions
        if options.tone != previous.tone { starting.setTone(options.tone) }
        if options.bass != previous.bass { starting.bass = options.bass }
        if options.evenness != previous.evenness { starting.evenness = options.evenness }
        if options.backgroundDB != previous.backgroundDB { starting.backgroundDB = options.backgroundDB }
        startingOptions = starting
        updateResult(for: take)
    }

    /// Notes the settings, for the next render to pick up.
    private func want(_ options: CleanOptions, for take: Take) {
        // Asked for again, so worth another try.
        if options.style == .clean, self.options(for: take).style != .clean { cannotImprove[take.id] = nil }
        // While a render is under way, changing back has to be noted too: the
        // render would otherwise bring back the settings it was started with.
        let isApplied = isCleaned(take) && options == appliedOptions(for: take) && resultTasks[take.id] == nil
        pendingOptions[take.fileName] = isApplied ? nil : options
    }

    /// Settings chosen on another device. Nothing to undo here, and where new
    /// recordings start stays this Mac's own.
    func useOptions(_ options: CleanOptions, for take: Take) {
        guard soundOptions(for: take) != options else { return }
        want(options, for: take)
        if take.id == selectedTakeID { updateResult(for: take) }
    }

    /// Puts the take's sound settings back to how Duvet has them at first.
    func resetOptions(for take: Take) {
        lastOptionsEdit = nil
        setOptions(CleanOptions().startingPoint, for: take)
        undoManager?.setActionName("Reset Sound")
    }

    // MARK: Undo

    /// The main window's, so Edit > Undo takes back edits. Set by ContentView.
    @ObservationIgnored weak var undoManager: UndoManager?
    /// One per take, so a trashed take's edits can be forgotten.
    @ObservationIgnored private var undoTargets: [UUID: UndoTarget] = [:]
    @ObservationIgnored private var lastOptionsEdit: (takeID: UUID, at: Date)?

    private final class UndoTarget {}

    private var isUndoingOrRedoing: Bool {
        undoManager.map { $0.isUndoing || $0.isRedoing } ?? false
    }

    /// Registers how to take back a change to `take`. `undo` gets the take as
    /// it is by then, selected so the change can be seen. Going through the
    /// same setter again is what makes redo work.
    private func registerUndo(_ name: String, for take: Take, _ undo: @escaping @MainActor (RecorderModel, Take) -> Void) {
        lastOptionsEdit = nil
        guard let undoManager else { return }
        let id = take.id
        let target = undoTargets[id] ?? UndoTarget()
        undoTargets[id] = target
        undoManager.registerUndo(withTarget: target) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let take = self.takes.first(where: { $0.id == id }) else { return }
                self.selectedTakeID = id
                undo(self, take)
            }
        }
        if !isUndoingOrRedoing { undoManager.setActionName(name) }
    }

    private func forgetUndo(for take: Take) {
        guard let target = undoTargets.removeValue(forKey: take.id) else { return }
        undoManager?.removeAllActions(withTarget: target)
    }

    /// Makes a change to a take's cuts or trim. What's playing carries on:
    /// the recording changes at once, the cleaned copy when it has caught up.
    private func edit(_ take: Take, _ change: () throws -> Void) -> Bool {
        let oldMap = playingMap(of: take)
        do {
            try change()
        } catch {
            fail(error)
            reloadTakes()
            return false
        }
        reloadTakes()
        guard let current = takes.first(where: { $0.id == take.id }) else { return true }
        updateResult(for: current)
        if isPlayingEdited(take) || (player.playingID == take.id && !choseOriginal) { followTake(current, from: oldMap) }
        return true
    }

    /// True if the take has a cleaned copy and its settings or trim have
    /// changed since, so cleaning again would give a different result.
    func cleanedWithOtherSettings(_ take: Take) -> Bool {
        isCleaned(take) && (pendingOptions[take.fileName] != nil || trimChangedSinceCleaning(take)
            || soundsChangedSinceCleaning(take) || cutsChangedSinceCleaning(take) || cleanedByOlderVersion(take))
    }

    /// True if the cleaned copy is from a version of Duvet whose settings
    /// sounded different. It's made again when the recording is opened.
    func cleanedByOlderVersion(_ take: Take) -> Bool {
        guard let info = cleanedInfo[take.fileName] else { return false }
        return (info?.madeByVersion ?? 1) < NaturalChain.version
    }

    /// True if the result had to stop short of its loudness, so its peaks
    /// don't distort.
    func isAsLoudAsItGoes(_ take: Take) -> Bool {
        (cleanedInfo[take.fileName] ?? nil)?.report.reachedTarget == false
    }

    /// True if sounds have been set to Remove or Keep since the take was
    /// cleaned.
    func soundsChangedSinceCleaning(_ take: Take) -> Bool {
        guard let info = cleanedInfo[take.fileName] else { return false }
        return Set(info?.removedSounds ?? []) != Set(take.soundsToRemove.map(\.id))
    }

    // MARK: Trimming

    /// True if the take has been trimmed differently since it was cleaned.
    func trimChangedSinceCleaning(_ take: Take) -> Bool {
        guard let info = cleanedInfo[take.fileName] else { return false }
        return info?.trim != take.trim
    }

    // MARK: Cuts

    /// True if the take's cuts differ from those its cleaned copy was made with.
    func cutsChangedSinceCleaning(_ take: Take) -> Bool {
        guard let info = cleanedInfo[take.fileName] else { return false }
        return Set(info?.cuts ?? []) != Set(take.cuts ?? [])
    }

    /// Sets a take's cuts. The recording is untouched.
    func setCuts(_ cuts: [TakeCut]?, for take: Take) {
        let previous = (takes.first { $0.id == take.id } ?? take).cuts
        let before = previous?.count ?? 0, after = cuts?.count ?? 0
        guard Set(previous ?? []) != Set(cuts ?? []),
              edit(take, { try store.setCuts(take, to: cuts) }) else { return }
        registerUndo(after > before ? "Remove" : after < before ? "Put Back" : "Adjust Edges", for: take) {
            $0.setCuts(previous, for: $1)
        }
    }

    /// Words selected in the editor, ready to remove.
    var wordSelection: WordSelection?

    struct WordSelection: Equatable {
        var takeID: UUID
        /// Indices into the take's words.
        var words: ClosedRange<Int>
        /// What removing them takes out, in seconds of the recording.
        var cut: ClosedRange<Double>
        var text: String
    }

    /// Removes the selected words (from the cleaned copy and exports; the
    /// recording is untouched).
    func removeSelectedWords(of words: [WordCheck.Word]) {
        guard let selection = wordSelection, let take = takes.first(where: { $0.id == selection.takeID }) else { return }
        wordSelection = nil
        let url = store.url(for: take), rate = CleanRenderer.sampleRate
        let within = TranscriptStore.keptRange(of: take)
        Task {
            let range = await Task.detached(priority: .userInitiated) { () -> ClosedRange<Double> in
                guard words.indices.contains(selection.words.upperBound),
                      let samples = try? CleanRenderer.readMono(url) else { return selection.cut }
                let cut = Tidy.cut(removing: selection.words, of: words, from: samples, sampleRate: rate,
                                   within: within, roomTone: take.roomToneFrames(in: samples.count))
                let checked = await ParakeetTranscriber.shared.checkJoins([cut], in: samples, sampleRate: rate)[0]
                return checked.start...checked.end
            }.value
            guard let now = takes.first(where: { $0.id == selection.takeID }) else { return }
            let cut = TakeCut(start: range.lowerBound, end: range.upperBound, sampleRate: rate, kind: .words)
            setCuts((now.cuts ?? []) + [cut], for: now)
        }
    }

    /// Puts back whatever cut covers `seconds`.
    func restoreCut(at seconds: Double, for take: Take) {
        let left = (take.cuts ?? []).filter { !($0.startSeconds...$0.endSeconds).contains(seconds) }
        setCuts(left, for: take)
    }

    /// Keeps a suggested cut, so it isn't suggested again.
    func keepSuggestion(_ id: String, for take: Take) {
        do {
            try store.setKeptSuggestions(take, to: (take.keptSuggestions ?? []) + [id])
        } catch {
            fail(error)
        }
        reloadTakes()
    }

    /// Undoes `keepSuggestion`.
    func unkeepSuggestion(_ id: String, for take: Take) {
        do {
            try store.setKeptSuggestions(take, to: (take.keptSuggestions ?? []).filter { $0 != id })
        } catch {
            fail(error)
        }
        reloadTakes()
    }

    /// Takes being searched for where the voice starts and ends.
    private(set) var trimming: Set<UUID> = []

    /// Sets or clears (nil) a take's trim. The recording is untouched.
    func setTrim(_ trim: TakeTrim?, for take: Take) {
        let previous = (takes.first { $0.id == take.id } ?? take).trim
        guard previous != trim, edit(take, { try store.setTrim(take, to: trim) }) else { return }
        registerUndo("Trim", for: take) { $0.setTrim(previous, for: $1) }
    }

    /// Trims the take to just before its first sound and just after its
    /// last, with a little to spare.
    func trimSilence(_ take: Take) async {
        guard !trimming.contains(take.id) else { return }
        trimming.insert(take.id)
        defer { trimming.remove(take.id) }
        let url = store.url(for: take)
        let from = take.contentStartFrame
        let bounds = try? await Task.detached(priority: .userInitiated) {
            let samples = try CleanRenderer.readMono(url)
            return Silence.voicedBounds(samples, sampleRate: CleanRenderer.sampleRate, from: from)
        }.value
        guard let bounds = bounds ?? nil else {
            notice = Notice(title: "Couldn't find where you start and stop talking in “\(take.name)”",
                            detail: "There may be too much background noise, or no quiet moments. Drag the handles at each end of the waveform instead.")
            return
        }
        setTrim(bounds, for: take)
    }

    // MARK: Importing

    /// Asks for audio or video files and imports them.
    func chooseFilesToImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Importer.contentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Import"
        panel.message = "Choose audio or video files to add as recordings. The files themselves aren't changed."
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await importFiles(urls) }
    }

    /// True for files `importFiles` can take: audio, or video for its sound.
    static func canImport(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return Importer.contentTypes.contains { type.conforms(to: $0) }
    }

    /// Files being imported, shown while they convert.
    private(set) var importingCount = 0

    /// Turns audio or video files into takes: 48 kHz mono WAVs in the takes
    /// folder. The files themselves are left where they are, unchanged.
    func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        importingCount += urls.count
        defer { importingCount -= urls.count }
        var failures: [String] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let samples = try await Importer.read(url)
                let name = TakeNaming.importedName(fileName: url.lastPathComponent)
                let date = Date()
                let destination = try store.prepareImport(name: name, at: date)
                let rate = CleanRenderer.sampleRate
                try await Task.detached(priority: .userInitiated) {
                    try CleanRenderer.write(samples, to: destination, settings: CleanRenderer.wavSettings)
                }.value
                let quiet = Silence.quietestStretch(samples, sampleRate: rate)
                let take = try store.add(
                    name: name, url: destination, createdAt: date,
                    duration: Double(samples.count) / rate, roomTone: quiet,
                    importedFrom: url.lastPathComponent
                )
                reloadTakes()
                Task { await findSounds(take) }
            } catch {
                failures.append("“\(url.lastPathComponent)”: \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            notice = Notice(title: failures.count == 1 ? "One file couldn't be added" : "\(failures.count) files couldn't be added",
                            detail: failures.joined(separator: "\n"))
        }
    }

    /// The take open in the before/after comparison.
    var comparing: Take?

    var cleanedFolder: URL { store.folder.appendingPathComponent("Cleaned", isDirectory: true) }

    func isCleaned(_ take: Take) -> Bool { cleanedInfo[take.fileName] != nil }

    // MARK: Sharing and export

    /// The take the Export sheet is open for.
    var exporting: Take?

    /// The Export sheet's last choices, remembered on this Mac.
    var exportSettings: ExportSettings = RecorderModel.load(ExportSettings.self, key: RecorderModel.exportSettingsKey) ?? ExportSettings() {
        didSet { Self.save(exportSettings, key: Self.exportSettingsKey) }
    }

    private static let exportSettingsKey = "exportSettings"

    /// The file to send: the cleaned M4A, or the take itself if it isn't
    /// cleaned.
    func shareURL(for take: Take) -> URL {
        let m4a = cleanedURL(for: take, fileExtension: "m4a")
        if isCleaned(take) {
            let ready = FileManager.default.fileExists(atPath: m4a.path)
            return (ready ? m4a : cleanedURL(for: take)).resolvingSymlinksInPath()
        }
        return store.url(for: take).resolvingSymlinksInPath()
    }

    /// The file dragged out of the list: as `shareURL`, or the cleaned WAV
    /// when `wav` is set (Option held).
    func dragURL(for take: Take, wav: Bool) -> URL {
        if wav, isCleaned(take) { return cleanedURL(for: take).resolvingSymlinksInPath() }
        return shareURL(for: take)
    }

    /// The settings an export uses for an unmastered clean: what made the cleaned copy, or for a take not yet
    /// cleaned, what the panel shows.
    func exportOptions(for take: Take) -> CleanOptions {
        isCleaned(take) ? appliedOptions(for: take) : options(for: take)
    }

    private func exportJob(for take: Take, settings: ExportSettings, to folder: URL) -> Exporter.Job {
        let options = exportOptions(for: take)
        let cleaned: (wav: URL, info: CleanedInfo?)? = isCleaned(take)
            ? (cleanedURL(for: take).resolvingSymlinksInPath(), cleanedInfo[take.fileName] ?? nil)
            : nil
        return Exporter.Job(
            takeName: take.name,
            createdAt: take.createdAt,
            original: store.url(for: take).resolvingSymlinksInPath(),
            take: take,
            cleaned: cleaned,
            options: options,
            settings: settings,
            folder: folder
        )
    }

    /// Whether Best quality is being worked out for the take, or waits its turn.
    func isImproving(_ take: Take) -> Bool {
        improving[take.id] != nil || improveQueue.contains(take.id)
    }

    /// Writes the take's export files into `folder` and returns them. Waits
    /// for the result to catch up with the take's settings and edits first,
    /// and with `waitingForBest` for Best quality too.
    func export(_ take: Take, to folder: URL, waitingForBest: Bool = false) async throws -> [URL] {
        let settings = exportSettings, id = take.id
        if settings.parts.contains(.cleaned) {
            failedGoal[id] = nil
            updateResult(for: take)
            while resultTasks[id] != nil || (waitingForBest && isImproving(take)) {
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        guard let take = takes.first(where: { $0.id == id }) else { throw Exporter.ExportError.takeGone }
        if settings.parts.contains(.cleaned), failedGoal[id] == goal(for: take) {
            throw Exporter.ExportError.noResult(resultProblem[id])
        }
        let job = exportJob(for: take, settings: settings, to: folder)
        if settings.parts.contains(.unmastered), let needed = model(for: job.options.style), !needed.isReady {
            throw CleanRenderer.RenderError.modelMissing
        }
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) {
            try Exporter.run(job)
        }.value
    }

    /// The style of each take's cleaned copy. A take has at most one.
    private(set) var cleanedStyles: [String: CleanOptions.Style] = [:]

    /// "Cleaned/<take file name> (Natural).wav" (or Deep), or .m4a.
    func cleanedURL(for take: Take, fileExtension: String = "wav") -> URL {
        Self.cleanedURL(forFileName: take.fileName, style: cleanedStyles[take.fileName] ?? .natural, in: cleanedFolder, fileExtension: fileExtension)
    }

    private static func cleanedBaseName(forFileName fileName: String, style: CleanOptions.Style) -> String {
        (fileName as NSString).deletingPathExtension + " (\(style.fileLabel))"
    }

    /// The Clean style became Deep: its files were named "<take> (Clean)".
    private static func renameLegacyCleanedFiles(forFileName fileName: String, in folder: URL) {
        let fm = FileManager.default
        let base = (fileName as NSString).deletingPathExtension
        for ext in ["wav", "json", "m4a"] {
            let old = folder.appendingPathComponent("\(base) (Clean).\(ext)")
            guard fm.fileExists(atPath: old.path) else { continue }
            let new = cleanedURL(forFileName: fileName, style: .clean, in: folder, fileExtension: ext)
            if !fm.fileExists(atPath: new.path) { try? fm.moveItem(at: old, to: new) }
        }
    }

    private static func cleanedURL(forFileName fileName: String, style: CleanOptions.Style, in folder: URL, fileExtension: String) -> URL {
        folder.appendingPathComponent(cleanedBaseName(forFileName: fileName, style: style) + "." + fileExtension)
    }

    // MARK: Showing that a setting took effect

    /// The setting each take is taking on, until its control is itself again.
    private var applying: [UUID: (change: SoundChange, progress: ApplyProgress)] = [:]
    /// The last setting changed on a take since it was opened, once it's
    /// been heard: what it did stays under the page.
    private(set) var lastChange: [UUID: SoundChange] = [:]
    /// How long each take's last render took, to go by for the next.
    @ObservationIgnored private var renderSeconds: [UUID: Double] = [:]

    func progress(of change: SoundChange, for take: Take) -> ApplyProgress? {
        guard let now = applying[take.id], now.change == change else { return nil }
        return now.progress
    }

    /// The setting that's being worked out, if any.
    func changeUnderWay(for take: Take) -> SoundChange? {
        guard let now = applying[take.id], now.progress.finishedAt == nil else { return nil }
        return now.change
    }

    /// What the last setting did to the take, in its own words.
    func outcome(of change: SoundChange, for take: Take) -> String? {
        guard let info = cleanedInfo[take.fileName] ?? nil else { return nil }
        return change.outcome(options: info.options, report: info.report)
    }

    private func showApplying(_ change: SoundChange, for take: Take) {
        let expected = renderSeconds[take.id] ?? max(0.8, (take.duration ?? 30) * 0.03)
        lastChange[take.id] = nil
        applying[take.id] = (change, ApplyProgress(startedAt: .now, expected: expected))
    }

    /// The sound is ready: ticks the control, then lets it go back.
    private func finishApplying(_ take: Take) {
        guard var now = applying[take.id], now.progress.finishedAt == nil else { return }
        now.progress.finishedAt = .now
        let finished = now.progress
        applying[take.id] = now
        lastChange[take.id] = now.change
        if let outcome = outcome(of: now.change, for: take) {
            AccessibilityNotification.Announcement("\(now.change.title): \(outcome)").post()
        }
        Task {
            try? await Task.sleep(for: .seconds(ApplyProgress.ending))
            if applying[take.id]?.progress == finished { applying[take.id] = nil }
        }
    }

    // MARK: Keeping the cleaned copy up to date

    /// Takes whose Best quality is being worked out, with when it started.
    private(set) var improving: [UUID: Date] = [:]
    /// Why a take's cleaned copy couldn't be made or improved.
    private(set) var resultProblem: [UUID: String] = [:]
    @ObservationIgnored private var resultTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var askedAgain: Set<UUID> = []
    /// Takes waiting for Best quality, which is worked out one at a time.
    private var improveQueue: [UUID] = []
    @ObservationIgnored private var improveTask: Task<Void, Never>?
    /// What was asked for when it failed, so it isn't tried again until
    /// something changes.
    @ObservationIgnored private var failedGoal: [UUID: ResultGoal] = [:]
    @ObservationIgnored private var cannotImprove: [UUID: String] = [:]
    /// The takes last prepared, newest last.
    @ObservationIgnored private var preparedTakes: [(id: UUID, prepared: CleanRenderer.Prepared)] = []

    /// Everything that decides how a cleaned copy sounds.
    private struct ResultGoal: Equatable {
        var options: CleanOptions
        var trim: TakeTrim?
        var cuts: Set<TakeCut>
        var removed: Set<UUID>
    }

    private func goal(for take: Take) -> ResultGoal {
        ResultGoal(options: options(for: take), trim: take.trim, cuts: Set(take.cuts ?? []), removed: Set(take.soundsToRemove.map(\.id)))
    }

    /// Makes or remakes the take's cleaned copy if it doesn't match its
    /// settings and edits. Changes made while it renders are picked up next.
    func updateResult(for take: Take) {
        let id = take.id
        // Already on it: look again when it's done.
        guard resultTasks[id] == nil else {
            askedAgain.insert(id)
            return
        }
        resultTasks[id] = Task {
            repeat {
                askedAgain.remove(id)
                await bringUpToDate(id)
                cleaning.remove(id)
            } while askedAgain.contains(id)
            // It couldn't be done: no tick, and the line under the page says why.
            if applying[id]?.progress.finishedAt == nil { applying[id] = nil }
            resultTasks[id] = nil
        }
    }

    private func bringUpToDate(_ id: UUID) async {
        while let take = takes.first(where: { $0.id == id }) {
            let goal = goal(for: take)
            guard failedGoal[id] != goal else { return }
            // Up to date, down to the quality.
            if isCleaned(take), !cleanedWithOtherSettings(take) { break }
            var options = goal.options
            let waitsForModel = options.style == .clean && (!cleanModel.isReady || cannotImprove[id] != nil)
            if waitsForModel { options.style = .natural }
            if waitsForModel, isUpToDate(take, with: options) { break }
            cleaning.insert(id)
            let started = Date.now
            do {
                let prepared = try await prepared(take)
                if options.style == .clean {
                    let ready = await Task.detached(priority: .userInitiated) { prepared.isSplit }.value
                    if !ready {
                        // Play it the quick way until Best is worked out.
                        improve(id)
                        options.style = .natural
                        if isUpToDate(take, with: options) { break }
                    }
                }
                try await render(take, prepared: prepared, options: options, wanted: goal.options)
                renderSeconds[id] = Date.now.timeIntervalSince(started)
                resultProblem[id] = cannotImprove[id]
                failedGoal[id] = nil
            } catch {
                failedGoal[id] = goal
                resultProblem[id] = error.localizedDescription
                return
            }
        }
        cleaning.remove(id)
        guard let take = takes.first(where: { $0.id == id }), isCleaned(take) else { return }
        finishApplying(take)
        await writeCopyToSend(take)
    }

    /// Whether the cleaned copy was made with `options` and the take's edits.
    private func isUpToDate(_ take: Take, with options: CleanOptions) -> Bool {
        isCleaned(take) && appliedOptions(for: take) == options && !trimChangedSinceCleaning(take)
            && !cutsChangedSinceCleaning(take) && !soundsChangedSinceCleaning(take) && !cleanedByOlderVersion(take)
    }

    private func prepared(_ take: Take) async throws -> CleanRenderer.Prepared {
        let source = store.url(for: take)
        if let known = preparedTakes.first(where: { $0.id == take.id && $0.prepared.source == source }) { return known.prepared }
        let prepared = try await Task.detached(priority: .userInitiated) {
            try CleanRenderer.prepare(source: source, take: take)
        }.value
        preparedTakes.removeAll { $0.id == take.id }
        preparedTakes.append((take.id, prepared))
        preparedTakes.removeFirst(VoiceSplitter.excess(preparedTakes.map(\.prepared.totalFrames)))
        return prepared
    }

    /// Writes the cleaned copy, then moves whatever is playing over to it.
    private func render(_ take: Take, prepared: CleanRenderer.Prepared, options: CleanOptions, wanted: CleanOptions) async throws {
        let folder = cleanedFolder
        let baseName = Self.cleanedBaseName(forFileName: take.fileName, style: options.style)
        // Remembered first: quitting just as the copy is saved would
        // otherwise leave the take on the quick way for good.
        if options != wanted, pendingOptions[take.fileName] == nil { pendingOptions[take.fileName] = wanted }
        let info = try await Task.detached(priority: .userInitiated) {
            try CleanRenderer.render(prepared, take: take, to: folder, baseName: baseName, options: options)
        }.value
        // Renamed or moved to the Trash meanwhile: these files belong to nothing.
        guard let current = takes.first(where: { $0.id == take.id }), current.fileName == take.fileName else {
            for ext in ["wav", "json"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(baseName).\(ext)")) }
            return
        }
        let oldMap = playingMap(of: current)
        // The settings wanted now: they may have moved on while it rendered.
        let latest = pendingOptions[take.fileName] ?? wanted
        cleanedInfo[take.fileName] = info
        cleanedStyles[take.fileName] = options.style
        pendingOptions[take.fileName] = latest == options ? nil : latest
        for file in cleanedFiles(forFileName: take.fileName) where file.style != options.style || file.url.pathExtension == "m4a" {
            try? FileManager.default.removeItem(at: file.url)
        }
        for url in retiredStudioFiles(forFileName: take.fileName) { try? FileManager.default.removeItem(at: url) }
        followTake(current, from: oldMap)
    }

    /// The M4A to send, once the cleaned copy has settled.
    private func writeCopyToSend(_ take: Take) async {
        let wav = cleanedURL(for: take), m4a = cleanedURL(for: take, fileExtension: "m4a")
        guard !FileManager.default.fileExists(atPath: m4a.path) else { return }
        try? await Task.detached(priority: .utility) {
            try CleanRenderer.write(CleanRenderer.readMono(wav), to: m4a, settings: CleanRenderer.aacSettings)
        }.value
        // Changed or gone while it was written.
        if let current = takes.first(where: { $0.id == take.id }), current.fileName == take.fileName, cleanedURL(for: current) == wav,
           !cleaning.contains(take.id) { return }
        try? FileManager.default.removeItem(at: m4a)
    }

    /// Works out Best quality for a take in the background; the cleaned copy
    /// moves to it when it's ready.
    private func improve(_ id: UUID) {
        guard improving[id] == nil, !improveQueue.contains(id) else { return }
        improveQueue.append(id)
        guard improveTask == nil else { return }
        improveTask = Task {
            while !improveQueue.isEmpty {
                // The take on screen first.
                let next = improveQueue.remove(at: improveQueue.firstIndex(where: { $0 == selectedTakeID }) ?? 0)
                guard let take = takes.first(where: { $0.id == next }), options(for: take).style == .clean else { continue }
                improving[next] = .now
                do {
                    let prepared = try await prepared(take)
                    try await Task.detached(priority: .utility) { try prepared.split() }.value
                    if let started = improving[next], let duration = take.duration, duration > 1 {
                        UserDefaults.standard.set(Date.now.timeIntervalSince(started) / duration, forKey: Self.improveRateKey)
                    }
                } catch {
                    cannotImprove[next] = "The better quality didn\u{2019}t work for this recording: \(error.localizedDescription)"
                    resultProblem[next] = cannotImprove[next]
                }
                improving[next] = nil
                if let take = takes.first(where: { $0.id == next }) { updateResult(for: take) }
            }
            improveTask = nil
        }
    }

    private static let improveRateKey = "bestQualitySecondsPerSecond"

    /// Seconds until the take's Best quality should be ready, going by how
    /// long the last one took on this Mac.
    func improveSecondsLeft(_ take: Take, now: Date) -> Double? {
        guard let started = improving[take.id], let duration = take.duration else { return nil }
        let rate = UserDefaults.standard.double(forKey: Self.improveRateKey)
        return max(0, duration * (rate > 0 ? rate : 1.4) - now.timeIntervalSince(started))
    }

    /// True while the take plays the quick way although Best was chosen.
    func isWaitingForBest(_ take: Take) -> Bool {
        options(for: take).style == .clean && cleanedStyles[take.fileName] != .clean
    }

    /// Waits until the take's cleaned copy is as good as it can be. For
    /// Claude and the self-tests; the app itself never waits.
    func clean(_ take: Take) async {
        failedGoal[take.id] = nil
        updateResult(for: take)
        while resultTasks[take.id] != nil || improving[take.id] != nil || improveQueue.contains(take.id) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: Script

    /// Transcribes the take and saves which script lines were skipped or
    /// changed.
    func checkScript(_ take: Take, lines: [ScriptLine]) async {
        guard !checkingScript.contains(take.id) else { return }
        checkingScript.insert(take.id)
        defer { checkingScript.remove(take.id) }
        do {
            let start = Double(take.contentStartFrame) / CleanRenderer.sampleRate
            let words = try await WordChecker.transcribe(store.url(for: take)).filter { $0.end > start }
            let result = await Task.detached(priority: .userInitiated) {
                ScriptCheck.compare(lines: lines, heard: words.map(\.text))
            }.value
            // Moved to the Trash meanwhile: nothing to save, and its Undo stays up.
            guard let current = takes.first(where: { $0.id == take.id }) else { return }
            try store.setScriptCheck(current, to: result)
        } catch {
            guard takes.contains(where: { $0.id == take.id }) else { return }
            fail(error)
        }
        reloadTakes()
    }

    // MARK: One-off sounds

    /// Listens through the take for one-off sounds and saves what it finds,
    /// keeping earlier Keep/Remove choices for sounds found again.
    func findSounds(_ take: Take) async {
        guard !checkingSounds.contains(take.id) else { return }
        checkingSounds.insert(take.id)
        defer { checkingSounds.remove(take.id) }
        let url = store.url(for: take)
        do {
            var found = try await Task.detached(priority: .utility) {
                try SoundDetector.find(in: url, take: take)
            }.value
            guard let current = takes.first(where: { $0.id == take.id }) else { return }
            for index in found.indices {
                if let earlier = current.sounds?.first(where: { $0.kind == found[index].kind && abs($0.startSeconds - found[index].startSeconds) < 0.5 }) {
                    found[index].remove = earlier.remove
                    // One that moved is a change: the result is made again.
                    if abs(earlier.startSeconds - found[index].startSeconds) < 0.02,
                       abs(earlier.endSeconds - found[index].endSeconds) < 0.02 {
                        found[index].id = earlier.id
                    }
                }
            }
            setSounds(found, for: current)
        } catch {
            guard takes.contains(where: { $0.id == take.id }) else { return }
            fail(error)
        }
    }

    /// Before build 11, a breath was often marked on the word after it, and
    /// removing it damaged the word. Looks again, once, where any is marked.
    private func correctBreaths() async {
        let key = "breathsPlacedAgain"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        for take in takes where take.sounds?.contains(where: { $0.kind == "breath" }) == true {
            await findSounds(take)
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    func setSounds(_ sounds: [SoundEvent]?, for take: Take) {
        do {
            try store.setSounds(take, to: sounds)
        } catch {
            fail(error)
        }
        reloadTakes()
        if let current = takes.first(where: { $0.id == take.id }) { updateResult(for: current) }
    }

    /// Sets one sound to Remove (true) or Keep.
    func setRemove(_ remove: Bool, sound: SoundEvent, in take: Take) {
        let take = takes.first { $0.id == take.id } ?? take
        guard var sounds = take.sounds, let index = sounds.firstIndex(where: { $0.id == sound.id }) else { return }
        guard sounds[index].remove != remove else { return }
        sounds[index].remove = remove
        setSounds(sounds, for: take)
        registerUndo(remove ? "Remove Sound" : "Keep Sound", for: take) { $0.setRemove(!remove, sound: sound, in: $1) }
    }

    /// Plays one sound in the original take, with a little either side.
    func playSound(_ sound: SoundEvent, in take: Take) {
        do {
            let start = max(0, sound.startSeconds - 0.4)
            try player.toggle(id: sound.id, url: store.url(for: take), from: start, seconds: sound.endSeconds + 0.4 - start)
        } catch {
            fail(error)
        }
    }

    /// How each removed sound came out of the latest cleaning, by id.
    func soundOutcome(_ sound: SoundEvent, in take: Take) -> SoundRemoval.Outcome? {
        cleanedInfo[take.fileName]??.soundOutcomes?.first { $0.id == sound.id }
    }

    /// Removed sounds still heard in the cleaned copy.
    func stillAudible(in take: Take) -> [SoundEvent] {
        let ids = Set(cleanedInfo[take.fileName]??.stillAudible ?? [])
        guard !ids.isEmpty, !soundsChangedSinceCleaning(take) else { return [] }
        return (take.sounds ?? []).filter { ids.contains($0.id) }
    }

    /// The downloaded model a style needs, if any.
    func model(for style: CleanOptions.Style) -> DownloadedModel? {
        switch style {
        case .natural: nil
        case .clean: cleanModel
        }
    }

    /// The word check of a take's cleaned copy, if it has run.
    func wordCheck(for take: Take) -> WordCheck.Result? {
        cleanedInfo[take.fileName]??.wordCheck
    }

    /// Transcribes the take and its cleaned copy and saves the comparison
    /// with the cleaned copy's settings.
    func checkWords(_ take: Take) async {
        guard isCleaned(take), !checkingWords.contains(take.id) else { return }
        checkingWords.insert(take.id)
        defer { checkingWords.remove(take.id) }
        let cleaned = cleanedURL(for: take)
        let sidecar = cleanedURL(for: take, fileExtension: "json")
        let checked = cleanedInfo[take.fileName] ?? nil
        do {
            let total = try AVAudioFile(forReading: store.url(for: take)).length
            let region = asCleaned(take).region(totalFrames: Int(total))
            let rate = CleanRenderer.sampleRate
            let start = Double(region.start) / rate, end = Double(region.end) / rate
            // With the same words taken out as in the cleaned copy, so only
            // what cleaning did counts as a difference.
            let edited = try await renderEdited(asCleaned(take), extra: nil, to: Self.temporaryURL("duvet-word-check")) { _ in (start, end) }
            defer { try? FileManager.default.removeItem(at: edited.url) }
            let result = try await WordChecker.check(
                original: edited.url, startSeconds: 0, lengthSeconds: .infinity, cleaned: cleaned
            )
            // Copies cleaned before settings were saved have no sidecar to add to.
            if let data = try? Data(contentsOf: sidecar), var info = try? CleanedInfo.decode(data),
               info.options == checked?.options, info.trim == checked?.trim, info.cuts == checked?.cuts {
                info.wordCheck = result
                try info.encoded().write(to: sidecar, options: .atomic)
            }
        } catch {
            fail(error)
        }
        reloadTakes()
    }

    /// Opens the before/after comparison for a cleaned take.
    func openComparison(_ take: Take) {
        player.stop()
        comparing = take
    }

    /// Everything the comparison needs to load a take.
    func comparisonSource(for take: Take) -> ComparePlayer.Source {
        ComparePlayer.Source(
            original: store.url(for: take),
            take: asCleaned(take),
            cleaned: cleanedURL(for: take)
        )
    }

    /// The take with the trim its cleaned copy was made with.
    private func asCleaned(_ take: Take) -> Take {
        var cleaned = take
        cleaned.trim = (cleanedInfo[take.fileName] ?? nil)?.trim
        cleaned.cuts = (cleanedInfo[take.fileName] ?? nil)?.cuts
        return cleaned
    }

    func toggleCleanedPlayback(_ take: Take) {
        do {
            try player.toggle(id: take.cleanedPlaybackID, url: cleanedURL(for: take))
        } catch {
            fail(error)
        }
    }

    /// Shows the .m4a, the file to send, in Finder.
    func revealCleaned(_ take: Take) {
        let m4a = cleanedURL(for: take, fileExtension: "m4a")
        let file = FileManager.default.fileExists(atPath: m4a.path) ? m4a : cleanedURL(for: take)
        NSWorkspace.shared.activateFileViewerSelecting([file.resolvingSymlinksInPath()])
    }

    /// Every cleaned file of a take, in any style.
    private func cleanedFiles(forFileName fileName: String) -> [(url: URL, style: CleanOptions.Style)] {
        CleanOptions.Style.allCases.flatMap { style in
            ["wav", "m4a", "json"].map { (Self.cleanedURL(forFileName: fileName, style: style, in: cleanedFolder, fileExtension: $0), style) }
        }
        .filter { FileManager.default.fileExists(atPath: $0.0.path) }
        .map { (url: $0.0, style: $0.1) }
    }

    /// A take's cleaned files from the Studio style, which was taken out.
    /// They aren't shown, and go when the take is cleaned again or trashed.
    private func retiredStudioFiles(forFileName fileName: String) -> [URL] {
        let base = (fileName as NSString).deletingPathExtension + " (Studio)"
        return ["wav", "m4a", "json"].map { cleanedFolder.appendingPathComponent(base + "." + $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func url(for take: Take) -> URL {
        store.url(for: take)
    }

    /// Where the part kept for cleaning starts in the recording, in seconds:
    /// after the room tone and any trim. `trim` defaults to the take's own.
    private func keptStart(of take: Take, trim: TakeTrim?) -> Double {
        let earliest = Double(take.contentStartFrame) / CleanRenderer.sampleRate
        return max(earliest, trim?.startSeconds ?? 0)
    }

    /// Where the cleaned copy starts in the recording, in seconds.
    func cleanedStart(of take: Take) -> Double {
        keptStart(of: take, trim: (cleanedInfo[take.fileName] ?? nil)?.trim)
    }

    /// Converts between the cleaned copy's time and the recording's,
    /// across the cuts the copy was made with.
    func cleanedMap(for take: Take) -> Cuts.Map {
        Cuts.Map(origin: cleanedStart(of: take), cuts: ((cleanedInfo[take.fileName] ?? nil)?.cuts ?? []).map(\.seconds))
    }

    /// The playhead in seconds along the recording while any version of
    /// `take` plays (the recording, its cleaned copy or the mix preview).
    func playhead(for take: Take) -> Double? {
        if player.playingID == take.id || player.playingID == take.previewID { return player.position }
        if player.playingID == take.cleanedPlaybackID { return cleanedMap(for: take).take(fromEdited: player.position) }
        if [take.editedPreviewID, take.editedPlaybackID, take.removedPlaybackID].contains(player.playingID),
           let map = editedPreviewMap { return map.take(fromEdited: player.position) }
        return nil
    }

    /// How the edited preview's time maps back to the take's.
    @ObservationIgnored private var editedPreviewMap: Cuts.Map?

    /// How the time of whichever whole version is playing maps to the take's.
    private func playingMap(of take: Take) -> Cuts.Map? {
        switch player.playingID {
        case take.id: Cuts.Map(origin: 0, cuts: [])
        case take.cleanedPlaybackID: cleanedMap(for: take)
        case take.editedPlaybackID, take.removedPlaybackID: editedPreviewMap
        default: nil
        }
    }

    /// What Play plays of the selected recording, edits and all.
    enum Hearing: CaseIterable {
        /// The sound as it's set.
        case result
        /// The sound as it was recorded.
        case original
        /// Only what the sound settings take out, to check it's noise and not
        /// voice.
        case removed
    }

    /// Switches at the same place while playing.
    var hears = Hearing.result {
        didSet {
            guard hears != oldValue else { return }
            removedTask?.cancel()
            cancelRendering()
            guard let take = selectedTake, isPlaying(take) else { return }
            choseOriginal = false
            followTake(take, from: playingMap(of: take))
        }
    }

    /// Moves playback to the take as it stands now, at the same place.
    /// `oldMap` is how the version still playing maps to the take.
    private func followTake(_ take: Take, from oldMap: Cuts.Map?) {
        guard let oldMap, isPlaying(take), !(player.playingID == take.id && choseOriginal) else { return }
        cancelRendering()
        switch currentVersion(of: take) {
        case .cleaned:
            movePlayback(of: take, from: oldMap, to: take.cleanedPlaybackID, url: cleanedURL(for: take), map: cleanedMap(for: take))
        case .edited:
            withEditedCopy(of: take) { [self] edited in
                guard isPlaying(take) else { return }
                movePlayback(of: take, from: oldMap, to: take.editedPlaybackID, url: edited.url, map: edited.map)
            }
        case .original:
            movePlayback(of: take, from: oldMap, to: take.id, url: store.url(for: take), map: Cuts.Map(origin: 0, cuts: []))
        case .removed:
            playRemoved(take, from: oldMap)
        }
    }

    private func movePlayback(of take: Take, from oldMap: Cuts.Map, to id: UUID, url: URL, map: Cuts.Map) {
        do {
            // Trimmed off where it was playing: nothing left to go on from.
            guard keptRange(of: take).contains(oldMap.take(fromEdited: player.position)) else {
                if player.playingID != take.id { player.stop() }
                return
            }
            try player.swap(to: id, url: url) { map.edited(fromTake: oldMap.take(fromEdited: $0)) }
            if id == take.editedPlaybackID { editedPreviewMap = map }
        } catch {
            fail(error)
        }
    }

    // MARK: What's taken out

    @ObservationIgnored private var removedTask: Task<Void, Never>?

    func isPlayingRemoved(_ take: Take) -> Bool { player.playingID == take.removedPlaybackID }

    /// Plays only what the sound settings take out of the take, from
    /// `seconds` along it. With `oldMap`, how the version now playing maps to
    /// the take, it takes over from that one at the same place.
    private func playRemoved(_ take: Take, from oldMap: Cuts.Map? = nil, at seconds: Double? = nil) {
        removedTask?.cancel()
        removedTask = Task {
            do {
                let prepared = try await prepared(take)
                let options = appliedOptions(for: take)
                let url = Self.temporaryURL("duvet-removed")
                try await Task.detached(priority: .userInitiated) {
                    try WAVFile.write(CleanRenderer.removed(prepared, take: take, options: options), sampleRate: CleanRenderer.sampleRate, to: url)
                }.value
                defer { try? FileManager.default.removeItem(at: url) }
                guard !Task.isCancelled else { return }
                let map = Cuts.Map(origin: keptStart(of: take, trim: take.trim), cuts: (take.cuts ?? []).map(\.seconds))
                if let oldMap {
                    guard isPlaying(take) else { return }
                    try player.swap(to: take.removedPlaybackID, url: url) { map.edited(fromTake: oldMap.take(fromEdited: $0)) }
                } else {
                    try player.play(id: take.removedPlaybackID, url: url, from: seconds.map(map.edited(fromTake:)) ?? 0)
                }
                editedPreviewMap = map
            } catch {
                fail(error)
            }
        }
    }

    /// The waveform of what Play plays, for the big waveform; nil for the
    /// original, or while there's no result yet.
    func heardWaveform(of take: Take, hears: Hearing, over original: DetailedWaveform) async -> HeardWaveform? {
        guard hears != .original, isCleaned(take) else { return nil }
        let url = cleanedURL(for: take)
        guard let cleaned = await Task.detached(priority: .userInitiated, operation: { DetailedWaveform.read(url) }).value,
              !Task.isCancelled else { return nil }
        if hears == .result {
            let map = cleanedMap(for: take)
            return await Task.detached(priority: .userInitiated) { .result(cleaned, map: map, over: original) }.value
        }
        guard let prepared = try? await prepared(take), !Task.isCancelled else { return nil }
        let options = appliedOptions(for: take)
        let map = Cuts.Map(origin: keptStart(of: take, trim: take.trim), cuts: (take.cuts ?? []).map(\.seconds))
        return await Task.detached(priority: .userInitiated) {
            guard let samples = try? CleanRenderer.removed(prepared, take: take, options: options) else { return nil }
            return .noise(DetailedWaveform(samples: samples, sampleRate: CleanRenderer.sampleRate),
                          resultPeak: cleaned.peak, map: map, over: original)
        }.value
    }

    /// Sound written only to be played, left by a crash or a forced quit.
    private nonisolated static func clearTemporaryFiles() {
        let folder = FileManager.default.temporaryDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix("duvet-") && file.pathExtension == "wav" {
            // Another copy of the app may be playing a newer one.
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date.now.timeIntervalSince(changed) > 24 * 3600 { try? FileManager.default.removeItem(at: file) }
        }
    }

    private static func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString).wav")
    }

    /// Plays a moment either side of `range` as it will sound edited: with
    /// the take's cuts taken out, and `removing` too if it isn't cut yet.
    /// Plays again from the start, or stops if already playing.
    func previewEdited(_ take: Take, around range: ClosedRange<Double>, removing extra: ClosedRange<Double>? = nil) {
        let lead = take.hiddenLeadSeconds
        playEdited(take, id: take.editedPreviewID, extra: extra) { total in
            (max(lead, range.lowerBound - 1.5), min(total, range.upperBound + 1.5))
        }
    }

    /// Whether the whole take is playing as it will sound edited.
    func isPlayingEdited(_ take: Take) -> Bool { player.playingID == take.editedPlaybackID }

    /// Plays the whole take as edited: trimmed, with every cut taken out,
    /// before any cleaning. Stops if already playing.
    func toggleEditedPlayback(_ take: Take) {
        if isPlayingEdited(take) {
            player.stop()
            return
        }
        playEdited(take, from: nil)
    }

    /// Plays the whole edited take from `seconds` of the recording, or from
    /// its start.
    private func playEdited(_ take: Take, from seconds: Double?) {
        let before = player.changes
        withEditedCopy(of: take) { [self] edited in
            guard player.changes == before else { return }
            do {
                try player.play(id: take.editedPlaybackID, url: edited.url, from: seconds.map(edited.map.edited(fromTake:)) ?? 0)
                editedPreviewMap = edited.map
            } catch {
                fail(error)
            }
        }
    }

    private typealias EditedCopy = (url: URL, map: Cuts.Map)

    /// The edited take last rendered for playing, kept until it changes so
    /// moving along the waveform is instant.
    @ObservationIgnored private var editedCopy: (take: UUID, trim: TakeTrim?, cuts: [TakeCut]?, url: URL, map: Cuts.Map)?

    /// Making an edited copy to play: seconds, for a long recording.
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    /// The take waiting for its edited copy, to play it.
    @ObservationIgnored private var waitingToPlay: UUID?

    private func cancelRendering() {
        renderTask?.cancel()
        renderTask = nil
        waitingToPlay = nil
    }

    /// Calls `use` with the take as edited: at once if it's ready, otherwise
    /// when it is, unless something else is played or changed before then.
    private func withEditedCopy(of take: Take, _ use: @escaping (EditedCopy) -> Void) {
        cancelRendering()
        if let copy = editedCopy, copy.take == take.id, copy.trim == take.trim, copy.cuts == take.cuts,
           FileManager.default.fileExists(atPath: copy.url.path) {
            use((copy.url, copy.map))
            return
        }
        waitingToPlay = take.id
        let url = Self.temporaryURL("duvet-edited")
        let start = keptStart(of: take, trim: take.trim)
        renderTask = Task {
            do {
                let copy = try await renderEdited(take, extra: nil, to: url) { total in
                    (start, min(total, take.trim?.endSeconds ?? total))
                }
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                waitingToPlay = nil
                // A new file each time: the last one may still be playing.
                dropEditedCopy()
                editedCopy = (take.id, take.trim, take.cuts, copy.url, copy.map)
                use(copy)
            } catch {
                try? FileManager.default.removeItem(at: url)
                guard !Task.isCancelled else { return }
                waitingToPlay = nil
                fail(error)
            }
        }
    }

    private func dropEditedCopy() {
        if let editedCopy { try? FileManager.default.removeItem(at: editedCopy.url) }
        editedCopy = nil
    }

    // MARK: Playing a take

    /// What Play plays: the take as it stands now.
    enum Version {
        case cleaned, edited, original, removed
    }

    /// The cleaned copy while it still matches the edits, otherwise (or with
    /// Original chosen) the recording with the edits taken out. The switch
    /// between them is for the selected take.
    func currentVersion(of take: Take) -> Version {
        let hears = take.id == selectedTakeID ? hears : .result
        if hears == .removed, isCleaned(take) { return .removed }
        if hears != .original, isCleaned(take), !trimChangedSinceCleaning(take), !cutsChangedSinceCleaning(take) { return .cleaned }
        return take.trim != nil || !(take.cuts ?? []).isEmpty ? .edited : .original
    }

    /// True while any whole version of `take` is playing or paused.
    func isPlaying(_ take: Take) -> Bool {
        [take.id, take.cleanedPlaybackID, take.editedPlaybackID, take.removedPlaybackID].contains(player.playingID)
    }

    /// Plays the take as it stands, or stops it.
    func toggleCurrentPlayback(_ take: Take) {
        // Pressed again before it started: never mind.
        if waitingToPlay == take.id {
            cancelRendering()
            if !isPlaying(take) { return }
        }
        if isPlaying(take) {
            player.stop()
            return
        }
        switch currentVersion(of: take) {
        case .cleaned: toggleCleanedPlayback(take)
        case .edited: toggleEditedPlayback(take)
        case .original:
            togglePlayback(take)
            choseOriginal = false
        case .removed: playRemoved(take)
        }
    }

    /// The part of the recording the take keeps.
    private func keptRange(of take: Take) -> ClosedRange<Double> {
        let start = keptStart(of: take, trim: take.trim)
        return start...max(start, take.trim?.endSeconds ?? .infinity)
    }

    private func playEdited(_ take: Take, id: UUID, extra: ClosedRange<Double>?,
                            span: @escaping @Sendable (_ total: Double) -> (Double, Double)) {
        if player.playingID == id {
            player.stop()
            return
        }
        cancelRendering()
        let before = player.changes
        let url = Self.temporaryURL("duvet-edited-preview")
        renderTask = Task {
            // Playing keeps the file open, so it can go once that has begun.
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let edited = try await renderEdited(take, extra: extra, to: url, span: span)
                guard !Task.isCancelled, player.changes == before else { return }
                try player.toggle(id: id, url: edited.url)
                editedPreviewMap = edited.map
            } catch {
                guard !Task.isCancelled else { return }
                fail(error)
            }
        }
    }

    /// Writes part of the recording with the take's cuts, and `extra`, taken out.
    private func renderEdited(_ take: Take, extra: ClosedRange<Double>?, to url: URL,
                              span: @escaping @Sendable (_ total: Double) -> (Double, Double)) async throws -> (url: URL, map: Cuts.Map) {
        let source = store.url(for: take)
        return try await Task.detached(priority: .userInitiated) {
            try Self.renderEdited(take, source: source, extra: extra, to: url, span: span)
        }.value
    }

    private nonisolated static func renderEdited(_ take: Take, source: URL, extra: ClosedRange<Double>?, to url: URL,
                                                 span: (_ total: Double) -> (Double, Double)) throws -> (url: URL, map: Cuts.Map) {
        let rate = CleanRenderer.sampleRate
        let samples = try CleanRenderer.readMono(source)
        let total = Double(samples.count) / rate
        let (from, to) = span(total)
        let lower = min(Int(from * rate), samples.count), upper = min(max(lower, Int(to * rate)), samples.count)
        let cuts = ((take.cuts ?? []).map(\.seconds) + (extra.map { [$0] } ?? []))
            .filter { $0.upperBound > from && $0.lowerBound < to }
            .map { max($0.lowerBound, from)...min($0.upperBound, to) }
        let ranges = cuts.map { Int(($0.lowerBound - from) * rate)..<Int(($0.upperBound - from) * rate) }
        let edited = Cuts.apply(Array(samples[lower..<upper]), removing: ranges, sampleRate: rate)
        try WAVFile.write(edited, sampleRate: rate, to: url)
        return (url, Cuts.Map(origin: from, cuts: cuts))
    }

    /// Puts `new` in place of the cut `old`, e.g. after its edges are dragged.
    func replaceCut(_ old: TakeCut, with new: TakeCut, for take: Take) {
        let others = (take.cuts ?? []).filter { $0 != old }
        setCuts(others + [new], for: take)
    }

    /// Plays a suggested cut with a moment either side, from the recording.
    func previewCut(_ take: Take, start: Double, end: Double) {
        do {
            let from = max(take.hiddenLeadSeconds, start - 1.2)
            try player.toggle(id: take.previewID, url: store.url(for: take), from: from, seconds: end + 1.2 - from)
        } catch {
            fail(error)
        }
    }

    /// Space bar: pauses or resumes the selected take, or starts it as it
    /// stands now.
    /// Returns whether there was anything to play or pause.
    @discardableResult
    func togglePlayPause() -> Bool {
        guard let take = selectedTake, !isTakeInProgress else { return false }
        if isPlaying(take) {
            if player.isPaused { player.resume() } else { player.pause() }
            return true
        }
        toggleCurrentPlayback(take)
        return true
    }

    /// Set while the recording plays because it was asked for, so clicking
    /// along the waveform stays with it.
    @ObservationIgnored private var choseOriginal = false

    /// Plays `take` from `seconds` along the recording, as it stands now.
    /// Parts trimmed off, and `original`, play from the recording itself.
    func play(_ take: Take, at seconds: Double, original: Bool = false) {
        do {
            let staysOriginal = original || (player.playingID == take.id && choseOriginal)
            let version = staysOriginal || !keptRange(of: take).contains(seconds) ? .original : currentVersion(of: take)
            switch version {
            case .cleaned:
                try player.play(id: take.cleanedPlaybackID, url: cleanedURL(for: take), from: cleanedMap(for: take).edited(fromTake: seconds))
            case .edited:
                playEdited(take, from: seconds)
            case .original:
                try player.play(id: take.id, url: store.url(for: take), from: seconds)
                choseOriginal = staysOriginal
            case .removed:
                if isPlayingRemoved(take), let map = editedPreviewMap {
                    try player.play(id: take.removedPlaybackID, url: store.url(for: take), from: map.edited(fromTake: seconds))
                } else {
                    playRemoved(take, at: seconds)
                }
            }
        } catch {
            fail(error)
        }
    }

    /// Plays or stops the recording itself, edits and all.
    func togglePlayback(_ take: Take) {
        do {
            // From the voice: the room tone before it is kept out of sight.
            try player.toggle(id: take.id, url: store.url(for: take), startingAt: take.hiddenLeadSeconds)
            choseOriginal = true
        } catch {
            fail(error)
        }
    }

    func rename(_ take: Take, to name: String) {
        do {
            try renameFiles(of: take, to: name)
        } catch TakeStore.StoreError.invalidName {
            errorMessage = "A recording needs a name."
        } catch {
            fail(error)
        }
        reloadTakes()
    }

    @discardableResult
    func renameFiles(of take: Take, to name: String) throws -> Take {
        if isPlaying(take) { player.stop() }
        let cleaned = cleanedFiles(forFileName: take.fileName)
        let renamed = try store.rename(take, to: name)
        if let pending = pendingOptions.removeValue(forKey: take.fileName) {
            pendingOptions[renamed.fileName] = pending
        }
        // Cleaned copies follow the take's new name.
        for file in cleaned {
            let target = Self.cleanedURL(forFileName: renamed.fileName, style: file.style, in: cleanedFolder, fileExtension: file.url.pathExtension)
            try? FileManager.default.moveItem(at: file.url, to: target)
        }
        return renamed
    }

    /// The person deleting a recording: with sync on, on every device.
    func deleteTake(_ take: Take) {
        do {
            try trash(take, title: "Moved \u{201C}\(take.name)\u{201D} to the Trash", detail: nil)
            sync?.deleted(take.id)
        } catch {
            fail(error)
        }
    }

    func trash(_ take: Take, title: String, detail: String?) throws {
        if isPlaying(take) { player.stop() }
        // Where each file went, so Undo can put it back.
        var moved: [(from: URL, to: URL)] = []
        func trash(_ url: URL) throws {
            var result: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &result)
            if let result { moved.append((url, result as URL)) }
        }
        do {
            let cleaned = cleanedFiles(forFileName: take.fileName).map(\.url) + retiredStudioFiles(forFileName: take.fileName)
            try store.delete(take) { url in try trash(url) }
            for url in cleaned { try? trash(url) }
            forgetUndo(for: take)
        } catch {
            reloadTakes()
            throw error
        }
        // Nothing of what was said stays behind outside the Trash.
        preparedTakes.removeAll { $0.id == take.id }
        if editedCopy?.take == take.id { dropEditedCopy() }
        TranscriptStore.forget(take.id)
        VoiceSplitter.forget(take.id)
        reloadTakes()
        notice = Notice(
            title: title,
            detail: detail,
            kind: .info,
            actionTitle: "Undo",
            action: { [weak self] in self?.putBack(take, files: moved) }
        )
    }

    private func putBack(_ take: Take, files: [(from: URL, to: URL)]) {
        do {
            for file in files where !FileManager.default.fileExists(atPath: file.from.path) {
                try FileManager.default.moveItem(at: file.to, to: file.from)
            }
            try store.restore(take)
        } catch {
            notice = Notice(title: "Couldn't put \u{201C}\(take.name)\u{201D} back",
                            detail: "It's still in the Trash in Finder.")
        }
        reloadTakes()
        selectedTakeID = take.id
    }

    /// Every finished recording, straight from the folder.
    func syncedTakes() throws -> [Take] {
        let inProgress = pending?.url
        return try store.list(recording: inProgress).filter { $0.fileName != inProgress?.lastPathComponent && ($0.duration ?? 0) > 0 }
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
        cancelRendering()
        dropEditedCopy()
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
            throw SelfTestError(errorDescription: reason ?? "The recording did not start.")
        }
        try? await Task.sleep(for: .seconds(seconds))
        stopTake()

        if let errorMessage { throw SelfTestError(errorDescription: errorMessage) }
        guard takes.contains(where: { $0.fileName == url.lastPathComponent }) else {
            throw SelfTestError(errorDescription: "The recording was not saved.")
        }
        return url.resolvingSymlinksInPath()
    }

    private func fail(_ error: Error) {
        notice = Notice(title: "Something went wrong", detail: error.localizedDescription)
    }
}

extension Take {
    /// A second id for playing the cleaned copy, so the player can tell it
    /// apart from the take itself.
    /// An id for previewing part of the recording, so the playhead follows it.
    var previewID: UUID {
        var bytes = id.uuid
        bytes.14 ^= 0xFF
        return UUID(uuid: bytes)
    }

    /// An id for previewing part of the take as it will sound edited.
    var editedPreviewID: UUID {
        var bytes = id.uuid
        bytes.13 ^= 0xFF
        return UUID(uuid: bytes)
    }

    /// An id for playing the whole take as edited.
    var editedPlaybackID: UUID {
        var bytes = id.uuid
        bytes.12 ^= 0xFF
        return UUID(uuid: bytes)
    }

    /// An id for playing only what the sound settings take out.
    var removedPlaybackID: UUID {
        var bytes = id.uuid
        bytes.11 ^= 0xFF
        return UUID(uuid: bytes)
    }

    var cleanedPlaybackID: UUID {
        var bytes = id.uuid
        bytes.15 ^= 0xFF
        return UUID(uuid: bytes)
    }
}
