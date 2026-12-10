import Foundation

/// Lets other "Pads" apps on this Mac (CodePad) borrow VoicePad's voice and Ask: a Unix domain socket at
/// ~/Library/Application Support/Pads/voicepad.sock speaking JSON lines, and voicepad.json next to it saying
/// what is offered. Only processes of the same user may connect. Both files go away when VoicePad quits.
/// Protocol: docs/pads-protocol.md.
final class PadsServer {
    typealias Handler = @Sendable (_ method: String, _ params: [String: Any]) async throws -> [String: Any]

    static let version = 1
    static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Pads")
    static let socket = dir.appendingPathComponent("voicepad.sock")
    static let manifest = dir.appendingPathComponent("voicepad.json")

    private let handler: Handler
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "voicepad.pads")

    init(_ handler: @escaping Handler) { self.handler = handler }

    func start() {
        let path = Self.socket.path
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        unlink(path)
        fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        guard fd >= 0, path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { NSLog("VoicePad: Pads socket unavailable"); return }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in path.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else { NSLog("VoicePad: Pads socket: %s", strerror(errno)); close(fd); fd = -1; return }
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.accept() }
        src.resume(); source = src
        let info: [String: Any] = ["app": "VoicePad", "version": Self.version,
                                   "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                                   "socket": path, "pid": ProcessInfo.processInfo.processIdentifier,
                                   "capabilities": ["transcribe", "polish_prompt", "ask"]]
        try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]).write(to: Self.manifest)
    }

    func stop() {
        source?.cancel(); if fd >= 0 { close(fd) }; fd = -1
        unlink(Self.socket.path); try? FileManager.default.removeItem(at: Self.manifest)
    }

    private func accept() {
        let c = Darwin.accept(fd, nil, nil)
        guard c >= 0 else { return }
        // Same user only: the socket's 0600 mode says so too, but ask the kernel who is on the other end.
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else { close(c); return }
        let handler = handler
        Thread.detachNewThread {
            let input = FileHandle(fileDescriptor: c, closeOnDealloc: true)
            var buffer = Data()
            while true {
                let chunk = input.availableData                       // blocks; empty at end of stream
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex ..< nl]; buffer.removeSubrange(buffer.startIndex ... nl)
                    let reply = Self.respond(to: Data(line), handler)
                    reply.withUnsafeBytes { p in var off = 0; while off < p.count { let n = write(c, p.baseAddress! + off, p.count - off); if n <= 0 { return }; off += n } }
                }
            }
        }
    }

    /// One request line in, one response line out: `{"id", "method", "params"}` → `{"id", "result"}` or `{"id", "error"}`.
    static func respond(to line: Data, _ handler: @escaping Handler) -> Data {
        var out: [String: Any] = [:]
        if let req = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let method = req["method"] as? String {
            out["id"] = req["id"] ?? NSNull()
            let params = req["params"] as? [String: Any] ?? [:]
            let sem = DispatchSemaphore(value: 0)
            final class Box: @unchecked Sendable { var result: [String: Any]?; var error: String? }
            let box = Box()
            Task.detached {
                do { box.result = try await handler(method, params) } catch { box.error = "\(error)" }
                sem.signal()
            }
            sem.wait()
            if let e = box.error { out["error"] = e } else { out["result"] = box.result ?? [:] }
        } else {
            out = ["id": NSNull(), "error": "not a JSON request with a method"]
        }
        var d = (try? JSONSerialization.data(withJSONObject: out)) ?? Data("{}".utf8)
        d.append(0x0A)
        return d
    }
}
