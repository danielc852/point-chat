import XCTest
@testable import PointChatCore

final class CanonTests: XCTestCase {
    // The expected text and hash come from another client whose requests Orca accepted live,
    // run on the same value.
    func testFingerprintMatchesAnAcceptedClient() {
        let fields: [String: JSON] = [
            "body": .object([
                "kind": .string("message"), "role": .string("user"),
                "blocks": .array([
                    .object(["type": .string("text"), "text": .string("What is \"this\"?\n\tTab \\ slash / é 你好 \u{01}")]),
                    .object(["type": .string("image-ref"), "path": .string("/tmp/a b.png")]),
                ]),
            ]),
            "delivery": .string("queue-if-active"),
        ]
        let canon = JSON.object(["method": .string("agentSession.send"), "sessionId": .string("s-1"), "fields": .object(fields)]).canonical
        XCTAssertEqual(canon, #"{"fields":{"body":{"blocks":[{"text":"What is \"this\"?\n\tTab \\ slash / é 你好 \u0001","type":"text"},{"path":"/tmp/a b.png","type":"image-ref"}],"kind":"message","role":"user"},"delivery":"queue-if-active"},"method":"agentSession.send","sessionId":"s-1"}"#)
        XCTAssertEqual(OrcaClient.fingerprint(method: "agentSession.send", sessionId: "s-1", fields: fields),
                       "ba71def6c4802cdecd6c538276aa3551f7654481b3b27c162a2d7a0e2e5aa347")
    }

    func testEnvelopeShape() {
        guard case .object(let env) = OrcaClient.envelope(sessionId: "s", fence: 7, method: "agentSession.send", fields: [:]) else {
            return XCTFail("not an object")
        }
        XCTAssertEqual(env["sessionId"], .string("s"))
        XCTAssertEqual(env["expectedRuntimeFence"], .int(7))
        guard case .string(let op)? = env["clientOperationId"] else { return XCTFail("no operation id") }
        XCTAssertNotNil(op.range(of: #"^\d{13}-[0-9a-f]{32}$"#, options: .regularExpression))
    }
}

final class MessageTests: XCTestCase {
    func testComposeAndCutBack() {
        let sent = Message.compose(question: "  What does this error mean?\n\nSecond paragraph. ", asker: "Alex  Kim",
                                   appName: "Slack", windowTitle: "general", kind: "text",
                                   text: "Build failed\n\nexit code 1")
        XCTAssertEqual(sent, """
        Asked by: Alex Kim (through Point & Chat on this Mac)

        What does this error mean?

        Second paragraph.

        [Point & Chat] I pointed at this on my screen: text in Slack (window "general").
        Its text:
        <pointed-text>
        Build failed

        exit code 1
        </pointed-text>
        """)
        XCTAssertEqual(Message.displayText(sent), "What does this error mean?\n\nSecond paragraph.")
    }

    func testNoNameOrAttachmentPathByDefault() {
        XCTAssertEqual(Message.compose(question: "Q"), "Q")
        XCTAssertEqual(Message.compose(question: "Q", asker: "  "), "Q")
        XCTAssertEqual(Message.compose(question: "Q", appName: "", kind: "area", text: ""), "Q")
        XCTAssertEqual(Message.displayText("Asked by: who?\n\nPlease check"), "Asked by: who?\n\nPlease check")
    }

    func testCapturedLinksAreHiddenButTypedQuestionsAreUnchanged() {
        let url = "https://user:pw@shop.example.com/orders/private?token=secret#part"
        let question = "Read \(url)"
        let sent = Message.compose(question: question, appName: "Browser",
                                   windowTitle: "Order - shop.example.com/orders/private",
                                   text: "🚀 \(url)\nlocalhost:8080/signin?code=secret\nDone", address: url)
        XCTAssertEqual(Message.displayText(sent), question)
        let note = String(sent.dropFirst(question.count))
        XCTAssertTrue(note.contains("Order - [link]"))
        XCTAssertTrue(note.contains("🚀 [link]\n[link]\nDone"))
        XCTAssertTrue(note.contains("The website is https://shop.example.com"))
        for fragment in ["private", "secret", "pw@", "#part"] { XCTAssertFalse(note.contains(fragment)) }
    }

    func testLinkDetectionForAutomaticPictures() {
        for text in ["HTTPS://shop.example.com/orders", "shop.example.com?token=secret", "localhost:8080/#top"] {
            XCTAssertTrue(Message.containsLink(text), text)
        }
        XCTAssertFalse(Message.containsLink("Build failed\napi.js line 42"))
    }

    func testTextOnly() {
        let text = Message.compose(question: "Q", asker: "D", appName: "Notes", kind: "table", text: "a\nb")
        XCTAssertTrue(text.hasSuffix("table in Notes.\nIts text:\n<pointed-text>\na\nb\n</pointed-text>"))
        XCTAssertEqual(Message.displayText(text), "Q")
    }

    func testFollowUpHasNoNote() {
        let sent = Message.compose(question: "And then?", asker: "D")
        XCTAssertFalse(sent.contains("[Point & Chat]"))
        XCTAssertEqual(Message.displayText(sent), "And then?")
    }

    func testOtherPeoplesTextIsLeftAlone() {
        XCTAssertEqual(Message.displayText("Typed in the Orca app"), "Typed in the Orca app")
    }
}

final class ChatStateTests: XCTestCase {
    private func item(_ id: String, _ seq: Int, rev: Int = 1, _ body: [String: Any]) -> [String: Any] {
        ["itemId": id, "sequence": seq, "revision": rev, "body": body]
    }

    private func msg(_ role: String, _ text: String) -> [String: Any] {
        ["kind": "message", "role": role, "blocks": [["type": "text", "text": text]]]
    }

    private func page(epoch: String = "e1", items: [[String: Any]], working: Bool = false, seq: Int = 0,
                      removed: [String] = [], actionable: [String] = []) -> [String: Any] {
        ["epoch": epoch, "items": items, "working": working, "fence": 3, "removedItemIds": removed,
         "actionablePromptIds": actionable, "liveCursor": ["epoch": epoch, "sequence": seq]]
    }

    func testEntriesInOrderWithoutReasoningOrTools() {
        var state = ChatState()
        state.apply(["ok": true, "page": page(items: [
            item("b", 5, msg("assistant", "It is a timeout.")),
            item("a", 1, msg("user", "Asked by: D (through Point & Chat on this Mac)\n\nWhat is this?")),
            item("r", 2, msg("reasoning", "thinking…")),
            item("t", 3, ["kind": "tool-call", "name": "Read", "state": "completed"]),
        ], seq: 5)])
        XCTAssertEqual(state.entries.map(\.text), ["What is this?", "It is a timeout."])
        XCTAssertEqual(state.entries.map(\.who), [.person, .bot])
        XCTAssertEqual(state.fence, 3)
        XCTAssertEqual(state.liveCursor, Cursor(epoch: "e1", sequence: 5))
        XCTAssertNil(state.currentTool)
    }

    func testNewerRevisionReplacesAndRemovedGoes() {
        var state = ChatState()
        state.apply(["ok": true, "page": page(items: [item("b", 5, rev: 1, msg("assistant", "It is")), item("x", 6, msg("assistant", "gone"))])])
        state.apply(["ok": true, "page": page(items: [item("b", 5, rev: 2, msg("assistant", "It is a timeout."))], removed: ["x"])])
        state.apply(["ok": true, "page": page(items: [item("b", 5, rev: 1, msg("assistant", "old"))])])
        XCTAssertEqual(state.entries.map(\.text), ["It is a timeout."])
    }

    func testResetAndNewEpochStartAgain() {
        var state = ChatState()
        state.apply(["ok": true, "page": page(items: [item("a", 1, msg("assistant", "one"))])])
        state.apply(["ok": false, "reset": "cursor_compacted", "page": page(items: [item("b", 2, msg("assistant", "two"))])])
        XCTAssertEqual(state.entries.map(\.text), ["two"])
        state.apply(["ok": true, "page": page(epoch: "e2", items: [item("c", 1, msg("assistant", "three"))])])
        XCTAssertEqual(state.entries.map(\.text), ["three"])
    }

    func testWorkingToolAndPendingCard() {
        var state = ChatState()
        state.apply(["ok": true, "page": page(items: [
            item("t", 3, ["kind": "tool-call", "name": "Bash", "state": "running"]),
            item("q", 4, ["kind": "question", "question": "Which one?", "resolution": ["state": "pending"]]),
            item("done", 2, ["kind": "approval", "title": "Allow Bash?", "resolution": ["state": "resolved"]]),
        ], working: true)])
        XCTAssertTrue(state.working)
        XCTAssertEqual(state.currentTool, "Bash")
        XCTAssertEqual(state.entries, [Entry(id: "q", who: .card, text: "Which one?")])
    }
}

final class RemoteTests: XCTestCase {
    func testOnlyAMacAddressIsTaken() {
        XCTAssertEqual(OrcaPlace(host: nil), .thisMac)
        XCTAssertEqual(OrcaPlace(host: "  "), .thisMac)
        XCTAssertEqual(OrcaPlace(host: " alex@192.0.2.10 "), .mac("alex@192.0.2.10"))
        XCTAssertEqual(OrcaPlace(host: "other-mac"), .mac("other-mac"))
        XCTAssertEqual(OrcaPlace(host: "alex@192.0.2.10")?.title, "alex@192.0.2.10")
        // Nothing ssh could read as an option or a second word.
        for bad in ["-oProxyCommand=x", "a b", "a@b@c", "user@", "@host", "a;b", "a@b c", "$(x)"] {
            XCTAssertNil(OrcaPlace(host: bad), bad)
        }
    }

    func testTheCommandIsTheLastWordAfterTheAddress() {
        let args = Remote.arguments(host: "alex@192.0.2.10", command: "echo hi")
        XCTAssertEqual(Array(args.suffix(3)), ["--", "alex@192.0.2.10", "echo hi"])
        XCTAssertTrue(args.contains("BatchMode=yes")) // never waits for a password
    }

    func testScriptsFitInsideSingleQuotes() {
        XCTAssertFalse(Remote.relay.contains("'"))
        XCTAssertFalse(Remote.pictures.contains("'"))
        XCTAssertTrue(Remote.python(Remote.relay, "30").hasSuffix("' 30"))
        XCTAssertTrue(Remote.upload(named: "point-1.png").contains("cat > \"$d/point-1.png\""))
    }

    func testPicturesAreCutBackIntoFiles() {
        var stream = Data()
        stream.append(Data("{\"folder\": \"a\", \"size\": 3}\n".utf8))
        stream.append(Data([1, 10, 3])) // a newline byte inside a picture
        stream.append(Data("{\"folder\": \"b\", \"size\": 2}\n".utf8))
        stream.append(Data([7, 8]))
        stream.append(Data("{\"folder\": \"cut\", \"size\": 9}\n".utf8))
        stream.append(Data([1]))
        XCTAssertEqual(Remote.split(stream), ["a": Data([1, 10, 3]), "b": Data([7, 8])])
    }
}

final class SitesTests: XCTestCase {
    func testAWebsiteIsNamedByItsAddressWithoutThePage() {
        XCTAssertEqual(Sites.name(of: URL(string: "https://shop.example.com/orders/12?x=1")!), "shop.example.com")
        XCTAssertEqual(Sites.name(of: URL(string: "https://WWW.Example.com/")!), "example.com")
        XCTAssertEqual(Sites.name(of: URL(string: "http://localhost:8080/login")!), "localhost:8080")
        XCTAssertEqual(Sites.name(of: URL(string: "https://example.com:443/")!), "example.com")
        XCTAssertNil(Sites.name(of: URL(string: "file:///tmp/page.html")!))
        XCTAssertNil(Sites.name(of: URL(string: "chrome://settings")!))
    }

    func testWhatAPersonWrites() {
        XCTAssertEqual(Sites.name(typed: " shop.example.com "), "shop.example.com")
        XCTAssertEqual(Sites.name(typed: "localhost:8080"), "localhost:8080")
        XCTAssertEqual(Sites.name(typed: "https://preview.shop.example.com/orders"), "preview.shop.example.com")
        XCTAssertNil(Sites.name(typed: "my desk"))
        XCTAssertNil(Sites.name(typed: "mydesk"))
        XCTAssertNil(Sites.name(typed: ""))
    }

    func testOnlyWebsiteOriginIsSent() {
        XCTAssertEqual(Sites.address(of: URL(string: "https://user:pw@shop.example.com/orders/12?token=abc#top")!),
                       "https://shop.example.com")
        XCTAssertEqual(Sites.address(of: URL(string: "http://localhost:8080/login")!), "http://localhost:8080")
        XCTAssertNil(Sites.address(of: URL(string: "file:///tmp/a.html")!))
        let sent = Message.compose(question: "Q", asker: "D", appName: "Chrome", address: "https://shop.example.com/orders")
        XCTAssertTrue(sent.contains("The website is https://shop.example.com"))
        XCTAssertFalse(sent.contains("orders"))
        XCTAssertEqual(Message.displayText(sent), "Q")
    }

    func testOneRulePerWebsite() {
        var rules = Sites.adding(SiteRule(site: "shop.example.com", host: "alex@192.0.2.10", botId: "b2", bot: "Shop"), to: [])
        rules = Sites.adding(SiteRule(site: "example.com", host: nil, botId: "b1", bot: "Helper"), to: rules)
        rules = Sites.adding(SiteRule(site: "example.com", host: nil, botId: "b9", bot: "Planner"), to: rules)
        XCTAssertEqual(rules.map(\.site), ["example.com", "shop.example.com"])
        XCTAssertEqual(Sites.rule(for: "example.com", in: rules)?.bot, "Planner")
        XCTAssertNil(Sites.rule(for: "other.example", in: rules))
        XCTAssertNil(Sites.rule(for: nil, in: rules))
        XCTAssertEqual(Sites.decode(Sites.encode(rules)), rules)
        XCTAssertEqual(Sites.decode("not json"), [])
        XCTAssertEqual(Sites.removing("example.com", from: rules).map(\.site), ["shop.example.com"])

        XCTAssertNil(Sites.bot(of: rules[1], in: [], on: .mac("alex@192.0.2.10")))
    }

    func testRuleRequiresTheOriginalBotAndMac() {
        var rule = SiteRule(site: "shop.example.com", host: nil, botId: "b1", bot: "Shop")
        let replacement = Bot(id: "b7", name: "Shop", agent: "demo", paused: false, avatarFile: nil)
        let original = Bot(id: "b1", name: "Renamed", agent: "demo", paused: false, avatarFile: nil)
        let paused = Bot(id: "b1", name: "Shop", agent: "demo", paused: true, avatarFile: nil)
        XCTAssertNil(Sites.bot(of: rule, in: [replacement, paused], on: .thisMac))
        XCTAssertEqual(Sites.bot(of: rule, in: [replacement, original], on: .thisMac), original)
        rule.host = "other-mac"
        XCTAssertNil(Sites.bot(of: rule, in: [original], on: .thisMac))
        XCTAssertEqual(Sites.bot(of: rule, in: [original], on: .mac("other-mac")), original)
    }

    func testMissingBotIDKeepsWebsiteLocked() {
        let legacy = Sites.decode(#"[{"site":"shop.example.com","bot":"Shop"}]"#)
        XCTAssertEqual(legacy.count, 1)
        let bot = Bot(id: "b1", name: "Shop", agent: "demo", paused: false, avatarFile: nil)
        for id in [nil, "", "  "] as [String?] {
            let rule = SiteRule(site: "shop.example.com", host: nil, botId: id, bot: "Shop")
            XCTAssertNil(Sites.bot(of: rule, in: [bot], on: .thisMac))
        }
    }
}
