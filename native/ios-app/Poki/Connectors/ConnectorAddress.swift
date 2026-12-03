import Foundation

/// Where a connector's server may live. https anywhere; http only on the owner's own network (a
/// loopback, private or link-local address, or a name on the local network), as 0.4.x's Agents
/// allowed, so a bearer token is not sent in the clear across the internet. A user name or password
/// in the address is dropped: credentials go in the keychain, never in a URL.
enum ConnectorAddress {
    /// The address a connector is saved with: http or https, a host, no user info and no fragment.
    /// A query stays, because some servers keep a routing hint there.
    static func url(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var parts = URLComponents(string: trimmed) else { return nil }
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        guard let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else { return nil }
        if scheme == "http", !isLocal(host) { return nil }
        return parts.url
    }

    /// Whether a saved address is one Poki connects to: the same rule the editor applies.
    static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return scheme == "https" || isLocal(host)
    }

    /// The owner's own network: loopback, private and link-local addresses (IPv4 and IPv6), `.local`
    /// names, and names without a dot, which resolve on the local network.
    static func isLocal(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if name == "localhost" || name.hasSuffix(".local") { return true }
        // IPv6 has no dots: only its loopback, unique-local and link-local forms are the owner's.
        if name.contains(":") {
            return name == "::1" || name.hasPrefix("fc") || name.hasPrefix("fd") || name.hasPrefix("fe80")
        }
        if name.contains(".") {
            let octets = name.split(separator: ".").compactMap { Int($0) }
            guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }
            return octets[0] == 127 || octets[0] == 10
                || (octets[0] == 172 && (16...31).contains(octets[1]))
                || (octets[0] == 192 && octets[1] == 168)
                || (octets[0] == 169 && octets[1] == 254)
        }
        return true
    }
}
