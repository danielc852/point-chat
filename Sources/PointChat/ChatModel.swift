import AppKit
import PointChatCore

/// Everything the small chat window shows, and the conversation with Orca behind it.
@MainActor
final class ChatModel: ObservableObject {
    @Published var bots: [Bot] = []
    @Published var botId: String?
    @Published var draft = ""
    @Published var entries: [Entry] = []
    /// The bot is working, or the message has just gone and the bot has not started yet.
    @Published var waiting = false
    @Published var tool: String?
    @Published var sending = false
    @Published var choosingTarget = false
    @Published var error: String?
    /// A quiet line under the bar, for a permission that is still off.
    @Published var hint: String?
    /// True once the first message has gone: the bot and the pointed item can no longer change.
    @Published var started = false

    /// What the pointer is on right now, shown in the bar: the app's icon and a few words.
    @Published var liveIcon: NSImage?
    @Published var liveLabel: String?
    /// What went to the bot with the first message.
    @Published var pointedPicture: NSImage?
    @Published var pointedLabel: String?

    /// Which Orca the bots are from, for the bot menu.
    @Published private(set) var place: OrcaPlace = .thisMac
    /// The website the pointer is on has a bot of its own: no other bot can be chosen there.
    @Published private(set) var lock: SiteRule?
    /// The website the pointer is on, with or without a rule.
    private(set) var site: String?

    var onClose: () -> Void = {}
    /// The bot's picture in the bar was clicked: show the list of bots.
    var onPickBot: () -> Void = {}
    var onHeight: (CGFloat) -> Void = { _ in }
    /// Reads the pointed item (its text, its picture) when the first message is sent.
    var collect: () async -> Pointed? = { nil }

    private var orca: OrcaClient?
    private let queue = DispatchQueue(label: "pointchat.orca") // one Orca call at a time, off the main thread
    private var state = ChatState()
    private var sessionId: String?
    private var pointed: Pointed?
    private var collected = false
    private var poll: Task<Void, Never>?
    private var sentAt: Date?
    private var peopleAtSend = 0
    private var pictures: [String: NSImage] = [:]
    /// The Orca and the bots the person chose themselves. A website's rule puts its own in
    /// their place while the pointer is on that website, and these come back afterwards.
    private var ownPlace: OrcaPlace
    private var ownBot: [String: String] = [:]
    /// Each Orca's bots are asked for once while the bar is open.
    private var clients: [String: OrcaClient] = [:]
    private var known: [String: [Bot]] = [:]
    private var loading: Set<String> = []

    init(orca: OrcaClient?) {
        let place = orca?.place ?? .thisMac
        self.orca = orca
        ownPlace = place
        self.place = place
        if let orca { clients[Self.key(place)] = orca }
    }

    private static func key(_ place: OrcaPlace) -> String { place.host ?? "" }

    /// Before the first message: take the bots of another Orca instead.
    func use(_ place: OrcaPlace) {
        guard !started, !sending else { return }
        Places.current = place
        ownPlace = place
        if lock == nil { show(place) }
    }

    func choose(_ bot: Bot) {
        guard !started, !sending, lock == nil else { return }
        botId = bot.id
        ownBot[Self.key(place)] = bot.id
        UserDefaults.standard.set(bot.id, forKey: lastBotKey)
    }

    /// The pointer is on this website now (nil: on no website).
    func point(at site: String?) {
        guard site != self.site else { return }
        self.site = site
        applyRules()
    }

    /// A website's rule was added or removed.
    func rulesChanged() { applyRules() }

    private func applyRules() {
        guard !started, !sending else { return }
        let rule = Sites.rule(for: site, in: SiteStore.rules)
        guard rule != lock else { return }
        lock = rule
        guard let rule else { return show(ownPlace) }
        guard let destination = OrcaPlace(host: rule.host), destination.host == rule.host else {
            orca = nil
            bots = []
            botId = nil
            error = "Invalid Mac for \(rule.site). Remove the rule and choose the bot again."
            return
        }
        show(destination)
    }

