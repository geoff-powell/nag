import CryptoKit
import Foundation

/// Where `MCPOAuth` keeps registered clients and grants, so connectors stay connected when Nag restarts.
public protocol MCPOAuthStore: Sendable {
    func load() -> MCPOAuth.State?
    func save(_ state: MCPOAuth.State)
}

/// Keeps OAuth state for as long as the process runs. For tests.
public final class MCPOAuthMemoryStore: MCPOAuthStore, @unchecked Sendable {
    private let lock = NSLock()
    private var state: MCPOAuth.State?

    public init(_ state: MCPOAuth.State? = nil) {
        self.state = state
    }

    public func load() -> MCPOAuth.State? { lock.withLock { state } }
    public func save(_ state: MCPOAuth.State) { lock.withLock { self.state = state } }
}

/// A minimal OAuth 2.1 authorization server for the HTTP MCP server, so Claude and ChatGPT connectors can
/// sign in. Clients register themselves (RFC 7591), the user approves them by typing the server's token as
/// a connection code, and PKCE (S256) is required.
///
/// Only hashes of access and refresh tokens are stored. Authorization codes live in memory: they're used
/// within seconds. Access tokens last a day; refresh tokens rotate on use and last until the grant is
/// disconnected.
public final class MCPOAuth: @unchecked Sendable {
    public static let accessTokenLifetime: TimeInterval = 24 * 60 * 60
    static let codeLifetime: TimeInterval = 10 * 60
    static let maxClients = 64
    static let maxGrants = 32
    static let maxFailures = 5
    static let failureWindow: TimeInterval = 15 * 60
    /// How stale a grant's last-used date can get before a request saves a new one.
    static let lastUsedResolution: TimeInterval = 60

    public struct State: Codable, Sendable, Hashable {
        public var clients: [Client] = []
        public var grants: [Grant] = []

        public init(clients: [Client] = [], grants: [Grant] = []) {
            self.clients = clients
            self.grants = grants
        }
    }

    /// An app that registered itself, such as Claude.
    public struct Client: Codable, Sendable, Hashable {
        public var id: String
        public var name: String?
        public var redirectURIs: [String]
        public var issued: Date
    }

    /// One app's access, from approving it until it's disconnected.
    public struct Grant: Codable, Sendable, Hashable, Identifiable {
        public var id: String
        public var clientID: String
        public var clientName: String?
        public var created: Date
        public var lastUsed: Date
        var accessTokenHash: String
        var accessTokenExpiry: Date
        var refreshTokenHash: String
    }

    struct Code {
        let clientID: String
        let redirectURI: String
        let codeChallenge: String
        let resource: String?
        let expiry: Date
    }

    public struct Tokens: Sendable, Hashable {
        public var accessToken: String
        public var refreshToken: String
        public var expiresIn: Int
    }

    /// An RFC 6749 error code, such as `invalid_grant`, and what went wrong.
    struct Failure: Error, Hashable {
        let code: String
        let description: String
    }

    private let store: any MCPOAuthStore
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var state: State
    private var codes: [String: Code] = [:]
    private var failures: [Date] = []
    private var onChange: (@Sendable () -> Void)?

    public init(store: any MCPOAuthStore = MCPOAuthMemoryStore(), now: @escaping @Sendable () -> Date = Date.init) {
        self.store = store
        self.now = now
        state = store.load() ?? State()
    }

    /// Calls `action` on an arbitrary queue whenever grants are added, used, refreshed or removed.
    public func setOnChange(_ action: (@Sendable () -> Void)?) {
        lock.withLock { onChange = action }
    }

    /// Connected apps, most recently used first.
    public var grants: [Grant] {
        lock.withLock { state.grants.sorted { $0.lastUsed > $1.lastUsed } }
    }

    public func revoke(grantID: String) {
        change { $0.grants.removeAll { $0.id == grantID } }
    }

    public func revokeAll() {
        change { $0.grants.removeAll() }
    }

    // MARK: - Clients

    /// Registers a client, or returns nil when the cap is reached and every client is approved or may still
    /// be mid-approval. Only stale clients (no grant, older than a code's lifetime, no live code) are evicted.
    func register(name: String?, redirectURIs: [String]) -> Client? {
        let date = now()
        let client = Client(id: MCPHTTPHandler.newToken(), name: name, redirectURIs: redirectURIs, issued: date)
        var accepted = true
        change(notify: false) { state in
            let granted = Set(state.grants.map(\.clientID))
            let pending = Set(codes.values.filter { $0.expiry > date }.map(\.clientID))
            func evictable(_ c: Client) -> Bool {
                !granted.contains(c.id) && !pending.contains(c.id) && date.timeIntervalSince(c.issued) > Self.codeLifetime
            }
            var candidate = state
            candidate.clients.append(client)
            while candidate.clients.count > Self.maxClients {
                guard let index = candidate.clients.firstIndex(where: evictable) else {
                    accepted = false
                    return
                }
                candidate.clients.remove(at: index)
            }
            state = candidate
        }
        return accepted ? client : nil
    }

    func client(_ id: String) -> Client? {
        lock.withLock { state.clients.first { $0.id == id } }
    }

    // MARK: - Connection codes

    /// Whether too many wrong connection codes were tried recently to accept any more.
    func isLockedOut() -> Bool {
        lock.withLock {
            pruneFailures()
            return failures.count >= Self.maxFailures
        }
    }

