import AppKit
import ApplicationServices
import PointChatCore

/// Screen points are measured from the top-left corner of the main display here: that is what
/// macOS's window list, its accessibility service and its screenshot service all use.
@MainActor
enum Geometry {
    static var mainHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// Top-left based <-> AppKit's bottom-left based: the same flip both ways.
    static func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
    }

    static var mouse: CGPoint {
        let p = NSEvent.mouseLocation
        return CGPoint(x: p.x, y: mainHeight - p.y)
    }
}

/// The thing under the pointer: one item of an app's window (a message, a table, a button), or
/// the whole window when the app tells us nothing finer.
struct Target {
    let rect: CGRect
    let pid: pid_t
    let appName: String
    let windowTitle: String?
    /// What kind of thing it is, in the app's own words ("text", "button", "table").
    let kind: String?
    /// The ordinary window it is in: where the bar moves to. nil for a menu or a dragged area.
    let window: CGRect?
    /// When it is part of a web page: the website (`shop.example.com`) and the page's address.
    var site: String?
    var address: String?
    fileprivate let windowElement: AXUIElement?
    fileprivate let element: AXUIElement?

    /// The same window of the same app as `other`.
    func sameWindow(as other: Target) -> Bool { pid == other.pid && window == other.window }
}

/// What the bot is given about the thing that was pointed at.
struct Pointed {
    let appName: String
    let windowTitle: String?
    let kind: String?
    let text: String
    let picture: URL?
    /// The web page it is on, when it is on one.
    var address: String?
}

/// Follows the mouse pointer and reports the item under it. macOS's accessibility service (the
/// one screen readers use) says which item that is and what text it holds.
///
/// Three ways to choose, until the first message goes:
/// - just point: the outline follows the pointer, and typing keeps whatever it is on;
/// - click: that item is kept, wherever the pointer goes next;
/// - drag: the dragged area is kept instead of an item (a picture only, no text).
/// Clicks and drags are caught before the app under them sees them; scrolling is not.
@MainActor
final class Pointer {
    var onTarget: (Target) -> Void = { _ in }
    var onChoosing: (Bool) -> Void = { _ in }
    private var selection = 0
    /// The pointer is not followed, and clicks are not caught, over this rectangle (our own chat window).
    var ignore: () -> CGRect = { .null }
    /// True while a menu of ours is open: nothing is followed and no click is caught.
    var paused = false
    /// True while there is text in the bar: the outline stays on what it was on.
    var typing = false {
        didSet { if oldValue && !typing { refresh() } }
    }

    private(set) var target: Target?

    /// For measuring (`POINTCHAT_DEMO_SWEEP`): the pointer is taken to be here, not where the mouse is.
    var stand: CGPoint?
    /// How quickly the outline keeps up, in milliseconds: from a pointer move to the outline
    /// being told (`lag`), the part of it spent asking the app (`find`) and drawing (`draw`).
    struct Pace {
        var lag: [Double] = []
        var find: [Double] = []
        var draw: [Double] = []
        var moves = 0
        var changes = 0
        let began = ProcessInfo.processInfo.systemUptime
    }
    private(set) var pace = Pace()
    /// When the oldest pointer move that the outline does not show yet happened.
    private var unserved: TimeInterval?

    var paceSummary: String {
        func line(_ name: String, _ values: [Double]) -> String {
            guard !values.isEmpty else { return "\(name): none" }
            let sorted = values.sorted()
            return String(format: "%@: middle %.1f ms, 9 in 10 under %.1f, worst %.1f (%d)", name, sorted[sorted.count / 2],
                          sorted[min(sorted.count - 1, sorted.count * 9 / 10)], sorted.last!, sorted.count)
        }
        let seconds = ProcessInfo.processInfo.systemUptime - pace.began
        return String(format: "pace over %.1f s: %d moves, %d answers, %d changes of item\n  ", seconds, pace.moves, pace.lag.count, pace.changes)
            + [line("move to outline", pace.lag), line("asking the app", pace.find), line("drawing", pace.draw)].joined(separator: "\n  ")
    }

    /// A click or a drag has fixed the choice.
    private var kept = false
    private var following: Bool { !kept && !typing && !stopped }
    private var stopped = false

