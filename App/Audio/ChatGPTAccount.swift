import AppKit
import CryptoKit
import Foundation
import Network
import Observation
import Security

/// Sign in with ChatGPT, so Tidy Up can read a take's words with a ChatGPT
/// model on the person's own plan. Only the words are sent, never the audio,
/// and only while signed in.
///
/// OpenAI's open-source flow: a public OAuth client registered on first
/// sign-in (no secret), PKCE, and a one-off listener on 127.0.0.1 that the
/// browser returns to. Tokens are kept in the Keychain; the access token
/// lasts an hour and is refreshed with a rotating 30-day refresh token.
@Observable @MainActor
final class ChatGPTAccount {
    static let shared = ChatGPTAccount()

    enum Phase: Equatable {
        case signedOut
        case signingIn
        case signedIn(email: String?)
    }

    private(set) var phase: Phase = .signedOut
    /// Why the last sign-in or request failed, for Settings.
    private(set) var problem: String?
    /// The person allowed their plan to be used, not just their identity.
    var canUsePlan: Bool {
        guard case .signedIn = phase, let session else { return false }
        return session.scope.split(separator: " ").contains("chatgpt.tokens.use.direct")
    }

    static let manageUsageURL = URL(string: "https://chatgpt.com/settings/usage")!

    private static let issuer = "https://auth.openai.com"
    private static let authorizeURL = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    private static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    nonisolated static let apiBase = URL(string: "https://api.openai.com/v1")!
    private static let resource = "https://api.openai.com/v1"
    private static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    private static let port: UInt16 = 1455
    private static var redirectURI: String { "http://127.0.0.1:\(port)/auth/callback" }

    struct Session: Codable {
        var clientID: String
        var accessToken: String
        var refreshToken: String?
        var expiresAt: Date
        var scope: String
        var idToken: String?
        var email: String?
    }

    private var session: Session? {
        didSet { saved = Keychain.save(session) }
    }
    /// Whether the session is in the keychain, so the next launch has it too.
    @ObservationIgnored private var saved = true
    @ObservationIgnored private var refreshing: Task<Session, Error>?
    @ObservationIgnored private var listener: CallbackListener?

    private init() {
        session = Keychain.load()
        if let session { phase = .signedIn(email: session.email) }
    }

    // MARK: Sign in and out

