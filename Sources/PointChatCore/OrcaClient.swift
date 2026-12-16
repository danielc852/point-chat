import CryptoKit
import Foundation

public struct OrcaError: Error, LocalizedError, Equatable {
    public enum Kind { case notRunning, restarted, failed }
    public let kind: Kind
    public let message: String
    public var errorDescription: String? { message }

    static let notRunning = OrcaError(kind: .notRunning, message: "Orca is not running on this Mac. Open Orca and try again.")
    static func failed(_ message: String) -> OrcaError { OrcaError(kind: .failed, message: message) }
    static func notRunning(on host: String) -> OrcaError {
        OrcaError(kind: .notRunning, message: "Orca is not running on \(host).")
    }
    static func unreachable(_ host: String) -> OrcaError {
        OrcaError(kind: .failed, message: "Could not reach \(host). This Mac must be on the same network (or VPN), and \"ssh \(host)\" must work without a password.")
    }
}

public struct Bot: Equatable, Identifiable {
    public let id: String
    public let name: String
    public let agent: String
    public let paused: Bool
    /// The bot's uploaded picture, when it has one.
    public let avatarFile: URL?

    public init(id: String, name: String, agent: String, paused: Bool, avatarFile: URL?) {
        self.id = id
        self.name = name
        self.agent = agent
        self.paused = paused
        self.avatarFile = avatarFile
    }
}

/// Which Orca: the one on this Mac, or the one on another Mac reached with `ssh` (see `Remote`).
public enum OrcaPlace: Equatable {
    case thisMac
    case mac(String)

    /// nil or empty is this Mac; anything else must look like `user@address`.
    public init?(host: String?) {
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty else {
            self = .thisMac
            return
        }
        guard Remote.isValid(host) else { return nil }
        self = .mac(host)
    }

    public var host: String? {
        if case .mac(let host) = self { return host }
        return nil
    }

    public var title: String { host ?? "This Mac" }
}

/// Talks to an Orca app through its local socket: the one on
/// this Mac directly, the one on another Mac through `ssh`.
/// Every call is blocking: use it off the main thread.
public final class OrcaClient {
    public static let defaultRuntimeFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/orca/orca-runtime.json")

    public let place: OrcaPlace
    private let runtimeFile: URL
    private let timeout: TimeInterval

    public init(place: OrcaPlace = .thisMac, runtimeFile: URL = OrcaClient.defaultRuntimeFile, timeout: TimeInterval = 30) {
        self.place = place
        self.runtimeFile = runtimeFile
        self.timeout = timeout
    }

    // MARK: What the app needs

    public func bots() throws -> [Bot] {
        let result = try call("bots.list", .object([:]))
        let list = result["bots"] as? [[String: Any]] ?? []
        return list.compactMap { b in
            guard let id = b["id"] as? String, let name = b["name"] as? String else { return nil }
            return Bot(id: id, name: name, agent: b["agent"] as? String ?? "",
                       paused: b["paused"] as? Bool ?? false, avatarFile: avatarFile(of: b))
        }
    }

