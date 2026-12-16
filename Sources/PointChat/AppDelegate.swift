import AppKit
import Carbon.HIToolbox
import PointChatCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var hotkey: Hotkey?
    private var session: PointSession?
    private var askedAccessibility = false
    private var askedScreen = false
    private let screenItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let accessibilityItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let shareName = NSMenuItem(title: "Include My Full Name in Messages", action: #selector(toggleName), keyEquivalent: "")
    private let placeItems = NSMenu()
    private let siteItems = NSMenu()
    private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The bigger mouse pointer belongs to the whole login session: put the normal size back
        // if an earlier run ended before it could, and when this one is told to end.
        BigPointer.stop()
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { BigPointer.stop() }
                exit(0)
            }
            source.resume()
            signals.append(source)
        }

        hotkey = Hotkey(keyCode: kVK_Space, modifiers: controlKey | shiftKey) { [weak self] in self?.point() }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: "Point & Chat")
        let menu = NSMenu()
        let pointItem = NSMenuItem(title: "Point and Chat", action: #selector(point), keyEquivalent: "")
        pointItem.target = self
        if hotkey != nil {
            // Shown next to the title; the shortcut itself is the system-wide one above.
            pointItem.keyEquivalent = " "
            pointItem.keyEquivalentModifierMask = [.control, .shift]
        }
        menu.addItem(pointItem)
        if hotkey == nil {
            let note = NSMenuItem(title: "Control+Shift+Space is taken by another app", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
        } else if Self.macOSUsesShortcut {
            // macOS keeps the key for itself, so the shortcut never reaches this app.
            let note = NSMenuItem(title: "macOS uses Control+Shift+Space for a shortcut of its own", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            let fix = NSMenuItem(title: "Turn That Off in Keyboard Settings…", action: #selector(openKeyboardSettings), keyEquivalent: "")
            fix.target = self
            menu.addItem(fix)
        }
        // Which Orca the bots are from: this Mac's, or another Mac's through ssh.
        menu.addItem(.separator())
        let places = NSMenuItem(title: "Bots From", action: nil, keyEquivalent: "")
        places.submenu = placeItems
        menu.addItem(places)
        // The websites where only one bot answers.
        let sites = NSMenuItem(title: "Websites With Their Own Bot", action: nil, keyEquivalent: "")
        sites.submenu = siteItems
        menu.addItem(sites)
        shareName.target = self
        menu.addItem(shareName)

        // The two permissions, as they are now: a click opens the right list in System Settings.
        menu.addItem(.separator())
        for item in [accessibilityItem, screenItem] {
            item.target = self
            menu.addItem(item)
        }
        let reveal = NSMenuItem(title: "Show Point & Chat in Finder", action: #selector(revealApp), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Point & Chat", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        statusItem.menu = menu

        // Ask for both permissions at the start: asking is what puts the app in the two lists
        // of System Settings, where it is then switched on.
        // (Not in a test run from a terminal: there macOS would ask for the terminal instead.)
        if ProcessInfo.processInfo.environment["POINTCHAT_DEMO"] != nil {
            askedAccessibility = true
            askedScreen = true
        }
        if !Pointer.allowed && !askedAccessibility {
            askedAccessibility = true
            Pointer.askForPermission()
        }
        if !Capture.allowed && !askedScreen {
            askedScreen = true
            Capture.askForPermission()
        }

        debugLog("launched, accessibility \(Pointer.allowed), screen \(Capture.allowed), shortcut \(hotkey != nil), macOS has it \(Self.macOSUsesShortcut)")
        // For trying it without hands: POINTCHAT_DEMO opens the bar, POINTCHAT_DEMO_ASK also
        // sends that question (with nothing pointed at) a moment later.
        let env = ProcessInfo.processInfo.environment
        // POINTCHAT_DEMO_SWEEP=FILE measures how well the outline keeps up with a made-up
        // pointer for six seconds, writes the numbers to FILE and quits.
        if let file = env["POINTCHAT_DEMO_SWEEP"] {
            let session = PointSession(orca: OrcaClient(place: Places.current)) { [weak self] in self?.session = nil }
            self.session = session
            session.sweep(seconds: 6) { summary in
                try? (summary + "\n").write(toFile: file, atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
            return
        }
        if env["POINTCHAT_DEMO"] != nil { point() }
        // POINTCHAT_DEMO_SITES=a.example,-,b.example: as if the pointer went from one website to the
        // next every second and a half ("-" is no website).
        if let sites = env["POINTCHAT_DEMO_SITES"] {
            for (index, site) in sites.split(separator: ",").enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 + 1.5 * Double(index)) {
                    MainActor.assumeIsolated { self.session?.model.point(at: site == "-" ? nil : String(site)) }
                }
            }
        }
        if let question = env["POINTCHAT_DEMO_ASK"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated {
                    guard let model = self.session?.model else { return }
                    model.collect = { nil }
                    model.draft = question
                    model.send()
                }
            }
        }
    }

    private func use(_ place: OrcaPlace) {
        Places.current = place
        if let open = session, !open.model.started { open.model.use(place) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        BigPointer.stop()
    }

    @objc private func toggleName() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "shareFullName"), forKey: "shareFullName")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        shareName.state = UserDefaults.standard.bool(forKey: "shareFullName") ? .on : .off
        placeItems.removeAllItems()
        for place in Places.all {
            placeItems.addItem(ActionItem(Places.menuTitle(place), on: place == Places.current) { [weak self] in
                self?.use(place)
            })
        }
        placeItems.addItem(.separator())
        placeItems.addItem(ActionItem("Orca on Another Mac…") { [weak self] in
            if let place = Places.askForOther() { self?.use(place) }
        })

        siteItems.removeAllItems()
        siteItems.autoenablesItems = false
        for rule in SiteStore.rules {
            let item = NSMenuItem(title: SiteStore.title(rule), action: nil, keyEquivalent: "")
            let inner = NSMenu()
            inner.addItem(ActionItem("Let Any Bot Answer on \(rule.site)") { [weak self] in
                SiteStore.remove(rule.site)
                self?.session?.model.rulesChanged()
            })
            item.submenu = inner
            siteItems.addItem(item)
        }
        if !siteItems.items.isEmpty { siteItems.addItem(.separator()) }
        for line in ["To give a website its own bot: point at the website,", "click the bot's picture in the bar, and choose \"Use Only…\"."] {
            let hint = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            hint.isEnabled = false
            siteItems.addItem(hint)
        }

        accessibilityItem.title = Pointer.allowed ? "Accessibility: On" : "Accessibility: Off. Turn On…"
        accessibilityItem.action = Pointer.allowed ? nil : #selector(openAccessibility)
        screenItem.title = Capture.allowed ? "Screen Recording: On" : "Screen Recording: Off. Turn On…"
        screenItem.action = Capture.allowed ? nil : #selector(openScreenRecording)
    }

    @objc private func openAccessibility() {
        Pointer.askForPermission()
        Self.openSettings("Privacy_Accessibility")
    }

    @objc private func openScreenRecording() {
        Capture.askForPermission()
        Self.openSettings("Privacy_ScreenCapture")
    }

    /// When the app is missing from a list, it can be dragged into it from Finder (or added
    /// with the list's + button).
    @objc private func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// The shortcut: the bar appears and the pointer starts choosing. Pressed again before
    /// anything was sent, it puts the bar away.
    @objc func point() {
        if let open = session {
            let untouched = !open.model.started
            open.close()
            if untouched { return }
        }
        let accessibility = Pointer.allowed
        let screen = Capture.allowed
        // macOS shows each of its own questions once; after that the person turns it on in Settings.
        if !accessibility && !askedAccessibility {
            askedAccessibility = true
            Pointer.askForPermission()
        }
        if !screen && !askedScreen {
            askedScreen = true
            Capture.askForPermission()
        }
        guard accessibility || screen else { return explainPermissions() }

        let session = PointSession(orca: OrcaClient(place: Places.current)) { [weak self] in self?.session = nil }
        if !accessibility {
            session.model.hint = "Accessibility is off for Point & Chat, so it can only take whole windows or an area you drag, and cannot read their text."
        } else if !screen {
            session.model.hint = "Screen Recording is off for Point & Chat, so the bot gets the text you point at but no picture."
        }
        self.session = session
        session.show()
    }

    /// True when one of macOS's own keyboard shortcuts (Keyboard > Keyboard Shortcuts) is on and
    /// set to our key. Control+Space and Control+Option+Space, for instance, are taken out of the
    /// box by the input source shortcuts, which is why the shortcut has Shift in it.
    private static var macOSUsesShortcut: Bool {
        let all = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
        return all.values.contains { entry in
            guard let entry = entry as? [String: Any], (entry["enabled"] as? Int ?? 0) != 0,
                  let keys = (entry["value"] as? [String: Any])?["parameters"] as? [Int], keys.count == 3 else { return false }
            return keys[1] == kVK_Space && keys[2] == Int(NSEvent.ModifierFlags([.control, .shift]).rawValue)
        }
    }

    @objc private func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func explainPermissions() {
        let box = NSAlert()
        box.messageText = "Point & Chat needs two permissions"
        box.informativeText = """
        Accessibility lets it see which item your pointer is on and read its text.
        Screen & System Audio Recording lets it give the bot a picture of that item.

        Turn Point & Chat on in both lists under System Settings > Privacy & Security, then open Point & Chat again.
        """
        box.addButton(withTitle: "Open Accessibility")
        box.addButton(withTitle: "Open Screen Recording")
        box.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        switch box.runModal() {
        case .alertFirstButtonReturn: Self.openSettings("Privacy_Accessibility")
        case .alertSecondButtonReturn: Self.openSettings("Privacy_ScreenCapture")
        default: break
        }
    }

    private static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