    private var monitors: [Any] = []
    private var timer: Timer?
    private let queue = DispatchQueue(label: "pointchat.accessibility")
    private let finder = Finder()
    private var busy = false
    private var again = false

    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var catchers: [NSWindow] = []
    private var pressed: CGPoint?
    private var dragging = false

    static var allowed: Bool { AXIsProcessTrusted() }

    /// Makes macOS show its own question and puts the app in the Accessibility list.
    static func askForPermission() {
        let prompt = "AXTrustedCheckOptionPrompt" as CFString // kAXTrustedCheckOptionPrompt
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    func start() {
        // The pointer's place is looked at 120 times a second. (macOS does tell an app about
        // pointer moves over other apps, but only some of the time: after another app's window
        // was brought forward it stopped, and the outline moved twice a second.) A still
        // pointer is looked under four times a second, because the page under it can change.
        var last = CGPoint(x: -1, y: -1)
        var ticks = 0
        let watch = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let point = Geometry.mouse
                ticks += 1
                if point != last {
                    last = point
                    self.pace.moves += 1
                    self.refresh()
                } else if ticks % 30 == 0 {
                    self.refresh()
                }
                if ticks % 240 == 0 { debugLog(self.paceSummary) }
            }
        }
        RunLoop.main.add(watch, forMode: .common)
        timer = watch
        // Scrolling changes what is under a still pointer at once, when macOS tells us about it.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.refresh() }
            return event
        }) { monitors.append(local) }
        // POINTCHAT_NO_CLICKS leaves clicks alone: for trying the bar without getting in the way.
        if ProcessInfo.processInfo.environment["POINTCHAT_NO_CLICKS"] == nil, !startTap() { startCatchers() }
        refresh()
    }

    /// Each time choosing ends, how well the outline kept up is added to
    /// `~/Library/Logs/PointChat/pace.log`, so that "it felt slow" can be looked up afterwards.
    private func keepPace() {
        guard pace.moves > 0, !pace.lag.isEmpty,
              let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let folder = logs.appendingPathComponent("Logs/PointChat")
        let file = folder.appendingPathComponent("pace.log")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > 200_000 { try? FileManager.default.removeItem(at: file) }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = Data("\(stamp) \(paceSummary)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: file)
        }
    }

    /// For measuring: follows a made-up pointer instead of the mouse. `next` is asked 120 times
    /// a second for where it is now.
    func startSweep(_ next: @escaping () -> CGPoint) {
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stand = next()
                self?.pace.moves += 1
                self?.refresh()
            }
        }
    }

    func stop() {
        if !stopped { keepPace() }
        stopped = true
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        timer?.invalidate()
        timer = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
            CFMachPortInvalidate(tap)
        }
        tap = nil
        tapSource = nil
        catchers.forEach { $0.orderOut(nil) }
        catchers = []
    }

    /// One step out to the item that contains this one (a line -> its message -> the list).
    func widen() { step(1) }
    func narrow() { step(-1) }

    private func step(_ by: Int) {
        guard following else { return }
        queue.async { self.finder.offset += by }
        refresh()
    }

    /// Asking an app about its items can take a moment, so it happens off the main thread, one
    /// question at a time, always for the newest pointer position.
    private func refresh(_ time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard following, pressed == nil, !paused else { return }
        if unserved == nil { unserved = time }
        if busy {
            again = true
            return
        }
        let point = stand ?? Geometry.mouse
        if ignore().contains(point) {
            unserved = nil
            return
        }
        busy = true
        let since = unserved ?? time
        unserved = nil
        let finder = self.finder
        queue.async {
            let asked = CFAbsoluteTimeGetCurrent()
            let found = finder.find(at: point)
            let took = (CFAbsoluteTimeGetCurrent() - asked) * 1000
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busy = false
                    defer {
                        self.pace.find.append(took)
                        self.pace.lag.append((ProcessInfo.processInfo.systemUptime - since) * 1000)
                    }
                    if self.following, self.pressed == nil, let found {
                        let same = self.target.map {
                            $0.rect == found.rect && $0.pid == found.pid && $0.kind == found.kind && $0.window == found.window
                                && $0.site == found.site
                        } ?? false
                        self.target = found
                        if !same {
                            let drawn = CFAbsoluteTimeGetCurrent()
                            self.onTarget(found)
                            if self.selection > 0 { self.onChoosing(false) }
                            self.pace.draw.append((CFAbsoluteTimeGetCurrent() - drawn) * 1000)
                            self.pace.changes += 1
                        }
                    }
                    if self.again {
                        self.again = false
                        self.refresh()
                    }
                }
            }
        }
    }

    // MARK: Click and drag

    /// Called for every left mouse press, drag and release while choosing. True means "ours":
    /// the app under the pointer never sees it.
    fileprivate func mouse(_ type: CGEventType, at point: CGPoint) -> Bool {
        guard !stopped, !paused else { return false }
        switch type {
        case .leftMouseDown:
            if ignore().contains(point) { return false } // a click in our own window
            selection += 1
            onChoosing(true)
            pressed = point
            dragging = false
            return true
        case .leftMouseDragged:
            guard let from = pressed else { return false }
            if !dragging && hypot(point.x - from.x, point.y - from.y) > 5 { dragging = true }
            if dragging { showArea(area(from, point), site: target?.site) }
            return true
        case .leftMouseUp:
            guard let from = pressed else { return false }
            pressed = nil
            let rect = area(from, point)
            if dragging, rect.width >= 12, rect.height >= 12 {
                keep(at: from, area: rect)
            } else {
                keep(at: point)
            }
            dragging = false
            return true
        default:
            return false
        }
    }

    private func area(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private func showArea(_ rect: CGRect, site: String?) {
        // The site is only for choosing a bot. No window details travel with an area.
        let area = Target(rect: rect, pid: 0, appName: "", windowTitle: nil,
                          kind: "area", window: nil, site: site, address: nil,
                          windowElement: nil, element: nil)
        target = area
        onTarget(area)
    }

    private func keep(at point: CGPoint, area: CGRect? = nil) {
        kept = true
        let finder = self.finder
        let current = selection
        queue.async {
            // Resolve the actual click or drag origin even if typing froze the last hover.
            let found = finder.find(at: point)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard !self.stopped, current == self.selection else { return }
                    if let area {
                        self.showArea(area, site: found?.site)
                    } else if let found {
                        self.target = found
                        self.onTarget(found)
                    } else {
                        // Do not send to the previous site's bot after a missed click.
                        self.kept = false
                        self.target = nil
                        self.refresh()
                        return
                    }
                    self.onChoosing(false)
                }
            }
        }
    }

    /// Brings the window of what is pointed at in front of every other window, and its app to
    /// the front. `done` says whether anything had to move.
    func bringForward(_ target: Target, done: @escaping (Bool) -> Void) {
        guard target.pid != 0, let app = NSRunningApplication(processIdentifier: target.pid) else { return done(false) }
        let appInFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
        queue.async {
            var moved = !appInFront
            if AXIsProcessTrusted() {
                if let window = target.windowElement {
                    let isMain: Bool = Finder.value(window, kAXMainAttribute) ?? false
                    if !isMain || !appInFront {
                        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                        moved = true
                    }
                }
                if !appInFront {
                    let element = AXUIElementCreateApplication(target.pid)
                    AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if !appInFront { app.activate() }
                    done(moved)
                }
            }
        }
    }

    /// `PointChat --probe FILE`: how long "what is under this point?" takes, asked for points all
    /// over the screens, by app and by part of the question. Nothing is shown or changed.
    static func probe() -> String {
        let finder = Finder()
        var rows: [String: [(window: Double, hit: Double, chain: Double, steps: Int)]] = [:]
        var sites: [String: Int] = [:]
        var pageTimes: [Double] = []
        for screen in NSScreen.screens {
            let frame = Geometry.flip(screen.frame)
            for x in stride(from: frame.minX + 60, to: frame.maxX, by: 130) {
                for y in stride(from: frame.minY + 60, to: frame.maxY, by: 110) {
                    let found = finder.find(at: CGPoint(x: x, y: y))
                    let time = finder.timing
                    if let found, found.pid != 0 {
                        sites["\(found.appName): \(found.site ?? "no website")", default: 0] += 1
                    }
                    if time.page > 0 { pageTimes.append(time.page) }
                    rows[found?.appName ?? "(nothing)", default: []].append((time.window, time.hit, time.chain, time.steps))
                }
            }
        }
        func middle(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        var lines = ["accessibility \(AXIsProcessTrusted())",
                     "app | points | window list ms (middle, worst) | hit ms | walk to window ms | steps (middle, most) | whole (middle, worst)"]
        for (app, list) in rows.sorted(by: { $0.key < $1.key }) {
            let whole = list.map { $0.window + $0.hit + $0.chain }
            let steps = list.map(\.steps).sorted()
            lines.append(String(format: "%@ | %d | %.1f, %.1f | %.1f, %.1f | %.1f, %.1f | %d, %d | %.1f, %.1f", app, list.count,
                                middle(list.map(\.window)), list.map(\.window).max()!, middle(list.map(\.hit)), list.map(\.hit).max()!,
                                middle(list.map(\.chain)), list.map(\.chain).max()!, steps[steps.count / 2], steps.last!,
                                middle(whole), whole.max()!))
        }
        lines.append("websites (points):")
        for (name, count) in sites.sorted(by: { $0.key < $1.key }) { lines.append("  \(name) | \(count)") }
        if !pageTimes.isEmpty {
            lines.append(String(format: "looking for the page from the browser window: %d times, middle %.1f ms, worst %.1f ms",
                                pageTimes.count, middle(pageTimes), pageTimes.max()!))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The usual way to catch clicks: a tap on the mouse events of the whole session. macOS
    /// allows it only with the Accessibility permission.
    private func startTap() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue | 1 << CGEventType.leftMouseDragged.rawValue
            | 1 << CGEventType.leftMouseUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: pointerTap,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        tapSource = source
        return true
    }

    fileprivate func tapWasDisabled() {
        if let tap, !stopped { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Without that permission: an almost invisible window over each screen takes the clicks
    /// instead. It also takes the scrolling, which is why the tap is preferred.
    private func startCatchers() {
        for screen in NSScreen.screens {
            let window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = NSColor(white: 0, alpha: 0.01) // fully clear windows get no clicks
            window.hasShadow = false
            window.level = .floating
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.setFrame(screen.frame, display: false)
            window.contentView = CatchView(pointer: self)
            window.orderFrontRegardless()
            catchers.append(window)
        }
    }

    /// The chosen item's text and its picture, for the first message.
    func collect() async -> Pointed? {
        guard let target else { return nil }
        let text: String = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: target.element.map { Finder.text(of: $0) } ?? "") }
        }
        var picture: URL?
        // A visible link can reveal the very codes removed from the text. A manual drag
        // is an explicit picture selection and has no accessibility text or window title.
        if Capture.allowed, !Message.containsLink(text), !Message.containsLink(target.windowTitle ?? "") {
            picture = try? await Capture.shoot(target.rect)
        }
        return Pointed(appName: target.appName, windowTitle: target.windowTitle, kind: target.kind, text: text,
                       picture: picture, address: target.address)
    }
}

