import Darwin
import Foundation

/// peer-hold LEND(hold/PROTOCOL.md "Lending the PTY"): 이 맥에서 도는 sm 세션의 PTY 마스터를 빌려 탭의 표면이
/// 직접 읽고 쓴다. 키와 출력이 `sm-session attach`·`peer-hold attach`·holder를 거치지 않는다(키 에코
/// 0.048 ms → 0.006 ms, hold/tests/test_lend.py). holder는 제 사본을 쥐고 있어 앱이 죽어도 에이전트는 끊기지
/// 않고, 표면이 보내는 사본(tee)으로 화면 모델·`sm tail --screen`·다른 화면을 이어 간다.
///
/// 시험 단계라 기본은 꺼짐: `defaults write com.seol.fine FineDirectPTY -bool YES`(또는 FINE_DIRECT_PTY=1).
/// 남는 한계: 빌린 쪽이 살아 있는데 읽지 않으면(앱이 멈춤) 에이전트도 멈춘다 — 빌려준 fd는 되찾을 수 없다.
final class HoldLease {
    let master: Int32
    let tee: Int32
    let screenFile: String
    private var control: Int32
    private var teeOpen = true

    private static let lend: UInt8 = 7, copy: UInt8 = 8, giveBack: UInt8 = 9, lent: UInt8 = 15, output: UInt8 = 10

    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["FINE_DIRECT_PTY"] == "1" || UserDefaults.standard.bool(forKey: "FineDirectPTY")
    }

    private init(master: Int32, tee: Int32, screenFile: String, control: Int32) {
        self.master = master
        self.tee = tee
        self.screenFile = screenFile
        self.control = control
    }

    deinit { close() }

    /// sm 기록(`$SM_STATE/sessions/NAME.json`)의 holder 소켓. 다른 기기 세션(NAME@HOST)과 PTY가 없는
    /// 네이티브 드라이버(agy serve)는 빌릴 수 없다.
    static func socketPath(for name: String, state: URL? = nil) -> String? {
        guard !name.contains("@"), !name.contains("/") else { return nil }
        let state = state ?? ProcessInfo.processInfo.environment["SM_STATE"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".smux/state/sm")
        guard let data = try? Data(contentsOf: state.appendingPathComponent("sessions/\(name).json")),
              let entry = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let hold = entry["hold"] as? String else { return nil }
        if let driver = entry["driver"] as? String, driver != "pty" { return nil }
        return hold
    }

    /// 빌린다. 세션이 잠들었거나(소켓 없음) 이미 다른 화면이 빌렸으면(busy) nil — 그때는 attach로 본다.
    /// `size`: 표면의 칸·줄. holder가 PTY를 그 크기로 맞춘 뒤 화면을 주므로 처음 그림이 어긋나지 않는다.
    static func borrow(socket path: String, size: (columns: UInt16, rows: UInt16)?) -> HoldLease? {
        guard lends(path), let control = connect(path) else { return nil }
        var payload = [UInt8](repeating: 0, count: 4)
        if let size {
            payload = [UInt8(size.columns >> 8), UInt8(size.columns & 0xff), UInt8(size.rows >> 8), UInt8(size.rows & 0xff)]
        }
        guard send(control, frame(lend, payload)),
              let (head, fd) = receiveHeaderWithFD(control), head[0] == lent,
              let reply = readExact(control, length(head)) else {
            Darwin.close(control)
            return nil
        }
        guard reply == Array("ok".utf8), let master = fd else {
            if let fd { Darwin.close(fd) }
            Darwin.close(control)
            return nil
        }
        // 지금 화면이 OUTPUT 한 프레임으로 뒤따른다. 표면이 PTY보다 먼저 그리도록 파일로 넘긴다.
        guard let screenHead = readExact(control, 5), screenHead[0] == output,
              let screen = readExact(control, length(screenHead)) else {
            Darwin.close(master)
            Darwin.close(control)
            return nil
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("fine-lend-\(UUID().uuidString).screen").path
        // 사본 연결: 실패해도 holder는 빌린 쪽이 RETURN 없이 떠난 것으로 보고 되찾는다.
        guard FileManager.default.createFile(atPath: file, contents: Data(screen)),
              let tee = connect(path), send(tee, frame(copy, [])) else {
            try? FileManager.default.removeItem(atPath: file)
            Darwin.close(master)
            Darwin.close(control)
            return nil
        }
        // 표면의 읽는 스레드가 이 소켓에 쓴다. 큰 버퍼로 출력이 몰려도 holder를 기다리지 않고, holder가 멈춰도 0.5초
        // 넘게 붙잡히지 않는다(넘으면 표면이 사본을 그만두고, holder는 PTY를 되찾을 때 화면을 다시 그리게 한다).
        var buffer: Int32 = 1 << 20
        setsockopt(tee, SOL_SOCKET, SO_SNDBUF, &buffer, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(tee, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        return HoldLease(master: master, tee: tee, screenFile: file, control: control)
    }

    /// 표면이 PTY를 더는 읽지 않는다: holder에 돌려준다. 사본 소켓은 반만 닫는다(표면이 아직 쥐고 있을 수 있다).
    func returnPTY() {
        guard control >= 0 else { return }
        _ = Self.send(control, Self.frame(Self.giveBack, []))
        shutdown(tee, SHUT_WR)
        Darwin.close(control)
        control = -1
    }

    /// 표면을 풀었다: 사본 소켓까지 닫는다.
    func close() {
        returnPTY()
        if teeOpen {
            Darwin.close(tee)
            teeOpen = false
        }
        try? FileManager.default.removeItem(atPath: screenFile)
    }

    /// 표면이 끝내 만들어지지 않았다: 마스터도 돌려받은 적 없는 것처럼 닫는다.
    func abandon() {
        Darwin.close(master)
        close()
    }

    // MARK: - socket

    /// 이 holder가 LEND를 아는가(PATH.json의 "lends"). 모르는 holder는 프레임을 무시해 응답을 기다리게 된다 —
    /// 설치 전에 떠 있던 세션은 다시 깨기 전까지 그렇다.
    private static func lends(_ socket: String) -> Bool {
        let meta = URL(fileURLWithPath: socket).deletingPathExtension().appendingPathExtension("json")
        guard let data = try? Data(contentsOf: meta),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return object["lends"] as? Bool == true
    }

    private static func frame(_ type: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let n = UInt32(payload.count)
        return [type, UInt8(n >> 24), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)] + payload
    }

    private static func length(_ head: [UInt8]) -> Int {
        Int(UInt32(head[1]) << 24 | UInt32(head[2]) << 16 | UInt32(head[3]) << 8 | UInt32(head[4]))
    }

    private static func connect(_ path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { Darwin.close(fd); return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
        }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // 메인 스레드에서 부른다: 응답 없는 holder에 오래 묶이지 않게.
        var wait = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { Darwin.close(fd); return nil }
        return fd
    }

    private static func send(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        var offset = 0
        while offset < bytes.count {
            let n = bytes[offset...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return false }
            offset += n
        }
        return true
    }

    private static func readExact(_ fd: Int32, _ count: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let n = bytes[offset...].withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            offset += n
        }
        return bytes
    }

    /// LENT 프레임 머리(5바이트)와 거기 실려 온 fd.
    private static func receiveHeaderWithFD(_ fd: Int32) -> ([UInt8], Int32?)? {
        var head = [UInt8](repeating: 0, count: 5)
        var control = [UInt8](repeating: 0, count: 64)
        var received: Int32?
        let n = head.withUnsafeMutableBytes { headBytes -> Int in
            control.withUnsafeMutableBytes { controlBytes -> Int in
                var vector = iovec(iov_base: headBytes.baseAddress, iov_len: headBytes.count)
                return withUnsafeMutablePointer(to: &vector) { vectorPointer -> Int in
                    var message = msghdr()
                    message.msg_iov = vectorPointer
                    message.msg_iovlen = 1
                    message.msg_control = controlBytes.baseAddress
                    message.msg_controllen = socklen_t(controlBytes.count)
                    let n = recvmsg(fd, &message, 0)
                    // cmsghdr: len u32, level i32, type i32, then the fd (Darwin aligns to 4 bytes).
                    if n > 0, message.msg_controllen >= 16 {
                        let level = controlBytes.load(fromByteOffset: 4, as: Int32.self)
                        let type = controlBytes.load(fromByteOffset: 8, as: Int32.self)
                        if level == SOL_SOCKET, type == SCM_RIGHTS {
                            received = controlBytes.load(fromByteOffset: 12, as: Int32.self)
                        }
                    }
                    return n
                }
            }
        }
        guard n > 0 else {
            if let received { Darwin.close(received) }
            return nil
        }
        if n < 5 {
            guard let rest = readExact(fd, 5 - n) else {
                if let received { Darwin.close(received) }
                return nil
            }
            head = Array(head[0..<n]) + rest
        }
        if let received { _ = fcntl(received, F_SETFD, FD_CLOEXEC) }
        return (head, received)
    }
}
