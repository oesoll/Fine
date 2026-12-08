import Foundation

/// CLI가 보내는 한 요청. 한 연결에 JSON 한 줄, 응답 한 줄.
struct ControlRequest {
    let command: String
    let args: [String: Any]

    func string(_ key: String) -> String? {
        if let s = args[key] as? String { return s }
        if let n = args[key] as? NSNumber { return n.stringValue }
        return nil
    }
    func bool(_ key: String) -> Bool? { args[key] as? Bool }
    func int(_ key: String) -> Int? {
        if let n = args[key] as? Int { return n }
        if let s = args[key] as? String { return Int(s) }
        return nil
    }
}

enum ControlResponse {
    case ok(Any)
    case error(String)

    var json: [String: Any] {
        switch self {
        case .ok(let result): return ["ok": true, "result": result]
        case .error(let message): return ["ok": false, "error": message]
        }
    }
}

/// UNIX 도메인 소켓 제어 서버. 앱 안에서 돌며 `fine` CLI의 요청을 메인 스레드로 넘긴다.
///
/// 왜 소켓인가: 창별 AppState는 프로세스 안에만 있고, 상태 파일(window-states.json)을
/// 밖에서 고치면 실행 중인 앱과 어긋난다. CLI가 "앱 내 기능 전부"를 쓰려면 앱 자신이
/// 명령을 받아야 한다. 프로토콜은 줄 단위 JSON — 어떤 언어의 스크립트도 붙을 수 있다.
final class ControlServer {
    typealias Handler = (ControlRequest, @escaping (ControlResponse) -> Void) -> Void

    static let maxRequestBytes = 1 << 20

    private let path: String
    private let handler: Handler
    private let healEvery: TimeInterval
    private var lockFD: Int32 = -1
    private var ownsSocket = false
    /// The socket being accepted on, the inode its name had when bound, and the source that accepts on it.
    private var listening: (fd: Int32, inode: ino_t, source: DispatchSourceRead)?
    private var watchdog: DispatchSourceTimer?
    private let acceptQueue = DispatchQueue(label: "Fine.control.accept", qos: .utility)

    init(path: String, healEvery: TimeInterval = 5, handler: @escaping Handler) {
        self.path = path
        self.healEvery = healEvery
        self.handler = handler
    }

    func start() throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // A second instance must not unlink the running app's socket. HOME alone
        // does not isolate Foundation paths on macOS (Fine bridge E2E incident).
        let lock = open(path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw ControlError.system("socket lock", errno) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            close(lock); throw ControlError.system("another Fine owns this socket", EADDRINUSE)
        }
        lockFD = lock
        var started = false
        defer { if !started { stop() } }
        var addr = try address()
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { throw ControlError.system("socket", errno) }
        let active = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        close(probe)
        guard !active else { throw ControlError.system("another Fine is listening", EADDRINUSE) }
        try openSocket()
        // The name can go while Fine runs: on 12/08 something removed ~/.fine/control.sock, Fine went on listening on
        // a name nobody could reach, and every `fine` command failed until Fine was restarted. This process holds the
        // lock, so the name is still its own: look now and then, and bind it again when it is gone.
        let timer = DispatchSource.makeTimerSource(queue: acceptQueue)
        timer.schedule(deadline: .now() + healEvery, repeating: healEvery)
        timer.setEventHandler { [weak self] in self?.healIfGone() }
        timer.resume()
        watchdog = timer
        started = true
    }

    func stop() {
        acceptQueue.sync {
            watchdog?.cancel(); watchdog = nil
            listening?.source.cancel(); listening = nil
        }
        if ownsSocket { unlink(path); ownsSocket = false }
        if lockFD >= 0 { close(lockFD); lockFD = -1 }
    }

    private func address() throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            throw ControlError.system("path too long", ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: pathBytes.map { UInt8(bitPattern: $0) })
        }
        return addr
    }

    /// Binds the path and accepts on it, in place of any socket accepted on before. Only while this process holds the
    /// lock: the name is ours then. Something that is not a socket at the path is left alone.
    private func openSocket() throws {
        var addr = try address()
        var existing = stat()
        if lstat(path, &existing) == 0 {
            guard existing.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK) else {
                throw ControlError.system("socket path is not a socket", EEXIST)
            }
            unlink(path)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlError.system("socket", errno) }
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { let e = errno; close(fd); throw ControlError.system("bind", e) }
        ownsSocket = true
        chmod(path, 0o600)   // 같은 사용자만
        guard listen(fd, 16) == 0 else { let e = errno; close(fd); throw ControlError.system("listen", e) }
        var mine = stat()
        lstat(path, &mine)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptWaiting(fd) }
        source.setCancelHandler { close(fd) }
        let previous = listening
        listening = (fd, mine.st_ino, source)
        source.resume()
        previous?.source.cancel()
    }

    private func healIfGone() {
        guard let current = listening else { return }
        var now = stat()
        if lstat(path, &now) == 0 && now.st_ino == current.inode { return }
        do {
            try openSocket()
            NSLog("Fine: the control socket %@ was gone; bound it again", path)
        } catch {
            // a file someone put there, or bind failed: the next look tries again
        }
    }

    private func acceptWaiting(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                if errno == EMFILE || errno == ENFILE { usleep(100_000) }   // out of descriptors: no busy loop
                return   // EAGAIN: none waiting
            }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)   // accepted sockets inherit O_NONBLOCK
            var enabled: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            DispatchQueue.global(qos: .utility).async { [weak self] in self?.serve(client) }
        }
    }

    private func serve(_ client: Int32) {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        readLoop: while data.count < Self.maxRequestBytes {
            let n = read(client, &buffer, buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
            if data.last == UInt8(ascii: "\n") { break readLoop }
        }
        let finish: (ControlResponse) -> Void = { response in
            var out = (try? JSONSerialization.data(withJSONObject: response.json)) ?? Data()
            out.append(UInt8(ascii: "\n"))
            DispatchQueue.global(qos: .utility).async {
                out.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        let n = write(client, raw.baseAddress! + offset, raw.count - offset)
                        if n <= 0 { break }
                        offset += n
                    }
                }
                close(client)
            }
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = obj["command"] as? String else {
            finish(.error("invalid request: expected {\"command\": ..., \"args\": {...}}"))
            return
        }
        let request = ControlRequest(command: command, args: obj["args"] as? [String: Any] ?? [:])
        DispatchQueue.main.async { [handler] in handler(request, finish) }
    }

    enum ControlError: Error, CustomStringConvertible {
        case system(String, Int32)
        var description: String {
            switch self { case .system(let what, let code): return "\(what): \(String(cString: strerror(code)))" }
        }
    }
}