/// The session-wide mouse tap calls this on the main thread for each press, drag and release.
private func pointerTap(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                        info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let info else { return Unmanaged.passUnretained(event) }
    let pointer = Unmanaged<Pointer>.fromOpaque(info).takeUnretainedValue()
    let ours = MainActor.assumeIsolated { () -> Bool in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            pointer.tapWasDisabled()
            return false
        }
        return pointer.mouse(type, at: event.location)
    }
    return ours ? nil : Unmanaged.passUnretained(event)
}

private final class CatchView: NSView {
    private weak var pointer: Pointer?

    init(pointer: Pointer) {
        self.pointer = pointer
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { _ = pointer?.mouse(.leftMouseDown, at: Geometry.mouse) }
    override func mouseDragged(with event: NSEvent) { _ = pointer?.mouse(.leftMouseDragged, at: Geometry.mouse) }
    override func mouseUp(with event: NSEvent) { _ = pointer?.mouse(.leftMouseUp, at: Geometry.mouse) }
}

/// The questions to macOS, asked on the background queue only.
private final class Finder: @unchecked Sendable {
    /// How many steps outwards from the item we would pick ourselves (Up / Down arrows).
    var offset = 0
    private var lastLeaf: AXUIElement?
    private var prepared: Set<pid_t> = []
    private let me = ProcessInfo.processInfo.processIdentifier

