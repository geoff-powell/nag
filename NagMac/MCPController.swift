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
        publicURL = defaults.string(forKey: Key.publicURL) ?? ""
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

    func setPublicURL(_ url: String) {
        let url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url != publicURL else { return }
        publicURL = url
        defaults.set(url, forKey: Key.publicURL)
        restart()
    }

    /// Replaces the token. Clients using the old one stop working; apps connected with OAuth stay connected.
    func regenerateToken() {
        token = MCPHTTPHandler.newToken()
        defaults.set(token, forKey: Key.token)
        oauth.resetFailures()
        restart()
    }

    private func restart() {
        server?.stop()
        server = nil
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
        var base = publicURL
        while base.hasSuffix("/") { base.removeLast() }
        return base.isEmpty ? nil : base + MCPHTTPHandler.path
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
