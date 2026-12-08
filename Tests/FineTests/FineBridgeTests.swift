import XCTest
@testable import Fine

final class FineBridgeTests: XCTestCase {
    func testExplicitHomeIsolationDoesNotDependOnShellHome() {
        let isolated = FinePaths.home(environment: ["FINE_HOME": "/tmp/fine-isolated", "HOME": "/wrong"])
        XCTAssertEqual(isolated.path, "/tmp/fine-isolated")
        XCTAssertEqual(FinePaths.home(environment: ["HOME": "/wrong"]), FileManager.default.homeDirectoryForCurrentUser)
        XCTAssertEqual(FinePaths.home(environment: ["FINE_HOME": "relative"]), FileManager.default.homeDirectoryForCurrentUser)
        XCTAssertEqual(FinePaths.codexHome(environment: ["FINE_HOME": "/tmp/fine-isolated"]).path, "/tmp/fine-isolated/.codex")
        XCTAssertEqual(FinePaths.codexHome(environment: ["FINE_HOME": "/tmp/fine-isolated", "CODEX_HOME": "/tmp/codex-custom"]).path, "/tmp/codex-custom")
    }

    func testRestoredTabGetsDifferentProcessFingerprint() {
        let id = UUID()
        let first = TerminalSession(id: id)
        let restored = TerminalSession(id: id)
        XCTAssertEqual(first.id, restored.id)
        XCTAssertNotEqual(first.controlFingerprint, restored.controlFingerprint)
        XCTAssertFalse(first.write(Data("must not report success before process start".utf8)))
    }

    func testSecondServerCannotReplaceFirstSocket() throws {
        let dir = URL(fileURLWithPath: "/tmp/fine-socket-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("control.sock").path
        let first = ControlServer(path: path) { _, done in done(.ok("first")) }
        let second = ControlServer(path: path) { _, done in done(.ok("second")) }
        try first.start()
        defer { first.stop() }
        let inode = try FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? NSNumber
        XCTAssertThrowsError(try second.start())
        second.stop()
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? NSNumber, inode)
    }

    func testServerBindsItsSocketAgainWhenTheNameIsRemoved() throws {
        let dir = URL(fileURLWithPath: "/tmp/fine-heal-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("control.sock").path
        let server = ControlServer(path: path, healEvery: 0.1) { _, done in done(.ok("healed")) }
        try server.start()
        defer { server.stop() }
        XCTAssertEqual(ask(path), "healed")
        unlink(path)   // what happened on 12/08: the name went, Fine kept listening on nothing
        let deadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: path) && Date() < deadline { usleep(50_000) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(ask(path), "healed")
    }

    /// One request over the socket, as the CLI sends it; the result string of the answer. The server hands requests to
    /// the main queue, and a test runs on it: ask from another thread while wait(for:) lets the main queue run.
    private func ask(_ path: String) -> String? {
        var answer: String?
        let answered = expectation(description: "answer over \(path)")
        DispatchQueue.global().async {
            answer = Self.request(path)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 5)
        return answer
    }

    private static func request(_ path: String) -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard rc == 0 else { return nil }
        let line = Array("{\"command\":\"ping\",\"args\":{}}\n".utf8)
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &buffer, buffer.count)
        guard n > 0, let obj = (try? JSONSerialization.jsonObject(with: Data(buffer[0..<n]))) as? [String: Any] else { return nil }
        return obj["result"] as? String
    }

    func testServerDoesNotRemoveOrdinaryFile() throws {
        let dir = URL(fileURLWithPath: "/tmp/fine-file-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("control.sock")
        try Data("keep me".utf8).write(to: file)
        let server = ControlServer(path: file.path) { _, done in done(.ok("test")) }
        XCTAssertThrowsError(try server.start())
        server.stop()
        XCTAssertEqual(try Data(contentsOf: file), Data("keep me".utf8))
    }

    func testTranscriptLimitCannotCrashWithNegativeInput() {
        XCTAssertEqual(HarnessTranscript.messages(harness: .claude, sessionID: "missing", limit: -1), [])
    }
}