    struct Window {
        let pid: pid_t
        let owner: String
        let title: String?
        let bounds: CGRect
        /// A normal app window, not a floating panel or an open menu.
        let ordinary: Bool
    }

    /// How long the parts of the last `find` took, in milliseconds.
    var timing: (window: Double, hit: Double, chain: Double, steps: Int, page: Double) = (0, 0, 0, 0, 0)

    func find(at point: CGPoint) -> Target? {
        let t0 = CFAbsoluteTimeGetCurrent()
        timing = (0, 0, 0, 0, 0)
        let top = topWindow(at: point)
        timing.window = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        guard let window = top else { return nil }
        let home = window.ordinary ? window.bounds : nil
        let whole = Target(rect: window.bounds, pid: window.pid, appName: window.owner, windowTitle: window.title,
                           kind: "window", window: home, site: nil, address: nil, windowElement: nil, element: nil)
        guard AXIsProcessTrusted() else { return whole }

        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.35)
        prepare(app, window.pid)

        var hit: AXUIElement?
        let t1 = CFAbsoluteTimeGetCurrent()
        let answer = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
        timing.hit = (CFAbsoluteTimeGetCurrent() - t1) * 1000
        guard answer == .success, let leaf = hit else { return whole }
        let t2 = CFAbsoluteTimeGetCurrent()
        defer { timing.chain = (CFAbsoluteTimeGetCurrent() - t2) * 1000 }
        if let lastLeaf, !CFEqual(lastLeaf, leaf) { offset = 0 }
        lastLeaf = leaf

