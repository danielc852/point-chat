import AppKit
import Combine
import PointChatCore
import SwiftUI

// MARK: Small pieces

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct Blur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// A part of the window that moves the window when it is dragged: the strip at the top of the
/// chat, and every empty part of the bar.
private struct DragArea: NSViewRepresentable {
    final class Handle: NSView {
        /// Where in the window the mouse took hold of it.
        private var grip: CGPoint?

        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let at = window.convertPoint(toScreen: event.locationInWindow)
            grip = CGPoint(x: at.x - window.frame.minX, y: at.y - window.frame.minY)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let grip else { return }
            let at = window.convertPoint(toScreen: event.locationInWindow)
            window.setFrameOrigin(CGPoint(x: at.x - grip.x, y: at.y - grip.y))
        }

        override func mouseUp(with event: NSEvent) { grip = nil }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

/// The colour that reads on top of `Color.primary`: white in light mode, near black in dark mode.
private let onPrimary = Color(nsColor: .windowBackgroundColor)

/// The bot's own picture, or its initial in a dark circle.
private struct Avatar: View {
    let name: String?
    let picture: NSImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let picture {
                Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color.primary
                    Text(String((name ?? "?").prefix(1)).uppercased())
                        .font(.system(size: size * 0.46, weight: .semibold))
                        .foregroundStyle(onPrimary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// Three dots that pulse while the bot works.
private struct TypingDots: View {
    @State private var on = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Color.primary)
                    .frame(width: 7, height: 7)
                    .opacity(on ? 0.85 : 0.3)
                    .animation(.easeInOut(duration: 0.5).repeatForever().delay(Double(index) * 0.17), value: on)
            }
        }
        .onAppear { on = true }
    }
}

// MARK: The view

/// First a single rounded bar to type in; after the first message it grows into a chat window.
struct ChatView: View {
    static let width: CGFloat = 600
    static let barHeight: CGFloat = 58
    static let radius: CGFloat = 29

    @ObservedObject var model: ChatModel
    @FocusState private var focused: Bool

    private let shape = RoundedRectangle(cornerRadius: ChatView.radius, style: .continuous)
    private let textFont = Font.system(size: 15)