    func recordFailure() {
        lock.withLock {
            pruneFailures()
            failures.append(now())
        }
    }

    /// Forgets wrong guesses. Call when the connection code changes, since guesses at the old one are useless.
    public func resetFailures() {
        lock.withLock { failures.removeAll() }
    }

    private func pruneFailures() {
        let cutoff = now().addingTimeInterval(-Self.failureWindow)
        failures.removeAll { $0 <= cutoff }
    }

    // MARK: - Codes and tokens

    func issueCode(clientID: String, redirectURI: String, codeChallenge: String, resource: String?) -> String {
        let code = MCPHTTPHandler.newToken()
        let issued = now()
        lock.withLock {
            codes = codes.filter { $0.value.expiry > issued }
            codes[code] = Code(
                clientID: clientID,
                redirectURI: redirectURI,
                codeChallenge: codeChallenge,
                resource: resource,
                expiry: issued.addingTimeInterval(Self.codeLifetime)
            )
        }
        return code
    }

    /// Trades an authorization code for tokens. A code works once, right or wrong.
    func exchange(code: String, verifier: String, clientID: String, redirectURI: String) -> Result<Tokens, Failure> {
        let issued: Code? = lock.withLock { codes.removeValue(forKey: code) }
        guard let issued, issued.expiry > now() else {
            return .failure(Failure(code: "invalid_grant", description: "The authorization code is unknown, used or expired."))
        }
        if clientID != issued.clientID {
            return .failure(Failure(code: "invalid_grant", description: "The code was issued to another client."))
        }
        if redirectURI != issued.redirectURI {
            return .failure(Failure(code: "invalid_grant", description: "redirect_uri doesn't match."))
        }
        guard Self.codeChallenge(for: verifier) == issued.codeChallenge else {
            return .failure(Failure(code: "invalid_grant", description: "code_verifier doesn't match the code challenge."))
        }
        guard let client = client(issued.clientID) else {
            return .failure(Failure(code: "invalid_client", description: "Unknown client."))
        }

        let tokens = newTokens()
        let date = now()
        let grant = Grant(
            id: UUID().uuidString,
            clientID: client.id,
            clientName: client.name,
            created: date,
            lastUsed: date,
            accessTokenHash: Self.hash(tokens.accessToken),
            accessTokenExpiry: date.addingTimeInterval(Self.accessTokenLifetime),
            refreshTokenHash: Self.hash(tokens.refreshToken)
        )
        change { state in
            state.grants.append(grant)
            if state.grants.count > Self.maxGrants {
                state.grants.sort { $0.lastUsed < $1.lastUsed }
                state.grants.removeFirst(state.grants.count - Self.maxGrants)
            }
        }
        return .success(tokens)
    }

    /// Trades a refresh token for new tokens. The old refresh and access tokens stop working.
    func refresh(_ refreshToken: String, clientID: String?) -> Result<Tokens, Failure> {
        let tokens = newTokens()
        let hash = Self.hash(refreshToken)
        let date = now()
        var failure: Failure?
        change { state in
            guard let index = state.grants.firstIndex(where: { $0.refreshTokenHash == hash }) else {
                failure = Failure(code: "invalid_grant", description: "The refresh token is unknown or was revoked.")
                return
            }
            if let clientID, clientID != state.grants[index].clientID {
                failure = Failure(code: "invalid_grant", description: "The refresh token was issued to another client.")
                return
            }
            state.grants[index].accessTokenHash = Self.hash(tokens.accessToken)
            state.grants[index].accessTokenExpiry = date.addingTimeInterval(Self.accessTokenLifetime)
            state.grants[index].refreshTokenHash = Self.hash(tokens.refreshToken)
            state.grants[index].lastUsed = date
        }
        if let failure { return .failure(failure) }
        return .success(tokens)
    }

    /// The grant an unexpired access token belongs to, noting that it was used.
    func grant(forAccessToken token: String) -> Grant? {
        let hash = Self.hash(token)
        let date = now()
        var found: Grant?
        var stale = false
        lock.withLock {
            guard let index = state.grants.firstIndex(where: { $0.accessTokenHash == hash }),
                  state.grants[index].accessTokenExpiry > date else { return }
            found = state.grants[index]
            stale = date.timeIntervalSince(state.grants[index].lastUsed) >= Self.lastUsedResolution
        }
        if stale, let found {
            change { state in
                if let index = state.grants.firstIndex(where: { $0.id == found.id }) { state.grants[index].lastUsed = date }
            }
        }
        return found
    }

    private func newTokens() -> Tokens {
        Tokens(accessToken: MCPHTTPHandler.newToken(), refreshToken: MCPHTTPHandler.newToken(), expiresIn: Int(Self.accessTokenLifetime))
    }

    /// Changes the state, saves it, and tells the observer unless `notify` is false or nothing changed.
    private func change(notify: Bool = true, _ update: (inout State) -> Void) {
        let observer: (@Sendable () -> Void)? = lock.withLock {
            let before = state
            update(&state)
            guard state != before else { return nil }
            store.save(state)
            return notify ? onChange : nil
        }
        observer?()
    }

    // MARK: - Hashing

    /// PKCE S256: base64url(SHA-256(verifier)), unpadded.
    static func codeChallenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func hash(_ token: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(token.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
