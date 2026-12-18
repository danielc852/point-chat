import Foundation

/// While the chat window is put away: has the bot said something the person has not seen?
public enum Away {
    /// What the bot had said when the window was put away: each of its lines by its id.
    public static func seen(_ entries: [Entry]) -> [String: String] {
        Dictionary(entries.filter { $0.who != .person }.map { ($0.id, $0.text) }, uniquingKeysWith: { _, last in last })
    }

    /// True when the bot asks something new, or has stopped working and has said something new.
    /// An answer that was half written when the window went away counts once it is finished.
    public static func hasNews(_ entries: [Entry], seen: [String: String], working: Bool) -> Bool {
        entries.contains { entry in
            guard entry.who != .person, seen[entry.id] != entry.text else { return false }
            return entry.who == .card || !working
        }
    }
}
