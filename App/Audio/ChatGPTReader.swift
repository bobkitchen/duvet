import Foundation
import VoiceoverCore

/// Reads a take's words with a ChatGPT model on the person's own plan, to
/// find where they corrected themselves. Only the words are sent. Every
/// quote that comes back is checked against the words before it's cut
/// (`EditSuggestions.corrections`), the same as with Apple's model.
enum ChatGPTReader {
    struct Model: Identifiable, Hashable, Decodable {
        var slug: String
        var displayName: String
        var id: String { slug }

        private enum CodingKeys: String, CodingKey { case slug, id, display_name, visibility }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? c.decode(String.self, forKey: .id)
            displayName = try c.decodeIfPresent(String.self, forKey: .display_name) ?? slug
        }
    }

    private static let modelKey = "chatgptModel"

    /// The model chosen in Settings, if any.
    static var chosenModel: String? {
        get { UserDefaults.standard.string(forKey: modelKey) }
        set { UserDefaults.standard.set(newValue, forKey: modelKey) }
    }

    /// The models this account can use, as listed by OpenAI.
    static func models() async throws -> [Model] {
        let (token, _) = try await ChatGPTAccount.shared.accessToken()
        var request = URLRequest(url: ChatGPTAccount.apiBase.appending(path: "models"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        try await check(response, data)
        // Keep the models OpenAI lists for people ("visibility": "list").
        let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let entries = (raw?["models"] ?? raw?["data"]) as? [[String: Any]] ?? []
        let shown = entries.filter { ($0["visibility"] as? String).map { $0 == "list" } ?? true }
        let decoded = try JSONDecoder().decode([Model].self, from: JSONSerialization.data(withJSONObject: shown))
        return decoded
    }

    /// The model to read with: the one chosen, else the first listed.
    private static func model() async throws -> String {
        if let chosen = chosenModel { return chosen }
        let listed = try await models()
        guard let first = listed.first?.slug else { throw ChatGPTError.failed("No ChatGPT model is available for this account.") }
        chosenModel = first
        return first
    }

    // MARK: Reading

    /// Words per request: a long take is read in parts that overlap, so a
    /// correction across a boundary is seen whole in one of them.
    static let window = 3000
    static let overlap = 40

    static func read(_ words: [WordCheck.Word]) async throws -> [EditSuggestions.Quote] {
        let model = try await model()
        var quotes: [EditSuggestions.Quote] = []
        var start = 0
        while start < words.count {
            let end = min(words.count, start + window)
            let text = words[start..<end].map(\.text).joined(separator: " ")
            do {
                quotes += try await ask(text, model: model)
            } catch ChatGPTError.api(let code, _) where code == "token_expired" || code == "http_401" {
                // The token ran out early: refresh it and ask once more.
                _ = try await ChatGPTAccount.shared.accessToken(forceRefresh: true)
                quotes += try await ask(text, model: model)
            }
            if end == words.count { break }
            start = end - overlap
        }
        return quotes
    }

    static let instructions = """
    You edit transcripts of someone recording their voice. Find the places where the speaker says \
    something, realises it is wrong or badly said, and says it again: a self-correction. For each, \
    choose words to delete so that what is left says only the corrected version and reads as natural, \
    fluent speech, as if the speaker had got it right first time.

    Rules:
    - You can only delete one run of consecutive words per correction. You can't add, change or move words.
    - Delete the wrong version and the words that announce the correction ("no", "sorry", "I mean", \
    "actually", "wait", "that's wrong"). Keep everything the corrected version needs.
    - Prefer the deletion that leaves the most natural sentence, even if it means deleting the start of \
    the sentence and keeping the restart. Never leave a broken sentence such as "We raised it was closer".
    - Copy words exactly as they appear in the transcript, including numbers written as digits and \
    punctuation; the transcript may join a number to the word before it ("to3").
    - Not corrections: emphasis ("good, really good"), lists, contrasts ("forty, not fifty"), a plan that \
    changed ("it was due in March; now it's April"), answers to a question, or anything meant. \
    Most transcripts have none; then return an empty list.

    Example: "The meeting is on Thursday. Sorry, that's wrong, it's Friday. Bring your laptop." → \
    delete "Thursday. Sorry, that's wrong, it's", keep_after "Friday. Bring", leaving "The meeting is on Friday."
    Example: "We sold 200 units, no wait, it was 300 units in May." → delete "200 units, no wait, it was", \
    keep_after "300 units in", leaving "We sold 300 units in May."
    Example: "I'm based in Leeds. No, I'm not. I'm based in York." → delete "I'm based in Leeds. No, I'm not.", \
    keep_after "I'm based in York."

    Answer with JSON only: {"corrections": [{"delete": "...", "keep_after": "...", "reason": "..."}]}. \
    "delete" is the exact consecutive words to delete; "keep_after" is the two to four words that come \
    right after them in the transcript, copied exactly; "reason" is a few words on what changed, e.g. \
    "age 46 → 48".
    """

    private struct Findings: Decodable {
        struct Item: Decodable { var delete: String; var keep_after: String; var reason: String? }
        var corrections: [Item]
    }

    private static func ask(_ text: String, model: String) async throws -> [EditSuggestions.Quote] {
        let reply = try await stream(text, model: model)
        // The JSON may come wrapped in a code fence.
        guard let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"),
              let data = String(reply[open...close]).data(using: .utf8),
              let findings = try? JSONDecoder().decode(Findings.self, from: data)
        else { throw ChatGPTError.failed("ChatGPT's answer couldn't be read.") }
        return findings.corrections.map {
            EditSuggestions.Quote(mistake: $0.delete, correction: $0.keep_after, reason: $0.reason ?? "", exact: true)
        }
    }

    /// One Responses request, streamed as OpenAI requires for plan usage.
    private static func stream(_ text: String, model: String) async throws -> String {
        let (token, _) = try await ChatGPTAccount.shared.accessToken()
        var request = URLRequest(url: ChatGPTAccount.apiBase.appending(path: "responses"))
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let body: [String: Any] = [
            "model": model,
            "instructions": instructions,
            "input": [["role": "user", "content": [["type": "input_text", "text": "Transcript:\n\(text)"]]]],
            "store": false,
            "stream": true,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 65_536 { break } }
            try await check(response, data)
        }

        var output = ""
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard payload != "[DONE]", let data = payload.data(using: .utf8),
                  let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let type = event["type"] as? String else { continue }
            switch type {
            case "response.output_text.delta":
                output += event["delta"] as? String ?? ""
            case "response.completed":
                return output
            case "response.failed", "response.incomplete", "error":
                let error = ((event["response"] as? [String: Any])?["error"] as? [String: Any])
                    ?? (event["error"] as? [String: Any]) ?? event
                throw await failure(code: error["code"] as? String, message: error["message"] as? String)
            default:
                continue
            }
        }
        throw ChatGPTError.failed("ChatGPT stopped before finishing. Try Tidy Up again.")
    }

    /// Turns an error response into something to say, and signs out when
    /// OpenAI says the sign-in is no longer valid.
    private static func check(_ response: URLResponse, _ data: Data) async throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = body?["error"] as? [String: Any]
        let code = error?["code"] as? String
        let message = error?["message"] as? String ?? body?["detail"] as? String
        throw await failure(code: code ?? "http_\(http.statusCode)", message: message)
    }

    private static func failure(code: String?, message: String?) async -> ChatGPTError {
        switch code {
        case "subscription_sharing_usage_limit_exceeded":
            return .api(code: code!, message: "ChatGPT says your plan's usage limit for Duvet is reached, so Apple's model read the words instead.")
        case "subscription_sharing_user_not_eligible":
            return .api(code: code!, message: "This ChatGPT account can't share its plan with apps.")
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable":
            return .api(code: code!, message: "ChatGPT is busy right now. Tidy Up used Apple's model instead.")
        case "subscription_sharing_invalid_user":
            await ChatGPTAccount.shared.sessionEnded("Your ChatGPT sign-in has ended. Sign in again.")
            return .signedOut
        default:
            return .api(code: code ?? "unknown", message: message.map { "ChatGPT: \($0)" } ?? "ChatGPT couldn't read the words (\(code ?? "unknown error")).")
        }
    }
}