        // From the item under the pointer outwards to its window, keeping each different size once.
        var chain: [(element: AXUIElement, frame: CGRect)] = []
        var title: String?
        var windowElement: AXUIElement?
        var page: URL?
        var current: AXUIElement? = leaf
        var steps = 0
        while let element = current, steps < 60 {
            steps += 1
            timing.steps = steps
            let role: String? = Self.value(element, kAXRoleAttribute)
            if role == (kAXApplicationRole as String) { break }
            if let frame = Self.frame(of: element), frame.width >= 4, frame.height >= 4, chain.last?.frame != frame {
                chain.append((element, frame))
            }
            // A page inside a page (a frame) has its own address: the outermost one is the website.
            if role == "AXWebArea", let url = Self.webAddress(element) { page = url }
            if role == (kAXWindowRole as String) {
                title = Self.value(element, kAXTitleAttribute)
                windowElement = element
                break
            }
            current = Self.element(element, kAXParentAttribute)
        }
        guard !chain.isEmpty else { return whole }

        // Our own pick: the first item big enough to be a thing rather than a single word.
        let pick = chain.firstIndex { $0.frame.width >= 60 && $0.frame.height >= 18 } ?? chain.count - 1
        let index = min(max(pick + offset, 0), chain.count - 1)
        offset = index - pick
        let chosen = chain[index]
        let kind: String? = Self.value(chosen.element, kAXRoleDescriptionAttribute)
        // On a browser's own parts (its tabs, its address bar) the website is still the one its window shows.
        if page == nil, let windowElement, Self.browsers.contains(bundle(of: window.pid)) {
            let t3 = CFAbsoluteTimeGetCurrent()
            page = shownPage(in: windowElement)
            timing.page = (CFAbsoluteTimeGetCurrent() - t3) * 1000
        }
        return Target(rect: chosen.frame, pid: window.pid, appName: window.owner, windowTitle: title ?? window.title,
                      kind: kind, window: home, site: page.flatMap(Sites.name(of:)), address: page.flatMap(Sites.address(of:)),
                      windowElement: windowElement, element: chosen.element)
    }

    // MARK: The web page

