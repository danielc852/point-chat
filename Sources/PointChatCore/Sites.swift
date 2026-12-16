import Foundation

/// "On this website, only this bot answers." A website is named by its address without the
/// page: `shop.example.com`, or `localhost:8080` when the address has a port.
public struct SiteRule: Codable, Equatable {
    public var site: String
    /// The Mac whose Orca has the bot, as ssh reaches it. nil is this Mac.
    public var host: String?
    /// The bot's id in that Orca, and its name: the name is shown, and finds the bot again if
    /// it was made anew and has another id.
    public var botId: String?
    public var bot: String

    public init(site: String, host: String?, botId: String?, bot: String) {
        self.site = site
        self.host = host
        self.botId = botId
        self.bot = bot
    }
}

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

    /// The same for what a person writes: `shop.example.com`, `localhost:8080`, or a whole
    /// address copied from the browser.
    public static func name(typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        guard let url = URL(string: text.contains("://") ? text : "https://" + text), let name = name(of: url),
              name.contains(".") || name.hasPrefix("localhost") else { return nil }
        return name
    }

    /// The page's address as the bot is told it: without what follows `?` or `#`, which can
    /// hold sign-in codes.
    public static func address(of url: URL) -> String? {
        guard name(of: url) != nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.string
    }

    public static func rule(for site: String?, in rules: [SiteRule]) -> SiteRule? {
        guard let site else { return nil }
        return rules.first { $0.site == site }
    }

    /// The rule's bot among an Orca's bots: by id, or else by name.
    public static func bot(of rule: SiteRule, in bots: [Bot]) -> Bot? {
        bots.first { $0.id == rule.botId } ?? bots.first { $0.name.caseInsensitiveCompare(rule.bot) == .orderedSame }
    }

    /// A website has one rule: a new one takes the place of the old one.
    public static func adding(_ rule: SiteRule, to rules: [SiteRule]) -> [SiteRule] {
        (rules.filter { $0.site != rule.site } + [rule]).sorted { $0.site < $1.site }
    }

    public static func removing(_ site: String, from rules: [SiteRule]) -> [SiteRule] {
        rules.filter { $0.site != site }
    }

    public static func decode(_ text: String?) -> [SiteRule] {
        guard let data = text?.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([SiteRule].self, from: data)) ?? []
    }

    public static func encode(_ rules: [SiteRule]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(rules)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}