    /// Makes this Orca the one the bar shows, with its bots.
    private func show(_ place: OrcaPlace) {
        let key = Self.key(place)
        if place != self.place || orca == nil {
            let client = clients[key] ?? OrcaClient(place: place)
            clients[key] = client
            orca = client
            self.place = place
            pictures = [:]
            error = nil
        }
        if let list = known[key] {
            bots = list
            settle()
        } else {
            bots = []
            botId = nil
            loadBots()
        }
    }

    /// Which bot is chosen, after the list of bots or the website's rule changed.
    private func settle() {
        guard !started else { return }
        if let lock {
            botId = Sites.bot(of: lock, in: bots, on: place)?.id
            error = botId == nil ? "The saved bot for \(lock.site) is unavailable. Remove the rule and choose the bot again." : nil
        } else if bots.isEmpty {
            botId = nil
            error = "Orca has no bots yet. Make one in Orca first."
        } else {
            let wanted = [ownBot[Self.key(place)], UserDefaults.standard.string(forKey: lastBotKey)]
            botId = wanted.compactMap { id in bots.first { $0.id == id }?.id }.first ?? bots.first?.id
            error = nil
        }
    }

    func picture(of bot: Bot) -> NSImage? {
        if let known = pictures[bot.id] { return known }
        guard let file = bot.avatarFile, let picture = NSImage(contentsOf: file) else { return nil }
        pictures[bot.id] = picture
        return picture
    }

    /// Each Orca has its own last-used bot.
    private var lastBotKey: String { place.host.map { "lastBot@\($0)" } ?? "lastBot" }

    var botName: String? { bots.first { $0.id == botId }?.name }

    /// The chosen bot's own picture, when it has one.
    var avatar: NSImage? {
        guard let bot = bots.first(where: { $0.id == botId }) else { return nil }
        return picture(of: bot)
    }

    /// Tab moves to the next bot, until the first message has gone.
    func nextBot() {
        guard !started, !sending, lock == nil, bots.count > 1, let index = bots.firstIndex(where: { $0.id == botId }) else { return }
        botId = bots[(index + 1) % bots.count].id
        ownBot[Self.key(place)] = botId
    }

