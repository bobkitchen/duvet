// duvet-mcp: the bridge between an assistant and Duvet.
//
// An MCP client (Claude Desktop, Claude Code, Codex, Cursor…) launches this
// tool and speaks MCP over its stdin and stdout, one JSON message per line.
// It connects to the socket the app listens on in their shared app group
// container and passes every line both ways. The app is the MCP server.
//
// It never opens Duvet: only the person does. While the app is closed the
// tool answers by itself (AssistantRelay) and looks out for it opening.

import Foundation
import Network

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("duvet-mcp: \(message)\n".utf8))
    exit(1)
}

/// Everything happens on `queue`.
final class Bridge: @unchecked Sendable {
    private let queue = DispatchQueue(label: "duvet-mcp")
    private let socketPath: String
    private let memory: URL
    private var relay: AssistantRelay
    private var connection: NWConnection?
    private var isOpen = false
    /// Lines from the assistant while it's being found out if the app is there.
    private var waiting: [Data] = []
    private var fromClient = LineSplitter()
    private var fromApp = LineSplitter()
    private var timer: (any DispatchSourceTimer)?

    init(container: URL, version: String) {
        socketPath = container.appendingPathComponent("mcp.sock").path
        memory = container.appendingPathComponent("mcp-remembered.json")
        let remembered = (try? Data(contentsOf: memory)).flatMap { try? JSONDecoder().decode([String: Data].self, from: $0) }
        relay = AssistantRelay(remembered: remembered ?? [:], version: version)
    }

    func start() {
        queue.async { self.look() }
        // So Duvet shows the assistant as connected soon after it opens.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 3, repeating: 3, leeway: .seconds(1))
        timer.setEventHandler { self.look() }
        timer.resume()
        self.timer = timer
        FileHandle.standardInput.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self.queue.async { data.isEmpty ? self.finish() : self.received(data) }
        }
    }

    private func received(_ data: Data) {
        for line in fromClient.add(data) {
            if !isOpen { look() }
            if connection != nil, !isOpen { waiting.append(line) } else { perform(relay.fromClient(line)) }
        }
    }

    /// The assistant is done.
    private func finish() {
        connection?.cancel()
        exit(0)
    }

    /// Connects if the app is listening. Never opens it.
    private func look() {
        guard connection == nil, FileManager.default.fileExists(atPath: socketPath) else { return }
        let connection = NWConnection(to: .unix(path: socketPath), using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak connection] state in
            guard let connection, connection === self.connection else { return }
            switch state {
            case .ready: self.opened(connection)
            case .waiting, .failed, .cancelled: self.closed(connection)
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 2) { [weak connection] in
            if let connection, connection === self.connection, !self.isOpen { self.closed(connection) }
        }
    }

    private func opened(_ connection: NWConnection) {
        isOpen = true
        perform(relay.appOpened())
        receive(connection)
        handleWaiting()
    }

    private func closed(_ connection: NWConnection) {
        guard connection === self.connection else { return }
        self.connection = nil
        isOpen = false
        fromApp = LineSplitter()
        connection.cancel()
        perform(relay.appClosed())
        handleWaiting()
    }

    private func handleWaiting() {
        let lines = waiting
        waiting = []
        for line in lines { perform(relay.fromClient(line)) }
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, complete, error in
            guard connection === self.connection else { return }
            if let data { for line in self.fromApp.add(data) { self.perform(self.relay.fromApp(line)) } }
            if complete || error != nil { self.closed(connection) } else { self.receive(connection) }
        }
    }

    private func perform(_ effects: [AssistantRelay.Effect]) {
        for effect in effects {
            switch effect {
            case .toClient(let line): FileHandle.standardOutput.write(line + [0x0A])
            case .toApp(let line): connection?.send(content: line + [0x0A], completion: .contentProcessed { _ in })
            case .remember: try? JSONEncoder().encode(relay.remembered).write(to: memory, options: .atomic)
            }
        }
    }
}

guard let group = Bundle.main.object(forInfoDictionaryKey: "VOAppGroup") as? String,
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
else { fail("the shared app group container isn't available") }

let bridge = Bridge(container: container,
                    version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
bridge.start()
dispatchMain()
