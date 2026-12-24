import AppKit
import Foundation
import MCP
import Network
import Observation
import DuvetCore

/// Lets assistants such as Claude read and control Duvet over MCP.
///
/// The app is the MCP server. It listens on a socket in the app group
/// container it shares with `duvet-mcp`, the relay an assistant launches;
/// each connection gets its own `Server`. Everything an assistant does goes
/// through the same model as the window, so the person sees it happen.
///
/// Changes reach assistants as they happen: resource-updated notifications on
/// `duvet://state`, `duvet://takes` and each take, and the `watch`
/// tool, which waits for the next change and says what it was.
@MainActor
@Observable
final class AssistantHub {
    struct Client: Identifiable, Equatable {
        let id: UUID
        var name: String
    }

    struct Event: Codable, Sendable, Equatable {
        var version: Int
        var time: Date
        var text: String
    }

    static let enabledKey = "assistantsEnabled"

    /// Off until it's asked for, here or with Connect to Claude: other apps
    /// could use it to record. Stays on where Claude was already connected.
    var isEnabled: Bool = UserDefaults.standard.object(forKey: AssistantHub.enabledKey) as? Bool
        ?? (UserDefaults.standard.object(forKey: AssistantHub.claudeKey) != nil) {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled { start() } else { stop() }
        }
    }

    /// Assistants connected now.
    private(set) var clients: [Client] = []
    /// What an assistant is doing, e.g. "Cleaning “Take 1”", while it does it.
    private(set) var activity: String?
    private(set) var listenerError: String?

    /// Goes up by one with every change an assistant can see.
    private(set) var version = 0
    /// The latest changes, oldest first.
    private(set) var events: [Event] = []

    let model: RecorderModel
    @ObservationIgnored lazy var tools = AssistantTools(hub: self, model: model)

    /// Where setting up Claude has got to, from the button in Settings.
    enum ClaudeSetup: Equatable { case idle, opening, waiting, failed(String) }
    private(set) var claudeSetup: ClaudeSetup = .idle
    /// When Claude last connected, kept between launches.
    private(set) var claudeLastConnected = UserDefaults.standard.object(forKey: AssistantHub.claudeKey) as? Date
    private static let claudeKey = "claudeLastConnected"
    @ObservationIgnored private var setupTask: Task<Void, Never>?

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var servers: [UUID: Server] = [:]
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var last: AssistantSnapshot?
    @ObservationIgnored private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    init(model: RecorderModel) {
        self.model = model
    }

    /// The socket's path, in the container shared with `duvet-mcp`.
    static var socketURL: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "VOAppGroup") as? String,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        return container.appendingPathComponent("mcp.sock")
    }

    /// The relay to give an assistant: inside this app.
    static var relayURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/duvet-mcp")
    }

    // MARK: Listening

    func start() {
        guard isEnabled, listener == nil else { return }
        guard let url = Self.socketURL else {
            listenerError = "The shared container isn't available."
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        do {
            let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
            parameters.requiredLocalEndpoint = .unix(path: url.path)
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    if case .failed(let error) = state { self?.listenerError = error.localizedDescription }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
            listenerError = nil
        } catch {
            listenerError = error.localizedDescription
        }
        startWatching()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for server in servers.values { Task { await server.stop() } }
        servers = [:]
        clients = []
        activity = nil
        cancelClaudeSetup()
        watcher?.cancel()
        watcher = nil
        if let url = Self.socketURL { try? FileManager.default.removeItem(at: url) }
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        clients.append(Client(id: id, name: "Assistant"))
        let tools = self.tools
        Task { [weak self] in
            let server = await AssistantServer.make(tools: tools, connectionID: id)
            self?.servers[id] = server
            do {
                try await server.start(transport: NetworkTransport(connection: connection))
                try await server.waitUntilFinished()
            } catch {}
            self?.disconnected(id)
        }
    }

    private func disconnected(_ id: UUID) {
        servers[id] = nil
        clients.removeAll { $0.id == id }
        if clients.isEmpty { activity = nil }
    }

    /// Names a connection after the client that's using it.
    func identify(_ id: UUID, as name: String?) {
        guard let name, !name.isEmpty, let index = clients.firstIndex(where: { $0.id == id }),
              clients[index].name != Self.friendlyName(name) else { return }
        clients[index].name = Self.friendlyName(name)
        if clients[index].name == Self.claudeName { claudeConnected() }
    }

    /// Every Claude client (the app, its Code tab, Claude Code, its agent
    /// sessions) is one "Claude" to the person.
    static func friendlyName(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("claude") || lower.hasPrefix("local-agent-mode") { return claudeName }
        return name
    }

    // MARK: Claude

    private static let claudeName = "Claude"

    var isClaudeConnected: Bool { clients.contains { $0.name == Self.claudeName } }

    /// Opens Duvet's extension in Claude, then waits for Claude to connect,
    /// which it does as soon as the person installs it.
    func setUpClaude() {
        setupTask?.cancel()
        isEnabled = true
        claudeSetup = .opening
        setupTask = Task {
            do {
                try await ClaudeDesktopExtension.install()
                guard !Task.isCancelled, claudeSetup == .opening else { return }
                claudeSetup = .waiting
                try await Task.sleep(for: .seconds(300))
                claudeSetup = .failed("Claude didn't connect. Try again, and choose Install when Claude asks.")
            } catch is CancellationError {
            } catch {
                claudeSetup = .failed(error.localizedDescription)
            }
        }
    }

    func cancelClaudeSetup() {
        setupTask?.cancel()
        claudeSetup = .idle
    }

    /// Set once the person lets assistants record without asking each time.
    @ObservationIgnored private var mayRecord = false

    /// Asks the person before an assistant uses the microphone: a program
    /// without its own permission mustn't get it through Duvet.
    func confirmRecording(by connection: UUID?) async -> Bool {
        if mayRecord { return true }
        let name = clients.first { $0.id == connection }?.name ?? "Another app"
        let alert = NSAlert()
        alert.messageText = "“\(name)” wants to record with your microphone"
        alert.informativeText = "Duvet will start a new recording. The app can then listen to it."
        // The first button answers to Return. It's the safe one: this can come
        // to the front while the person is typing somewhere else.
        alert.addButton(withTitle: "Don’t Record")
        alert.addButton(withTitle: "Record")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t ask again until Duvet quits"
        NSApp.activate()
        let answer: NSApplication.ModalResponse
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain && $0.attachedSheet == nil }) {
            answer = await alert.beginSheetModal(for: window)
        } else {
            answer = alert.runModal()
        }
        guard answer == .alertSecondButtonReturn else { return false }
        if alert.suppressionButton?.state == .on { mayRecord = true }
        return true
    }

    private func claudeConnected() {
        cancelClaudeSetup()
        claudeLastConnected = Date()
        UserDefaults.standard.set(claudeLastConnected, forKey: Self.claudeKey)
    }

    /// The connected clients' names, each once: two Claude sessions show as
    /// one Claude.
    var connectedNames: [String] {
        var seen = Set<String>()
        return clients.map(\.name).filter { seen.insert($0).inserted }
    }

    // MARK: Activity

    /// Shows what an assistant is doing for as long as `work` runs.
    func doing<T>(_ text: String, _ work: () async throws -> T) async rethrows -> T {
        activity = text
        defer { if activity == text { activity = nil } }
        return try await work()
    }

    // MARK: Watching for changes

    private func startWatching() {
        guard watcher == nil else { return }
        last = AssistantSnapshot(model: model)
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.checkForChanges()
            }
        }
    }

    private func checkForChanges() {
        let now = AssistantSnapshot(model: model)
        guard let before = last, now != before else { return }
        last = now
        let changes = now.changes(since: before)
        version += 1
        for text in changes.events {
            events.append(Event(version: version, time: .now, text: text))
        }
        if events.count > 200 { events.removeFirst(events.count - 200) }

        var uris = ["duvet://state"]
        if changes.takesChanged { uris.append("duvet://takes") }
        uris += changes.changedTakes.map { "duvet://takes/\($0.uuidString)" }
        for server in servers.values {
            for uri in uris {
                Task { try? await server.notify(ResourceUpdatedNotification.message(uri: uri)) }
            }
        }
        for waiter in waiters.values { waiter.resume() }
        waiters = [:]
    }

    /// Waits until something changes after `version`, or `seconds` pass.
    func waitForChange(after version: Int, seconds: Double) async {
        guard self.version <= version else { return }
        let id = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters[id] = continuation
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.timeOut(id)
            }
        }
    }

    private func timeOut(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume()
    }

    func events(after version: Int) -> [Event] {
        events.filter { $0.version > version }
    }
}