    private static let chromium: Set<String> = ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser",
                                                "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "org.chromium.Chromium"]
    private static let browsers = chromium.union(["com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox"])
    private var bundles: [pid_t: String] = [:]
    private var shown: (window: AXUIElement, at: Date, page: URL?)?

    private func bundle(of pid: pid_t) -> String {
        if let known = bundles[pid] { return known }
        let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        bundles[pid] = id
        return id
    }

    static func webAddress(_ area: AXUIElement) -> URL? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(area, "AXURL" as CFString, &raw) == .success, let raw else { return nil }
        if let url = raw as? URL { return url }
        return (raw as? String).flatMap(URL.init(string:))
    }

    /// The page a browser window shows, looked for among the window's parts. Asked again at
    /// most every second and a half, and never deep or wide: a browser window is a small tree
    /// until the page itself begins.
    private func shownPage(in window: AXUIElement) -> URL? {
        if let shown, CFEqual(shown.window, window), Date().timeIntervalSince(shown.at) < 1.5 { return shown.page }
        var found: URL?
        var row = [window]
        var visited = 0
        var depth = 0
        search: while !row.isEmpty, depth < 12 {
            var next: [AXUIElement] = []
            for element in row {
                visited += 1
                if visited > 300 { break search }
                let role: String? = Self.value(element, kAXRoleAttribute)
                if role == "AXWebArea" {
                    if let url = Self.webAddress(element), Sites.name(of: url) != nil {
                        found = url
                        break search
                    }
                    continue // not a website (a new-tab page): its inside is not worth reading
                }
                if role == (kAXMenuBarRole as String) { continue }
                next += Self.value(element, kAXChildrenAttribute) ?? []
            }
            row = next
            depth += 1
        }
        shown = (window, Date(), found)
        return found
    }

    /// Apps built on Chromium (Slack, Chrome, VS Code, Claude) describe their pages only after
    /// they are asked to.
    private func prepare(_ app: AXUIElement, _ pid: pid_t) {
        guard prepared.insert(pid).inserted else { return }
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if Self.chromium.contains(bundle(of: pid)) {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    /// The front-most ordinary window of another app at that point.
    func topWindow(at point: CGPoint) -> Window? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, [0, 3, 8, 101].contains(layer), // windows, panels, menus
                  let pid = info[kCGWindowOwnerPID as String] as? Int, pid_t(pid) != me,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.width >= 40, bounds.height >= 20, bounds.contains(point)
            else { continue }
            return Window(pid: pid_t(pid), owner: info[kCGWindowOwnerName as String] as? String ?? "",
                          title: info[kCGWindowName as String] as? String, bounds: bounds, ordinary: layer == 0)
        }
        return nil
    }

    // MARK: Reading an item

    static func value<T>(_ element: AXUIElement, _ name: String) -> T? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success else { return nil }
        return raw as? T
    }

    static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success, let raw,
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size,
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    /// The words in the item and everything inside it, top to bottom, each once. Bounded in
    /// size and time: a whole web page can hold thousands of items.
    static func text(of root: AXUIElement, limit: Int = 6000) -> String {
        var lines: [String] = []
        var seen: Set<String> = []
        var length = 0
        var visited = 0
        let deadline = Date().addingTimeInterval(1.5)

        func add(_ raw: String?) {
            guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  seen.insert(text).inserted else { return }
            lines.append(text)
            length += text.count + 1
        }

        func walk(_ element: AXUIElement, _ depth: Int) {
            guard length < limit, visited < 800, depth < 40, Date() < deadline else { return }
            visited += 1
            let role: String? = value(element, kAXRoleAttribute)
            add(value(element, kAXTitleAttribute))
            add(value(element, kAXValueAttribute))
            add(value(element, kAXDescriptionAttribute))
            if role == (kAXStaticTextRole as String) || role == (kAXTextFieldRole as String) || role == (kAXTextAreaRole as String) {
                return // their value is the whole text already
            }
            let children: [AXUIElement] = value(element, kAXChildrenAttribute) ?? []
            for child in children { walk(child, depth + 1) }
        }

        walk(root, 0)
        return String(lines.joined(separator: "\n").prefix(limit))
    }
}
