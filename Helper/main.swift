// voiceover-mcp: the bridge between an assistant and Voiceover.
//
// An MCP client (Claude Desktop, Claude Code, Codex, Cursor…) launches this
// tool and speaks MCP over its stdin and stdout, one JSON message per line.
// The tool opens Voiceover if it isn't running, connects to the socket the app
// listens on in their shared app group container, and passes every line both
// ways unchanged. The app is the MCP server; this is only a pipe.

import AppKit
import Foundation
import Network

let bundleID = "com.bobkitchen.voiceover"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("voiceover-mcp: \(message)\n".utf8))
    exit(1)
}

func log(_ message: String) {
    FileHandle.standardError.write(Data("voiceover-mcp: \(message)\n".utf8))
}

guard let group = Bundle.main.object(forInfoDictionaryKey: "VOAppGroup") as? String,
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
else { fail("the shared app group container isn't available") }
let socketPath = container.appendingPathComponent("mcp.sock").path

/// Voiceover's bundle: the app this tool sits inside, or the installed one.
func appURL() -> URL? {
    let own = Bundle.main.bundleURL.resolvingSymlinksInPath()
    var url = own
    for _ in 0..<4 {
        if url.pathExtension == "app", Bundle(url: url)?.bundleIdentifier == bundleID { return url }
        url.deleteLastPathComponent()
    }
    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
}

func openApp() {
    guard let url = appURL() else { fail("Voiceover isn't installed") }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.addsToRecentItems = false
    let done = DispatchSemaphore(value: 0)
    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
        if let error { log("couldn't open Voiceover: \(error.localizedDescription)") }
        done.signal()
    }
    _ = done.wait(timeout: .now() + 15)
}

let queue = DispatchQueue(label: "voiceover-mcp")

/// Connects to the app's socket; nil if nothing is listening.
func connect(timeout: TimeInterval) -> NWConnection? {
    let connection = NWConnection(to: .unix(path: socketPath), using: .tcp)
    let ready = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var ok = false
    connection.stateUpdateHandler = { state in
        switch state {
        case .ready: ok = true; ready.signal()
        case .failed, .waiting, .cancelled: ready.signal()
        default: break
        }
    }
    connection.start(queue: queue)
    if ready.wait(timeout: .now() + timeout) == .timedOut || !ok {
        connection.stateUpdateHandler = nil
        connection.cancel()
        return nil
    }
    connection.stateUpdateHandler = { state in
        switch state {
        case .failed, .cancelled: exit(0)        // the app quit; the client restarts us
        default: break
        }
    }
    return connection
}

var connection = FileManager.default.fileExists(atPath: socketPath) ? connect(timeout: 2) : nil
if connection == nil {
    openApp()
    let deadline = Date().addingTimeInterval(30)
    while connection == nil, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.3)
        if FileManager.default.fileExists(atPath: socketPath) { connection = connect(timeout: 2) }
    }
}
guard let connection else {
    fail("Voiceover didn't answer. Open it, and check Settings ▸ Assistants is on.")
}

// App → stdout.
@Sendable func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, complete, error in
        if let data, !data.isEmpty { FileHandle.standardOutput.write(data) }
        if complete || error != nil { exit(0) }
        receive()
    }
}
receive()

// stdin → app. EOF means the client is done.
let input = FileHandle.standardInput
input.readabilityHandler = { handle in
    let data = handle.availableData
    if data.isEmpty {
        connection.cancel()
        exit(0)
    }
    connection.send(content: data, completion: .contentProcessed { error in
        if error != nil { exit(0) }
    })
}

dispatchMain()