/// What assistants can see, compared every quarter second to find changes.
struct AssistantSnapshot: Equatable {
    var phase: String
    var takes: [UUID: TakeState]
    var order: [UUID]
    var selected: UUID?
    var playing: String?
    var busy: [String]
    var error: String?

    struct TakeState: Equatable {
        var name: String
        var trim: TakeTrim?
        var sounds: [SoundEvent]?
        var options: CleanOptions
        var cleaned: Bool
        var cleanedStyle: String?
    }

    @MainActor
    init(model: RecorderModel) {
        phase = AssistantTools.phaseText(model.phase)
        var takes: [UUID: TakeState] = [:]
        for take in model.takes {
            takes[take.id] = TakeState(
                name: take.name, trim: take.trim, sounds: take.sounds,
                options: model.options(for: take), cleaned: model.isCleaned(take),
                cleanedStyle: model.isCleaned(take) ? model.appliedOptions(for: take).style.rawValue : nil
            )
        }
        self.takes = takes
        order = model.takes.map(\.id)
        selected = model.selectedTakeID
        playing = AssistantTools.playbackText(model)
        busy = AssistantTools.busyText(model)
        error = model.errorMessage
    }

    struct Changes {
        var events: [String] = []
        var takesChanged = false
        var changedTakes: [UUID] = []
    }

