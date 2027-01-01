import Foundation
import Testing
@testable import NagMCP

struct MCPOAuthTests {
    let fixture = MCPFixture()
    let token = "secret-token"
    let store = MCPOAuthMemoryStore()
    let redirect = "https://claude.ai/api/mcp/auth_callback"
    let verifier = "a-verifier-that-is-long-enough-for-pkce-0123456789"

    func handler(publicURL: String? = nil, oauth: MCPOAuth? = nil) -> MCPHTTPHandler {
        MCPHTTPHandler(server: fixture.server, token: token, oauth: oauth ?? MCPOAuth(store: store), publicURL: publicURL)
    }

    let host = ["Host": "nag.example.com", "X-Forwarded-Proto": "https"]

    func get(_ path: String, query: [String: String] = [:], headers: [String: String]? = nil, from handler: MCPHTTPHandler) -> HTTPResponse {
        handler.respond(to: HTTPRequest(method: "GET", path: path, query: query, headers: headers ?? host))
    }

    func postForm(_ path: String, _ fields: [String: String], origin: String? = nil, to handler: MCPHTTPHandler) -> HTTPResponse {
        var headers = host
        headers["Content-Type"] = "application/x-www-form-urlencoded"
        if let origin { headers["Origin"] = origin }
        let body = fields.map { "\(HTTPRequest.formEncode($0.key))=\(HTTPRequest.formEncode($0.value))" }.joined(separator: "&")
        return handler.respond(to: HTTPRequest(method: "POST", path: path, headers: headers, body: Data(body.utf8)))
    }

    func register(_ uris: [String] = ["https://claude.ai/api/mcp/auth_callback"], name: String = "Claude", with handler: MCPHTTPHandler) -> HTTPResponse {
        let body: JSONValue = ["client_name": .string(name), "redirect_uris": .array(uris.map(JSONValue.string))]
        return handler.respond(to: HTTPRequest(method: "POST", path: "/oauth/register", headers: host, body: body.encoded()))
    }

    func clientID(_ handler: MCPHTTPHandler) throws -> String {
        try #require(JSONValue.decode(register(with: handler).body)?["client_id"]?.stringValue)
    }

    func authorization(_ clientID: String) -> [String: String] {
        [
            "response_type": "code", "client_id": clientID, "redirect_uri": redirect,
            "code_challenge": MCPOAuth.codeChallenge(for: verifier), "code_challenge_method": "S256",
            "state": "xyz & more", "resource": "https://nag.example.com/mcp",
        ]
    }

    func query(_ location: String?) -> [String: String] {
        guard let location, let query = URLComponents(string: location)?.percentEncodedQuery else { return [:] }
        return HTTPRequest.formDecode(query)
    }

    /// Approves the client and returns the authorization code.
    func code(_ clientID: String, with handler: MCPHTTPHandler) throws -> String {
        var fields = authorization(clientID)
        fields["action"] = "allow"
        fields["connection_code"] = token
        let response = postForm("/oauth/authorize", fields, origin: "https://nag.example.com", to: handler)
        #expect(response.status == 302)
        return try #require(query(response.headers["Location"])["code"])
    }

    func exchange(_ fields: [String: String], with handler: MCPHTTPHandler) -> (HTTPResponse, JSONValue?) {
        let response = postForm("/oauth/token", fields, to: handler)
        return (response, JSONValue.decode(response.body))
    }

