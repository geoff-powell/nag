import Foundation

/// The OAuth endpoints that let Claude and ChatGPT connectors sign in, following the MCP authorization
/// spec (2025-06-18): protected resource metadata (RFC 9728), authorization server metadata (RFC 8414),
/// dynamic client registration (RFC 7591), and the authorization code flow with PKCE.
extension MCPHTTPHandler {
    static let protectedResourceMetadataPath = "/.well-known/oauth-protected-resource"
    static let authorizationServerMetadataPath = "/.well-known/oauth-authorization-server"
    static let registerPath = "/oauth/register"
    static let authorizePath = "/oauth/authorize"
    static let tokenPath = "/oauth/token"
    static let maxClientNameLength = 100

    /// Answers OAuth requests, or returns `nil` for anything else.
    func respondToOAuth(_ request: HTTPRequest) -> HTTPResponse? {
        switch request.path {
        case Self.protectedResourceMetadataPath, Self.protectedResourceMetadataPath + Self.path:
            guard request.method == "GET" else { return .text(405, "Use GET.", headers: ["Allow": "GET"]) }
            let base = baseURL(for: request)
            return .json(200, [
                "resource": .string(base + Self.path),
                "authorization_servers": [.string(base)],
                "bearer_methods_supported": ["header"],
                "resource_name": "Nag",
            ])
        case Self.authorizationServerMetadataPath, Self.authorizationServerMetadataPath + Self.path:
            guard request.method == "GET" else { return .text(405, "Use GET.", headers: ["Allow": "GET"]) }
            let base = baseURL(for: request)
            return .json(200, [
                "issuer": .string(base),
                "authorization_endpoint": .string(base + Self.authorizePath),
                "token_endpoint": .string(base + Self.tokenPath),
                "registration_endpoint": .string(base + Self.registerPath),
                "response_types_supported": ["code"],
                "grant_types_supported": ["authorization_code", "refresh_token"],
                "code_challenge_methods_supported": ["S256"],
                "token_endpoint_auth_methods_supported": ["none"],
            ])
        case Self.registerPath:
            guard request.method == "POST" else { return .text(405, "Use POST.", headers: ["Allow": "POST"]) }
            return register(request)
        case Self.authorizePath:
            switch request.method {
            case "GET": return authorize(request)
            case "POST": return approve(request)
            default: return .text(405, "Use GET or POST.", headers: ["Allow": "GET, POST"])
            }
        case Self.tokenPath:
            guard request.method == "POST" else { return .text(405, "Use POST.", headers: ["Allow": "POST"]) }
            return token(request)
        default:
            return nil
        }
    }

    // MARK: - Base URL

    static func normalizedPublicURL(_ url: String?) -> String? {
        guard var url = url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else { return nil }
        while url.hasSuffix("/") { url.removeLast() }
        return url.isEmpty ? nil : url
    }

