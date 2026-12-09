import XCTest
@testable import Fine

/// sm 모드: Fine 탭의 에이전트를 sm 세션으로 띄우는 인자가 맞는지(실제 sm-session은 부르지 않는다).
final class SmSessionBridgeTests: XCTestCase {
    private let tab = UUID(uuidString: "1A2B3C4D-0000-4000-8000-000000000001")!

    func testNameComesFromTheTabAndIsStable() {
        XCTAssertEqual(SmSessionBridge.name(for: tab), "fine-1a2b3c4d")
    }

    func testClaudeTabSpawnsThroughCcvWithFinesFlags() throws {
        let configuration = QuickSessionConfiguration.defaultConfiguration(for: .claude)
        let blank = try XCTUnwrap(SmSessionBridge.spawn(name: "fine-1a2b3c4d", tabID: tab, launch: .initialPrompt("안녕"),
                                                       configuration: configuration, workingDirectory: "/tmp",
                                                       path: "/usr/bin:/bin", usesWrapper: true))
        XCTAssertEqual(blank.kind, "claude")
        XCTAssertEqual(blank.args, ["-y", "--", "안녕"])
        XCTAssertEqual(blank.env["FINE_TAB_ID"], tab.uuidString.lowercased())
        XCTAssertEqual(blank.env["PEER_WRAPPER"], QuickSessionPolicy.ccvExecutablePath)
        XCTAssertEqual(blank.env["CLAUDE_CODE_FORCE_SESSION_PERSISTENCE"], "1")
        XCTAssertTrue(blank.env["PATH"]?.hasPrefix((QuickSessionPolicy.ccvExecutablePath as NSString).deletingLastPathComponent) == true)
        XCTAssertNil(blank.env["PEER_NAME"])   // sm-session이 정한다(--env로는 못 넘긴다)
        XCTAssertTrue(blank.env["LANG"]?.hasSuffix("UTF-8") == true)

        let chosen = QuickSessionConfiguration(harness: .claude, modelID: "claude-opus-5-5", effort: .high,
                                               proxyEnabled: false)
        let resumed = try XCTUnwrap(SmSessionBridge.spawn(name: "fine-1a2b3c4d", tabID: tab,
                                                         launch: .resume(sessionId: "abc"), configuration: chosen,
                                                         workingDirectory: "/tmp", path: "", usesWrapper: true))
        XCTAssertEqual(resumed.args.prefix(2), ["-ry", "abc"])
        XCTAssertTrue(resumed.args.contains("--model") && resumed.args.contains("claude-opus-5-5"))
        let arguments = resumed.arguments
        XCTAssertEqual(Array(arguments.prefix(4)), ["spawn", "fine-1a2b3c4d", "--kind", "claude"])
        XCTAssertEqual(arguments.drop { $0 != "--" }.dropFirst().first, "-ry")
    }

    /// ccv가 없는 맥(seol 공개 설치)에서도 Claude 탭은 sm 세션이 된다 — 앱을 꺼도 대화가 산다. 인자는 같은 줄임말이고
    /// peer-session이 순정 claude의 플래그로 바꾼다. PEER_WRAPPER는 넘기지 않는다: 그 자리에 claude를 두면
    /// ccv를 기대하는 peer-session이 -y를 그대로 claude에 넘긴다.
    func testClaudeTabWithoutCcvStillBecomesASession() throws {
        let configuration = QuickSessionConfiguration.defaultConfiguration(for: .claude)
        let blank = try XCTUnwrap(SmSessionBridge.spawn(name: "fine-1a2b3c4d", tabID: tab, launch: .blank,
                                                       configuration: configuration, workingDirectory: "/tmp",
                                                       path: "/usr/bin:/bin", usesWrapper: false))
        XCTAssertEqual(blank.kind, "claude")
        XCTAssertEqual(blank.args, ["-y"])
        XCTAssertNil(blank.env["PEER_WRAPPER"])
        XCTAssertEqual(blank.env["FINE_TAB_ID"], tab.uuidString.lowercased())

        let resumed = try XCTUnwrap(SmSessionBridge.spawn(name: "fine-1a2b3c4d", tabID: tab,
                                                         launch: .resume(sessionId: "abc"), configuration: configuration,
                                                         workingDirectory: "/tmp", path: "", usesWrapper: false))
        XCTAssertEqual(resumed.args, ["-ry", "abc"])
        let latest = try XCTUnwrap(SmSessionBridge.spawn(name: "fine-1a2b3c4d", tabID: tab, launch: .resumeLatest,
                                                        configuration: configuration, workingDirectory: "/tmp",
                                                        path: "", usesWrapper: false))
        XCTAssertEqual(latest.args, ["-y", "--continue"])
    }

