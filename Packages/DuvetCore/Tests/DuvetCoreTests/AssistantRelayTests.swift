import Foundation
import Testing
@testable import DuvetCore

struct AssistantRelayTests {
    func data(_ text: String) -> Data { Data(text.utf8) }
    func request(_ id: Int, _ method: String, _ params: String = "{}") -> Data {
        data(#"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(params)}"#)
    }
    func toClient(_ effects: [AssistantRelay.Effect]) -> [[String: Any]] {
        effects.compactMap { if case .toClient(let line) = $0 { AssistantRelay.object(line) } else { nil } }
    }
    func toApp(_ effects: [AssistantRelay.Effect]) -> [[String: Any]] {
        effects.compactMap { if case .toApp(let line) = $0 { AssistantRelay.object(line) } else { nil } }
    }
    let introduce = #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"Claude","version":"1"}}"#
    let tools = #"{"tools":[{"name":"get_state"}]}"#

    @Test func whileClosedItAnswersAndSaysDuvetIsNotOpen() throws {
        var relay = AssistantRelay(remembered: ["tools/list": data(tools)], version: "1")
        let hello = try #require(toClient(relay.fromClient(request(1, "initialize", introduce))).first?["result"] as? [String: Any])
        #expect(hello["protocolVersion"] as? String == "2025-06-18")
        #expect(relay.fromClient(data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)).isEmpty)
        let list = try #require(toClient(relay.fromClient(request(2, "tools/list"))).first?["result"] as? [String: Any])
        #expect((list["tools"] as? [[String: Any]])?.first?["name"] as? String == "get_state")
        let effects = relay.fromClient(request(3, "tools/call", #"{"name":"get_state"}"#))
        #expect(toApp(effects).isEmpty)
        let result = try #require(toClient(effects).first?["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
        #expect(((result["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("isn't open") == true)
        #expect(toClient(relay.fromClient(request(4, "something/new"))).first?["error"] != nil)
    }

    @Test func whenDuvetOpensTheAssistantIsIntroducedThenHeardInOrder() throws {
        var relay = AssistantRelay(version: "1")
        _ = relay.fromClient(request(1, "initialize", introduce))
        _ = relay.fromClient(request(2, "tools/list"))
        _ = relay.fromClient(request(3, "resources/subscribe", #"{"uri":"duvet://state"}"#))
        let greeting = toApp(relay.appOpened())
        #expect(greeting.map { $0["method"] as? String } == ["initialize"])
        #expect(((greeting[0]["params"] as? [String: Any])?["clientInfo"] as? [String: Any])?["name"] as? String == "Claude")
        // Held until the app has answered.
        #expect(relay.fromClient(request(4, "tools/call")).isEmpty)
        let after = relay.fromApp(data(#"{"jsonrpc":"2.0","id":"duvet-mcp-initialize","result":{"protocolVersion":"2025-06-18"}}"#))
        #expect(toClient(after).isEmpty)
        #expect(toApp(after).map { $0["method"] as? String }
                == ["notifications/initialized", "resources/subscribe", "tools/list", "tools/call"])
        // It was given no tools while closed, so it's told to look again.
        let listed = relay.fromApp(data(#"{"jsonrpc":"2.0","id":"duvet-mcp-tools/list","result":\#(tools)}"#))
        #expect(toClient(listed).first?["method"] as? String == "notifications/tools/list_changed")
        #expect(listed.contains(.remember))
        #expect(relay.fromApp(data(#"{"jsonrpc":"2.0","id":"duvet-mcp-subscribe","result":{}}"#)).isEmpty)
    }

    @Test func whileOpenLinesPassUnchangedAndToolsAreRemembered() {
        var relay = AssistantRelay(version: "1")
        #expect(relay.appOpened().isEmpty)
        let ask = request(1, "tools/list"), answer = data(#"{"id":1,"jsonrpc":"2.0","result":\#(tools)}"#)
        #expect(relay.fromClient(ask) == [.toApp(ask)])
        #expect(relay.fromApp(answer) == [.toClient(answer), .remember])
        // The same again isn't news.
        _ = relay.fromClient(ask)
        #expect(relay.fromApp(answer) == [.toClient(answer)])
        let news = data(#"{"jsonrpc":"2.0","method":"notifications/resources/updated","params":{}}"#)
        #expect(relay.fromApp(news) == [.toClient(news)])
    }

    @Test func quittingAnswersWhatWasWaitingAndItCanOpenAgain() throws {
        var relay = AssistantRelay(version: "1")
        _ = relay.appOpened()
        _ = relay.fromClient(request(1, "initialize", introduce))
        _ = relay.fromApp(data(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}"#))
        _ = relay.fromClient(request(2, "tools/call", #"{"name":"clean"}"#))
        let closed = toClient(relay.appClosed())
        #expect(closed.count == 1 && closed[0]["id"] as? Int == 2)
        #expect((closed[0]["result"] as? [String: Any])?["isError"] as? Bool == true)
        #expect(relay.appClosed().isEmpty)
        #expect(toApp(relay.appOpened()).first?["method"] as? String == "initialize")
        // Quits while being greeted: what was held is still answered.
        _ = relay.fromClient(request(3, "tools/call"))
        #expect(toClient(relay.appClosed()).map { $0["id"] as? Int } == [3])
    }

    @Test func linesAreSplitWhateverPiecesTheyComeIn() {
        var splitter = LineSplitter()
        #expect(splitter.add(data("{\"a\"")).isEmpty)
        #expect(splitter.add(data(":1}\n\n{\"b\":2}\n{")) == [data("{\"a\":1}"), data("{\"b\":2}")])
        #expect(splitter.add(data("}\n")) == [data("{}")])
    }
}