    /// The configured public URL, or else the scheme and host the request was sent to, as forwarded by a
    /// tunnel or proxy.
    func baseURL(for request: HTTPRequest) -> String {
        if let publicURL { return publicURL }
        func first(_ header: String) -> String? {
            request.headers[header]?.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let scheme = first("x-forwarded-proto").flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? "http"
        let host = first("x-forwarded-host").flatMap { $0.isEmpty ? nil : $0 } ?? request.headers["host"] ?? "localhost"
        return "\(scheme)://\(host)"
    }

    // MARK: - Registration

    private func register(_ request: HTTPRequest) -> HTTPResponse {
        guard let metadata = JSONValue.decode(request.body)?.objectValue else {
            return Self.oauthError("invalid_client_metadata", "Send client metadata as a JSON object.")
        }
        guard case .array(let values) = metadata["redirect_uris"], !values.isEmpty else {
            return Self.oauthError("invalid_redirect_uri", "redirect_uris needs at least one URI.")
        }
        guard values.count <= MCPOAuth.maxRedirectURIs else {
            return Self.oauthError("invalid_redirect_uri", "Register at most \(MCPOAuth.maxRedirectURIs) redirect URIs.")
        }
        var redirectURIs: [String] = []
        for value in values {
            guard let uri = value.stringValue, uri.utf8.count <= MCPOAuth.maxRedirectURILength, Self.isAllowedRedirectURI(uri) else {
                return Self.oauthError("invalid_redirect_uri", "Redirect URIs must be https, or http on localhost, without a fragment, and at most \(MCPOAuth.maxRedirectURILength) bytes.")
            }
            redirectURIs.append(uri)
        }
        let name = metadata["client_name"]?.stringValue
            .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxClientNameLength)) }
            .flatMap { $0.isEmpty ? nil : $0 }

        // Nothing is stored: the client ID carries the metadata, signed, so registering can't fill anything up.
        let client = oauth.register(name: name, redirectURIs: redirectURIs)
        var body: [String: JSONValue] = [
            "client_id": .string(client.id),
            "client_id_issued_at": .int(Int(client.issued.timeIntervalSince1970)),
            "redirect_uris": .array(redirectURIs.map(JSONValue.string)),
            "token_endpoint_auth_method": "none",
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
        ]
        if let name { body["client_name"] = .string(name) }
        return .json(201, .object(body))
    }

    static func isAllowedRedirectURI(_ uri: String) -> Bool {
        guard let components = URLComponents(string: uri), components.fragment == nil,
              let host = components.host?.lowercased(), !host.isEmpty else { return false }
        switch components.scheme?.lowercased() {
        case "https": return true
        case "http": return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        default: return false
        }
    }

    // MARK: - Authorization

    /// What a client asked for when it sent the user to approve it.
    struct AuthorizationRequest {
        var client: MCPOAuth.Client
        var redirectURI: String
        var codeChallenge: String
        var state: String?
        var resource: String?
        /// The parameters to carry through the approval form.
        var fields: [String: String]
    }

    /// Checks an authorization request. Problems with the client or redirect URI get an error page, since
    /// there's nowhere trustworthy to redirect to; other problems redirect back to the client.
    private enum Validation {
        case valid(AuthorizationRequest)
        case invalid(HTTPResponse)
    }

    private func validate(_ parameters: [String: String], for request: HTTPRequest) -> Validation {
        guard let clientID = parameters["client_id"], let client = oauth.client(clientID) else {
            return .invalid(Self.page(400, title: "Can't connect", message: "This app isn't registered with Nag. Try adding the connector again."))
        }
        guard let redirectURI = parameters["redirect_uri"], client.redirectURIs.contains(redirectURI) else {
            return .invalid(Self.page(400, title: "Can't connect", message: "The app's redirect address doesn't match the one it registered."))
        }
        let state = parameters["state"]
        guard parameters["response_type"] == "code" else {
            return .invalid(Self.redirect(redirectURI, ["error": "unsupported_response_type", "state": state]))
        }
        guard let challenge = parameters["code_challenge"], !challenge.isEmpty, parameters["code_challenge_method"] == "S256" else {
            return .invalid(Self.redirect(redirectURI, ["error": "invalid_request", "error_description": "PKCE with S256 is required.", "state": state]))
        }
        // Tokens are only good for Nag, so a request naming another resource is refused (RFC 8707).
        if let resource = parameters["resource"], resource != baseURL(for: request) + Self.path {
            return .invalid(Self.redirect(redirectURI, ["error": "invalid_target", "error_description": "resource must be this server's MCP endpoint.", "state": state]))
        }
        let names = ["response_type", "client_id", "redirect_uri", "code_challenge", "code_challenge_method", "state", "resource", "scope"]
        return .valid(AuthorizationRequest(
            client: client,
            redirectURI: redirectURI,
            codeChallenge: challenge,
            state: state,
            resource: parameters["resource"],
            fields: parameters.filter { names.contains($0.key) }
        ))
    }

    private func authorize(_ request: HTTPRequest) -> HTTPResponse {
        switch validate(request.query, for: request) {
        case .invalid(let response): response
        case .valid(let authorization): Self.approvalPage(authorization, error: nil)
        }
    }

    /// The approval form's submission: Deny, or Allow with the connection code.
    private func approve(_ request: HTTPRequest) -> HTTPResponse {
        // A page elsewhere could otherwise submit the form and guess codes with the user's browser.
        if let origin = request.headers["origin"], !isSameHost(origin, as: request) {
            return Self.page(403, title: "Can't connect", message: "Approve connections from Nag's own page.")
        }
        let form = HTTPRequest.formDecode(String(decoding: request.body, as: UTF8.self))
        let authorization: AuthorizationRequest
        switch validate(form, for: request) {
        case .invalid(let response): return response
        case .valid(let valid): authorization = valid
        }
        guard form["action"] == "allow" else {
            return Self.redirect(authorization.redirectURI, ["error": "access_denied", "state": authorization.state])
        }
        // The code is checked first, so a right one always works. Wrong ones are counted, and once there are
        // too many they get the lockout page instead of another try. The code is a 256-bit random token, so
        // this only slows guessing down; it can't be what keeps Nag safe, and it mustn't let a stranger lock
        // the owner out.
        guard Self.matches(form["connection_code"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", token: token) else {
            if oauth.isLockedOut() {
                return Self.page(429, title: "Too many tries", message: "Too many wrong connection codes. Wait 15 minutes, or rotate the connection code in Nag (Settings, AI assistants, New token), then try again.")
            }
            oauth.recordFailure()
            return Self.approvalPage(authorization, error: "That connection code isn’t right.", status: 401)
        }
        guard oauth.canGrant(clientID: authorization.client.id) else {
            return Self.approvalPage(authorization, error: "Too many apps are connected. Disconnect one in Nag’s Settings, under AI assistants, then try again.", status: 409)
        }
        let code = oauth.issueCode(
            clientID: authorization.client.id,
            redirectURI: authorization.redirectURI,
            codeChallenge: authorization.codeChallenge,
            resource: authorization.resource
        )
        return Self.redirect(authorization.redirectURI, ["code": code, "state": authorization.state])
    }

    /// Whether an `Origin` is this server as the browser sees it. `null` (an opaque origin, such as after
    /// a redirect) is allowed, since the connection code still has to be right.
    func isSameHost(_ origin: String, as request: HTTPRequest) -> Bool {
        if origin == "null" { return true }
        guard let originHost = URL(string: origin)?.host()?.lowercased(),
              let baseHost = URL(string: baseURL(for: request))?.host()?.lowercased() else { return false }
        return originHost == baseHost
    }

    /// Sends the browser back to the client with `parameters` added to the redirect URI's query.
    static func redirect(_ uri: String, _ parameters: [String: String?]) -> HTTPResponse {
        let added = parameters.compactMap { name, value in value.map { (name, $0) } }
            .sorted { $0.0 < $1.0 }
            .map { "\(HTTPRequest.formEncode($0.0))=\(HTTPRequest.formEncode($0.1))" }
            .joined(separator: "&")
        let separator = !uri.contains("?") ? "?" : uri.hasSuffix("?") || uri.hasSuffix("&") ? "" : "&"
        let location = added.isEmpty ? uri : uri + separator + added
        return HTTPResponse(status: 302, headers: ["Location": location, "Cache-Control": "no-store"])
    }

    // MARK: - Tokens

    private func token(_ request: HTTPRequest) -> HTTPResponse {
        let parameters: [String: String]
        if request.headers["content-type"]?.lowercased().contains("application/json") == true {
            parameters = (JSONValue.decode(request.body)?.objectValue ?? [:]).compactMapValues(\.stringValue)
        } else {
            parameters = HTTPRequest.formDecode(String(decoding: request.body, as: UTF8.self))
        }
        let clientID = parameters["client_id"]
        if let clientID, !oauth.isKnownClient(clientID) {
            return Self.oauthError("invalid_client", "Unknown client.")
        }

        let result: Result<MCPOAuth.Tokens, MCPOAuth.Failure>
        switch parameters["grant_type"] {
        case "authorization_code":
            guard let code = parameters["code"], let verifier = parameters["code_verifier"] else {
                return Self.oauthError("invalid_request", "code and code_verifier are required.")
            }
            guard let clientID, let redirectURI = parameters["redirect_uri"] else {
                return Self.oauthError("invalid_request", "client_id and redirect_uri are required.")
            }
            result = oauth.exchange(code: code, verifier: verifier, clientID: clientID, redirectURI: redirectURI, resource: parameters["resource"])
        case "refresh_token":
            guard let refreshToken = parameters["refresh_token"] else {
                return Self.oauthError("invalid_request", "refresh_token is required.")
            }
            result = oauth.refresh(refreshToken, clientID: clientID, resource: parameters["resource"])
        case nil:
            return Self.oauthError("invalid_request", "grant_type is required.")
        default:
            return Self.oauthError("unsupported_grant_type", "Use authorization_code or refresh_token.")
        }
        switch result {
        case .success(let tokens):
            return .json(200, [
                "access_token": .string(tokens.accessToken),
                "token_type": "Bearer",
                "expires_in": .int(tokens.expiresIn),
                "refresh_token": .string(tokens.refreshToken),
            ])
        case .failure(let failure):
            return Self.oauthError(failure.code, failure.description)
        }
    }

    static func oauthError(_ code: String, _ description: String) -> HTTPResponse {
        .json(400, ["error": .string(code), "error_description": .string(description)])
    }

    // MARK: - Pages

    private static func approvalPage(_ authorization: AuthorizationRequest, error: String?, status: Int = 200) -> HTTPResponse {
        let name = escape(authorization.client.name ?? "An app")
        let destination = URLComponents(string: authorization.redirectURI)?.host.map { "It will send you back to <strong>\(escape($0))</strong>." } ?? ""
        let hidden = authorization.fields.sorted { $0.key < $1.key }
            .map { "<input type=\"hidden\" name=\"\(escape($0.key))\" value=\"\(escape($0.value))\">" }
            .joined(separator: "\n")
        let errorHTML = error.map { "<p class=\"error\" role=\"alert\">\(escape($0))</p>" } ?? ""
        let content = """
            <h1>Connect \(name) to Nag</h1>
            <p>\(name) will be able to add, list, finish and snooze your nags, and read and change your task lists. \(destination)</p>
            <form method="post" action="\(authorizePath)">
            \(hidden)
            <label for="code">Connection code</label>
            <input id="code" type="password" name="connection_code" autocomplete="off" autofocus>
            <p class="hint">The token in Nag’s Settings on your Mac, under AI assistants.</p>
            \(errorHTML)
            <div class="buttons">
            <button type="submit" name="action" value="allow" class="primary">Allow</button>
            <button type="submit" name="action" value="deny">Deny</button>
            </div>
            </form>
            """
        return html(status, title: "Connect \(name) to Nag", content: content)
    }

    static func page(_ status: Int, title: String, message: String) -> HTTPResponse {
        html(status, title: escape(title), content: "<h1>\(escape(title))</h1>\n<p>\(escape(message))</p>")
    }

    /// `title` and `content` must already be escaped.
    private static func html(_ status: Int, title: String, content: String) -> HTTPResponse {
        let document = """
            <!doctype html>
            <html lang="en">
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>\(title)</title>
            <style>
            :root { color-scheme: light dark; font-family: -apple-system, system-ui, sans-serif; }
            body { max-width: 26rem; margin: 3rem auto; padding: 0 1.25rem; line-height: 1.4; }
            h1 { font-size: 1.4rem; }
            label { display: block; font-weight: 600; margin-top: 1.5rem; }
            input[type=password] { width: 100%; box-sizing: border-box; font: inherit; padding: 0.5rem; margin-top: 0.4rem; }
            .hint { color: GrayText; font-size: 0.9rem; margin-top: 0.4rem; }
            .error { color: #d70015; }
            .buttons { display: flex; flex-direction: row-reverse; gap: 0.75rem; justify-content: flex-start; margin-top: 1.5rem; }
            button { font: inherit; padding: 0.5rem 1.25rem; }
            .primary { font-weight: 600; }
            </style>
            </head>
            <body>
            \(content)
            </body>
            </html>
            """
        return HTTPResponse(status: status, headers: [
            "Content-Type": "text/html; charset=utf-8",
            "Cache-Control": "no-store",
            "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
            "X-Frame-Options": "DENY",
        ], body: Data(document.utf8))
    }

    static func escape(_ text: String) -> String {
        var escaped = ""
        for character in text {
            switch character {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            case "'": escaped += "&#39;"
            default: escaped.append(character)
            }
        }
        return escaped
    }
}
