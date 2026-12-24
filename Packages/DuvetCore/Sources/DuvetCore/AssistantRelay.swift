import Foundation

/// What `duvet-mcp` says and passes on between an assistant and Duvet.
///
/// It never opens Duvet. While the app is closed it answers the assistant
/// itself: what Duvet can do, remembered from the last time the app was
/// open, and "Duvet isn't open" for anything that needs the app. When the
/// app opens it introduces the assistant again and passes everything on.
///
/// The helper compiles this file too, so it depends on Foundation only.
struct AssistantRelay {
    enum Effect: Equatable {
        case toClient(Data)
        case toApp(Data)
        /// What Duvet can do has changed: keep it for next time.
        case remember
    }

    static let notOpen = """
    Duvet isn't open, so nothing was done. Don't open it yourself. Tell the person that Duvet needs to be open \
    (with Assistants on in its settings) and wait for them to open it.
    """
    static let quitMeanwhile = """
    Duvet closed before this finished. Don't open it yourself. Tell the person, and wait for them to open it again.
    """
    /// Read by an assistant that connects before Duvet has ever been open.
    static let fallbackInstructions = """
    Duvet is a Mac app that records and cleans voice recordings. Use it only when the person asks for something \
    specifically about Duvet. Never open the app: if it isn't open, ask the person to open it.
    """

    private enum State { case closed, greeting, open }

    /// Answers remembered from the app, by request.
    private(set) var remembered: [String: Data]
    private let version: String
    private var state = State.closed
    /// The assistant's own introduction, repeated to the app when it opens.
    private var introduction: [String: Any]?
    private var subscriptions: Set<String> = []
    /// Requests the app hasn't answered yet, by id.
    private var pending: [String: [String: Any]] = [:]
    /// Lines that came while the app was being greeted.
    private var held: [Data] = []
    /// The tools the assistant was last given while the app was closed.
    private var toolsGiven: Data?