    func changes(since old: AssistantSnapshot) -> Changes {
        var out = Changes()
        if phase != old.phase { out.events.append("Recorder: \(phase)") }
        for id in order where old.takes[id] == nil {
            out.events.append("New recording: “\(takes[id]?.name ?? "")”")
            out.takesChanged = true
        }
        for id in old.order where takes[id] == nil {
            out.events.append("Recording removed: “\(old.takes[id]?.name ?? "")”")
            out.takesChanged = true
        }
        for id in order {
            guard let new = takes[id], let before = old.takes[id], new != before else { continue }
            out.changedTakes.append(id)
            out.takesChanged = true
            let name = "“\(new.name)”"
            if new.name != before.name { out.events.append("“\(before.name)” renamed \(name)") }
            if new.trim != before.trim { out.events.append("Trim changed on \(name)") }
            if new.sounds != before.sounds { out.events.append("One-off sounds changed on \(name)") }
            if new.options != before.options { out.events.append("Cleaning settings changed on \(name): \(new.options.summary)") }
            if new.cleaned != before.cleaned || new.cleanedStyle != before.cleanedStyle {
                out.events.append(new.cleaned ? "\(name) cleaned as \(new.cleanedStyle ?? "")" : "\(name) no longer cleaned")
            }
        }
        if selected != old.selected {
            let name = selected.flatMap { takes[$0]?.name }
            out.events.append(name.map { "Selected “\($0)”" } ?? "No recording selected")
        }
        if playing != old.playing { out.events.append(playing.map { "Playing \($0)" } ?? "Playback stopped") }
        for job in busy where !old.busy.contains(job) { out.events.append("Started: \(job)") }
        for job in old.busy where !busy.contains(job) { out.events.append("Finished: \(job)") }
        if error != old.error, let error { out.events.append("Message shown: \(error)") }
        return out
    }
}
