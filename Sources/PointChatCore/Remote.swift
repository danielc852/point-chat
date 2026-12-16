import Foundation

/// The Orca of another Mac, reached with `ssh` (which must work to that Mac without a password).
/// Every request is one `ssh` run: a few lines of Python on that Mac read Orca's runtime file
/// there, add the key to the request and pass it through Orca's local socket. The key never
/// leaves that Mac. The `ssh` connection is kept open for two minutes and shared, so only the
/// first request pays for the login.
enum Remote {
    /// `user@address`, or a name from `~/.ssh/config`. Nothing that `ssh` could take for an option.
    static func isValid(_ host: String) -> Bool {
        host.range(of: "^([A-Za-z0-9._-]+@)?[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil
    }

    /// Passes one request line (without a key) to the Orca on that Mac and prints the answer.
    /// Exit 3: Orca is not running there. Exit 4: Orca closed the connection without an answer.
    static let relay = """
    import json, os, socket, sys
    try:
        meta = json.load(open(os.path.expanduser("~/Library/Application Support/orca/orca-runtime.json")))
        endpoint = [t["endpoint"] for t in meta["transports"] if t.get("kind") == "unix"][0]
        request = json.loads(sys.stdin.readline())
        request["authToken"] = meta["authToken"]
        s = socket.socket(socket.AF_UNIX)
        s.settimeout(float(sys.argv[1]))
        s.connect(endpoint)
    except Exception:
        sys.exit(3)
    s.sendall((json.dumps(request) + "\\n").encode())
    buffer = b""
    while True:
        data = s.recv(65536)
        if not data:
            sys.exit(4)
        buffer += data
        while b"\\n" in buffer:
            line, buffer = buffer.split(b"\\n", 1)
            try:
                frame = json.loads(line)
            except Exception:
                continue
            if "_keepalive" in frame or frame.get("id") != request["id"]:
                continue
            frame["_want"] = meta.get("runtimeId")
            sys.stdout.write(json.dumps(frame) + "\\n")
            sys.exit(0)
    """

    /// Prints the pictures of the bots whose folders come in as a JSON list: for each one a JSON
    /// line with its folder and size, then that many bytes.
    static let pictures = """
    import json, os, sys
    base = os.path.expanduser("~/.orca/bots")
    for folder in json.loads(sys.stdin.readline()):
        path = os.path.join(folder if folder.startswith("/") else os.path.join(base, folder), "avatar.png")
        try:
            data = open(path, "rb").read()
        except Exception:
            continue
        if len(data) > 4000000:
            continue
        sys.stdout.buffer.write((json.dumps({"folder": folder, "size": len(data)}) + "\\n").encode())
        sys.stdout.buffer.write(data)
    """

    static func python(_ script: String, _ argument: String = "") -> String {
        precondition(!script.contains("'"))
        return "/usr/bin/python3 -c '\(script)' \(argument)"
    }

    /// Saves what comes in as a picture file on that Mac, prints where, and removes pictures
    /// older than a week.
    static func upload(named name: String) -> String {
        precondition(name.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil)
        return "d=\"$HOME/Library/Application Support/PointChat/shots\"; mkdir -p \"$d\" && "
            + "find \"$d\" -name \"point-*\" -mtime +7 -delete; cat > \"$d/\(name)\" && printf %s \"$d/\(name)\""
    }

    static func arguments(host: String, command: String) -> [String] {
        var options = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=15"]
        if let shared = sharedFolder {
            options += ["-o", "ControlMaster=auto", "-o", "ControlPersist=120", "-o", "ControlPath=\(shared)/%C"]
        }
        return options + ["--", host, command]
    }

    /// Where the open connection is shared from: a folder only this person can enter. The path
    /// must be short (a socket's path is limited to about 100 characters), hence /tmp.
    private static let sharedFolder: String? = {
        let path = "/tmp/pointchat-\(getuid())"
        mkdir(path, 0o700)
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid(), (info.st_mode & 0o077) == 0 else { return nil }
        return path
    }()

    private final class Box: @unchecked Sendable { var data = Data() }

    /// Runs one command on that Mac, gives it `input` and returns what it printed.
    static func run(host: String, command: String, input: Data, timeout: TimeInterval) throws -> (status: Int32, output: Data) {
        guard isValid(host) else { throw OrcaError.failed("\"\(host)\" is not a Mac's address. Write it like user@address.") }
        signal(SIGPIPE, SIG_IGN) // a connection that drops while we write must not end the app

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = arguments(host: host, command: command)
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw OrcaError.unreachable(host)
        }
        DispatchQueue.global().async {
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
        }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            box.data = stdout.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            throw OrcaError.failed("\(host) did not answer in time.")
        }
        process.waitUntilExit()
        return (process.terminationStatus, box.data)
    }

    /// One Orca request, answered by the Orca on that Mac.
    static func call(host: String, method: String, params: JSON, timeout: TimeInterval) throws -> [String: Any] {
        let id = UUID().uuidString.lowercased()
        let line = JSON.object(["id": .string(id), "method": .string(method), "params": params]).canonical + "\n"
        let (status, output) = try run(host: host, command: python(relay, String(Int(timeout))),
                                       input: Data(line.utf8), timeout: timeout + 10)
        switch status {
        case 0: break
        case 3: throw OrcaError.notRunning(on: host)
        case 255: throw OrcaError.unreachable(host)
        case 127: throw OrcaError.failed("\(host) has no /usr/bin/python3, which Point & Chat needs there.")
        default: throw OrcaError.failed("The Orca on \(host) did not answer.")
        }
        guard let frame = try? JSONSerialization.jsonObject(with: output) as? [String: Any] else {
            throw OrcaError.failed("The Orca on \(host) gave an answer that cannot be read.")
        }
        if let want = frame["_want"] as? String,
           let got = (frame["_meta"] as? [String: Any])?["runtimeId"] as? String, got != want {
            throw OrcaError(kind: .restarted, message: "Orca restarted.")
        }
        if frame["ok"] as? Bool == true {
            return frame["result"] as? [String: Any] ?? [:]
        }
        let message = (frame["error"] as? [String: Any])?["message"] as? String
        throw OrcaError.failed(message ?? "Orca refused the request.")
    }

    /// The pictures of those bots, by folder.
    static func fetchPictures(host: String, folders: [String]) throws -> [String: Data] {
        guard !folders.isEmpty else { return [:] }
        let list = JSON.array(folders.map { .string($0) }).canonical + "\n"
        let (status, output) = try run(host: host, command: python(pictures), input: Data(list.utf8), timeout: 60)
        guard status == 0 else { throw status == 255 ? OrcaError.unreachable(host) : OrcaError.failed("No pictures from \(host).") }
        return split(output)
    }

    /// Cuts the `pictures` output back into files.
    static func split(_ output: Data) -> [String: Data] {
        var found: [String: Data] = [:]
        var rest = output[...]
        while let newline = rest.firstIndex(of: 0x0A) {
            guard let head = try? JSONSerialization.jsonObject(with: rest[rest.startIndex..<newline]) as? [String: Any],
                  let folder = head["folder"] as? String, let size = head["size"] as? Int, size >= 0 else { break }
            let start = rest.index(after: newline)
            guard rest.endIndex - start >= size else { break }
            found[folder] = Data(rest[start..<(start + size)])
            rest = rest[(start + size)...]
        }
        return found
    }

    /// Copies a picture to that Mac and returns where it is there.
    static func upload(host: String, file: URL) throws -> String {
        let data = try Data(contentsOf: file)
        // Always a name of our own: the clean-up on that Mac removes only "point-*" files, and a
        // second picture with the same name must not replace one a bot may still be reading.
        let kind = file.pathExtension.lowercased()
        let name = "point-\(UUID().uuidString.lowercased()).\(["jpg", "jpeg", "gif", "webp"].contains(kind) ? kind : "png")"
        let (status, output) = try run(host: host, command: upload(named: name), input: data, timeout: 60)
        guard status == 0, let path = String(data: output, encoding: .utf8), path.hasPrefix("/") else {
            throw status == 255 ? OrcaError.unreachable(host) : OrcaError.failed("The picture could not be copied to \(host).")
        }
        return path
    }
}