    func tokens(with handler: MCPHTTPHandler) throws -> (access: String, refresh: String, clientID: String) {
        let clientID = try clientID(handler)
        let code = try code(clientID, with: handler)
        let (_, body) = exchange(
            ["grant_type": "authorization_code", "code": code, "code_verifier": verifier, "client_id": clientID, "redirect_uri": redirect],
            with: handler
        )
        return (try #require(body?["access_token"]?.stringValue), try #require(body?["refresh_token"]?.stringValue), clientID)
    }

    func initialize(_ bearer: String, origin: String? = nil, with handler: MCPHTTPHandler) -> HTTPResponse {
        var headers = ["Authorization": "Bearer \(bearer)", "Content-Type": "application/json"]
        if let origin { headers["Origin"] = origin }
        let message: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]]
        return handler.respond(to: HTTPRequest(method: "POST", path: "/mcp", headers: headers, body: message.encoded()))
    }

    // MARK: - Metadata

    @Test func metadataFromHeaders() {
        let handler = handler()
        for path in ["/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp"] {
            let body = JSONValue.decode(get(path, from: handler).body)
            #expect(body?["resource"] == "https://nag.example.com/mcp")
            #expect(body?["authorization_servers"] == ["https://nag.example.com"])
        }
        let server = JSONValue.decode(get("/.well-known/oauth-authorization-server", headers: ["Host": "127.0.0.1:4747"], from: handler).body)
        #expect(server?["issuer"] == "http://127.0.0.1:4747")
        #expect(server?["token_endpoint"] == "http://127.0.0.1:4747/oauth/token")
        #expect(server?["code_challenge_methods_supported"] == ["S256"])

        let forwarded = ["Host": "localhost:4747", "X-Forwarded-Host": "tunnel.example", "X-Forwarded-Proto": "https"]
        let viaTunnel = JSONValue.decode(get("/.well-known/oauth-authorization-server/mcp", headers: forwarded, from: handler).body)
        #expect(viaTunnel?["authorization_endpoint"] == "https://tunnel.example/oauth/authorize")
    }

    @Test func metadataFromPublicURL() {
        let handler = handler(publicURL: "https://nag.mine.dev/")
        let body = JSONValue.decode(get("/.well-known/oauth-protected-resource", from: handler).body)
        #expect(body?["resource"] == "https://nag.mine.dev/mcp")
        let server = JSONValue.decode(get("/.well-known/oauth-authorization-server", from: handler).body)
        #expect(server?["registration_endpoint"] == "https://nag.mine.dev/oauth/register")
    }

    // MARK: - Registration

    @Test func registration() {
        let handler = handler()
        let response = register(with: handler)
        #expect(response.status == 201)
        let body = JSONValue.decode(response.body)
        #expect(body?["client_name"] == "Claude")
        #expect(body?["token_endpoint_auth_method"] == "none")
        #expect(body?["client_id"]?.stringValue?.isEmpty == false)

        #expect(register(["http://localhost:3000/callback"], with: handler).status == 201)
        #expect(register(["http://evil.example/callback"], with: handler).status == 400)
        #expect(register(["https://ok.example/cb", "javascript:alert(1)"], with: handler).status == 400)
        #expect(register([], with: handler).status == 400)
        #expect(JSONValue.decode(register(["http://evil.example/cb"], with: handler).body)?["error"] == "invalid_redirect_uri")
    }

    // MARK: - Authorization

    @Test func authorizePageAndBadRequests() throws {
        let handler = handler()
        let clientID = try clientID(handler)
        let page = get("/oauth/authorize", query: authorization(clientID), from: handler)
        #expect(page.status == 200)
        #expect(page.headers["Content-Type"] == "text/html; charset=utf-8")
        let html = String(decoding: page.body, as: UTF8.self)
        #expect(html.contains("Connect Claude to Nag"))
        #expect(html.contains("xyz &amp; more"))
        #expect(html.contains("name=\"connection_code\""))

        var unknown = authorization(clientID)
        unknown["client_id"] = "nope"
        let unknownResponse = get("/oauth/authorize", query: unknown, from: handler)
        #expect(unknownResponse.status == 400)
        #expect(unknownResponse.headers["Location"] == nil)

        var mismatched = authorization(clientID)
        mismatched["redirect_uri"] = "https://evil.example/cb"
        let mismatchedResponse = get("/oauth/authorize", query: mismatched, from: handler)
        #expect(mismatchedResponse.status == 400)
        #expect(mismatchedResponse.headers["Location"] == nil)

        var noPKCE = authorization(clientID)
        noPKCE["code_challenge_method"] = nil
        let noPKCEResponse = get("/oauth/authorize", query: noPKCE, from: handler)
        #expect(noPKCEResponse.status == 302)
        #expect(query(noPKCEResponse.headers["Location"])["error"] == "invalid_request")
    }

    @Test func escapesTheClientName() throws {
        let handler = handler()
        let body = JSONValue.decode(register(name: "<script>x</script>", with: handler).body)
        let clientID = try #require(body?["client_id"]?.stringValue)
        let html = String(decoding: get("/oauth/authorize", query: authorization(clientID), from: handler).body, as: UTF8.self)
        #expect(!html.contains("<script>"))
        #expect(html.contains("&lt;script&gt;"))
    }

    @Test func wrongCodesThenLockout() throws {
        let handler = handler()
        let clientID = try clientID(handler)
        var fields = authorization(clientID)
        fields["action"] = "allow"
        fields["connection_code"] = "wrong"
        for _ in 0..<5 {
            let response = postForm("/oauth/authorize", fields, to: handler)
            #expect(response.status == 401)
            #expect(String(decoding: response.body, as: UTF8.self).contains("isn’t right"))
        }
        fields["connection_code"] = token
        // A right code gets through even while wrong ones are being refused.
        #expect(postForm("/oauth/authorize", fields, to: handler).status == 302)
        fields["connection_code"] = "wrong"
        let locked = postForm("/oauth/authorize", fields, to: handler)
        #expect(locked.status == 429)
        #expect(locked.headers["Location"] == nil)
    }

    @Test func lockoutEndsAfterTheWindow() throws {
        let clock = Clock()
        let handler = handler(oauth: MCPOAuth(store: store, now: { clock.now }))
        let clientID = try clientID(handler)
        var fields = authorization(clientID)
        fields["action"] = "allow"
        fields["connection_code"] = "wrong"
        for _ in 0..<5 { _ = postForm("/oauth/authorize", fields, to: handler) }
        #expect(postForm("/oauth/authorize", fields, to: handler).status == 429)
        clock.advance(15 * 60 + 1)
        #expect(postForm("/oauth/authorize", fields, to: handler).status == 401)
    }

    @Test func allowAndDeny() throws {
        let handler = handler()
        let clientID = try clientID(handler)
        var fields = authorization(clientID)
        fields["action"] = "allow"
        fields["connection_code"] = token
        let allowed = postForm("/oauth/authorize", fields, to: handler)
        #expect(allowed.status == 302)
        let location = try #require(allowed.headers["Location"])
        #expect(location.hasPrefix(redirect + "?"))
        #expect(query(location)["state"] == "xyz & more")
        #expect(query(location)["code"] != nil)

        fields["action"] = "deny"
        let denied = postForm("/oauth/authorize", fields, to: handler)
        #expect(query(denied.headers["Location"]) == ["error": "access_denied", "state": "xyz & more"])
    }

    @Test func redirectKeepsAnExistingQuery() {
        let response = MCPHTTPHandler.redirect("https://app.example/cb?x=1", ["code": "abc", "state": nil])
        #expect(response.headers["Location"] == "https://app.example/cb?x=1&code=abc")
    }

    @Test func formOrigins() throws {
        let handler = handler()
        let clientID = try clientID(handler)
        var fields = authorization(clientID)
        fields["action"] = "allow"
        fields["connection_code"] = token
        #expect(postForm("/oauth/authorize", fields, origin: "https://nag.example.com", to: handler).status == 302)
        #expect(postForm("/oauth/authorize", fields, origin: "null", to: handler).status == 302)
        #expect(postForm("/oauth/authorize", fields, origin: "https://evil.example", to: handler).status == 403)
        #expect(initialize(token, origin: "https://nag.example.com", with: handler).status == 403)
    }

    // MARK: - Tokens

    @Test func exchangesCodesWithPKCE() throws {
        let handler = handler()
        let clientID = try clientID(handler)

        let wrongVerifier = try code(clientID, with: handler)
        let (wrong, wrongBody) = exchange(["grant_type": "authorization_code", "code": wrongVerifier, "code_verifier": "nope", "client_id": clientID, "redirect_uri": redirect], with: handler)
        #expect(wrong.status == 400)
        #expect(wrongBody?["error"] == "invalid_grant")

        let code = try code(clientID, with: handler)
        let fields = ["grant_type": "authorization_code", "code": code, "code_verifier": verifier, "client_id": clientID, "redirect_uri": redirect]
        let (response, body) = exchange(fields, with: handler)
        #expect(response.status == 200)
        #expect(response.headers["Cache-Control"] == "no-store")
        #expect(body?["token_type"] == "Bearer")
        #expect(body?["expires_in"] == 86400)
        #expect(body?["refresh_token"]?.stringValue != nil)

        let (reused, reusedBody) = exchange(fields, with: handler)
        #expect(reused.status == 400)
        #expect(reusedBody?["error"] == "invalid_grant")

        #expect(exchange(["grant_type": "password"], with: handler).1?["error"] == "unsupported_grant_type")
        #expect(exchange(["grant_type": "authorization_code", "code": "x"], with: handler).1?["error"] == "invalid_request")
        #expect(exchange(["grant_type": "refresh_token", "refresh_token": "x", "client_id": "nope"], with: handler).1?["error"] == "invalid_client")
    }

    @Test func acceptsJSONTokenRequests() throws {
        let handler = handler()
        let clientID = try clientID(handler)
        let code = try code(clientID, with: handler)
        let body: JSONValue = [
            "grant_type": "authorization_code", "code": .string(code), "code_verifier": .string(verifier),
            "client_id": .string(clientID), "redirect_uri": .string(redirect),
        ]
        let response = handler.respond(to: HTTPRequest(method: "POST", path: "/oauth/token", headers: ["Content-Type": "application/json"], body: body.encoded()))
        #expect(response.status == 200)
    }

    @Test func codeExchangeRequiresClientAndRedirect() throws {
        let handler = handler()
        let clientID = try clientID(handler)
        let full = ["grant_type": "authorization_code", "code_verifier": verifier, "client_id": clientID, "redirect_uri": redirect]
        for omitted in ["client_id", "redirect_uri"] {
            var fields = full
            fields["code"] = try code(clientID, with: handler)
            fields[omitted] = nil
            let (response, body) = exchange(fields, with: handler)
            #expect(response.status == 400)
            #expect(body?["error"] == "invalid_request")
        }
    }

    // MARK: - Lockout and registration limits

    @Test func resetFailuresClearsLockout() throws {
        let oauth = MCPOAuth(store: store)
        let handler = handler(oauth: oauth)
        let clientID = try clientID(handler)
        var fields = authorization(clientID)
        fields["action"] = "allow"
        fields["connection_code"] = "wrong"
        for _ in 0..<5 { _ = postForm("/oauth/authorize", fields, to: handler) }
        #expect(postForm("/oauth/authorize", fields, to: handler).status == 429)
        oauth.resetFailures()
        #expect(postForm("/oauth/authorize", fields, to: handler).status == 401)
    }

    @Test func lockoutIsSharedAcrossClients() throws {
        let handler = handler()
        for _ in 0..<5 {
            var fields = authorization(try clientID(handler))
            fields["action"] = "allow"
            fields["connection_code"] = "wrong"
            #expect(postForm("/oauth/authorize", fields, to: handler).status == 401)
        }
        var fields = authorization(try clientID(handler))
        fields["action"] = "allow"
        fields["connection_code"] = "wrong"
        #expect(postForm("/oauth/authorize", fields, to: handler).status == 429)
        fields["connection_code"] = token
        #expect(postForm("/oauth/authorize", fields, to: handler).status == 302)
    }

    @Test func clientIDsAreSignedAndStoreNothing() throws {
        let oauth = MCPOAuth(store: store)
        let handler = handler(oauth: oauth)
        let id = try clientID(handler)
        #expect(oauth.client(id)?.name == "Claude")
        #expect(oauth.client(id)?.redirectURIs == [redirect])
        #expect(store.load()?.grants.isEmpty == true)

        // Another server's secret, a changed payload and a changed signature are all refused.
        #expect(MCPOAuth(store: MCPOAuthMemoryStore()).client(id) == nil)
        let parts = id.split(separator: ".").map(String.init)
        let forged = MCPOAuth.base64URL(Data(#"{"n":"Claude","r":["https://evil.example/cb"],"i":1}"#.utf8))
        #expect(oauth.client(forged + "." + parts[1]) == nil)
        #expect(oauth.client(parts[0] + "." + String(parts[1].reversed())) == nil)
        #expect(oauth.client(parts[0]) == nil)
        #expect(oauth.client("nope") == nil)

        // The secret is saved, so IDs still verify after a restart.
        #expect(MCPOAuth(store: store).client(id) != nil)
    }

    @Test func savedStateFromBeforeSignedIDsStillLoads() throws {
        let old = Data(#"{"clients":[],"grants":[]}"#.utf8)
        let state = try JSONDecoder().decode(MCPOAuth.State.self, from: old)
        #expect(state.secret.isEmpty)
        let oauth = MCPOAuth(store: MCPOAuthMemoryStore(state))
        #expect(oauth.client(oauth.register(name: nil, redirectURIs: [redirect]).id) != nil)
    }

    @Test func registrationRejectsOversizeMetadata() {
        let handler = handler()
        let long = "https://claude.ai/" + String(repeating: "a", count: MCPOAuth.maxRedirectURILength)
        let tooLong = register([long], with: handler)
        #expect(tooLong.status == 400)
        #expect(JSONValue.decode(tooLong.body)?["error"] == "invalid_redirect_uri")
        let many = (0...MCPOAuth.maxRedirectURIs).map { "https://claude.ai/cb\($0)" }
        #expect(register(many, with: handler).status == 400)
        #expect(register(Array(many.prefix(MCPOAuth.maxRedirectURIs)), with: handler).status == 201)
        let body = JSONValue.decode(register(name: String(repeating: "n", count: 500), with: handler).body)
        #expect(body?["client_name"]?.stringValue?.count == MCPHTTPHandler.maxClientNameLength)
    }

    @Test func registeringManyClientsNeverRefuses() throws {
        let handler = handler()
        for _ in 0..<200 { #expect(register(with: handler).status == 201) }
        #expect(store.load()?.grants.isEmpty == true)
    }

    @Test func aNewAppIsRefusedAtTheGrantLimitButAReauthorizationReplaces() throws {
        let oauth = MCPOAuth(store: store)
        let handler = handler(oauth: oauth)
        var first: String?
        for index in 0..<MCPOAuth.maxGrants {
            let id = try #require(JSONValue.decode(register(name: "App \(index)", with: handler).body)?["client_id"]?.stringValue)
            first = first ?? id
            let code = try code(id, with: handler)
            #expect(exchange(["grant_type": "authorization_code", "code": code, "code_verifier": verifier, "client_id": id, "redirect_uri": redirect], with: handler).0.status == 200)
        }
        #expect(oauth.grants.count == MCPOAuth.maxGrants)

        var fields = authorization(try clientID(handler))
        fields["action"] = "allow"
        fields["connection_code"] = token
        let refused = postForm("/oauth/authorize", fields, to: handler)
        #expect(refused.status == 409)
        #expect(String(decoding: refused.body, as: UTF8.self).contains("Disconnect one in Nag"))
        #expect(oauth.grants.count == MCPOAuth.maxGrants)

        let again = try code(try #require(first), with: handler)
        let fresh = exchange(["grant_type": "authorization_code", "code": again, "code_verifier": verifier, "client_id": try #require(first), "redirect_uri": redirect], with: handler)
        #expect(fresh.0.status == 200)
        #expect(oauth.grants.count == MCPOAuth.maxGrants)
        #expect(oauth.grants.filter { $0.clientID == first }.count == 1)
    }

    @Test func reusingASpentRefreshTokenRevokesTheGrant() throws {
        let oauth = MCPOAuth(store: store)
        let handler = handler(oauth: oauth)
        let (_, refresh, clientID) = try tokens(with: handler)
        let (_, body) = exchange(["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientID], with: handler)
        let newAccess = try #require(body?["access_token"]?.stringValue)
        let newRefresh = try #require(body?["refresh_token"]?.stringValue)

        #expect(exchange(["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientID], with: handler).1?["error"] == "invalid_grant")
        #expect(oauth.grants.isEmpty)
        #expect(initialize(newAccess, with: handler).status == 401)
        #expect(exchange(["grant_type": "refresh_token", "refresh_token": newRefresh], with: handler).1?["error"] == "invalid_grant")
    }

    @Test func resourceIsValidatedWhenGiven() throws {
        let handler = handler()
        let clientID = try clientID(handler)
        var wrong = authorization(clientID)
        wrong["resource"] = "https://attacker.example/mcp"
        let response = get("/oauth/authorize", query: wrong, from: handler)
        #expect(response.status == 302)
        #expect(query(response.headers["Location"])["error"] == "invalid_target")

        var omitted = authorization(clientID)
        omitted["resource"] = nil
        #expect(get("/oauth/authorize", query: omitted, from: handler).status == 200)

        // The token request can name a resource too; it has to be the approved one.
        let code = try code(clientID, with: handler)
        var fields = ["grant_type": "authorization_code", "code": code, "code_verifier": verifier, "client_id": clientID, "redirect_uri": redirect]
        fields["resource"] = "https://attacker.example/mcp"
        #expect(exchange(fields, with: handler).1?["error"] == "invalid_target")

        let (_, refresh, refreshClient) = try tokens(with: handler)
        let mismatch = exchange(["grant_type": "refresh_token", "refresh_token": refresh, "client_id": refreshClient, "resource": "https://attacker.example/mcp"], with: handler)
        #expect(mismatch.1?["error"] == "invalid_target")
        let match = exchange(["grant_type": "refresh_token", "refresh_token": refresh, "client_id": refreshClient, "resource": "https://nag.example.com/mcp"], with: handler)
        #expect(match.0.status == 200)
    }

    @Test func consentPageShowsTheRedirectHostAndAllowComesFirst() throws {
        let handler = handler()
        let clientID = try clientID(handler)
        let html = String(decoding: get("/oauth/authorize", query: authorization(clientID), from: handler).body, as: UTF8.self)
        #expect(html.contains("It will send you back to <strong>claude.ai</strong>."))
        let allow = try #require(html.range(of: "value=\"allow\""))
        let deny = try #require(html.range(of: "value=\"deny\""))
        #expect(allow.lowerBound < deny.lowerBound)
    }

    @Test func accessTokensAndTheStaticTokenBothWork() throws {
        let handler = handler()
        let (access, _, _) = try tokens(with: handler)
        #expect(initialize(access, with: handler).status == 200)
        #expect(initialize(token, with: handler).status == 200)
        let rejected = initialize("nope", with: handler)
        #expect(rejected.status == 401)
        #expect(rejected.headers["WWW-Authenticate"] == "Bearer resource_metadata=\"http://localhost/.well-known/oauth-protected-resource\"")
    }

    @Test func nagsFromOAuthClientsUseTheRegisteredName() throws {
        let handler = handler()
        let (access, _, _) = try tokens(with: handler)
        let message: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "create_nag", "arguments": ["title": "From Claude"]]]
        let headers = ["Authorization": "Bearer \(access)", "Content-Type": "application/json"]
        #expect(handler.respond(to: HTTPRequest(method: "POST", path: "/mcp", headers: headers, body: message.encoded())).status == 200)
        #expect(fixture.store.load().tasks.first?.source == "Claude")
    }

    @Test func refreshRotates() throws {
        let handler = handler()
        let (access, refresh, clientID) = try tokens(with: handler)
        let (response, body) = exchange(["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientID], with: handler)
        #expect(response.status == 200)
        let newAccess = try #require(body?["access_token"]?.stringValue)
        let newRefresh = try #require(body?["refresh_token"]?.stringValue)
        #expect(newRefresh != refresh)

        #expect(initialize(access, with: handler).status == 401)
        #expect(initialize(newAccess, with: handler).status == 200)
        #expect(exchange(["grant_type": "refresh_token", "refresh_token": newRefresh], with: handler).0.status == 200)
        // Replaying the spent token ends the grant; reuse is covered in reusingASpentRefreshTokenRevokesTheGrant.
        #expect(exchange(["grant_type": "refresh_token", "refresh_token": refresh], with: handler).1?["error"] == "invalid_grant")
    }

    @Test func accessTokensExpire() throws {
        let clock = Clock()
        let handler = handler(oauth: MCPOAuth(store: store, now: { clock.now }))
        let (access, refresh, _) = try tokens(with: handler)
        clock.advance(MCPOAuth.accessTokenLifetime + 1)
        #expect(initialize(access, with: handler).status == 401)
        #expect(exchange(["grant_type": "refresh_token", "refresh_token": refresh], with: handler).0.status == 200)
    }

    @Test func revokedGrantsStopWorking() throws {
        let oauth = MCPOAuth(store: store)
        let changes = Counter()
        oauth.setOnChange { changes.increment() }
        let handler = handler(oauth: oauth)
        let (access, refresh, _) = try tokens(with: handler)
        let grant = try #require(oauth.grants.first)
        #expect(grant.clientName == "Claude")
        #expect(changes.value == 1)

        oauth.revoke(grantID: grant.id)
        #expect(oauth.grants.isEmpty)
        #expect(changes.value == 2)
        let rejected = initialize(access, with: handler)
        #expect(rejected.status == 401)
        #expect(rejected.headers["WWW-Authenticate"]?.contains("resource_metadata=") == true)
        #expect(exchange(["grant_type": "refresh_token", "refresh_token": refresh], with: handler).1?["error"] == "invalid_grant")

        let (second, _, _) = try tokens(with: handler)
        oauth.revokeAll()
        #expect(initialize(second, with: handler).status == 401)
    }

    @Test func grantsSurviveARestartAsHashes() throws {
        let (access, refresh, _) = try tokens(with: handler())
        let saved = try #require(store.load())
        #expect(saved.grants.count == 1)
        let encoded = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        #expect(!encoded.contains(access))
        #expect(!encoded.contains(refresh))

        let restarted = handler()
        #expect(initialize(access, with: restarted).status == 200)
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { date } }
        func advance(_ interval: TimeInterval) { lock.withLock { date += interval } }
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }
}
