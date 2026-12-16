import Foundation

public enum Sites {
    /// The website a page belongs to. nil for anything that is not a web page (a file, a
    /// browser's own settings page).
    public static func name(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www."), host.count > 4 { host.removeFirst(4) }
        if let port = url.port, port != (scheme == "http" ? 80 : 443) { host += ":\(port)" }
        return host
    }

    /// Only the origin is useful for context. Even a path can contain a private share code.
    public static func address(of url: URL) -> String? {
        guard name(of: url) != nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.string
    }
}
