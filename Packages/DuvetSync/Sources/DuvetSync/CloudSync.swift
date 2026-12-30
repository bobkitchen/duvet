import CloudKit
import DuvetCore
import Foundation
import Observation
import os

/// The app's side of syncing: where its recordings and script are, and how to
/// change them. The Mac app and the iPhone app each have one.
@MainActor
public protocol SyncHost: AnyObject {
    /// Every finished recording on this device. Throw if the list can't be
    /// read, rather than give a short one.
    func syncedTakes() throws -> [Take]
    func audioURL(for take: Take) -> URL
    /// The sound settings, if any were chosen for it here.
    func soundOptions(for take: Take) -> CleanOptions?
    /// Changed on another device.
    func update(_ take: Take, from recording: SyncedRecording) throws
    /// Recorded on another device. Moves `audio` in with the others.
    func add(_ recording: SyncedRecording, movingAudioFrom audio: URL) throws
    /// Deleted on another device. It must go to the Trash, not be erased.
    func moveToTrash(_ take: Take) throws

    var syncedScript: SyncedScript { get }
    /// Shows `script`. If it was changed in two places, `other` is the
    /// version that would otherwise be lost.
    func use(_ script: SyncedScript, insteadOf other: SyncedScript?)
}

/// Keeps recordings and the script the same on every device signed in to the
/// same iCloud account, through its private database.
@MainActor
@Observable
public final class CloudSync {
    public struct Setup: Sendable {
        public var containerID: String
        /// Where to keep notes on what's been synced. One for each CloudKit
        /// environment: development and TestFlight copies see different data.
        public var folder: URL
        /// Whether to bring every recording's audio here, or leave it in
        /// iCloud until `downloadAudio` asks for it.
        public var bringsAudio: Bool

        public init(containerID: String, folder: URL, bringsAudio: Bool) {
            self.containerID = containerID
            self.folder = folder
            self.bringsAudio = bringsAudio
        }
    }

    public enum Status: Sendable, Equatable {
        case off
        case starting
        case working
        case upToDate(Date)
        /// Will carry on by itself, or once the person has done as it says.
        case waiting(String)
        /// Stopped, and won't start again unless asked.
        case stopped(String)
    }

    public private(set) var status: Status = .off
    /// In iCloud and not on this device.
    public private(set) var elsewhere: [SyncedRecording] = []
    /// Recordings with audio still to send.
    public private(set) var sendingCount = 0

    /// Called when syncing stops for good, so the switch can show it.
    @ObservationIgnored public var onStopped: (() -> Void)?

    @ObservationIgnored private weak var host: (any SyncHost)?
    @ObservationIgnored private let setup: Setup
    @ObservationIgnored private var container: CKContainer?
    @ObservationIgnored private var engine: CKSyncEngine?
    @ObservationIgnored private var ledger = SyncLedger()
    @ObservationIgnored private var accountObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var isOn = false
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var noticing: Task<Void, Never>?
    @ObservationIgnored private var catchingUp: Task<Void, Never>?
    @ObservationIgnored private var syncing: Task<Void, Never>?
    /// What the next round has to do.
    @ObservationIgnored private var wantsFetch = false
    @ObservationIgnored private var wantsSend = false
    @ObservationIgnored private var retrying: Task<Void, Never>?
    @ObservationIgnored private var failuresInARow = 0
    /// Whether iCloud has been asked, since starting, what's new.
    @ObservationIgnored private var hasFetched = false
    @ObservationIgnored private var uploading: Task<Void, Never>?
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var lastChecked = Date.distantPast
    @ObservationIgnored private var assembling: Set<UUID> = []
    @ObservationIgnored private var problem: String?

    private static let log = Logger(subsystem: "com.bobkitchen.duvet", category: "sync")

    public init(setup: Setup, host: any SyncHost) {
        self.setup = setup
        self.host = host
    }

    // MARK: On and off

