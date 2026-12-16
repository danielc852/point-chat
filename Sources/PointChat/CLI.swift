import AppKit
import PointChatCore

/// Terminal use, mostly to check the Orca side without any window:
///   PointChat --bots [--on user@address]
///   PointChat --ask "What is in this picture?" [--bot "Helper"] [--image /path/to.png] [--wait 120] [--on user@address] [--share-name]
/// `--on` takes the Orca of another Mac, through ssh, instead of this Mac's.
enum CLI {
    @MainActor static func run(_ args: [String]) -> Int32? {
        guard let place = OrcaPlace(host: value("--on", args)) else {
            fputs("--on wants a Mac's address, like user@address.\n", stderr)
            return 1
        }
        let orca = OrcaClient(place: place)
        if let i = args.firstIndex(of: "--probe"), i + 1 < args.count {
            fputs("The probe report includes app names and visible websites. Review it before sharing.\n", stderr)
            return (try? Pointer.probe().write(toFile: args[i + 1], atomically: true, encoding: .utf8)) != nil ? 0 : 1
        }
        if args.contains("--pointer") {
            print("pointer size \(BigPointer.size.map { String($0) } ?? "unknown")")
            return 0
        }
        if args.contains("--sites") {
            for rule in SiteStore.rules { print(SiteStore.title(rule)) }
            if SiteStore.rules.isEmpty { print("No website has a bot of its own.") }
            return 0
        }
        if let typed = value("--site", args) { return site(typed, orca: orca, bot: value("--bot", args), remove: args.contains("--remove")) }
        if args.contains("--bots") { return bots(orca) }
        if args.contains("--check") { return check(orca, image: value("--image", args)) }
        if let i = args.firstIndex(of: "--ask"), i + 1 < args.count {
            // A question, bot name or filename that happens to be "--share-name" is not consent.
            let takesValue = ["--ask", "--image", "--bot", "--wait", "--on"]
            let shareName = args.indices.contains { index in
                args[index] == "--share-name" && (index == 0 || !takesValue.contains(args[index - 1]))
            }
            return ask(args[i + 1], orca: orca, bot: value("--bot", args), image: value("--image", args),
                       wait: Double(value("--wait", args) ?? "") ?? 120, shareName: shareName)
        }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            return Snapshot.write(to: args[i + 1], bar: args.contains("bar"), locked: args.contains("locked"))
        }
        if let i = args.firstIndex(of: "--shoot"), i + 1 < args.count {
            return shoot(args[i + 1])
        }
        if args.contains("--help") || args.contains("-h") {
            print("PointChat            the menu bar app (Control+Shift+Space to point)")
            print("PointChat --bots     list the bots of the Orca on this Mac")
            print("PointChat --ask \"question\" [--bot NAME] [--image FILE] [--wait SECONDS] [--share-name]")
            print("  --share-name adds your macOS full name to this question")
            print("PointChat --check [--image FILE]   try the connection without sending anything to a bot")
            print("  --check --image FILE --on user@address uploads the file to that Mac")
            print("  --on user@address  with any of these: the Orca of that Mac (through ssh) instead")
            print("PointChat --sites    the websites where only one bot answers")
            print("PointChat --site shop.example.com --bot NAME [--on user@address]   give a website its own bot")
            print("PointChat --site shop.example.com --remove                         let any bot answer there again")
            return 0
        }
        return nil
    }

    private static func value(_ flag: String, _ args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// `--shoot x,y,width,height`: saves a picture of that part of the screen and prints where.
    private static func shoot(_ text: String) -> Int32 {
        let n = text.split(separator: ",").compactMap { Double($0) }
        guard n.count == 4 else { return 1 }
        let rect = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        let done = DispatchSemaphore(value: 0)
        var saved: URL?
        Task.detached {
            saved = try? await Capture.shoot(rect)
            done.signal()
        }
        done.wait()
        guard let saved else {
            fputs("No picture. Is Screen Recording on for this program?\n", stderr)
            return 1
        }
        print(saved.path)
        return 0
    }

    /// `--check`: reads the bots, their pictures and one chat, and (with --image) puts a picture
    /// where that Orca can read it. Nothing is sent to a bot.
    private static func check(_ orca: OrcaClient, image: String?) -> Int32 {
        do {
            let started = Date()
            let raw = try orca.call("bots.list", .object([:]))["bots"] as? [[String: Any]] ?? []
            print("Orca on \(orca.place.title): \(raw.count) bots, first answer in \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            let arrived = try orca.fetchPictures()
            let bots = try orca.bots()
            print("Bot pictures: \(bots.filter { $0.avatarFile != nil }.count) of \(bots.count)\(arrived ? " (some copied just now)" : "")")
            if let chat = raw.compactMap({ $0["chatSessionId"] as? String }).first(where: { !$0.isEmpty }) {
                var state = ChatState()
                let again = Date()
                state.apply(try orca.history(sessionId: chat))
                print("Reading a chat: \(state.entries.count) lines in \(String(format: "%.2f", Date().timeIntervalSince(again))) s")
            }
            if let image {
                if let host = orca.place.host {
                    fputs("Uploading the image to \(host) for the check. The file will remain there.\n", stderr)
                }
                print("Picture is at: \(try orca.deliver(picture: URL(fileURLWithPath: image).standardizedFileURL))")
            }
            return 0
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    /// `--site`: on that website only that bot answers (the bot must exist), or `--remove`.
    @MainActor private static func site(_ typed: String, orca: OrcaClient, bot wanted: String?, remove: Bool) -> Int32 {
        guard let site = Sites.name(typed: typed) else {
            fputs("--site wants a website's address, like shop.example.com or localhost:8080.\n", stderr)
            return 1
        }
        if remove {
            SiteStore.remove(site)
            print("Any bot can answer on \(site).")
            return 0
        }
        guard let wanted else {
            fputs("Say which bot: --bot NAME (or --remove).\n", stderr)
            return 1
        }
        do {
            guard let bot = try orca.bots().first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) else {
                fputs("Orca on \(orca.place.title) has no bot named \(wanted). Try --bots.\n", stderr)
                return 1
            }
            let rule = SiteRule(site: site, host: orca.place.host, botId: bot.id, bot: bot.name)
            SiteStore.set(rule)
            print(SiteStore.title(rule))
            return 0
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func bots(_ orca: OrcaClient) -> Int32 {
        do {
            for bot in try orca.bots() {
                print("\(bot.name)\t\(bot.agent)\(bot.paused ? "\tpaused" : "")")
            }
            return 0
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func ask(_ question: String, orca: OrcaClient, bot wanted: String?, image: String?, wait: Double, shareName: Bool) -> Int32 {
        do {
            let bots = try orca.bots().filter { !$0.paused }
            let match = wanted.map { w in bots.first { $0.name.caseInsensitiveCompare(w) == .orderedSame } } ?? bots.first
            guard let bot = match else {
                fputs("No such bot. Try --bots.\n", stderr)
                return 1
            }
            let imagePath = try image.map { try orca.deliver(picture: URL(fileURLWithPath: $0).standardizedFileURL) }
            let session = try orca.startChat(botId: bot.id)
            var state = ChatState()
            state.apply(try orca.history(sessionId: session))
            let text = Message.compose(question: question, asker: shareName ? NSFullUserName() : nil)
            try orca.send(sessionId: session, fence: state.fence, text: text, imagePaths: imagePath.map { [$0] } ?? [])
            fputs("Sent to \(bot.name), chat \(session). Waiting…\n", stderr)

            let deadline = Date().addingTimeInterval(wait)
            // An answer is finished when the bot has said something and is no longer working. A quick
            // bot can start and finish between two looks, so "working" may never be seen: then two
            // looks in a row with an answer and no work count as finished too.
            var sawWork = false
            var quiet = 0
            while Date() < deadline {
                Thread.sleep(forTimeInterval: 1)
                state.apply(try orca.history(sessionId: session, after: state.liveCursor))
                if state.working { sawWork = true }
                let said = state.entries.filter { $0.who == .bot }
                quiet = !state.working && !said.isEmpty ? quiet + 1 : 0
                if quiet > 0, sawWork || quiet >= 2 {
                    print(said.map(\.text).joined(separator: "\n\n"))
                    return 0
                }
                if let card = state.entries.last(where: { $0.who == .card }) {
                    print("The bot is asking: \(card.text)\nAnswer it in Orca.")
                    return 0
                }
            }
            fputs("No answer within \(Int(wait)) s. The chat is still in Orca.\n", stderr)
            return 2
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}