    /// For another Mac: copies the bots' pictures that are not here yet. True when some arrived,
    /// so that `bots()` is worth asking again.
    public func fetchPictures() throws -> Bool {
        guard case .mac(let host) = place else { return false }
        let list = try call("bots.list", .object([:]))["bots"] as? [[String: Any]] ?? []
        var wanted: [String: URL] = [:]
        for bot in list {
            guard let file = cachedPicture(of: bot), !FileManager.default.fileExists(atPath: file.path),
                  let folder = bot["folder"] as? String else { continue }
            wanted[folder] = file
        }
        let pictures = try Remote.fetchPictures(host: host, folders: wanted.keys.sorted())
        var arrived = false
        for (folder, data) in pictures {
            guard let file = wanted[folder] else { continue }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? data.write(to: file, options: .atomic)) != nil { arrived = true }
        }
        return arrived
    }

    /// Puts a picture where this Orca can read it and returns its path there: for another Mac
    /// the file is copied over first.
    public func deliver(picture: URL) throws -> String {
        guard case .mac(let host) = place else { return picture.path }
        return try Remote.upload(host: host, file: picture)
    }

    /// A chat of that bot with nothing in it yet. Orca hands out the same one until it is written in.
    public func startChat(botId: String) throws -> String {
        let result = try call("bots.session.start", .object(["botId": .string(botId)]))
        guard let id = result["sessionId"] as? String, !id.isEmpty else {
            throw OrcaError.failed("Orca did not start a chat.")
        }
        return id
    }

    /// The chat's latest items, or only what came after `after`. Feed the answer to `ChatState.apply`.
    public func history(sessionId: String, after: Cursor? = nil) throws -> [String: Any] {
        var params: [String: JSON] = ["sessionId": .string(sessionId)]
        if let after {
            params["direction"] = .string("after")
            params["cursor"] = .object(["epoch": .string(after.epoch), "sequence": .int(after.sequence)])
        } else {
            params["direction"] = .string("tail")
            params["limit"] = .int(60)
        }
        return try call("agentSession.history", .object(params))
    }

    /// Sends a person's message, with pictures given as file paths Orca can read.
    public func send(sessionId: String, fence: Int, text: String, imagePaths: [String] = []) throws {
        var blocks: [JSON] = [.object(["type": .string("text"), "text": .string(text)])]
        for path in imagePaths.prefix(20) {
            blocks.append(.object(["type": .string("image-ref"), "path": .string(path)]))
        }
        let fields: [String: JSON] = [
            "body": .object(["kind": .string("message"), "role": .string("user"), "blocks": .array(blocks)]),
            "delivery": .string("queue-if-active"),
        ]
        var params = fields
        params["envelope"] = Self.envelope(sessionId: sessionId, fence: fence, method: "agentSession.send", fields: fields)
        let result = try call("agentSession.send", .object(params))
        if (result["ok"] as? Bool) == false {
            let refusal = result["refusal"] as? [String: Any]
            throw OrcaError.failed(refusal?["message"] as? String ?? "Orca refused the message.")
        }
    }

    // MARK: Envelope

    /// What Orca checks on every change: the chat, a fresh operation id, the chat's fence and a
    /// SHA-256 of the canonical request.
    static func envelope(sessionId: String, fence: Int, method: String, fields: [String: JSON],
                         operationId: String? = nil) -> JSON {
        .object([
            "sessionId": .string(sessionId),
            "clientOperationId": .string(operationId ?? newOperationId()),
            "expectedRuntimeFence": .int(fence),
            "payloadFingerprint": .string(fingerprint(method: method, sessionId: sessionId, fields: fields)),
        ])
    }

    static func fingerprint(method: String, sessionId: String, fields: [String: JSON]) -> String {
        let canon = JSON.object(["method": .string(method), "sessionId": .string(sessionId), "fields": .object(fields)]).canonical
        return SHA256.hash(data: Data(canon.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func newOperationId() -> String {
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        let hex = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        return "\(ms)-\(hex)"
    }

    // MARK: Transport

    struct Runtime {
        let endpoint: String
        let token: String
        let runtimeId: String?
    }

    /// One request. The runtime file is read again each time: Orca rewrites it when it restarts.
    public func call(_ method: String, _ params: JSON) throws -> [String: Any] {
        if case .mac(let host) = place {
            do {
                return try Remote.call(host: host, method: method, params: params, timeout: timeout)
            } catch let error as OrcaError where error.kind == .restarted {
                return try Remote.call(host: host, method: method, params: params, timeout: timeout)
            }
        }
        do {
            return try Self.exchange(try readRuntime(), method: method, params: params, timeout: timeout)
        } catch let error as OrcaError where error.kind == .restarted {
            do {
                return try Self.exchange(try readRuntime(), method: method, params: params, timeout: timeout)
            } catch let again as OrcaError where again.kind == .restarted {
                throw OrcaError.notRunning
            }
        }
    }

    func readRuntime() throws -> Runtime {
        guard let data = try? Data(contentsOf: runtimeFile),
              let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = meta["authToken"] as? String,
              let transports = meta["transports"] as? [[String: Any]],
              let endpoint = transports.first(where: { $0["kind"] as? String == "unix" })?["endpoint"] as? String
        else { throw OrcaError.notRunning }
        return Runtime(endpoint: endpoint, token: token, runtimeId: meta["runtimeId"] as? String)
    }

    /// One JSON line out, one JSON line back, then the socket is closed. Errors never carry the token.
    static func exchange(_ rt: Runtime, method: String, params: JSON, timeout: TimeInterval) throws -> [String: Any] {
        let id = UUID().uuidString.lowercased()
        let line = JSON.object([
            "id": .string(id), "authToken": .string(rt.token), "method": .string(method), "params": params,
        ]).canonical + "\n"

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw OrcaError.failed("Could not talk to Orca.") }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(rt.endpoint.utf8)
        guard path.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw OrcaError.failed("Could not talk to Orca.") }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, byte) in path.enumerated() { raw[i] = byte }
        }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw OrcaError.notRunning }

        let out = Array(line.utf8)
        var sent = 0
        while sent < out.count {
            let n = out[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw OrcaError.notRunning }
            sent += n
        }

        let deadline = Date().addingTimeInterval(timeout)
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { throw OrcaError.failed("Orca did not answer in time.") }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, Int32(min(left, 5) * 1000))
            if ready < 0 {
                if errno == EINTR { continue }
                throw OrcaError.failed("Could not talk to Orca.")
            }
            if ready == 0 { continue }
            let n = read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw OrcaError.failed("Could not talk to Orca.")
            }
            if n == 0 { throw OrcaError.notRunning } // closed without an answer
            buffer.append(contentsOf: chunk[0..<n])

            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                guard !lineData.isEmpty,
                      let frame = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
                else { continue }
                if frame["_keepalive"] != nil || frame["id"] as? String != id { continue }
                if let want = rt.runtimeId,
                   let got = (frame["_meta"] as? [String: Any])?["runtimeId"] as? String, got != want {
                    throw OrcaError(kind: .restarted, message: "Orca restarted.")
                }
                if frame["ok"] as? Bool == true {
                    return frame["result"] as? [String: Any] ?? [:]
                }
                let message = (frame["error"] as? [String: Any])?["message"] as? String
                throw OrcaError.failed(message ?? "Orca refused the request.")
            }
        }
    }

    // MARK: Bot pictures

    private func avatarFile(of bot: [String: Any]) -> URL? {
        if place != .thisMac {
            guard let file = cachedPicture(of: bot), FileManager.default.fileExists(atPath: file.path) else { return nil }
            return file
        }
        guard let avatar = bot["avatar"] as? String, avatar.hasPrefix("upload:"),
              let folder = bot["folder"] as? String, !folder.isEmpty else { return nil }
        let base = folder.hasPrefix("/")
            ? URL(fileURLWithPath: folder)
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".orca/bots").appendingPathComponent(folder)
        let file = base.appendingPathComponent("avatar.png")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Where the copy of another Mac's bot picture is kept here. The name carries the picture's
    /// revision, so a changed picture is fetched again.
    private func cachedPicture(of bot: [String: Any]) -> URL? {
        guard case .mac(let host) = place, let avatar = bot["avatar"] as? String, avatar.hasPrefix("upload:"),
              let id = bot["id"] as? String, let folder = bot["folder"] as? String, !folder.isEmpty else { return nil }
        let safe = { (text: String) in String(text.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" }) }
        let revision = (bot["avatarRevision"] as? Int).map(String.init) ?? safe(String(avatar.dropFirst(7).prefix(16)))
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PointChat/avatars")
            .appendingPathComponent(safe(host))
            .appendingPathComponent("\(safe(id))-\(revision).png")
    }
}
