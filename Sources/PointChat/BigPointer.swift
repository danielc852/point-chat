import AppKit

/// While something is being chosen, the mouse pointer is a little bigger, so it is easy to see
/// what the blue outline belongs to.
///
/// It is macOS's own pointer that grows (the window server draws it at another size), so it
/// moves exactly as smoothly as always and keeps its shapes (arrow, text bar, hand). An earlier
/// version hid the real pointer and moved a small window with a picture of an arrow instead:
/// that one trailed and stuttered, because a window is moved by this app, between its other
/// work, and not in step with the screen.
///
/// The size is asked for with window server functions Apple does not publish, looked up by
/// name: if a later macOS drops them, the pointer simply keeps its size. The size belongs to the
/// whole login session and outlives this app, so the size from before is written down first and
/// put back when choosing ends, when the app quits, and at the next start if it never got to.
@MainActor
enum BigPointer {
    static let factor: Float = 1.6
    private static let savedKey = "pointerSizeBefore"

    private typealias Connection = @convention(c) () -> Int32
    private typealias GetScale = @convention(c) (Int32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetScale = @convention(c) (Int32, Float) -> Int32

    private static let server: (id: Int32, get: GetScale, set: SetScale)? = {
        let all = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let connection = dlsym(all, "_CGSDefaultConnection"),
              let get = dlsym(all, "CGSGetCursorScale"), let set = dlsym(all, "CGSSetCursorScale") else { return nil }
        return (unsafeBitCast(connection, to: Connection.self)(),
                unsafeBitCast(get, to: GetScale.self), unsafeBitCast(set, to: SetScale.self))
    }()

    /// The pointer's size now (1 is normal), or nil when macOS will not say.
    static var size: Float? {
        guard let server else { return nil }
        var now: Float = 0
        return server.get(server.id, &now) == 0 ? now : nil
    }

    static func start() {
        guard let server, UserDefaults.standard.object(forKey: savedKey) == nil else { return }
        var before: Float = 0
        guard server.get(server.id, &before) == 0, before >= 0.5, before <= 8 else { return }
        UserDefaults.standard.set(before, forKey: savedKey)
        if server.set(server.id, before * factor) != 0 { UserDefaults.standard.removeObject(forKey: savedKey) }
        debugLog("pointer size \(before) -> \(size ?? -1)")
    }

    /// Puts the size from before back. Also called at launch and at quit: harmless when nothing
    /// was changed.
    static func stop() {
        guard let before = UserDefaults.standard.object(forKey: savedKey) as? NSNumber else { return }
        if let server, before.floatValue >= 0.5, before.floatValue <= 8 {
            _ = server.set(server.id, before.floatValue)
        }
        UserDefaults.standard.removeObject(forKey: savedKey)
        debugLog("pointer size back to \(size ?? -1)")
    }
}
