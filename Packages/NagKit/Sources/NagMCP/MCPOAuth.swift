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
    static let maxRedirectURIs = 5
    static let maxRedirectURILength = 512
    static let maxGrants = 32
    static let maxFailures = 5
    static let failureWindow: TimeInterval = 15 * 60
    /// How stale a grant's last-used date can get before a request saves a new one.
    static let lastUsedResolution: TimeInterval = 60

    public struct State: Codable, Sendable, Hashable {
        public var grants: [Grant] = []
        /// Signs client IDs, so registration needs no storage. Random, and made once.
        public var secret: String = ""

        public init(grants: [Grant] = [], secret: String = "") {
            self.grants = grants
            self.secret = secret
        }

        /// Saved state from before client IDs were signed has no secret (one is made on load) and lists
        /// clients, which are now encoded in their IDs and ignored here.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            grants = try container.decodeIfPresent([Grant].self, forKey: .grants) ?? []
            secret = try container.decodeIfPresent(String.self, forKey: .secret) ?? ""
        }

        private enum CodingKeys: String, CodingKey { case grants, secret }
    }

    /// An app that registered itself, such as Claude. Its ID carries these fields and a signature.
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
        /// The refresh token this one replaced. Seeing it again means it leaked, so the grant is revoked.
        var previousRefreshTokenHash: String?
        var resource: String?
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
        var loaded = store.load() ?? State()
        if loaded.secret.isEmpty {
            loaded.secret = Self.base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
            store.save(loaded)
        }
        state = loaded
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

    /// Registers a client without storing anything: its ID is its metadata plus an HMAC signature, so
    /// anyone can register but nobody can fill up Nag's storage.
    func register(name: String?, redirectURIs: [String]) -> Client {
        let issued = Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down))
        let secret = lock.withLock { state.secret }
        let id = Self.clientID(ClientFields(name: name, redirectURIs: redirectURIs, issued: Int(issued.timeIntervalSince1970)), secret: secret)
        return Client(id: id, name: name, redirectURIs: redirectURIs, issued: issued)
    }

    /// The client an ID was issued for, or nil when it isn't one of ours.
    func client(_ id: String) -> Client? {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let payload = Self.data(fromBase64URL: String(parts[0])),
              let mac = Self.data(fromBase64URL: String(parts[1])) else { return nil }
        let secret = lock.withLock { state.secret }
        guard let key = Self.key(secret),
              HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data(parts[0].utf8), using: key),
              let fields = try? JSONDecoder().decode(ClientFields.self, from: payload) else { return nil }
        return Client(id: id, name: fields.name, redirectURIs: fields.redirectURIs, issued: Date(timeIntervalSince1970: TimeInterval(fields.issued)))
    }

    /// Whether `id` is a signed client ID or belongs to a grant made before IDs were signed, whose
    /// refresh tokens keep working.
    func isKnownClient(_ id: String) -> Bool {
        client(id) != nil || lock.withLock { state.grants.contains { $0.clientID == id } }
    }

    private struct ClientFields: Codable {
        var name: String?
        var redirectURIs: [String]
        var issued: Int

        private enum CodingKeys: String, CodingKey {
            case name = "n", redirectURIs = "r", issued = "i"
        }
    }

    private static func key(_ secret: String) -> SymmetricKey? {
        data(fromBase64URL: secret).map { SymmetricKey(data: $0) }
    }

    private static func clientID(_ fields: ClientFields, secret: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let payload = base64URL((try? encoder.encode(fields)) ?? Data())
        guard let key = key(secret) else { return payload }
        return payload + "." + base64URL(Data(HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: key)))
    }

    /// Whether the user can approve `clientID`: it has a grant to replace, or there's room for a new one.
    func canGrant(clientID: String) -> Bool {
        lock.withLock { state.grants.contains { $0.clientID == clientID } || state.grants.count < Self.maxGrants }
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
    func exchange(code: String, verifier: String, clientID: String, redirectURI: String, resource: String? = nil) -> Result<Tokens, Failure> {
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
        if let resource, resource != issued.resource {
            return .failure(Failure(code: "invalid_target", description: "resource doesn't match the one that was approved."))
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
            refreshTokenHash: Self.hash(tokens.refreshToken),
            resource: issued.resource
        )
        var full = false
        change { state in
            // Approving an app again replaces its earlier grant; a new app never pushes another one out.
            state.grants.removeAll { $0.clientID == client.id }
            guard state.grants.count < Self.maxGrants else {
                full = true
                return
            }
            state.grants.append(grant)
        }
        if full { return .failure(Failure(code: "temporarily_unavailable", description: "Too many apps are connected. Disconnect one in Nag's Settings.")) }
        return .success(tokens)
    }

    /// Trades a refresh token for new tokens. The old refresh and access tokens stop working.
    func refresh(_ refreshToken: String, clientID: String?, resource: String? = nil) -> Result<Tokens, Failure> {
        let tokens = newTokens()
        let hash = Self.hash(refreshToken)
        let date = now()
        var failure: Failure?
        change { state in
            // A spent token showing up again means someone kept a copy: end the grant (RFC 9700 4.14.2).
            if state.grants.contains(where: { $0.previousRefreshTokenHash == hash }) {
                state.grants.removeAll { $0.previousRefreshTokenHash == hash }
                failure = Failure(code: "invalid_grant", description: "The refresh token was already used, so the connection was ended. Connect again.")
                return
            }
            guard let index = state.grants.firstIndex(where: { $0.refreshTokenHash == hash }) else {
                failure = Failure(code: "invalid_grant", description: "The refresh token is unknown or was revoked.")
                return
            }
            if let clientID, clientID != state.grants[index].clientID {
                failure = Failure(code: "invalid_grant", description: "The refresh token was issued to another client.")
                return
            }
            if let resource, resource != state.grants[index].resource {
                failure = Failure(code: "invalid_target", description: "resource doesn't match the one that was approved.")
                return
            }
            state.grants[index].previousRefreshTokenHash = hash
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

    static func data(fromBase64URL text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
