import Foundation

/// The text a bot receives from Point & Chat, and the same text cut back to what the person typed.
public enum Message {
    static let askedBy = "Asked by: "
    static let via = " (through Point & Chat on this Mac)"
    static let note = "[Point & Chat] "

    // Browsers may expose a URL through an ordinary text field or title as well as AXURL.
    // Also match addresses shown without the scheme, e.g. shop.example.com/orders/12.
    private static let links = try! NSRegularExpression(
        pattern: #"(?i)(?:https?://|(?:\b(?:[\w-]+\.)+[\w-]+|\blocalhost)(?::\d+)?[/?#])[^\s<>"]*"#
    )

    public static func containsLink(_ text: String) -> Bool {
        links.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Only explicitly supplied names are included. The attachment path belongs in Orca's
    /// image reference and must never be copied into the question.
    public static func compose(question: String, asker: String? = nil, appName: String? = nil,
                               windowTitle: String? = nil, kind: String? = nil, text: String? = nil,
                               address: String? = nil) -> String {
        func clean(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return links.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "[link]")
        }
        var parts: [String] = []
        if let name = asker?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !name.isEmpty {
            parts.append(askedBy + name + via)
        }
        parts.append(question.trimmingCharacters(in: .whitespacesAndNewlines))

        let app = clean(appName), pointedText = clean(text)
        if app != nil || pointedText != nil {
            var lines = [note + "I pointed at this on my screen: " + (clean(kind) ?? "something")
                + (app.map { " in \($0)" } ?? "")
                + (clean(windowTitle).map { " (window \"\($0)\")" } ?? "") + "."]
            if let address, let page = URL(string: address).flatMap(Sites.address(of:)) {
                lines.append("The website is \(page)")
            }
            if let pointedText {
                lines += ["Its text:", "<pointed-text>", pointedText, "</pointed-text>"]
            }
            parts.append(lines.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    /// What the small window shows for a message the person sent: the question only.
    public static func displayText(_ sent: String) -> String {
        var text = sent
        if text.hasPrefix(askedBy), let end = text.range(of: "\n\n"), text[..<end.lowerBound].hasSuffix(via) {
            text = String(text[end.upperBound...])
        } else if text.hasPrefix(askedBy), text.hasSuffix(via), !text.contains("\n") {
            text = ""
        }
        if let pointed = text.range(of: "\n\n" + note) {
            text = String(text[..<pointed.lowerBound])
        } else if text.hasPrefix(note) {
            text = ""
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
