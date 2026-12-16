import AppKit
import PointChatCore

/// Which Orca the bar talks to: the one on this Mac, or the one on another Mac, reached with
/// ssh. The choice is remembered.
@MainActor
enum Places {
    /// The other Mac that the menus offer, once the person has named one ("Orca on Another Mac…").
    static var other: String? {
        get { OrcaPlace(host: UserDefaults.standard.string(forKey: "otherMac"))?.host }
        set { UserDefaults.standard.set(newValue ?? "", forKey: "otherMac") }
    }

    static var current: OrcaPlace {
        get { OrcaPlace(host: UserDefaults.standard.string(forKey: "orcaHost")) ?? .thisMac }
        set { UserDefaults.standard.set(newValue.host ?? "", forKey: "orcaHost") }
    }

    static var all: [OrcaPlace] {
        var places: [OrcaPlace] = [.thisMac]
        if let other { places.append(.mac(other)) }
        // The Orca in use is always in the list, even when it is not the remembered other Mac.
        if !places.contains(current) { places.append(current) }
        return places
    }

    static func menuTitle(_ place: OrcaPlace) -> String {
        place == .thisMac ? "Orca on This Mac" : "Orca on \(place.title)"
    }

    /// Asks for another Mac's address. nil when the person cancels or the text is no address.
    static func askForOther() -> OrcaPlace? {
        let alert = NSAlert()
        alert.messageText = "Orca on another Mac"
        alert.informativeText = "Write how ssh reaches that Mac, like user@address. It must work without a password (try \"ssh user@address\" in Terminal), and Orca must be running there under that user."
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = other ?? ""
        field.placeholderString = "user@address"
        alert.accessoryView = field
        alert.addButton(withTitle: "Use This Mac's Orca")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn,
              let place = OrcaPlace(host: field.stringValue), let host = place.host else { return nil }
        other = host
        return place
    }
}

/// The websites that have a bot of their own ("on shop.example.com only Helper answers"),
/// kept in this app's settings.
@MainActor
enum SiteStore {
    static var rules: [SiteRule] {
        get { Sites.decode(UserDefaults.standard.string(forKey: "siteRules")) }
        set { UserDefaults.standard.set(Sites.encode(newValue), forKey: "siteRules") }
    }

    static func set(_ rule: SiteRule) { rules = Sites.adding(rule, to: rules) }
    static func remove(_ site: String) { rules = Sites.removing(site, from: rules) }

    static func title(_ rule: SiteRule) -> String {
        "\(rule.site): \(rule.bot) (\(Places.menuTitle(OrcaPlace(host: rule.host) ?? .thisMac)))"
    }
}

/// A menu line that runs a closure.
final class ActionItem: NSMenuItem {
    private var run: () -> Void = {}

    convenience init(_ title: String, on: Bool = false, image: NSImage? = nil, run: @escaping () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.run = run
        target = self
        state = on ? .on : .off
        self.image = image
    }

    @objc private func fire() { run() }
}

extension NSImage {
    /// The picture cut to a circle, for a menu line.
    func circle(_ side: CGFloat) -> NSImage {
        let result = NSImage(size: CGSize(width: side, height: side))
        result.lockFocus()
        let box = CGRect(x: 0, y: 0, width: side, height: side)
        NSBezierPath(ovalIn: box).addClip()
        let scale = max(side / max(size.width, 1), side / max(size.height, 1))
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2, width: drawn.width, height: drawn.height),
             from: .zero, operation: .sourceOver, fraction: 1)
        result.unlockFocus()
        return result
    }
}
