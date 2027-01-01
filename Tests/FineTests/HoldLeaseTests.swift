import AppKit
import Darwin
import GhosttyTerminal
import XCTest
@testable import Fine

/// 시험 기능 FineDirectPTY: 진짜 peer-hold(`../hold`, `cargo build --release`)에서 PTY를 빌려 libghostty 표면이
/// 직접 읽고 쓰는지, 표면을 놓으면 holder가 되찾고 에이전트는 그대로인지.
@MainActor
final class HoldLeaseTests: XCTestCase {
    private static let holder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("hold/target/release/peer-hold").path
    private static let python = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/python3")
        ? "/opt/homebrew/bin/python3" : "/usr/bin/python3"

    private func hold(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.holder)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func status(_ socket: String) -> [String: Any] {
        let text = (try? hold(["status", "--sock", socket])) ?? ""
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    private func wait(timeout: TimeInterval = 5, _ done: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if done() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return done()
    }

    /// 진짜 holder 아래 에이전트. 끝나면 `stop()`.
    private func startAgent(_ script: String) throws -> (socket: String, child: pid_t, stop: () -> Void) {
        let socket = "/tmp/fl-\(getpid())-\(Int.random(in: 0..<1_000_000)).sock"
        let started = try hold(["start", "--sock", socket, "--cols", "80", "--rows", "24", "--", Self.python, "-c", script])
        let info = try XCTUnwrap((try? JSONSerialization.jsonObject(with: Data(started.utf8))) as? [String: Any], started)
        let child = pid_t(try XCTUnwrap(info["child"] as? Int))
        let holder = pid_t(try XCTUnwrap(info["holder"] as? Int))
        return (socket, child, {
            kill(child, SIGKILL)
            kill(holder, SIGKILL)
            let base = URL(fileURLWithPath: socket).deletingPathExtension().path
            for path in [socket, base + ".json", base + ".exit", base + ".screen"] { try? FileManager.default.removeItem(atPath: path) }
        })
    }

    private func tail(_ socket: String) -> String { (try? hold(["tail", "--sock", socket, "--lines", "400"])) ?? "" }

    private func requireEngine() throws {
        _ = NSApplication.shared
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: Self.holder), "peer-hold not built: " + Self.holder)
        try XCTSkipUnless(GhosttyRuntime.shared.isAvailable, "libghostty did not initialise")
    }

    #if SEOL_DIRECT_INPUT
    func testDirectInputAndFrozenScreenUseRealHolder() throws {
        try requireEngine()
        let agent = try startAgent("import sys\nprint('DIRECT-READY',flush=True)\nfor line in sys.stdin:\n print('\\x1b[2J\\x1b[HHEADER\\x1b[26;1HACK-'+line.strip()+'\\x1b[27;1HINPUT>\\x1b[28;1HFOOTER',end='',flush=True)")
        defer { agent.stop() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let env = ProcessInfo.processInfo.environment["SM_STATE"]
        setenv("SM_STATE", root.path, 1)
        defer { if let env { setenv("SM_STATE", env, 1) } else { unsetenv("SM_STATE") } }
        let record = try JSONSerialization.data(withJSONObject:["name":"test-direct", "hold":agent.socket])
        try record.write(to: sessions.appendingPathComponent("test-direct.json"))
        XCTAssertTrue(wait { self.tail(agent.socket).contains("DIRECT-READY") })
        let tab = FineTerminalView(palette: .quickDark, statusText: "test", harness: .claude, cropsFooterRow: true)
        defer { tab.detach() }
        let launch = TerminalSession.heldLaunch("test-direct", executable: "/usr/bin/false")
        XCTAssertNil(TerminalSession.heldLaunch("test-direct@arch", executable: "/usr/bin/false").localSession)
        let view = tab.start(launch)
        XCTAssertTrue(view.write(Data("first\r".utf8)))
        XCTAssertTrue(wait { (view.readText(lastLines: 50) ?? "").contains("ACK-first") })
        XCTAssertNotNil(view.launch.adopted)
        XCTAssertNil(view.launch.command)
        XCTAssertEqual(status(agent.socket)["direct_input"] as? Bool, true)
        XCTAssertEqual(status(agent.socket)["lent"] as? Bool, false)
        XCTAssertTrue(tail(agent.socket).contains("ACK-first"))
        tab.lower()
        XCTAssertTrue(wait { self.status(agent.socket)["direct_input"] as? Bool == false })
        XCTAssertTrue(sendThroughHolder(agent.socket, "hidden\r"))
        XCTAssertTrue(wait { self.tail(agent.socket).contains("ACK-hidden") })
        let next = tab.start(launch, covered: true)
        XCTAssertTrue(tab.stage.scene === view)
        tab.stage.revealWhenQuiet()
        XCTAssertTrue(wait { !tab.stage.isCovered })
        let restored = try XCTUnwrap(next.readText(lastLines: 30))
        XCTAssertTrue(restored.hasSuffix("ACK-hidden\nINPUT>\nFOOTER"), restored)
        XCTAssertTrue(next.write(Data("last\r".utf8)))
        XCTAssertTrue(wait { self.tail(agent.socket).contains("ACK-last") })
        tab.detach()
        XCTAssertTrue(wait { self.status(agent.socket)["direct_input"] as? Bool == false })
        XCTAssertEqual(kill(agent.child, 0), 0)
        let cancelled = tab.start(launch)
        tab.detach()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        XCTAssertFalse(cancelled.isProcessRunning)
        XCTAssertEqual(status(agent.socket)["direct_input"] as? Bool, false)
    }
    #endif

    func testTheSocketComesFromTheSmRecordOnlyForLocalPtySessions() throws {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent("hold-lease-\(UUID().uuidString)")
        let sessions = state.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: state) }
        try Data(#"{"name":"a","hold":"/tmp/a.sock"}"#.utf8).write(to: sessions.appendingPathComponent("a.json"))
        try Data(#"{"name":"b","hold":"/tmp/b.sock","driver":"pty"}"#.utf8).write(to: sessions.appendingPathComponent("b.json"))
        try Data(#"{"name":"c","hold":"/tmp/c.sock","driver":"agy"}"#.utf8).write(to: sessions.appendingPathComponent("c.json"))
        XCTAssertEqual(HoldLease.socketPath(for: "a", state: state), "/tmp/a.sock")
        XCTAssertEqual(HoldLease.socketPath(for: "b", state: state), "/tmp/b.sock")
        XCTAssertNil(HoldLease.socketPath(for: "c", state: state), "a native driver has no pty to lend")
        XCTAssertNil(HoldLease.socketPath(for: "a@arch", state: state), "another machine's session")
        XCTAssertNil(HoldLease.socketPath(for: "missing", state: state))
    }

    func testAFineSurfaceReadsTheLentPtyAndTheHolderTakesItBackWithTheAgentAlive() throws {
        try requireEngine()
        let agent = try startAgent("import sys\nprint('UP-1', flush=True)\nfor line in sys.stdin:\n    print('GOT-' + line.strip(), flush=True)")
        defer { agent.stop() }
        let socket = agent.socket
        XCTAssertTrue(wait { self.tail(socket).contains("UP-1") })

        let lease = try XCTUnwrap(HoldLease.borrow(socket: socket, size: (80, 24)), "LEND refused")
        XCTAssertNil(HoldLease.borrow(socket: socket, size: nil), "one borrower at a time")
        XCTAssertEqual(status(socket)["lent"] as? Bool, true)

        let view = GhosttyTerminalView(
            launch: .init(command: nil, workingDirectory: NSHomeDirectory(),
                          adopted: .init(master: lease.master, tee: lease.tee, screenFile: lease.screenFile)),
            theme: .fallback, initialSize: NSSize(width: 640, height: 320))
        XCTAssertFalse(view.failedToStart)
        view.onPTYReleased = { lease.returnPTY() }
        view.onSurfaceFreed = { lease.close() }
        XCTAssertTrue(wait { (view.readText(lastLines: 50) ?? "").contains("UP-1") }, "the holder's screen came first")

        // Keys go to the pty without the holder; the holder still hears the answer through the copy.
        XCTAssertTrue(view.write(Data("ping\r".utf8)))
        XCTAssertTrue(wait { (view.readText(lastLines: 50) ?? "").contains("GOT-ping") }, view.readText(lastLines: 50) ?? "")
        XCTAssertTrue(wait { self.tail(socket).contains("GOT-ping") }, "no copy reached the holder")

        // Lowering the tab releases the pty: the holder reads again and the agent lives on.
        view.endProcess()
        XCTAssertTrue(wait { self.status(socket)["lent"] as? Bool == false }, "the holder did not take the pty back")
        XCTAssertEqual(kill(agent.child, 0), 0, "the agent died with the surface")
        let again = try XCTUnwrap(HoldLease.borrow(socket: socket, size: nil), "the pty can be lent again")
        again.close()
        XCTAssertTrue(wait { self.status(socket)["lent"] as? Bool == false })
        view.terminate()
        XCTAssertEqual(kill(agent.child, 0), 0)
    }

    /// Fine의 경로 그대로: 탭을 띄우고, 가리고(lower), 다시 빌려 그 장면 위에 새 표면을 깐다.
    func testATabLowersAndRaisesAgainOnAFreshLease() throws {
        try requireEngine()
        let agent = try startAgent("import sys\nprint('UP-5', flush=True)\nfor line in sys.stdin:\n    print('GOT-' + line.strip(), flush=True)")
        defer { agent.stop() }
        let socket = agent.socket
        XCTAssertTrue(wait { self.tail(socket).contains("UP-5") })
        let tab = FineTerminalView(palette: .quickDark, statusText: "test", harness: .claude, cropsFooterRow: true)

        func raise(covered: Bool) throws -> GhosttyTerminalView {
            let lease = try XCTUnwrap(HoldLease.borrow(socket: socket, size: tab.gridSize), "LEND refused")
            let live = tab.start(.init(command: nil, workingDirectory: NSHomeDirectory(),
                                       adopted: .init(master: lease.master, tee: lease.tee, screenFile: lease.screenFile)),
                                 covered: covered)
            XCTAssertFalse(live.failedToStart)
            live.onPTYReleased = { lease.returnPTY() }
            live.onSurfaceFreed = { lease.close() }
            return live
        }

        let first = try raise(covered: false)
        XCTAssertTrue(first.write(Data("one\r".utf8)))
        XCTAssertTrue(wait { (first.readText(lastLines: 50) ?? "").contains("GOT-one") })
        tab.lower()
        XCTAssertTrue(wait { self.status(socket)["lent"] as? Bool == false }, "lower() did not give the pty back")

        // Typed while the tab is hidden (peer say): the holder takes it, and the next lease's screen shows it.
        XCTAssertTrue(sendThroughHolder(socket, "two\r"))
        XCTAssertTrue(wait { self.tail(socket).contains("GOT-two") })
        let second = try raise(covered: true)
        XCTAssertTrue(wait { (second.readText(lastLines: 50) ?? "").contains("GOT-two") }, second.readText(lastLines: 50) ?? "")
        XCTAssertTrue(second.write(Data("three\r".utf8)))
        XCTAssertTrue(wait { (second.readText(lastLines: 50) ?? "").contains("GOT-three") })
        XCTAssertTrue(wait { self.tail(socket).contains("GOT-three") })
        tab.detach()
        XCTAssertTrue(wait { self.status(socket)["lent"] as? Bool == false }, "closing the tab did not give the pty back")
        XCTAssertEqual(kill(agent.child, 0), 0)
    }

    /// 터미널 질의(커서 위치·장치 속성)에는 표면 하나만 답한다. holder의 화면 모델은 답하지 않는다.
    func testTerminalQueriesGetExactlyOneAnswer() throws {
        try requireEngine()
        let script = """
        import os, sys, termios, time, tty, select
        tty.setraw(0)
        sys.stdin.buffer.read(1)
        os.write(1, b'\\x1b[6n\\x1b[c')
        got, end = b'', time.time() + 1.5
        while time.time() < end:
            if select.select([0], [], [], 0.1)[0]:
                got += os.read(0, 1024)
        os.write(1, ('\\r\\nANSWERS=%d\\r\\n' % got.count(b'\\x1b')).encode())
        time.sleep(30)
        """
        let agent = try startAgent(script)
        defer { agent.stop() }
        let lease = try XCTUnwrap(HoldLease.borrow(socket: agent.socket, size: (80, 24)))
        let view = GhosttyTerminalView(
            launch: .init(command: nil, workingDirectory: NSHomeDirectory(),
                          adopted: .init(master: lease.master, tee: lease.tee, screenFile: lease.screenFile)),
            theme: .fallback, initialSize: NSSize(width: 640, height: 320))
        view.onPTYReleased = { lease.returnPTY() }
        view.onSurfaceFreed = { lease.close() }
        defer { view.terminate() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertTrue(view.write(Data("g".utf8)))
        XCTAssertTrue(wait { (view.readText(lastLines: 50) ?? "").contains("ANSWERS=") })
        let screen = view.readText(lastLines: 50) ?? ""
        XCTAssertTrue(screen.contains("ANSWERS=2"), screen)
    }

    /// 출력이 몰려도(Claude의 긴 다시 그리기) 사본이 끊기지 않는다.
    func testABurstOfOutputKeepsTheCopyAlive() throws {
        try requireEngine()
        let agent = try startAgent("import sys\nfor line in sys.stdin:\n    if line.strip() == 'go':\n        sys.stdout.write(''.join('burst %06d ' % i + 'x' * 60 + '\\n' for i in range(40000)))\n        print('END-BURST', flush=True)\n    else:\n        print('GOT-' + line.strip(), flush=True)")
        defer { agent.stop() }
        let lease = try XCTUnwrap(HoldLease.borrow(socket: agent.socket, size: (80, 24)))
        let view = GhosttyTerminalView(
            launch: .init(command: nil, workingDirectory: NSHomeDirectory(),
                          adopted: .init(master: lease.master, tee: lease.tee, screenFile: lease.screenFile)),
            theme: .fallback, initialSize: NSSize(width: 640, height: 320))
        view.onPTYReleased = { lease.returnPTY() }
        view.onSurfaceFreed = { lease.close() }
        defer { view.terminate() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertTrue(view.write(Data("go\r".utf8)))
        XCTAssertTrue(wait(timeout: 15) { (view.readText(lastLines: 20) ?? "").contains("END-BURST") })
        XCTAssertTrue(wait(timeout: 10) { self.tail(agent.socket).contains("END-BURST") }, "the copy fell behind or stopped")
        XCTAssertTrue(view.write(Data("after\r".utf8)))
        XCTAssertTrue(wait { self.tail(agent.socket).contains("GOT-after") }, "the copy stopped after the burst")
    }

    /// 대여를 모르는 holder(설치 전에 뜬 세션): 묻지도 않고 바로 nil — 메인 스레드가 응답을 기다리지 않는다.
    func testAHolderThatDoesNotLendIsNotAsked() throws {
        let directory = URL(fileURLWithPath: "/tmp/fl-old-\(getpid())")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("s.sock").path
        // Listens and never answers, like an older holder ignoring frame 7.
        let listener = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(listener) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in Array(socket.utf8).enumerated() { raw[index] = byte }
        }
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(listen(listener, 4), 0)
        try Data(#"{"holder":1,"child":2}"#.utf8).write(to: directory.appendingPathComponent("s.json"))
        let began = Date()
        XCTAssertNil(HoldLease.borrow(socket: socket, size: nil))
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.1, "it waited on a holder that never answers")
    }

    private func sendThroughHolder(_ socket: String, _ text: String) -> Bool {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in Array(socket.utf8).enumerated() { raw[index] = byte }
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return false }
        let payload = Array(text.utf8)
        let n = UInt32(payload.count)
        // HELLO 0x0 (a passive side view, as `sm send` attaches) then INPUT.
        let bytes: [UInt8] = [1, 0, 0, 0, 4, 0, 0, 0, 0]
            + [2, UInt8(n >> 24), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)] + payload
        let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        return written == bytes.count
    }
}
