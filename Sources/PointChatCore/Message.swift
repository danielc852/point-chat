import Foundation

/// The text a bot receives from Point & Chat, and the same text cut back to what the person typed.
public enum Message {
    static let askedBy = "Asked by: "
    static let via = " (through Point & Chat on this Mac)"
    static let note = "[Point & Chat] "

    /// The bot gets who asked, the question, and a note saying what was pointed at: which app
    /// and window (and web page), the item's own text, and where its picture is, so a bot that cannot take
    /// pictures directly can still open the file.
    public static func compose(question: String, asker: String, appName: String? = nil, windowTitle: String? = nil,
                               kind: String? = nil, text: String? = nil, imagePath: String? = nil,
                               address: String? = nil) -> String {
        func clean(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        let name = asker.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var parts = [askedBy + (name.isEmpty ? "someone" : name) + via,
                     question.trimmingCharacters(in: .whitespacesAndNewlines)]

        let app = clean(appName), pointedText = clean(text)
        if app != nil || pointedText != nil || imagePath != nil {
            var lines = [note + "I pointed at this on my screen: " + (clean(kind) ?? "something")
                + (app.map { " in \($0)" } ?? "")
                + (clean(windowTitle).map { " (window \"\($0)\")" } ?? "") + "."]
            if let address = clean(address) {
                lines.append("The page is \(address)")
            }
            if let pointedText {
                lines += ["Its text:", "<pointed-text>", pointedText, "</pointed-text>"]
            }
            if let imagePath {
                lines.append("A picture of it is saved at \(imagePath)")
            }
            parts.append(lines.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    /// What the small window shows for a message the person sent: the question only.
    public static func displayText(_ sent: String) -> String {
        var text = sent
        if text.hasPrefix(askedBy), let end = text.range(of: "\n\n") {
            text = String(text[end.upperBound...])
        } else if text.hasPrefix(askedBy), !text.contains("\n") {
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