    /// Opens the browser to sign in, and waits for it to come back.
    func signIn() async {
        guard phase != .signingIn else { return }
        problem = nil
        phase = .signingIn
        do {
            // A failed sign-in may mean ChatGPT no longer knows this copy of
            // Duvet, which only the browser shows. The next try registers again.
            let known = UserDefaults.standard.string(forKey: Self.clientIDKey)
            if session == nil, triedClient == known, known != nil { UserDefaults.standard.removeObject(forKey: Self.clientIDKey) }
            triedClient = known
            let session = try await authorize()
            triedClient = nil
            self.session = session
            phase = .signedIn(email: session.email)
            if !saved { problem = "Your Mac didn't save this sign-in, so you'll need to sign in again next time you open Duvet." }
            // The person is still in the browser: come back and show it worked.
            _ = try? await NSWorkspace.shared.openApplication(
                at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
        } catch is CancellationError {
            phase = session.map { .signedIn(email: $0.email) } ?? .signedOut
        } catch {
            problem = error.localizedDescription
            phase = session.map { .signedIn(email: $0.email) } ?? .signedOut
        }
        listener = nil
    }

    /// The registration the last sign-in used, if it didn't finish.
    @ObservationIgnored private var triedClient: String?

    func cancelSignIn() {
        listener?.cancel()
    }

    /// Revokes the refresh token and forgets the session. The registered
    /// client is kept, so signing in again doesn't register a new one.
    func signOut() {
        if let session, let refresh = session.refreshToken {
            Task.detached { await Self.revoke(refresh, clientID: session.clientID) }
        }
        endRefreshing()
        session = nil
        problem = nil
        phase = .signedOut
    }

    /// A refresh still under way must not sign back in when it finishes.
    private func endRefreshing() {
        refreshing?.cancel()
        refreshing = nil
    }

    /// A short-lived token to call the model with, refreshed when needed.
    func accessToken(forceRefresh: Bool = false) async throws -> (token: String, clientID: String) {
        guard let current = session else { throw ChatGPTError.signedOut }
        let expires = min(current.expiresAt, Self.expiry(of: current.accessToken) ?? .distantFuture)
        if !forceRefresh, expires.timeIntervalSinceNow > 60 { return (current.accessToken, current.clientID) }
        if let refreshing { let s = try await refreshing.value; return (s.accessToken, s.clientID) }
        let task = Task { try await refresh(current) }
        refreshing = task
        defer { if refreshing == task { refreshing = nil } }
        let fresh = try await task.value
        return (fresh.accessToken, fresh.clientID)
    }

    /// When an access token says it expires (its JWT `exp`), if it says.
    nonisolated static func expiry(of token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count == 3, let data = Data(base64URL: String(parts[1])),
              let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let exp = claims["exp"] as? Double else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    /// The server confirmed the session is gone: sign out, and say why.
    func sessionEnded(_ reason: String) {
        endRefreshing()
        session = nil
        phase = .signedOut
        problem = reason
    }

    func report(_ problem: String?) { self.problem = problem }

    /// For the self-test: a made-up session, saved, read back and removed,
    /// away from the real one.
    static func keychainWorks() -> Bool {
        let made = Session(clientID: "test", accessToken: "test", refreshToken: nil, expiresAt: Date(),
                           scope: "", idToken: nil, email: "test@example.com")
        defer { _ = Keychain.save(nil, account: "self-test") }
        return Keychain.save(made, account: "self-test") && Keychain.load(account: "self-test")?.email == made.email
    }

    // MARK: OAuth

    private func authorize() async throws -> Session {
        let hostID = Self.hostID
        let savedClient = UserDefaults.standard.string(forKey: Self.clientIDKey)
        let verifier = Self.randomString(48)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomString(24), nonce = Self.randomString(24)

        var items = [
            URLQueryItem(name: "client_id", value: savedClient ?? "dynamic_agent_client"),
            URLQueryItem(name: "ext_agent_host_id", value: hostID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "resource", value: Self.resource),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        if savedClient == nil {
            items.append(URLQueryItem(name: "agent_name_hint", value: "Duvet"))
        }
        var components = URLComponents(url: Self.authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = items
        // "+" isn't a space in every parser: encode it.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")

        let listener = try CallbackListener(port: Self.port)
        self.listener = listener
        NSWorkspace.shared.open(components.url!)
        let callback = try await listener.waitForCallback(state: state, timeout: .seconds(300))

        guard callback["state"] == state else { throw ChatGPTError.failed("The sign-in reply didn't match. Try again.") }
        if let error = callback["error"] {
            throw ChatGPTError.failed(error == "access_denied" ? "Sign-in was cancelled." : "Sign-in failed: \(error).")
        }
        guard let code = callback["code"] else { throw ChatGPTError.failed("Sign-in didn't return a code. Try again.") }
        let issued = callback["client_id"]
        if let savedClient, let issued, issued != savedClient {
            throw ChatGPTError.failed("Sign-in came back for a different app. Try again.")
        }
        guard let clientID = savedClient ?? issued else {
            throw ChatGPTError.failed("ChatGPT didn't finish registering Duvet. Try again.")
        }

        let tokens = try await Self.token([
            "grant_type": "authorization_code",
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": Self.redirectURI,
            "resource": Self.resource,
        ])
        guard let idToken = tokens.id_token else { throw ChatGPTError.failed("ChatGPT didn't say who you are. Try again.") }
        let claims = try await IDToken.verify(idToken, issuer: Self.issuer, audience: clientID, nonce: nonce)
        // Kept only once it's known to work.
        UserDefaults.standard.set(clientID, forKey: Self.clientIDKey)
        return Session(
            clientID: clientID, accessToken: tokens.access_token, refreshToken: tokens.refresh_token,
            expiresAt: Date().addingTimeInterval(TimeInterval(tokens.expires_in ?? 3600)),
            scope: tokens.scope ?? callback["scope"] ?? "", idToken: idToken, email: claims.email
        )
    }

    private func refresh(_ current: Session) async throws -> Session {
        guard let refreshToken = current.refreshToken else {
            sessionEnded("Your ChatGPT sign-in has ended. Sign in again.")
            throw ChatGPTError.signedOut
        }
        do {
            let tokens = try await Self.token([
                "grant_type": "refresh_token",
                "client_id": current.clientID,
                "refresh_token": refreshToken,
                "resource": Self.resource,
            ])
            var next = current
            next.accessToken = tokens.access_token
            next.refreshToken = tokens.refresh_token ?? refreshToken
            next.expiresAt = Date().addingTimeInterval(TimeInterval(tokens.expires_in ?? 3600))
            if let scope = tokens.scope { next.scope = scope }
            if let id = tokens.id_token { next.idToken = id }
            // Signed out, or in as someone else, while this was on its way.
            guard !Task.isCancelled, session?.refreshToken == refreshToken else {
                if let unwanted = next.refreshToken {
                    Task.detached { await Self.revoke(unwanted, clientID: current.clientID) }
                }
                throw ChatGPTError.signedOut
            }
            session = next
            return next
        } catch ChatGPTError.oauth(let code) where Self.deadClientCodes.contains(code) {
            UserDefaults.standard.removeObject(forKey: Self.clientIDKey)
            sessionEnded("Your ChatGPT sign-in has ended. Sign in again.")
            throw ChatGPTError.signedOut
        } catch ChatGPTError.oauth(let code) where Self.deadRefreshCodes.contains(code) {
            sessionEnded("Your ChatGPT sign-in has ended. Sign in again.")
            throw ChatGPTError.signedOut
        }
    }

    /// ChatGPT no longer knows this copy of Duvet: it has to register again.
    private static let deadClientCodes: Set<String> = ["invalid_client", "unauthorized_client"]

    private static let deadRefreshCodes: Set<String> = [
        "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
        "refresh_token_invalidated", "refresh_token_reused",
    ]

    private struct Tokens: Decodable {
        var access_token: String
        var refresh_token: String?
        var id_token: String?
        var expires_in: Int?
        var scope: String?
    }

    private static func token(_ form: [String: String]) async throws -> Tokens {
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody(form)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let code = body?["error"] as? String ?? (body?["error"] as? [String: Any])?["code"] as? String
            throw ChatGPTError.oauth(code ?? "http_\(status)")
        }
        return try JSONDecoder().decode(Tokens.self, from: data)
    }

    private static func revoke(_ refreshToken: String, clientID: String) async {
        guard let discovery = try? await Discovery.load(), let endpoint = discovery.revocation_endpoint,
              let url = URL(string: endpoint) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody(["token": refreshToken, "token_type_hint": "refresh_token", "client_id": clientID])
        _ = try? await URLSession.shared.data(for: request)
    }

    private static func formBody(_ form: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(form.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&").utf8)
    }

    // MARK: Stored ids

    private static let clientIDKey = "chatgptClientID"
    private static let hostIDKey = "chatgptHostID"

    /// Stable for this Mac's copy of Duvet: never an email or account id.
    private static var hostID: String {
        if let saved = UserDefaults.standard.string(forKey: hostIDKey) { return saved }
        let id = "urn:uuid:\(UUID().uuidString.lowercased())"
        UserDefaults.standard.set(id, forKey: hostIDKey)
        return id
    }

    private static func randomString(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return data.base64URL
    }
}

enum ChatGPTError: LocalizedError {
    case signedOut
    case failed(String)
    case oauth(String)
    case api(code: String, message: String)

    var errorDescription: String? {
        switch self {
        case .signedOut: "Not signed in to ChatGPT."
        case .failed(let message): message
        case .oauth(let code): "ChatGPT sign-in failed (\(code))."
        case .api(_, let message): message
        }
    }
}

// MARK: - The browser's way back

/// Listens on 127.0.0.1 for the one request the browser makes after
/// sign-in, answers it with a short page, and hands back its query.
private final class CallbackListener: @unchecked Sendable {
    private let listener: NWListener
    private var continuation: CheckedContinuation<[String: String], Error>?
    private let lock = NSLock()

    init(port: UInt16) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = true
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw ChatGPTError.failed("Couldn't wait for the sign-in to come back (port \(port) is in use). Close other apps signing in to ChatGPT and try again.")
        }
    }

    /// Waits for the reply that carries `state`. Any other request to the
    /// address (a web page, another app) is turned away and doesn't count.
    func waitForCallback(state: String, timeout: Duration) async throws -> [String: String] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { self.continuation = continuation }
                listener.newConnectionHandler = { [weak self] connection in self?.handle(connection, state: state) }
                listener.stateUpdateHandler = { [weak self] state in
                    if case .failed = state {
                        self?.finish(.failure(ChatGPTError.failed("Couldn't wait for the sign-in to come back. Try again.")))
                    }
                }
                listener.start(queue: .global(qos: .userInitiated))
                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.finish(.failure(ChatGPTError.failed("Sign-in timed out. Try again.")))
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() { finish(.failure(CancellationError())) }

    private func handle(_ connection: NWConnection, state: String) {
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let target = request.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            guard target.hasPrefix("/auth/callback"), let components = URLComponents(string: "http://127.0.0.1\(target)") else {
                self.respond(connection, status: "404 Not Found", body: "")
                return
            }
            var query: [String: String] = [:]
            for item in components.queryItems ?? [] { query[item.name] = item.value ?? "" }
            guard query["state"] == state else {
                self.respond(connection, status: "400 Bad Request", body: "")
                return
            }
            let ok = query["code"] != nil && query["error"] == nil
            self.respond(connection, status: "200 OK", body: Self.page(ok: ok))
            self.finish(.success(query))
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String) {
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func finish(_ result: Result<[String: String], Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<[String: String], Error>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        guard let continuation else { return }
        listener.cancel()
        continuation.resume(with: result)
    }

    private static func page(ok: Bool) -> String {
        let message = ok ? "You're signed in. You can close this tab and go back to Duvet." : "Sign-in didn't finish. Go back to Duvet to try again."
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>Duvet</title>
        <style>body{font:16px -apple-system,system-ui;display:grid;place-items:center;height:90vh;color:#1d1c1b;background:#fbfbfa}
        @media(prefers-color-scheme:dark){body{color:#ecebe9;background:#1f1f1f}}</style></head>
        <body><p>\(message)</p></body></html>
        """
    }
}

// MARK: - ID token

/// Checks the ID token's signature against OpenAI's published keys, and its
/// issuer, audience, expiry and nonce.
private enum IDToken {
    struct Claims: Decodable {
        var iss: String
        var aud: Audience
        var exp: Double
        var nonce: String?
        var email: String?
    }

    enum Audience: Decodable {
        case one(String), many([String])
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let one = try? container.decode(String.self) { self = .one(one) } else { self = .many(try container.decode([String].self)) }
        }
        func contains(_ id: String) -> Bool {
            switch self { case .one(let a): a == id; case .many(let all): all.contains(id) }
        }
    }

    private struct Header: Decodable { var alg: String; var kid: String? }

    static func verify(_ token: String, issuer: String, audience: String, nonce: String) async throws -> Claims {
        let parts = token.split(separator: ".").map(String.init)
        let invalid = ChatGPTError.failed("ChatGPT's sign-in reply couldn't be checked. Try again.")
        guard parts.count == 3, let headerData = Data(base64URL: parts[0]), let payload = Data(base64URL: parts[1]),
              let signature = Data(base64URL: parts[2]),
              let header = try? JSONDecoder().decode(Header.self, from: headerData), header.alg == "RS256"
        else { throw invalid }

        let keys = try await Discovery.keys()
        guard let jwk = keys.first(where: { $0.kid == header.kid }) ?? (keys.count == 1 ? keys.first : nil),
              let key = jwk.publicKey()
        else { throw invalid }
        let signed = Data("\(parts[0]).\(parts[1])".utf8)
        guard SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil) else {
            throw invalid
        }

        guard let claims = try? JSONDecoder().decode(Claims.self, from: payload),
              claims.iss == issuer, claims.aud.contains(audience),
              claims.exp > Date().timeIntervalSince1970 - 60, claims.nonce == nonce
        else { throw invalid }
        return claims
    }
}

private struct Discovery: Decodable {
    var jwks_uri: String
    var revocation_endpoint: String?

    static func load() async throws -> Discovery {
        let url = URL(string: "https://auth.openai.com/.well-known/openid-configuration")!
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONDecoder().decode(Discovery.self, from: data)
    }

    struct JWK: Decodable {
        var kid: String?
        var kty: String
        var n: String?
        var e: String?

        /// The RSA key, from its modulus and exponent.
        func publicKey() -> SecKey? {
            guard kty == "RSA", let n = n.flatMap({ Data(base64URL: $0) }), let e = e.flatMap({ Data(base64URL: $0) }) else { return nil }
            let der = DER.sequence(DER.integer(n) + DER.integer(e))
            let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
            return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil)
        }
    }

    static func keys() async throws -> [JWK] {
        struct Set: Decodable { var keys: [JWK] }
        let discovery = try await load()
        guard let url = URL(string: discovery.jwks_uri) else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONDecoder().decode(Set.self, from: data).keys
    }
}

private enum DER {
    static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var bytes: [UInt8] = []
        var n = count
        while n > 0 { bytes.insert(UInt8(n & 0xFF), at: 0); n >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
    static func integer(_ value: Data) -> Data {
        var bytes = Data(value.drop(while: { $0 == 0 }))
        if bytes.isEmpty || bytes.first! & 0x80 != 0 { bytes.insert(0, at: 0) }
        return Data([0x02]) + length(bytes.count) + bytes
    }
    static func sequence(_ content: Data) -> Data { Data([0x30]) + length(content.count) + content }
}

// MARK: - Keychain

private enum Keychain {
    nonisolated(unsafe) private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "com.bobkitchen.duvet.chatgpt",
        kSecAttrAccount: "session",
    ]

    static func load(account: String = "session") -> ChatGPTAccount.Session? {
        var request = query
        request[kSecAttrAccount] = account
        request[kSecReturnData] = true
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(ChatGPTAccount.Session.self, from: data)
    }

    static func save(_ session: ChatGPTAccount.Session?, account: String = "session") -> Bool {
        var query = query
        query[kSecAttrAccount] = account
        SecItemDelete(query as CFDictionary)
        guard let session else { return true }
        guard let data = try? JSONEncoder().encode(session) else { return false }
        var item = query
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

// MARK: - base64url

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL: String) {
        var text = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        self.init(base64Encoded: text)
    }
}