    var body: some View {
        VStack(spacing: 0) {
            if model.started {
                conversation
            }
            if let error = model.error {
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.top, model.started ? 0 : 12)
                    .padding(.bottom, model.started ? 4 : 0)
            }
            inputBar
            if !model.started, let hint = model.hint {
                Text(hint)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 12)
            }
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { geo in Color.clear.preference(key: HeightKey.self, value: geo.size.height) })
        .onPreferenceChange(HeightKey.self) { model.onHeight($0) }
        .background(DragArea())
        .background(Blur())
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12)))
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { focused = true }
        .onChange(of: model.started) { focused = true }
    }

    // MARK: Chat window

    private var conversation: some View {
        ZStack(alignment: .top) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(model.entries) { row($0) }
                        if model.waiting {
                            HStack(spacing: 10) {
                                TypingDots()
                                if let tool = model.tool {
                                    Text("Using \(tool)…").font(.system(size: 13)).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.leading, 6)
                            .padding(.vertical, 6)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 64)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 150, maxHeight: 340)
                .onChange(of: model.entries) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: model.waiting) { proxy.scrollTo("end", anchor: .bottom) }
            }
            header
        }
    }

    /// Close on the left, the bot in the middle; the chat scrolls underneath. The whole strip
    /// is a handle: dragging it moves the chat.
    private var header: some View {
        ZStack {
            HStack(spacing: 8) {
                Avatar(name: model.botName, picture: model.avatar, size: 24)
                Text(model.botName ?? "Bot").font(.system(size: 14, weight: .medium)).lineLimit(1)
            }
            .padding(.leading, 7)
            .padding(.trailing, 14)
            .frame(height: 38)
            .background(onPrimary, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 6, y: 1)
            .overlay(DragArea()) // the bot's name is part of the handle

            HStack {
                Button { model.onClose() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 36, height: 36)
                        .background(onPrimary, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .shadow(color: .black.opacity(0.12), radius: 6, y: 1)
                .help("Close (Esc). The chat stays in Orca. A click on another window only puts the chat away.")
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(DragArea())
        .help("Drag to move the chat")
    }

    @ViewBuilder
    private func row(_ entry: Entry) -> some View {
        switch entry.who {
        case .person:
            VStack(alignment: .trailing, spacing: 6) {
                // What was pointed at goes with the first question.
                if entry.id == model.entries.first(where: { $0.who == .person })?.id {
                    if let picture = model.pointedPicture {
                        Image(nsImage: picture)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 180, maxHeight: 110)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
                    }
                    if let label = model.pointedLabel {
                        Label(label, systemImage: "cursorarrow.rays")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(entry.text)
                    .font(textFont)
                    .foregroundStyle(onPrimary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.88), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 70)
        case .bot:
            Text(Self.markdown(entry.text))
                .font(textFont)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 50)
        case .card:
            Label("\(model.botName ?? "The bot") is asking: \(entry.text) Answer it in Orca.", systemImage: "questionmark.bubble")
                .font(.system(size: 13))
                .foregroundStyle(.orange)
                .padding(.horizontal, 6)
        }
    }

    // MARK: Input

    /// The same row in both states, so the cursor stays in the text field when the window grows.
    private var inputBar: some View {
        HStack(alignment: .center, spacing: 10) {
            if !model.started {
                // A click on the bot's picture lists the bots (and the Orcas); Tab is the next bot.
                Avatar(name: model.botName, picture: model.avatar, size: 36)
                    .contentShape(Circle())
                    .onTapGesture { model.onPickBot() }
                    .help(avatarHelp)
            }

            TextField(placeholder, text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .lineLimit(1...5)
                .focused($focused)
                .onSubmit { model.send() }

            if !model.started, let label = model.liveLabel {
                HStack(spacing: 6) {
                    if let icon = model.liveIcon {
                        Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                    }
                    Text(label).font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Color.accentColor.opacity(0.18), in: Capsule())
                .frame(maxWidth: 190, alignment: .trailing)
                .help("What you are pointing at. Click to keep it, drag to take an area instead, Up and Down arrows for more or less of it.")
            }

            if model.sending {
                ProgressView().controlSize(.small).frame(width: 36, height: 36)
            } else {
                Button { model.send() } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(onPrimary)
                        .frame(width: 36, height: 36)
                        .background(Color.primary.opacity(model.canSend ? 0.88 : 0.25), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!model.canSend)
                .help("Send (Return)")
            }
        }
        .padding(.leading, model.started ? 18 : 11)
        .padding(.trailing, model.started ? 7 : 11)
        .padding(.vertical, model.started ? 7 : 11)
        .frame(minHeight: model.started ? 50 : Self.barHeight)
        .background {
            if model.started {
                RoundedRectangle(cornerRadius: 25, style: .continuous)
                    .fill(onPrimary.opacity(0.7))
                    .overlay(RoundedRectangle(cornerRadius: 25, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            }
        }
        .padding(.horizontal, model.started ? 10 : 0)
        .padding(.bottom, model.started ? 10 : 0)
        .padding(.top, model.started ? 4 : 0)
    }

    private var placeholder: String {
        guard let name = model.botName else { return "Ask about this" }
        if model.started { return "Message \(name)" }
        return model.bots.count > 1 ? "Ask \(name)  ·  Tab to switch bots" : "Ask \(name) about this"
    }

    private var avatarHelp: String {
        "\(model.botName ?? "No bot") (\(Places.menuTitle(model.place))): click to choose a bot, or press Tab for the next one"
    }

    /// Bold, italics, code and links are drawn; line breaks stay as the bot wrote them.
    static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

// MARK: The windows

/// A window with no title bar that can still be typed in, and that takes the keyboard without
/// bringing this app to the front.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class OutlineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let line = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 6, yRadius: 6)
        line.lineWidth = 3
        NSColor.systemBlue.setStroke()
        line.stroke()
    }
}

/// One "point": the bar, the blue outline that follows the pointer, and the chat they turn into.
@MainActor
final class PointSession {
    /// On screen; put away by a click on another window; or put away with something from the
    /// bot that the person has not seen yet.
    enum Presence { case shown, away, news }

    let model: ChatModel
    private(set) var presence = Presence.shown {
        didSet { if presence != oldValue { onPresence(presence) } }
    }
    var onPresence: (Presence) -> Void = { _ in }
    /// What the bot had said when the chat was put away.
    private var seen: [String: String] = [:]
    private var resign: NSObjectProtocol?
    private var changes: AnyCancellable?
    /// The chat has been given its place (the middle of the window that was pointed at).
    private var centred = false
    private let panel: KeyPanel
    private let outline: NSWindow
    private let pointer = Pointer()
    /// The icon of each app pointed at, kept so that it is made once.
    private var icons: [pid_t: NSImage] = [:]
    /// The usable part of the screen the bar is on.
    private var visible: CGRect
    /// The window the bar sits in, and where we last put the bar: if it is somewhere else, the
    /// person dragged it and it is left where they want it.
    private var home: CGRect?
    private var placedAt: CGPoint?
    private var settled = Date.distantPast
    /// The window that was last brought to the front, and the one waiting its turn.
    private var raised: Target?
    private var raising: DispatchWorkItem?
    private var keyMonitor: Any?
    private var typing: AnyCancellable?
    private var closed = false
    private var sweeping = false
    private let onClose: () -> Void

    init(model: ChatModel, onClose: @escaping () -> Void) {
        self.onClose = onClose
        self.model = model

        // The bar opens low on the screen the pointer is on, out of the way of most content.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        visible = screen.visibleFrame

        outline = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        outline.isOpaque = false
        outline.backgroundColor = .clear
        outline.hasShadow = false
        outline.ignoresMouseEvents = true
        outline.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        outline.isReleasedWhenClosed = false
        outline.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        outline.contentView = OutlineView()

        let width = ChatView.width
        let frame = CGRect(x: visible.midX - width / 2, y: visible.minY + max(70, visible.height * 0.12),
                           width: width, height: ChatView.barHeight)
        panel = KeyPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2) // above the outline
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false // `DragArea` moves it
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let host = NSHostingView(rootView: ChatView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        placedAt = frame.origin

        model.onClose = { [weak self] in self?.close() }
        model.onHeight = { [weak self] height in self?.resize(to: height) }
        model.collect = { [weak self] in await self?.freeze() }
        pointer.ignore = { [weak self] in self.map { Geometry.flip($0.panel.frame) } ?? .null }
        pointer.onTarget = { [weak self] target in self?.mark(target) }
        pointer.onChoosing = { [weak self] in self?.model.choosingTarget = $0 }
        model.onPickBot = { [weak self] in self?.pickBot() }

        // A click on another window (or another app coming to the front) takes the keyboard
        // away from the chat: that puts the chat away.
        resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.putAway() }
        }
        // (The model says a change is coming, so look once it has happened.)
        changes = model.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.lookForNews() }
    }

    // MARK: Put away and shown again

    /// Once a question has gone, the chat leaves the screen when the person turns to another
    /// window. The bot goes on working and the chat is still read; `reveal` shows it again.
    /// Before that the bar stays: clicking on things is how something is chosen.
    private func putAway() {
        guard !closed, presence == .shown, model.started || model.sending else { return }
        seen = Away.seen(model.entries)
        presence = .away
        model.setAway(true)
        panel.orderOut(nil)
        outline.orderOut(nil) // the blue outline goes with it, and does not come back: what it was on may have moved
        debugLog("put away")
        lookForNews()
    }

    private func lookForNews() {
        guard !closed, presence != .shown else { return }
        // The first question could not be sent: show why, there is no chat to come back to.
        if !model.started, !model.sending { return reveal(takeKeyboard: false) }
        guard presence == .away else { return }
        if model.error != nil || Away.hasNews(model.entries, seen: seen, working: model.waiting) {
            presence = .news
            debugLog("news while away")
        }
    }

    func reveal(takeKeyboard: Bool = true) {
        guard !closed, presence != .shown else { return }
        presence = .shown
        model.setAway(false)
        if takeKeyboard { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        debugLog("shown again at \(panel.frame)")
    }

    /// The list of bots, and under it which Orca they are from.
    private func pickBot() {
        guard !model.started, let view = panel.contentView else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func note(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        note("Bots of \(Places.menuTitle(model.place))")
        for bot in model.bots {
            menu.addItem(ActionItem(bot.name, on: bot.id == model.botId, image: model.picture(of: bot)?.circle(18)) { [weak self] in
                self?.model.choose(bot)
            })
        }
        if model.bots.isEmpty { note(model.error == nil ? "Loading…" : "No bots") }
        menu.addItem(.separator())
        for place in Places.all {
            menu.addItem(ActionItem(Places.menuTitle(place), on: place == model.place) { [weak self] in
                self?.model.use(place)
            })
        }
        // While the menu is open its clicks are its own, not a choice of something on screen.
        pointer.paused = true
        menu.popUp(positioning: nil, at: view.convert(panel.mouseLocationOutsideOfEventStream, from: nil), in: view)
        pointer.paused = false
        if !model.started, !closed { panel.makeKeyAndOrderFront(nil) }
    }

    /// The bar, where the pointer chooses what the question is about.
    func show() {
        open()
        // The outline follows the pointer until the person starts typing (or clicks, or drags an
        // area); clearing the text lets it follow again.
        typing = model.$draft.sink { [weak self] draft in
            guard let self, !self.model.started else { return }
            self.pointer.typing = !draft.isEmpty
        }
        pointer.start()
        BigPointer.start()
        model.loadBots()
    }

    /// Only the window and its keys (`POINTCHAT_DEMO_CHAT` shows a made-up chat with it).
    func open() {
        panel.makeKeyAndOrderFront(nil)
        debugLog("bar \(panel.frame) visible \(panel.isVisible) key \(panel.isKeyWindow)")
        // Esc closes, Tab changes the bot, and with nothing typed the Up and Down arrows take
        // more or less of what is pointed at. Keys of half-typed Chinese or Japanese are left alone.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            if let editor = self.panel.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
            let choosing = !self.model.started && self.model.draft.isEmpty
            switch event.keyCode {
            case 53: // Esc
                self.close()
            case 48 where !self.model.started: // Tab
                self.model.nextBot()
            case 126 where choosing: // Up
                self.pointer.widen()
            case 125 where choosing: // Down
                self.pointer.narrow()
            default:
                return event
            }
            return nil
        }
    }

    /// For measuring (`POINTCHAT_DEMO_SWEEP`): the bar opens, and a made-up pointer runs across
    /// the screen in a zigzag for a few seconds. The real mouse is left alone and no window is
    /// brought forward. `done` gets how well the outline kept up.
    func sweep(seconds: Double, done: @escaping (String) -> Void) {
        sweeping = true
        panel.makeKeyAndOrderFront(nil)
        model.loadBots()
        var area = Geometry.flip(visible).insetBy(dx: 40, dy: 60)
        // POINTCHAT_SWEEP_AREA=x,y,width,height (from the main screen's top-left corner) sweeps there instead.
        let given = (ProcessInfo.processInfo.environment["POINTCHAT_SWEEP_AREA"] ?? "").split(separator: ",").compactMap { Double($0) }
        if given.count == 4 { area = CGRect(x: given[0], y: given[1], width: given[2], height: given[3]) }
        let began = Date()
        pointer.startSweep {
            let t = Date().timeIntervalSince(began)
            let across = abs((t / 1.6).truncatingRemainder(dividingBy: 2) - 1) // 0...1...0, one way in 1.6 s
            return CGPoint(x: area.minX + area.width * across, y: area.minY + area.height * min(t / seconds, 1))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            let summary = self.pointer.paceSummary
            self.close()
            done(summary)
        }
    }

    /// Draws the outline around what the pointer is on and names it in the bar.
    private func mark(_ target: Target) {
        outline.setFrame(Geometry.flip(target.rect).insetBy(dx: -4, dy: -4), display: true)
        if !outline.isVisible { outline.orderFrontRegardless() }
        // This runs for every item the pointer crosses, so the bar is told only what changed.
        let label = ChatModel.label(app: target.appName, kind: target.kind)
        if model.liveLabel != label { model.liveLabel = label }
        if icons[target.pid] == nil { icons[target.pid] = NSRunningApplication(processIdentifier: target.pid)?.icon }
        if model.liveIcon !== icons[target.pid] { model.liveIcon = icons[target.pid] }
        if let window = target.window {
            follow(window)
            bringForward(target)
        }
    }

    /// The pointer is in another window (maybe on another screen): the bar goes there, to the
    /// bottom middle of that window, or just under it when the window is small.
    private func follow(_ window: CGRect) {
        guard !model.started, window != home else { return }
        if dragged { return }
        let first = home == nil
        home = window

        let inWindow = Geometry.flip(window) // AppKit measures from the bottom-left
        let centre = CGPoint(x: inWindow.midX, y: inWindow.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(centre) } ?? panel.screen ?? NSScreen.screens[0]
        visible = screen.visibleFrame

        var frame = panel.frame
        frame.origin.x = inWindow.midX - frame.width / 2
        frame.origin.y = inWindow.height >= 260 ? inWindow.minY + 28 : inWindow.minY - frame.height - 12
        frame.origin.x = min(max(frame.origin.x, visible.minX + 8), visible.maxX - frame.width - 8).rounded()
        frame.origin.y = min(max(frame.origin.y, visible.minY + 8), visible.maxY - frame.height - 8).rounded()
        placedAt = frame.origin
        settled = Date().addingTimeInterval(0.35) // while it slides, its place is not the person's doing
        debugLog("bar to \(frame.origin) for window \(window)")
        if first {
            panel.setFrame(frame, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        }
    }

    /// Pointing at another window brings that window to the front, once the pointer has rested
    /// on it for a moment (so windows crossed on the way stay where they are). The app coming
    /// to the front takes the keyboard with it, so the bar takes it back.
    private func bringForward(_ target: Target) {
        if sweeping { return }
        if let raised, raised.sameWindow(as: target) { return }
        raising?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.closed, !self.model.started,
                  let now = self.pointer.target, now.sameWindow(as: target) else { return }
            self.raised = target
            self.pointer.bringForward(target) { [weak self] moved in
                guard let self, moved, !self.closed else { return }
                for delay in [0.05, 0.25] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        guard let self, !self.closed, self.presence == .shown else { return }
                        self.outline.orderFrontRegardless()
                        self.panel.makeKeyAndOrderFront(nil)
                    }
                }
            }
        }
        raising = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (raised == nil ? 0 : 0.3), execute: work)
    }

    /// The window is not where we last put it: the person dragged it, and it is left there.
    private var dragged: Bool {
        guard Date() > settled, let placedAt else { return false }
        return !Self.near(panel.frame.origin, placedAt)
    }

    private static func near(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) < 1.5 && abs(a.y - b.y) < 1.5
    }

    /// The first message is going: the choice is final, read its text and take its picture.
    private func freeze() async -> Pointed? {
        pointer.stop()
        BigPointer.stop()
        return await pointer.collect()
    }

    /// The window is as tall as its content. The bar grows upwards. The chat goes to the middle
    /// of the window that was pointed at (unless the person had put the bar somewhere
    /// themselves) and from then on keeps its middle wherever it is, growing up and down.
    private func resize(to height: CGFloat) {
        guard height > 0 else { return }
        if let screen = panel.screen { visible = screen.visibleFrame } // it may have been dragged to another screen
        let moved = dragged
        var frame = panel.frame
        if model.started {
            var middle = CGPoint(x: frame.midX, y: frame.midY)
            if !centred {
                centred = true
                if !moved {
                    let area = home.map { Geometry.flip($0) } ?? visible
                    middle = CGPoint(x: area.midX, y: area.midY)
                    if let screen = NSScreen.screens.first(where: { $0.frame.contains(middle) }) { visible = screen.visibleFrame }
                }
            }
            frame.origin = CGPoint(x: middle.x - frame.width / 2, y: middle.y - height / 2)
        }
        frame.size.height = height
        frame.origin.x = min(max(frame.origin.x, visible.minX + 8), visible.maxX - frame.width - 8).rounded()
        frame.origin.y = max(min(frame.origin.y, visible.maxY - height - 8), visible.minY + 8).rounded()
        guard abs(frame.height - panel.frame.height) > 0.5 || !Self.near(frame.origin, panel.frame.origin) else { return }
        if !moved { placedAt = frame.origin } // our own move, not a drag
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    func close() {
        guard !closed else { return }
        closed = true
        debugLog(pointer.paceSummary)
        pointer.stop()
        BigPointer.stop()
        raising?.cancel()
        typing = nil
        changes = nil
        if let resign { NotificationCenter.default.removeObserver(resign) }
        model.stop()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        panel.orderOut(nil)
        outline.orderOut(nil)
        presence = .shown // nothing is waiting behind the menu bar icon any more
        onClose()
    }
}

/// Printed only when POINTCHAT_DEBUG is set.
func debugLog(_ text: @autoclosure () -> String) {
    guard ProcessInfo.processInfo.environment["POINTCHAT_DEBUG"] != nil else { return }
    let seconds = String(format: "%.2f ", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
    FileHandle.standardError.write(Data((seconds + text() + "\n").utf8))
}

// MARK: Layout picture

/// `PointChat --snapshot file.png [bar]` draws the chat window (or the first bar) with made-up
/// content into a picture, to check the layout without Orca or a screenshot.
@MainActor
enum Snapshot {
    static func write(to path: String, bar: Bool) -> Int32 {
        _ = NSApplication.shared
        let model = ChatModel.sample(started: !bar)
        var height: CGFloat = 0
        model.onHeight = { height = $0 }
        let host = NSHostingView(rootView: ChatView(model: model))
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: ChatView.width, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        if height > 0 {
            window.setContentSize(CGSize(width: ChatView.width, height: height))
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return 1 }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return 1 }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            print("height \(Int(height))")
            return 0
        } catch {
            return 1
        }
    }
}