    var canSend: Bool {
        !choosingTarget && !sending && botId != nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func background<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    func loadBots() {
        guard let orca else { return }
        let key = Self.key(orca.place)
        guard loading.insert(key).inserted else { return }
        Task {
            defer { loading.remove(key) }
            do {
                let list = try await background { try orca.bots() }.filter { !$0.paused }
                known[key] = list
                if orca === self.orca { // else another Orca was chosen meanwhile
                    bots = list
                    settle()
                }
                // Another Mac's bot pictures are copied here once, then the list is read again.
                if try await background({ try orca.fetchPictures() }) {
                    let again = try await background { try orca.bots() }.filter { !$0.paused }
                    known[key] = again
                    guard orca === self.orca else { return }
                    pictures = [:]
                    bots = again
                    if lock != nil { settle() }
                }
            } catch {
                guard orca === self.orca else { return }
                self.error = error.localizedDescription
            }
        }
    }

    func send() {
        guard canSend, let orca, let botId else { return }
        if !started {
            // A rule can change from the menu or CLI while this bar is open.
            guard Sites.rule(for: site, in: SiteStore.rules) == lock else {
                applyRules()
                error = "The website rule changed. Check the selected bot before sending."
                return
            }
            if let lock, Sites.bot(of: lock, in: bots, on: orca.place)?.id != botId { return }
        }
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let asker = UserDefaults.standard.bool(forKey: "shareFullName") ? NSFullUserName() : nil
        sending = true
        error = nil
        Task {
            defer { sending = false }
            do {
                // The first message opens a new chat of the bot and carries what was pointed at;
                // later ones go to the same chat as plain text.
                let first = sessionId == nil
                if first, !collected {
                    pointed = await collect()
                    collected = true
                    pointedPicture = pointed?.picture.flatMap { NSImage(contentsOf: $0) }
                    pointedLabel = pointed.map { Self.label(app: $0.appName, kind: $0.kind) }
                }
                let session: String
                if let known = sessionId {
                    session = known
                } else {
                    session = try await background { try orca.startChat(botId: botId) }
                }
                state.apply(try await background { try orca.history(sessionId: session) })
                let about = first ? pointed : nil
                // For the Orca of another Mac the picture is copied there first.
                var picture: String?
                if let file = about?.picture {
                    picture = try await background { try orca.deliver(picture: file) }
                }
                let text = Message.compose(question: question, asker: asker, appName: about?.appName,
                                           windowTitle: about?.windowTitle, kind: about?.kind, text: about?.text,
                                           address: about?.address)
                let fence = state.fence
                try await background {
                    try orca.send(sessionId: session, fence: fence, text: text, imagePaths: picture.map { [$0] } ?? [])
                }
                sessionId = session
                // A website's own bot is not what the person would choose elsewhere.
                if lock == nil { UserDefaults.standard.set(botId, forKey: lastBotKey) }
                draft = ""
                started = true
                sentAt = Date()
                peopleAtSend = state.entries.filter { $0.who == .person }.count
                publish()
                startPolling(session)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    static func label(app: String, kind: String?) -> String {
        guard let kind, !kind.isEmpty else { return app }
        return app.isEmpty ? kind : "\(app) · \(kind)"
    }

    /// Orca gives no live feed on its local socket, so the chat is read again every second while
    /// the bot works and every few seconds otherwise.
    private func startPolling(_ session: String) {
        guard poll == nil, let orca else { return }
        poll = Task {
            while !Task.isCancelled {
                do {
                    let cursor = state.liveCursor
                    state.apply(try await background { try orca.history(sessionId: session, after: cursor) })
                    if !Task.isCancelled { publish() }
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
                try? await Task.sleep(nanoseconds: waiting ? 1_000_000_000 : 3_000_000_000)
            }
        }
    }

    private func publish() {
        entries = state.entries
        if let sent = sentAt {
            let people = entries.filter { $0.who == .person }.count
            let answered = people > peopleAtSend && entries.last?.who != .person
            if state.working || answered || Date().timeIntervalSince(sent) > 90 { sentAt = nil }
        }
        waiting = state.working || sentAt != nil
        tool = state.currentTool
        if state.working { error = nil }
    }

    func stop() {
        poll?.cancel()
        poll = nil
    }

    /// Made-up content for the layout picture (`--snapshot`).
    static func sample(started: Bool, locked: Bool = false) -> ChatModel {
        let model = ChatModel(orca: nil)
        model.bots = [Bot(id: "1", name: "Helper", agent: "claude", paused: false, avatarFile: nil),
                      Bot(id: "2", name: "Planner", agent: "claude", paused: false, avatarFile: nil)]
        model.botId = "1"
        model.liveIcon = NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app")
        model.liveLabel = "Notes · table"
        if locked {
            model.lock = SiteRule(site: "shop.example.com", host: nil, botId: "2", bot: "Planner")
            model.botId = "2"
            model.liveIcon = NSWorkspace.shared.icon(forFile: "/Applications/Safari.app")
            model.liveLabel = "Safari · table"
        }
        guard started else { return model }
        model.started = true
        model.pointedLabel = "Notes · table"
        model.entries = [
            Entry(id: "a", who: .person, text: "Why is this build red?"),
            Entry(id: "b", who: .bot, text: "The **lint** step failed: `api.js` line 42 has an unused variable. Remove it or prefix it with `_`.\n\nThe tests themselves passed."),
            Entry(id: "c", who: .person, text: "Can you fix it?"),
        ]
        model.waiting = true
        model.tool = "Bash"
        return model
    }
}