    func testCodexAndOtherEngines() throws {
        let codex = try XCTUnwrap(SmSessionBridge.spawn(name: "n", tabID: tab, launch: .blank,
                                                       configuration: .defaultConfiguration(for: .codex),
                                                       workingDirectory: "/tmp", path: ""))
        XCTAssertEqual(codex.kind, "codex")
        XCTAssertEqual(codex.args, ["-y"])
        // "마지막 대화 이어서"는 sm 세션으로 표현할 수 없다 — 그 탭은 직접 띄운다.
        XCTAssertNil(SmSessionBridge.spawn(name: "n", tabID: tab, launch: .resumeLatest,
                                           configuration: .defaultConfiguration(for: .codex), workingDirectory: "/tmp",
                                           path: ""))
        let opencode = try XCTUnwrap(SmSessionBridge.spawn(name: "n", tabID: tab, launch: .blank,
                                                          configuration: .defaultConfiguration(for: .opencode),
                                                          workingDirectory: "/tmp", path: ""))
        XCTAssertEqual(opencode.kind, "shell")
        XCTAssertEqual(Array(opencode.args.prefix(2)), ["-i", "-c"])
        XCTAssertTrue(opencode.args[2].contains("$FINE_OPENCODE"))
        XCTAssertNotNil(opencode.env["FINE_OPENCODE"])
    }

    /// agy-tui가 깔린 맥의 agy 탭은 sm의 agy 종류다(peer_agy가 agy-tui를 띄운다). 인자는 peer run agy의 문법만 쓴다.
    func testAgyTabSpawnsAgyTUIThroughSmAgyKind() throws {
        let plain = QuickSessionConfiguration.defaultConfiguration(for: .agy)
        let chosen = QuickSessionConfiguration(harness: .agy, modelID: "gemini-4-neon-high", effort: .high, proxyEnabled: false)
        func spawn(_ launch: QuickLaunch, _ configuration: QuickSessionConfiguration) throws -> SmSessionBridge.Spawn {
            try XCTUnwrap(SmSessionBridge.spawn(name: "fine-1a2b3c4d", tabID: tab, launch: launch, configuration: configuration,
                                                workingDirectory: "/tmp", path: "", agyTUI: true))
        }
        let blank = try spawn(.blank, plain)
        XCTAssertEqual(blank.kind, "agy")
        XCTAssertEqual(blank.args, ["--dangerously-skip-permissions"])
        XCTAssertEqual(blank.env["FINE_TAB_ID"], tab.uuidString.lowercased())
        XCTAssertEqual(try spawn(.initialPrompt("-안녕"), chosen).args,
                       ["--dangerously-skip-permissions", "-m", "gemini-4-neon-high", "--", "-안녕"])
        let id = "8b436942-6b42-4243-bb5f-63f3a9d16f49"
        XCTAssertEqual(try spawn(.resume(sessionId: id), chosen).args,
                       ["--dangerously-skip-permissions", "-m", "gemini-4-neon-high", "--conversation", id])
        // 못 찾은 "마지막 대화"는 빈 대화다. nil이면 순정 agy로 직접 떠 버린다.
        XCTAssertEqual(try spawn(.resumeLatest, plain).args, ["--dangerously-skip-permissions"])
        XCTAssertEqual(try spawn(.resume(sessionId: id), plain).arguments.drop { $0 != "--" }.dropFirst().first,
                       "--dangerously-skip-permissions")

        // agy-tui가 없으면 그 종류는 텍스트 클라이언트라, 순정 agy를 셸 세션에 싣는다.
        let stock = try XCTUnwrap(SmSessionBridge.spawn(name: "n", tabID: tab, launch: .blank, configuration: plain,
                                                        workingDirectory: "/tmp", path: "", agyTUI: false))
        XCTAssertEqual(stock.kind, "shell")
        XCTAssertTrue(stock.args[2].contains("$FINE_AGY"))
    }

