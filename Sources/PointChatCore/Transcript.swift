import Foundation

public struct Cursor: Equatable {
    public let epoch: String
    public let sequence: Int
    public init(epoch: String, sequence: Int) {
        self.epoch = epoch
        self.sequence = sequence
    }
}

/// One line of the small chat window.
public struct Entry: Equatable, Identifiable {
    public enum Who: Equatable { case person, bot, card }
    public let id: String
    public let who: Who
    public let text: String

    public init(id: String, who: Who, text: String) {
        self.id = id
        self.who = who
        self.text = text
    }
}

/// What we know of one chat, built from `agentSession.history` answers.
public struct ChatState {
    struct Item {
        let revision: Int
        let sequence: Int
        let body: [String: Any]
    }

    private var epoch: String?
    private var items: [String: Item] = [:]
    private var actionable: Set<String> = []

    public private(set) var working = false
    public private(set) var fence = 0
    public private(set) var liveCursor: Cursor?

    public init() {}

    /// Takes the `result` of `agentSession.history`: a first page, a page of newer items, or a
    /// full snapshot when Orca says our cursor is too old.
    public mutating func apply(_ result: [String: Any]) {
        guard let page = result["page"] as? [String: Any] else { return }
        let pageEpoch = page["epoch"] as? String
        if (result["ok"] as? Bool) == false || pageEpoch != epoch {
            items = [:]
        }
        epoch = pageEpoch

        for raw in page["items"] as? [[String: Any]] ?? [] {
            guard let id = raw["itemId"] as? String, let body = raw["body"] as? [String: Any] else { continue }
            let revision = raw["revision"] as? Int ?? 0
            if let known = items[id], known.revision > revision { continue }
            items[id] = Item(revision: revision, sequence: raw["sequence"] as? Int ?? 0, body: body)
        }
        for id in page["removedItemIds"] as? [String] ?? [] {
            items[id] = nil
        }

        working = page["working"] as? Bool ?? false
        fence = page["fence"] as? Int ?? fence
        actionable = Set(page["actionablePromptIds"] as? [String] ?? [])
        if let live = page["liveCursor"] as? [String: Any],
           let e = live["epoch"] as? String, let s = live["sequence"] as? Int {
            liveCursor = Cursor(epoch: e, sequence: s)
        }
    }

    private var ordered: [(id: String, item: Item)] {
        items.map { (id: $0.key, item: $0.value) }.sorted { $0.item.sequence < $1.item.sequence }
    }

    /// What the person asked, what the bot said, and any card the bot is waiting on.
    /// The bot's private reasoning and its tool calls are left out.
    public var entries: [Entry] {
        ordered.compactMap { id, item in
            let body = item.body
            switch body["kind"] as? String {
            case "message":
                let text = Self.text(of: body)
                switch body["role"] as? String {
                case "user":
                    let shown = Message.displayText(text)
                    return shown.isEmpty ? nil : Entry(id: id, who: .person, text: shown)
                case "assistant":
                    return text.isEmpty ? nil : Entry(id: id, who: .bot, text: text)
                default:
                    return nil
                }
            case "question", "approval":
                let state = (body["resolution"] as? [String: Any])?["state"] as? String
                guard state == "pending" || (state == nil && actionable.contains(id)) else { return nil }
                let what = body["question"] as? String ?? body["title"] as? String ?? "The bot is asking something."
                return Entry(id: id, who: .card, text: what)
            default:
                return nil
            }
        }
    }

    /// The tool the bot is using right now, for the "working" line.
    public var currentTool: String? {
        guard working else { return nil }
        let last = ordered.last { ($0.item.body["kind"] as? String) == "tool-call" }
        guard let body = last?.item.body, (body["state"] as? String) != "completed" else { return nil }
        return body["name"] as? String
    }

    private static func text(of body: [String: Any]) -> String {
        (body["blocks"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
