import Foundation

/// The move from 0.4.x's Agents (external MCP servers saved as `mcp.servers`, with an optional bearer
/// token under `mcp-key.<id>` in the keychain) onto Connectors: one custom connector and one account
/// per server, keeping its name, address, enabled state and token. The old list and keychain items
/// are removed once moved, so a second launch does nothing.
@MainActor
enum LegacyMCPMigration {
    private static let serversKey = "mcp.servers"
    private static let tokenAccountPrefix = "mcp-key."

    /// The fields 0.4.x wrote that matter here; anything else it kept was a cached tool list.
    private struct Server: Decodable {
        var id: UUID
        var name: String
        var address: String
        var enabled: Bool
    }

    static func runIfNeeded(defaults: UserDefaults = .standard) {
        guard let data = defaults.data(forKey: serversKey) else { return }
        guard let servers = try? JSONDecoder().decode([Server].self, from: data) else {
            // A list this Nivo cannot read stays where it is rather than being lost.
            return
        }
        let store = MCPConnectors.shared
        for server in servers {
            let token = ((try? Keychain.read(tokenAccount(server.id))) ?? nil)
                .flatMap { String(data: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let id = connectorID(server.id)
            if store.connector(id) == nil {
                let name = server.name.trimmingCharacters(in: .whitespacesAndNewlines)
                store.addCustom(MCPConnector(
                    id: id,
                    name: name.isEmpty ? server.address : name,
                    url: server.address,
                    sign: token?.isEmpty == false ? .token : .none,
                    symbol: "puzzlepiece.extension",
                    custom: true
                ))
            }
            guard let connector = store.connector(id) else { continue }
            if let account = store.accounts.first(where: { $0.connector == connector.id }) {
                // A partial earlier run left the account without its token: put it back.
                if let token, !token.isEmpty, MCPCredentials.token(account.id) == nil {
                    MCPCredentials.save(token: token, for: account.id)
                }
            } else {
                var account = MCPConnectorAccount(id: UUID(), connector: connector.id, label: "")
                // 0.4.x ran these tools directly, as steps in the chat; keep that.
                account.asks = .never
                // A switched-off server stays out of every chat until the owner turns it on.
                account.automatic = server.enabled
                store.add(account)
                if let token, !token.isEmpty { MCPCredentials.save(token: token, for: account.id) }
            }
            Keychain.delete(tokenAccount(server.id))
        }
        defaults.removeObject(forKey: serversKey)
    }

    private static func connectorID(_ id: UUID) -> String {
        "custom-legacy-" + id.uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
    }

    private static func tokenAccount(_ id: UUID) -> String { tokenAccountPrefix + id.uuidString }
}