    /// Starts syncing. `afresh` forgets what was synced before, for when the
    /// person turns it on again after it stopped.
    public func turnOn(afresh: Bool = false) {
        guard !isOn else { return }
        isOn = true
        if accountObserver == nil {
            accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.restart() }
            }
        }
        if afresh { forgetEverything() } else { load() }
        restart()
    }

    /// Stops syncing. Leaves everything where it is, here and in iCloud.
    public func turnOff() {
        isOn = false
        stopEngine()
        status = .off
    }

    /// Stops for a reason the person should know, until they turn it on again.
    private func stop(_ reason: String) {
        isOn = false
        stopEngine()
        status = .stopped(reason)
        onStopped?()
    }

    private func stopEngine() {
        starting?.cancel()
        noticing?.cancel()
        catchingUp?.cancel()
        catchingUp = nil
        syncing?.cancel()
        syncing = nil
        uploading?.cancel()
        uploading = nil
        checking?.cancel()
        retrying?.cancel()
        (wantsFetch, wantsSend, failuresInARow) = (false, false, 0)
        hasFetched = false
        let old = engine
        engine = nil
        if let old { Task { await old.cancelOperations() } }
    }

    private func restart() {
        guard isOn else { return }
        stopEngine()
        status = .starting
        starting = Task { await start() }
    }

    private func start() async {
        let container = container ?? CKContainer(identifier: setup.containerID)
        self.container = container
        do {
            let account = try await container.accountStatus()
            guard !Task.isCancelled else { return }
            switch account {
            case .available: break
            case .noAccount:
                status = .waiting("Sign in to iCloud in System Settings to sync.")
                return
            case .restricted:
                status = .waiting("iCloud isn't allowed on this device.")
                return
            default:
                status = .waiting("Can't reach iCloud at the moment.")
                retryLater()
                return
            }
            let user = try await container.userRecordID().recordName
            guard !Task.isCancelled else { return }
            if let known = ledger.account, known != user {
                stop("This device is signed in to a different iCloud account. Turn syncing on again to use it.")
                return
            }
            ledger.account = user
            guard save() else { return }
        } catch {
            guard !Task.isCancelled else { return }
            Self.record(error)
            status = .waiting(Self.explain(error) ?? "Can't reach iCloud at the moment.")
            retryLater()
            return
        }

        // Not left to sync by itself: it then waits for a push before asking
        // iCloud anything, even when told to.
        var configuration = CKSyncEngine.Configuration(database: container.privateCloudDatabase, stateSerialization: loadState(), delegate: self)
        configuration.automaticallySync = false
        let engine = CKSyncEngine(configuration)
        self.engine = engine
        if configuration.stateSerialization == nil { saveZones(engine) }
        checking = Task { [weak self] in
            await Self.subscribe(container.privateCloudDatabase)
            // Push should say when something changes. This is for when it doesn't.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled else { return }
                self?.syncNow()
            }
        }
        syncNow()
    }

    /// Asks iCloud to say, silently, when another device changes something.
    /// The app passes that on by calling `syncNow`.
    private static func subscribe(_ database: CKDatabase) async {
        let subscription = CKDatabaseSubscription(subscriptionID: "duvet-changes")
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        do { _ = try await database.save(subscription) } catch { record(error) }
    }

    private func retryLater() {
        starting = Task {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            await start()
        }
    }

    private func saveZones(_ engine: CKSyncEngine) {
        engine.state.add(pendingDatabaseChanges: Records.zones.map { .saveZone(CKRecordZone(zoneID: $0)) })
    }

    /// Asks iCloud what's new, and sends what has changed here. Call it when a
    /// push arrives, too.
    public func syncNow() {
        guard isOn else { return }
        guard engine != nil else {
            if case .starting = status { return }
            return restart()
        }
        lastChecked = .now
        (wantsFetch, wantsSend) = (true, true)
        run()
    }

    /// One round at a time: overlapping sends would hold each other up. What
    /// is asked for meanwhile gets a round of its own.
    private func run() {
        guard syncing == nil, let engine else { return }
        retrying?.cancel()
        // Detached, as this may be asked for while the engine is telling us
        // something. A plain task would count as part of that, and the engine
        // ends the app if it's called from there.
        syncing = Task.detached { [weak self] in await self?.rounds(engine) }
        updateStatus()
    }

    private func rounds(_ engine: CKSyncEngine) async {
        var failure: (any Error)?
        while wantsFetch || wantsSend, failure == nil {
            do {
                if wantsFetch {
                    wantsFetch = false
                    try await engine.fetchChanges()
                    guard self.engine === engine else { return }
                    hasFetched = true
                    catchUp()
                }
                if wantsSend {
                    wantsSend = false
                    await noticeChanges()
                    guard self.engine === engine else { return }
                    try await engine.sendChanges()
                }
            } catch let error as CKError where error.code == .partialFailure {
                // `handleSent` has dealt with each record by now.
            } catch { failure = error }
            guard !Task.isCancelled, self.engine === engine else { return }
        }
        syncing = nil
        if let failure {
            note(failure)
            failuresInARow += 1
            retry(after: (failure as? CKError)?.retryAfterSeconds ?? 0)
        } else {
            failuresInARow = 0
        }
        updateStatus()
    }

    /// Ever longer between tries, up to five minutes.
    private func retry(after seconds: Double) {
        let wait = max(seconds, min(300, 5 * pow(2, Double(min(failuresInARow, 7) - 1))))
        retrying = Task {
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            syncNow()
        }
    }

    /// Call when the app comes to the front.
    public func becameActive() {
        if isOn, lastChecked.timeIntervalSinceNow < -30 { syncNow() }
    }

    // MARK: Changes made here

    /// Call after anything here may have changed. Cheap to call often: it
    /// waits for a pause, then works out for itself what's different.
    public func localChanged() {
        // First what iCloud has: this may have been sent by another device.
        guard engine != nil, hasFetched else { return }
        noticing?.cancel()
        noticing = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            wantsSend = true
            run()
        }
    }

    /// Call when a recording is deleted in the app: the only thing that
    /// deletes it everywhere. Works while syncing is waiting, too.
    public func deleted(_ id: UUID) {
        // While off too, or it would come back when syncing is turned on.
        if !isOn {
            guard FileManager.default.fileExists(atPath: ledgerURL.path) else { return }
            load()
        }
        ledger.delete(id)
        save()
        try? FileManager.default.removeItem(at: incoming(id))
        guard let engine else { return }
        queueDeletions(engine)
        localChanged()
    }

    private func queueDeletions(_ engine: CKSyncEngine) {
        let items = ledger.toDelete()
        guard !items.isEmpty else { return }
        engine.state.remove(pendingRecordZoneChanges: items.filter { !$0.isAudio }.map { .saveRecord(Records.id($0)) })
        engine.state.add(pendingRecordZoneChanges: items.map { .deleteRecord(Records.id($0)) })
    }

    private func noticeChanges() async {
        guard let host, let takes = try? host.syncedTakes() else { return }
        // Undo after deleting.
        for take in takes where ledger.deleted[take.id] != nil {
            let items = ledger.toDelete().filter { $0.recordingID == take.id }
            ledger.putBack(take.id)
            engine?.state.remove(pendingRecordZoneChanges: items.map { .deleteRecord(Records.id($0)) })
        }
        for take in ledger.unmeasured(in: takes) {
            let url = host.audioURL(for: take)
            let audio = await Task.detached(priority: .utility) { () -> SyncedAudio? in
                // Not while something is still writing it.
                let before = Self.stamp(url)
                guard let audio = try? SyncedAudio(of: url), Self.stamp(url) == before else { return nil }
                return audio
            }.value
            guard !Task.isCancelled, engine != nil else { return }
            if let audio { ledger.add(take.id, audio: audio) }
        }
        guard save(), let engine else { return }
        let local = localRecordings()
        let items = ledger.toSave(local: Array(local.values), script: host.syncedScript)
        engine.state.add(pendingRecordZoneChanges: items.filter { !$0.isAudio }.map { .saveRecord(Records.id($0)) })
        queueDeletions(engine)
        uploadAudio()
    }

    private nonisolated static func stamp(_ url: URL) -> [String] {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return ["\(attributes?[.size] ?? 0)", "\(attributes?[.modificationDate] ?? 0)"]
    }

    /// This device's recordings that iCloud knows of, or is about to.
    private func localRecordings() -> [UUID: SyncedRecording] {
        guard let host, let takes = try? host.syncedTakes() else { return [:] }
        var result: [UUID: SyncedRecording] = [:]
        for take in takes {
            guard let audio = ledger.entries[take.id]?.audio else { continue }
            result[take.id] = SyncedRecording(take, options: host.soundOptions(for: take), audio: audio)
        }
        return result
    }

    private func localRecording(_ id: UUID, audio: SyncedAudio) -> (take: Take, recording: SyncedRecording)? {
        guard let host, let take = try? host.syncedTakes().first(where: { $0.id == id }) else { return nil }
        return (take, SyncedRecording(take, options: host.soundOptions(for: take), audio: audio))
    }

    // MARK: Changes made elsewhere

    func receive(_ records: [CKRecord]) {
        // Details first, so audio has something to belong to.
        for record in records where record.recordID.zoneID == Records.library { received(record) }
        for record in records where record.recordID.zoneID == Records.audio { received(record) }
    }

    // For the checks.
    var isAssembling: Bool { !assembling.isEmpty }
    var unsentItems: [SyncItem] { ledger.toSave(local: Array(localRecordings().values), script: host?.syncedScript) }

    private func received(_ record: CKRecord) {
        guard let item = SyncItem(name: record.recordID.recordName) else { return }
        switch item {
        case .recording(let id): receivedRecording(id, record)
        case .script: receivedScript(record)
        case .audio(let id, let piece):
            if let file = (record["data"] as? CKAsset)?.fileURL { receivedAudio(id, piece: piece, file: file) }
        }
    }

    private func receivedRecording(_ id: UUID, _ record: CKRecord) {
        guard let host else { return }
        guard let remote = try? Records.recording(from: record) else {
            Self.log.error("A recording in iCloud can't be read by this version")
            ledger.stale.insert(id)
            problem = "Some recordings were changed by a newer Duvet. Update this one to see the changes."
            return
        }
        let local = localRecording(id, audio: ledger.entries[id]?.audio ?? remote.audio)
        let before = ledger
        do {
            switch ledger.received(remote, systemFields: Records.systemFields(of: record), local: local?.recording) {
            case .nothing: break
            case .update(let merged): if let local { try host.update(local.take, from: merged) }
            case .new: assembleIfComplete(id)
            }
            ledger.stale.remove(id)
        } catch {
            // Go back to what was agreed before, or this device's old
            // version would look like a new change and be sent.
            ledger = before
            ledger.stale.insert(id)
            note(error)
        }
    }

    private func receivedScript(_ record: CKRecord) {
        guard let host else { return }
        guard let remote = try? Records.script(from: record) else { return }
        switch ledger.received(remote, systemFields: Records.systemFields(of: record), local: host.syncedScript) {
        case .nothing: break
        case .use(let script): host.use(script, insteadOf: nil)
        case .conflict(let script, let other): host.use(script, insteadOf: other)
        }
    }

    func receiveDeletion(of recordID: CKRecord.ID) {
        // Pieces go with their recording, which has a deletion of its own.
        guard case .recording(let id)? = SyncItem(name: recordID.recordName), let host else { return }
        let local = ledger.entries[id].flatMap { localRecording(id, audio: $0.audio) }
        guard ledger.receivedDeletion(id, local: local?.recording) else {
            try? FileManager.default.removeItem(at: incoming(id))
            return
        }
        if let local {
            do { try host.moveToTrash(local.take) } catch { note(error) }
        }
    }

    // MARK: Audio

    private func incoming(_ id: UUID) -> URL {
        setup.folder.appendingPathComponent("Incoming/\(id.uuidString)", isDirectory: true)
    }

    private func receivedAudio(_ id: UUID, piece: Int, file: URL) {
        guard ledger.deleted[id] == nil else { return }
        if let host, let takes = try? host.syncedTakes(), takes.contains(where: { $0.id == id }) { return }
        let folder = incoming(id), target = folder.appendingPathComponent("\(piece)")
        do {
            // CloudKit's own copy goes away once this event is over.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: file, to: target)
        } catch {
            return note(error)
        }
        assembleIfComplete(id)
    }

    /// Puts a recording together once its details and every piece are here.
    private func assembleIfComplete(_ id: UUID) {
        let folder = incoming(id)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        ledger.setPiecesHere(id, Set(names.compactMap(Int.init)))
        guard let entry = ledger.entries[id], entry.base != nil, entry.hasAllPieces, assembling.insert(id).inserted else { return }
        Task {
            defer { assembling.remove(id) }
            let joined = folder.appendingPathComponent("joined.wav"), audio = entry.audio
            do {
                try await Task.detached(priority: .utility) {
                    try audio.join({ folder.appendingPathComponent("\($0)") }, to: joined)
                }.value
                // It may have been renamed or deleted meanwhile.
                guard let recording = ledger.entries[id]?.base, let host else { return }
                if try !host.syncedTakes().contains(where: { $0.id == id }) {
                    try host.add(recording, movingAudioFrom: joined)
                }
                try? FileManager.default.removeItem(at: folder)
            } catch SyncedAudio.FileError.damaged {
                Self.log.error("A download didn't match its recording; it will be fetched again")
                try? FileManager.default.removeItem(at: folder)
            } catch {
                note(error)
            }
            ledger.clearPieces(id)
            save()
            updateStatus()
        }
    }

    /// Pieces sent or fetched at the same time.
    private static let atOnce = 4

    /// Audio goes by its own way: the engine sends at the system's leisure,
    /// one batch after another, which took two minutes for a minute of sound.
    private static func quickly<T: Sendable>(_ database: CKDatabase, _ body: @Sendable (CKDatabase) async throws -> T) async throws -> T {
        let configuration = CKOperation.Configuration()
        configuration.qualityOfService = .userInitiated
        configuration.timeoutIntervalForResource = 600
        return try await database.configuredWith(configuration: configuration, body: body)
    }

    private func uploadAudio() {
        guard uploading == nil, hasFetched, let database = container?.privateCloudDatabase else { return }
        guard !audioToSend().isEmpty else { return }
        uploading = Task {
            var failures = 0
            while !Task.isCancelled {
                let items = audioToSend().prefix(Self.atOnce)
                guard !items.isEmpty else { break }
                let error = await withTaskGroup(of: (any Error)?.self) { group in
                    for item in items { group.addTask { await self.upload(item, to: database) } }
                    var first: (any Error)?
                    for await error in group { first = first ?? error }
                    return first
                }
                guard !Task.isCancelled else { return }
                save()
                updateStatus()
                guard let error else { failures = 0; continue }
                failures += 1
                note(error)
                if (error as? CKError)?.code == .zoneNotFound, let engine { saveZones(engine) }
                // Ever longer between tries, up to five minutes.
                let wait = (error as? CKError)?.retryAfterSeconds ?? 0
                try? await Task.sleep(for: .seconds(max(wait, min(300, 5 * pow(2, Double(min(failures, 7) - 1))))))
            }
            guard !Task.isCancelled else { return }
            uploading = nil
            save()
            localChanged()  // Now the details can go.
            updateStatus()
        }
    }

    private func audioToSend() -> [(id: UUID, piece: Int)] {
        ledger.toSave(local: Array(localRecordings().values), script: nil).compactMap { item in
            if case .audio(let id, let piece) = item { (id, piece) } else { nil }
        }
    }

    /// Returns what went wrong, if anything did.
    private func upload(_ item: (id: UUID, piece: Int), to database: CKDatabase) async -> (any Error)? {
        let (id, piece) = item
        guard let audio = ledger.entries[id]?.audio, let host, let take = localRecording(id, audio: audio)?.take else { return nil }
        let source = host.audioURL(for: take), target = outgoing(id, piece)
        defer { try? FileManager.default.removeItem(at: target) }
        do {
            try await Task.detached(priority: .utility) {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try audio.writePiece(piece, of: source, to: target)
            }.value
            try await Self.quickly(database) { database in
                // The same piece is always the same, so sending it twice is safe.
                let result = try await database.modifyRecords(saving: [Records.audioPiece(id, piece, file: target)], deleting: [], savePolicy: .allKeys)
                for (_, saved) in result.saveResults { _ = try saved.get() }
            }
            if ledger.entries[id] != nil {
                ledger.sentAudio(id, piece: piece)
            } else {
                // Deleted while this was on its way.
                engine?.state.add(pendingRecordZoneChanges: [.deleteRecord(Records.id(.audio(id, piece: piece)))])
            }
            #if DEBUG
            Self.trace("\(setup.folder.deletingLastPathComponent().lastPathComponent) sent piece \(piece)")
            #endif
            return nil
        } catch {
            return error
        }
    }

    /// Brings one recording's audio to a device that leaves it in iCloud.
    public func downloadAudio(_ id: UUID) async throws {
        guard let entry = ledger.entries[id], let database = container?.privateCloudDatabase else { return }
        try await downloadPieces(id, entry.audio, from: database)
    }

    private func downloadPieces(_ id: UUID, _ audio: SyncedAudio, from database: CKDatabase) async throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: incoming(id).path)) ?? []
        var wanted = audio.pieces.subtracting(names.compactMap(Int.init)).sorted()[...]
        while !wanted.isEmpty {
            try Task.checkCancellation()
            let now = wanted.prefix(Self.atOnce)
            wanted = wanted.dropFirst(Self.atOnce)
            try await withThrowingTaskGroup(of: CKRecord.self) { group in
                for piece in now {
                    group.addTask {
                        try await Self.quickly(database) { try await $0.record(for: Records.id(.audio(id, piece: piece))) }
                    }
                }
                for try await record in group { received(record) }
            }
        }
        assembleIfComplete(id)
    }

    /// Fetches what the engine doesn't: audio, whether new or gone from this
    /// device, and changes that couldn't be used at the time.
    private func catchUp() {
        guard catchingUp == nil, let database = container?.privateCloudDatabase, let host,
              let takes = try? host.syncedTakes() else { return }
        let missing = setup.bringsAudio
            ? ledger.notHere(local: Set(takes.map(\.id))).filter { !assembling.contains($0.id) } : []
        let stale = ledger.stale
        guard !missing.isEmpty || !stale.isEmpty else { return }
        catchingUp = Task {
            do {
                for id in stale {
                    do {
                        received(try await database.record(for: Records.id(.recording(id))))
                    } catch let error as CKError where error.code == .unknownItem {
                        ledger.stale.remove(id)
                    }
                }
                for recording in missing {
                    do {
                        try await downloadPieces(recording.id, recording.audio, from: database)
                    } catch let error as CKError where error.code == .unknownItem {
                        // Deleted since. The engine will hear of it.
                    }
                }
            } catch {
                if !Task.isCancelled { note(error) }
            }
            guard !Task.isCancelled else { return }
            catchingUp = nil
            save()
            updateStatus()
        }
    }

    // MARK: Status

    private func updateStatus() {
        guard isOn, let engine else { return }
        let here = Set(((try? host?.syncedTakes()) ?? []).map(\.id))
        elsewhere = ledger.notHere(local: here)
        let pending = engine.state.pendingRecordZoneChanges
        sendingCount = Set(audioToSend().map(\.id)).count
        if let problem {
            status = .waiting(problem)
        } else if !hasFetched || syncing != nil || uploading != nil || !pending.isEmpty || !assembling.isEmpty || catchingUp != nil {
            status = .working
        } else {
            status = .upToDate(.now)
        }
    }

    private func note(_ error: any Error) {
        Self.record(error)
        if let text = Self.explain(error) { problem = text }
        updateStatus()
    }

    /// The kind of error can be read in a log; the rest may name recordings.
    private static func record(_ error: any Error) {
        let kind = error as NSError
        log.error("\(kind.domain, privacy: .public) \(kind.code, privacy: .public): \(String(describing: error), privacy: .private)")
        #if DEBUG
        trace("error: \(error)")
        #endif
    }

    #if DEBUG
    /// For Duvet Sync Check: every step, as it happens.
    private static func trace(_ text: String) {
        if ProcessInfo.processInfo.environment["DUVET_SYNC_VERBOSE"] != nil {
            print("\(Date.now.formatted(.dateTime.minute().second())) \(text)")
        }
    }
    #endif

    /// In words, if there's something to say. Nil for what sorts itself out.
    static func explain(_ error: any Error) -> String? {
        if let error = error as? CKError {
            switch error.code {
            case .quotaExceeded: return "Your iCloud storage is full."
            case .networkUnavailable, .networkFailure: return "Waiting for an internet connection."
            case .notAuthenticated: return "Sign in to iCloud in System Settings to sync."
            case .accountTemporarilyUnavailable: return "iCloud needs you to sign in again in System Settings."
            case .incompatibleVersion: return "Update Duvet to keep syncing."
            // A new container takes a while to be known everywhere.
            case .badContainer, .serverResponseLost, .serviceUnavailable: return "Can't reach iCloud at the moment."
            case .missingEntitlement, .permissionFailure: return "This copy of Duvet can't use iCloud."
            default: return nil
            }
        }
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace { return "There isn't enough space on this device." }
        return nil
    }

    // MARK: What's remembered

    private var ledgerURL: URL { setup.folder.appendingPathComponent("ledger.json") }
    private var stateURL: URL { setup.folder.appendingPathComponent("engine.json") }

    private func load() {
        do {
            ledger = try JSONDecoder().decode(SyncLedger.self, from: Data(contentsOf: ledgerURL))
        } catch {
            // Without it, start again: iCloud sends everything once more, and
            // it's compared with what is here.
            ledger = SyncLedger()
            try? FileManager.default.removeItem(at: stateURL)
        }
    }

    /// Returns false if it couldn't be saved, when nothing more should be sent.
    @discardableResult
    private func save() -> Bool {
        do {
            try FileManager.default.createDirectory(at: setup.folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(ledger).write(to: ledgerURL, options: .atomic)
            return true
        } catch {
            note(error)
            return false
        }
    }

    private func loadState() -> CKSyncEngine.State.Serialization? {
        (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
    }

    private func forgetEverything() {
        ledger.reset()
        try? FileManager.default.removeItem(at: ledgerURL)
        try? FileManager.default.removeItem(at: stateURL)
        try? FileManager.default.removeItem(at: setup.folder.appendingPathComponent("Incoming"))
        try? FileManager.default.removeItem(at: setup.folder.appendingPathComponent("Outgoing"))
    }
}

// MARK: - The engine's questions

extension CloudSync: CKSyncEngineDelegate {
    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // A late word from an engine already stopped.
        guard engine === syncEngine else { return }
        #if DEBUG
        let device = setup.folder.deletingLastPathComponent().lastPathComponent
        switch event {
        case .stateUpdate: break
        case .sentRecordZoneChanges(let sent):
            Self.trace("\(device) sent \(sent.savedRecords.map(\.recordID.recordName)) failed \(sent.failedRecordSaves.map { "\($0.record.recordID.recordName): \($0.error)" }) deleted \(sent.deletedRecordIDs.map(\.recordName))")
        case .fetchedRecordZoneChanges(let got):
            Self.trace("\(device) got \(got.modifications.map(\.record.recordID.recordName)) gone \(got.deletions.map(\.recordID.recordName))")
        case .sentDatabaseChanges(let sent): Self.trace("\(device) zones \(sent.savedZones.map(\.zoneID.zoneName)) failed \(sent.failedZoneSaves.map(\.error))")
        default: Self.trace("\(device) \(String(describing: event).prefix(60))")
        }
        #endif
        switch event {
        case .stateUpdate(let update):
            // What was received is saved before the note that it was.
            guard save() else { return }
            try? JSONEncoder().encode(update.stateSerialization).write(to: stateURL, options: .atomic)

        case .accountChange(let change):
            switch change.changeType {
            case .signIn: break  // `start` has checked who it is.
            case .signOut, .switchAccounts: restart()
            @unknown default: restart()
            }

        case .fetchedDatabaseChanges(let changes):
            for deletion in changes.deletions where Records.zones.contains(deletion.zoneID) {
                if deletion.reason == .encryptedDataReset {
                    // iCloud lost the keys, not the person their recordings.
                    let account = ledger.account
                    forgetEverything()
                    ledger.account = account
                    save()
                    restart()
                } else {
                    forgetEverything()
                    stop("Duvet's recordings were removed from iCloud. The ones on this device are safe. Turn syncing on to send them again.")
                }
                return
            }

        case .fetchedRecordZoneChanges(let changes):
            receive(changes.modifications.map(\.record))
            for deletion in changes.deletions { receiveDeletion(of: deletion.recordID) }
            save()
            localChanged()

        case .sentDatabaseChanges(let sent):
            if let failure = sent.failedZoneSaves.first { note(failure.error) }

        case .sentRecordZoneChanges(let sent): handleSent(sent, syncEngine)

        case .didFetchChanges: updateStatus()

        case .didSendChanges: updateStatus()

        case .willFetchChanges: problem = nil  // Said again if it's still so.
        case .willSendChanges, .willFetchRecordZoneChanges, .didFetchRecordZoneChanges: break
        @unknown default: break
        }
    }

    private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, _ engine: CKSyncEngine) {
        if !sent.savedRecords.isEmpty { problem = nil }
        for record in sent.savedRecords {
            switch SyncItem(name: record.recordID.recordName) {
            case .recording:
                if let recording = try? Records.recording(from: record) {
                    ledger.sent(recording, systemFields: Records.systemFields(of: record))
                }
            case .script:
                if let script = try? Records.script(from: record) {
                    ledger.sent(script, systemFields: Records.systemFields(of: record))
                }
            case .audio, nil: break
            }
        }
        var again: [SyncItem] = []
        for failure in sent.failedRecordSaves {
            guard let item = SyncItem(name: failure.record.recordID.recordName) else { continue }
            switch failure.error.code {
            case .serverRecordChanged:
                if let theirs = failure.error.serverRecord { received(theirs) }
            case .unknownItem:
                // Deleted elsewhere, but changed here since: keep it.
                if case .recording(let id) = item { ledger.forgetCloudCopy(of: id) }
                if case .script = item { ledger.sentDeletion(.script) }
            case .zoneNotFound, .userDeletedZone:
                saveZones(engine)
                again.append(item)
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .requestRateLimited,
                 .notAuthenticated, .operationCancelled, .batchRequestFailed:
                again.append(item)  // On the next round.
            default: note(failure.error)
            }
        }
        for id in sent.deletedRecordIDs {
            if let item = SyncItem(name: id.recordName) { ledger.sentDeletion(item) }
        }
        for (id, error) in sent.failedRecordDeletes {
            guard let item = SyncItem(name: id.recordName) else { continue }
            if error.code == .unknownItem || error.code == .zoneNotFound { ledger.sentDeletion(item) } else { note(error) }
        }
        save()
        if !again.isEmpty {
            engine.state.add(pendingRecordZoneChanges: again.map { .saveRecord(Records.id($0)) })
            failuresInARow += 1
            retry(after: sent.failedRecordSaves.compactMap(\.error.retryAfterSeconds).max() ?? 0)
        }
        // More may have changed here while that was on its way. Not after a
        // failure alone, which would ask again and again.
        if !sent.savedRecords.isEmpty || sent.failedRecordSaves.contains(where: { [.serverRecordChanged, .unknownItem].contains($0.error.code) }) {
            localChanged()
        }
        updateStatus()
    }

    public func nextFetchChangesOptions(_ context: CKSyncEngine.FetchChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.FetchChangesOptions {
        var options = context.options
        options.scope = .allExcluding([Records.audio])
        return options
    }

    private func outgoing(_ id: UUID, _ piece: Int) -> URL {
        setup.folder.appendingPathComponent("Outgoing/\(id.uuidString)-\(piece)")
    }

    public func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard engine === syncEngine else { return nil }
        let scope = context.options.scope
        while true {
            var next: [(CKSyncEngine.PendingRecordZoneChange, SyncItem)] = [], deletions: [CKRecord.ID] = []
            for change in syncEngine.state.pendingRecordZoneChanges where scope.contains(change) {
                switch change {
                case .deleteRecord(let id): deletions.append(id)
                case .saveRecord(let id):
                    if let item = SyncItem(name: id.recordName), !item.isAudio {
                        next.append((change, item))
                    } else {
                        syncEngine.state.remove(pendingRecordZoneChanges: [change])
                    }
                @unknown default: break
                }
            }
            if !deletions.isEmpty {
                return CKSyncEngine.RecordZoneChangeBatch(recordIDsToDelete: Array(deletions.prefix(200)))
            }
            guard !next.isEmpty else { return nil }
            var records: [CKRecord] = []
            for (change, item) in next.prefix(100) {
                if let record = record(for: item) {
                    records.append(record)
                } else {
                    // Gone, or already the same as what's there.
                    syncEngine.state.remove(pendingRecordZoneChanges: [change])
                }
            }
            if !records.isEmpty { return CKSyncEngine.RecordZoneChangeBatch(recordsToSave: records) }
        }
    }

    private func record(for item: SyncItem) -> CKRecord? {
        guard let host else { return nil }
        switch item {
        case .script:
            let script = host.syncedScript
            guard ledger.toSave(local: [], script: script).contains(.script) else { return nil }
            return Records.record(for: script, systemFields: ledger.scriptSystemFields)
        case .recording(let id):
            guard let entry = ledger.entries[id], let local = localRecording(id, audio: entry.audio)?.recording,
                  ledger.toSave(local: [local], script: nil).contains(item) else { return nil }
            return try? Records.record(for: ledger.outgoing(local), systemFields: entry.systemFields)
        case .audio: return nil
        }
    }
}

extension SyncItem {
    var isAudio: Bool { if case .audio = self { true } else { false } }

    var recordingID: UUID? {
        switch self {
        case .script: nil
        case .recording(let id), .audio(let id, _): id
        }
    }
}