    private static let ownID = "duvet-mcp-"
    private static let kept: Set<String> = ["initialize", "tools/list", "resources/list", "resources/templates/list", "server/discover"]
    private static let versions: Set<String> = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]

    init(remembered: [String: Data] = [:], version: String) {
        self.remembered = remembered
        self.version = version
    }

    // MARK: From the assistant

    mutating func fromClient(_ line: Data) -> [Effect] {
        if state == .greeting {
            held.append(line)
            return []
        }
        guard let message = Self.object(line) else { return state == .open ? [.toApp(line)] : [] }
        let method = message["method"] as? String
        if method == "initialize" { introduction = message["params"] as? [String: Any] ?? [:] }
        if let uri = (message["params"] as? [String: Any])?["uri"] as? String {
            if method == "resources/subscribe" { subscriptions.insert(uri) }
            if method == "resources/unsubscribe" { subscriptions.remove(uri) }
        }
        let id = Self.key(message["id"])
        if state == .open {
            if let id, method != nil { pending[id] = message }
            return [.toApp(line)]
        }
        guard id != nil, method != nil else { return [] }
        return [.toClient(answer(message, because: Self.notOpen))]
    }

    // MARK: From the app

    mutating func fromApp(_ line: Data) -> [Effect] {
        guard let message = Self.object(line) else { return [.toClient(line)] }
        guard message["method"] == nil, let id = Self.key(message["id"]) else { return [.toClient(line)] }
        if let own = message["id"] as? String, own.hasPrefix(Self.ownID) {
            return answered(String(own.dropFirst(Self.ownID.count)), message)
        }
        guard let request = pending.removeValue(forKey: id) else { return [.toClient(line)] }
        var effects: [Effect] = [.toClient(line)]
        if keep(message["result"], for: request) { effects.append(.remember) }
        return effects
    }

    /// The app answered something this tool asked by itself.
    private mutating func answered(_ what: String, _ message: [String: Any]) -> [Effect] {
        switch what {
        case "initialize":
            var effects: [Effect] = []
            if keep(message["result"], for: ["method": "initialize"]) { effects.append(.remember) }
            effects.append(.toApp(Self.line(["jsonrpc": "2.0", "method": "notifications/initialized"])))
            for uri in subscriptions.sorted() {
                effects.append(.toApp(Self.line(["jsonrpc": "2.0", "id": Self.ownID + "subscribe " + uri, "method": "resources/subscribe",
                                                 "params": ["uri": uri]])))
            }
            effects.append(.toApp(Self.line(["jsonrpc": "2.0", "id": Self.ownID + "tools/list", "method": "tools/list"])))
            state = .open
            let waiting = held
            held = []
            for line in waiting { effects += fromClient(line) }
            return effects
        case "tools/list":
            var effects: [Effect] = []
            if keep(message["result"], for: ["method": "tools/list"]) { effects.append(.remember) }
            // Given an older list, or none: look again.
            if let toolsGiven, toolsGiven != remembered["tools/list"] {
                effects.append(.toClient(Self.line(["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])))
            }
            toolsGiven = nil
            return effects
        default:
            return []
        }
    }

    // MARK: Opening and closing

    /// The person opened Duvet, or it was open already.
    mutating func appOpened() -> [Effect] {
        guard state == .closed else { return [] }
        guard let introduction else {
            state = .open
            return []
        }
        state = .greeting
        return [.toApp(Self.line(["jsonrpc": "2.0", "id": Self.ownID + "initialize", "method": "initialize", "params": introduction]))]
    }

    /// Duvet quit: nothing is left waiting for an answer.
    mutating func appClosed() -> [Effect] {
        guard state != .closed else { return [] }
        state = .closed
        let unanswered = pending.sorted { $0.key < $1.key }.map(\.value)
        pending = [:]
        var effects = unanswered.map { Effect.toClient(answer($0, because: Self.quitMeanwhile)) }
        let waiting = held
        held = []
        for line in waiting { effects += fromClient(line) }
        return effects
    }

    // MARK: Answers while it's closed

    private mutating func answer(_ request: [String: Any], because reason: String) -> Data {
        let method = request["method"] as? String ?? ""
        let known = remembered[Self.name(request)].flatMap(Self.object)
        var result: [String: Any]
        switch method {
        case "initialize":
            result = known ?? [
                "protocolVersion": "2025-11-25",
                "serverInfo": ["name": "duvet", "title": "Duvet", "version": version],
                "capabilities": ["tools": ["listChanged": true], "resources": ["subscribe": true, "listChanged": true]],
                "instructions": Self.fallbackInstructions,
            ]
            if let asked = introduction?["protocolVersion"] as? String, Self.versions.contains(asked) { result["protocolVersion"] = asked }
        case "tools/list":
            result = known ?? ["tools": []]
            toolsGiven = remembered["tools/list"] ?? Data()
        case "resources/list": result = known ?? ["resources": []]
        case "resources/templates/list": result = known ?? ["resourceTemplates": []]
        case "ping", "resources/subscribe", "resources/unsubscribe", "logging/setLevel": result = [:]
        case "tools/call": result = ["content": [["type": "text", "text": reason]], "isError": true]
        default:
            if method == "server/discover", let known {
                result = known
                break
            }
            let unknown = method != "resources/read"
            return Self.line(["jsonrpc": "2.0", "id": request["id"] ?? NSNull(),
                              "error": ["code": unknown ? -32601 : -32000, "message": unknown ? "Method not found" : reason] as [String: Any]])
        }
        if Self.isStateless(request), result["resultType"] == nil { result["resultType"] = "complete" }
        return Self.line(["jsonrpc": "2.0", "id": request["id"] ?? NSNull(), "result": result])
    }

    /// Keeps an answer for when the app is closed. True if it's news.
    private mutating func keep(_ result: Any?, for request: [String: Any]) -> Bool {
        guard let method = request["method"] as? String, Self.kept.contains(method), let result = result as? [String: Any] else { return false }
        let data = Self.line(result), name = Self.name(request)
        guard remembered[name] != data else { return false }
        remembered[name] = data
        return true
    }

    /// Newer assistants send their version with every request and get
    /// answers in a slightly different form, so those are kept apart.
    private static func name(_ request: [String: Any]) -> String {
        (request["method"] as? String ?? "") + (isStateless(request) ? "@stateless" : "")
    }

    private static func isStateless(_ request: [String: Any]) -> Bool {
        ((request["params"] as? [String: Any])?["_meta"] as? [String: Any])?["io.modelcontextprotocol/protocolVersion"] != nil
    }

    // MARK: JSON

    static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    static func line(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// 1 and "1" are different ids.
    private static func key(_ id: Any?) -> String? {
        switch id {
        case let text as String: "s" + text
        case let number as NSNumber: "n" + number.stringValue
        default: nil
        }
    }
}

/// Splits what arrives into lines, whatever pieces it comes in.
struct LineSplitter {
    private var rest = Data()

    mutating func add(_ data: Data) -> [Data] {
        var lines: [Data] = []
        var start = data.startIndex
        while let end = data[start...].firstIndex(of: 0x0A) {
            rest.append(data[start..<end])
            if !rest.isEmpty { lines.append(rest) }
            rest = Data()
            start = data.index(after: end)
        }
        rest.append(data[start...])
        return lines
    }
}