    func testNamedLookupWorksWithCurrentAndOlderSessionLayers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cli = dir.appendingPathComponent("sm-session")
        let log = dir.appendingPathComponent("calls")
        let legacy = dir.appendingPathComponent("legacy")
        try """
        #!/bin/sh
        echo "$*" >> '\(log.path)'
        if [ "$3" = --name ] && [ -f '\(legacy.path)' ]; then
            echo 'sm ls: error: unrecognized arguments: --name wanted' >&2
            exit 2
        fi
        echo '{"sessions":[{"name":"other","session":"first"},{"name":"wanted","session":"second"}]}'
        """.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let previous = ProcessInfo.processInfo.environment["FINE_SM_SESSION"]
        setenv("FINE_SM_SESSION", cli.path, 1)
        defer {
            if let previous { setenv("FINE_SM_SESSION", previous, 1) } else { unsetenv("FINE_SM_SESSION") }
        }
        XCTAssertEqual(SmSessionBridge.row(named: "wanted")?.session, "second")
        try Data().write(to: legacy)
        XCTAssertEqual(SmSessionBridge.row(named: "wanted")?.session, "second")
        let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(calls, ["ls --json --name wanted", "ls --json --name wanted", "ls --json"])
    }

    /// 가려진 sm 탭에 치는 글은 `sm-session input`으로 한 번에 넘기고, `input`을 모르는 구버전 세션 층은
    /// `keys`로 떨어져 한 글자씩 넘긴다.
    func testInputReachesTheSessionLayerOneScalarAtATime() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fine-input-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("args")
        let stdinLog = dir.appendingPathComponent("stdin")
        let fake = dir.appendingPathComponent("sm-session")
        try """
        #!/bin/sh
        for a in "$@"; do printf '%s\\0' "$a"; done > '\(log.path)'
        if [ "$1" = input ]; then
            cat > '\(stdinLog.path)'
            [ "$2" = gone ] && { echo "gone is not running" >&2; exit 1; }
            [ "$2" = legacy ] && { echo "sm: no command input" >&2; exit 1; }
            exit 0
        fi
        [ "$2" = gone ] && { echo "gone is not running" >&2; exit 1; }
        exit 0
        """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        func arguments() throws -> [String] {
            try String(contentsOf: log, encoding: .utf8).split(separator: "\0", omittingEmptySubsequences: false)
                .dropLast().map(String.init)
        }

        try SmSessionBridge.input("fine-1a2b3c4d", Data("Enter --json 한".utf8) + Data([13]), executable: fake.path)
        XCTAssertEqual(try arguments(), ["input", "fine-1a2b3c4d"])
        XCTAssertEqual(try Data(contentsOf: stdinLog), Data("Enter --json 한\r".utf8))

        try SmSessionBridge.input("fine-1a2b3c4d", Data("\u{1b}[A".utf8), executable: fake.path)
        XCTAssertEqual(try arguments(), ["input", "fine-1a2b3c4d"])
        XCTAssertEqual(try Data(contentsOf: stdinLog), Data("\u{1b}[A".utf8))

        // Legacy fallback when sm-session does not know `input`
        try SmSessionBridge.input("legacy", Data("Enter 한".utf8) + Data([13]), executable: fake.path)
        XCTAssertEqual(try arguments(), ["keys", "legacy"] + "Enter 한".map(String.init) + ["\r"])

        XCTAssertThrowsError(try SmSessionBridge.input("gone", Data("x".utf8), executable: fake.path)) { error in
            XCTAssertTrue(String(describing: error).contains("not running"))
        }
        XCTAssertThrowsError(try SmSessionBridge.input("legacy", Data([0x61, 0]), executable: fake.path))
    }

    func testListRowsCarryTheConversation() {
        let rows = SmSessionBridge.parseRows("""
        {"sessions": [{"name": "fine-1a2b3c4d", "status": "running", "kind": "claude", "session": "s-1"},
                      {"name": "dev", "status": "ended", "kind": "shell", "session": null}], "host": "mac"}
        """)
        XCTAssertEqual(rows, [
            .init(name: "fine-1a2b3c4d", status: "running", kind: "claude", session: "s-1"),
            .init(name: "dev", status: "ended", kind: "shell", session: nil),
        ])
    }

    /// 다시 띄운 Fine이 같은 세션에 다시 붙으려면 탭 상태에 이름이 남아야 한다. 예전 상태 파일도 읽혀야 한다.
    func testSnapshotKeepsTheSessionAndReadsOldFiles() throws {
        let session = TerminalSession(attaching: "docs-writer", harness: .claude)
        let snapshot = session.snapshot()
        XCTAssertEqual(snapshot.smSessionName, "docs-writer")
        let decoded = try JSONDecoder().decode(QuickSessionSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(TerminalSession(snapshot: decoded).smSessionName, "docs-writer")

        let old = #"{"id":"1A2B3C4D-0000-4000-8000-000000000001","name":"x","configuration":{"harness":"claude","modelID":"","effort":"high","proxyEnabled":false}}"#
        if let decodedOld = try? JSONDecoder().decode(QuickSessionSnapshot.self, from: Data(old.utf8)) {
            XCTAssertNil(decodedOld.smSessionName)
        }
    }
    @MainActor
    func testClosingHeldTabStopsTheSessionButQuittingPreservesIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let command = directory.appendingPathComponent("sm-session")
        let log = directory.appendingPathComponent("calls")
        try "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(log.path)'\n".write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        let previous = ProcessInfo.processInfo.environment["FINE_SM_SESSION"]
        setenv("FINE_SM_SESSION", command.path, 1)
        defer {
            if let previous { setenv("FINE_SM_SESSION", previous, 1) } else { unsetenv("FINE_SM_SESSION") }
        }
        for force in [false, true] {
            let tab = TerminalSession(attaching: "shared-agent", harness: .claude)
            tab.cleanup(force: force)
            XCTAssertEqual(tab.smSessionName, "shared-agent")
        }
        let quitTab = TerminalSession(attaching: "kept-on-quit", harness: .claude)
        quitTab.cleanupForTermination()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let calls = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            if calls.split(separator: "\n").count >= 2 { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(calls, ["stop shared-agent", "stop shared-agent"])

    }

    /// 다른 기기의 세션(NAME@HOST)은 이 맥의 `sm-session ls`에 없어 대화 id를 끝내 못 찾는다. 그래도 물으면
    /// 2초마다 ls를 띄우며 영영 돈다(12/01 @arch 탭 하나가 맥 발열을 보탰다) — 원격 탭은 ls를 부르지 않는다.
    @MainActor
    func testRemoteHeldTabNeverListsLocalSessions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let command = directory.appendingPathComponent("sm-session")
        let log = directory.appendingPathComponent("calls")
        try "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(log.path)'\n".write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        let previous = ProcessInfo.processInfo.environment["FINE_SM_SESSION"]
        setenv("FINE_SM_SESSION", command.path, 1)
        defer {
            if let previous { setenv("FINE_SM_SESSION", previous, 1) } else { unsetenv("FINE_SM_SESSION") }
        }
        let remote = TerminalSession(attaching: "astra@arch", harness: .claude)
        let local = TerminalSession(attaching: "astra", harness: .claude)
        remote.refreshSessionMetadata(processIdentifier: 0)
        local.refreshSessionMetadata(processIdentifier: 0)
        // 로컬 탭의 ls가 찍힐 때까지 기다리고, 원격 탭이 늦게 부를 틈을 조금 더 준다.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, ((try? String(contentsOf: log, encoding: .utf8)) ?? "").isEmpty {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(calls, ["ls --json --name astra"])
    }

}
