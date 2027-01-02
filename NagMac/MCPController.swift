import Foundation
import NagCore
import NagMCP
import Observation
import SystemConfiguration

/// Nag's MCP server over HTTP, for AI assistants that can't launch Nag themselves: other machines, or
/// clients that only speak HTTP, including Claude and ChatGPT connectors through an HTTPS tunnel. Off until
/// switched on in Settings. The settings, token and connected apps live in this Mac's user defaults; they
/// don't sync.
@MainActor
@Observable
final class MCPController {
    enum Status: Equatable {
        case off
        case starting
        case running(port: UInt16)
        case failed(String)
    }

    static let defaultPort = 4747
    static let portRange = 1024...65535

    private(set) var isEnabled: Bool
    private(set) var allowsNetwork: Bool
    private(set) var port: Int
    private(set) var token: String
    /// Where connectors reach this Mac, such as an HTTPS tunnel's address. Empty when not set.
    private(set) var publicURL: String
    private(set) var status: Status = .off
    /// Apps that signed in with OAuth, most recently used first.
    private(set) var connectedApps: [MCPOAuth.Grant] = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let oauth: MCPOAuth
    @ObservationIgnored private var server: MCPHTTPServer?

    private enum Key {
        static let enabled = "mcp.http.enabled"
        static let allowsNetwork = "mcp.http.allowsNetwork"
        static let port = "mcp.http.port"
        static let token = "mcp.http.token"
        static let publicURL = "mcp.http.publicURL"
        static let oauth = "mcp.oauth.state"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Key.enabled)
        allowsNetwork = defaults.bool(forKey: Key.allowsNetwork)
        let savedPort = defaults.integer(forKey: Key.port)
        port = Self.portRange.contains(savedPort) ? savedPort : Self.defaultPort
        if case .success(let saved) = Self.normalizePublicURL(defaults.string(forKey: Key.publicURL) ?? "") {
            publicURL = saved
        } else {
            publicURL = ""
        }
        oauth = MCPOAuth(store: DefaultsOAuthStore(defaults: defaults, key: Key.oauth))
        if let saved = defaults.string(forKey: Key.token), !saved.isEmpty {
            token = saved
        } else {
            token = MCPHTTPHandler.newToken()
            defaults.set(token, forKey: Key.token)
        }
        connectedApps = oauth.grants
        oauth.setOnChange { [weak self] in
            Task { @MainActor in self?.refreshConnectedApps() }
        }
    }

    func start() {
        restart()
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: Key.enabled)
        restart()
    }

    func setAllowsNetwork(_ allows: Bool) {
        allowsNetwork = allows
        defaults.set(allows, forKey: Key.allowsNetwork)
        restart()
    }

    func setPort(_ port: Int) {
        let port = min(max(port, Self.portRange.lowerBound), Self.portRange.upperBound)
        guard port != self.port else { return }
        self.port = port
        defaults.set(port, forKey: Key.port)
        restart()
    }

    /// Saves the Public URL after normalizing it. Returns an error message, and saves nothing, when it isn't valid.
    @discardableResult
    func setPublicURL(_ url: String) -> String? {
        switch Self.normalizePublicURL(url) {
        case .failure(let error):
            return error.message
        case .success(let normalized):
            guard normalized != publicURL else { return nil }
            publicURL = normalized
            defaults.set(normalized, forKey: Key.publicURL)
            restart()
            return nil
        }
    }

    struct PublicURLError: Error {
        let message: String
    }

    /// Turns what was typed into the address connectors use: `scheme://host[:port][/prefix]` with no
    /// trailing slash, no `/mcp` and no query or fragment. Empty stays empty. http is only for this Mac.
    nonisolated static func normalizePublicURL(_ raw: String) -> Result<String, PublicURLError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .success("") }
        guard var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host?.lowercased(), !host.isEmpty
        else { return .failure(.init(message: "Enter a full address such as https://nag.example.com.")) }
        guard parts.user == nil, parts.password == nil else {
            return .failure(.init(message: "Leave out the user name and password."))
        }
        guard parts.query == nil, parts.fragment == nil else {
            return .failure(.init(message: "Leave out anything after ? or #."))
        }
        let isLocal = host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
        guard scheme == "https" || isLocal else {
            return .failure(.init(message: "Use an https address. http only works for localhost."))
        }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.lowercased().hasSuffix(MCPHTTPHandler.path) { path.removeLast(MCPHTTPHandler.path.count) }
        while path.hasSuffix("/") { path.removeLast() }
        parts.scheme = scheme
        parts.host = host
        parts.path = path
        guard let result = parts.string else {
            return .failure(.init(message: "Enter a full address such as https://nag.example.com."))
        }
        return .success(result)
    }

    /// Replaces the token. Clients using the old one stop working. Apps connected with OAuth keep their own
    /// credentials and stay connected, so rotating the token after sharing it doesn't sign them out; use
    /// Disconnect all for that.
    func regenerateToken() {
        token = MCPHTTPHandler.newToken()
        defaults.set(token, forKey: Key.token)
        oauth.resetFailures()
        restart()
    }

    /// Bumped on every restart, so a restart waiting on the old listener gives way to a newer one.
    @ObservationIgnored private var generation = 0

    private func restart() {
        generation += 1
        let current = generation
        let old = server
        server = nil
        guard let old else {
            launch()
            return
        }
        status = .starting
        // Wait for the old listener to release its port before binding it again.
        old.stop { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.launch()
            }
        }
    }

    private func launch() {
        guard isEnabled else {
            status = .off
            return
        }
        let tools = NagTools(store: .shared)
        let handler = MCPHTTPHandler(
            server: MCPServer(tools: tools, version: MCPCommand.version),
            token: token,
            oauth: oauth,
            publicURL: publicURL
        )
        let server = MCPHTTPServer(handler: handler, port: UInt16(port), scope: allowsNetwork ? .network : .thisMac)
        self.server = server
        status = .starting
        server.start { [weak self, weak server] state in
            Task { @MainActor in
                // Ignore a server that's since been replaced.
                guard let self, let server, self.server === server else { return }
                switch state {
                case .starting: self.status = .starting
                case .ready(let port): self.status = .running(port: port)
                case .failed(let message): self.status = .failed(message)
                case .stopped: self.status = .off
                }
            }
        }
    }

    // MARK: - Connected apps

    func disconnect(_ app: MCPOAuth.Grant) {
        oauth.revoke(grantID: app.id)
        refreshConnectedApps()
    }

    func disconnectAll() {
        oauth.revokeAll()
        refreshConnectedApps()
    }

    private func refreshConnectedApps() {
        let apps = oauth.grants
        if apps != connectedApps { connectedApps = apps }
    }

    // MARK: - Connection details

    /// What to add as a custom connector in Claude or ChatGPT, or `nil` without a public URL.
    var connectorURL: String? {
        publicURL.isEmpty ? nil : publicURL + MCPHTTPHandler.path
    }

    /// Where clients connect.
    var endpoint: String {
        let host = allowsNetwork ? Self.localHostName ?? "127.0.0.1" : "127.0.0.1"
        return "http://\(host):\(port)\(MCPHTTPHandler.path)"
    }

    /// This Mac's Bonjour name, such as `Jane-MacBook.local`, for other devices to reach it by.
    static var localHostName: String? {
        (SCDynamicStoreCopyLocalHostName(nil) as String?).map { "\($0).local" }
    }

    /// The command that runs Nag as a stdio MCP server.
    var executablePath: String {
        Bundle.main.executableURL?.path ?? "/Applications/Nag.app/Contents/MacOS/Nag"
    }

    /// For `claude_desktop_config.json`, Cursor's `mcp.json` and the like.
    var stdioConfig: String {
        let server: JSONValue = ["command": .string(executablePath), "args": [.string(MCPCommand.flag)]]
        let config: JSONValue = ["mcpServers": ["nag": server]]
        return config.prettyString()
    }

    var claudeCodeStdioCommand: String {
        "claude mcp add --scope user nag -- \"\(executablePath)\" \(MCPCommand.flag)"
    }

    var claudeCodeHTTPCommand: String {
        "claude mcp add --scope user --transport http nag \(endpoint) --header \"Authorization: Bearer \(token)\""
    }
}

/// Keeps OAuth clients and grants in user defaults as JSON. Only hashes of tokens are stored.
private final class DefaultsOAuthStore: MCPOAuthStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults, key: String) {
        self.defaults = defaults
        self.key = key
    }

    func load() -> MCPOAuth.State? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(MCPOAuth.State.self, from: $0) }
    }

    func save(_ state: MCPOAuth.State) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key)
    }
}
