import AppKit
import Darwin
import XCTest
@testable import Fine

final class ShellAgentTests: XCTestCase {
    func testRecognisesHarnessesTheWayTheyAreLaunched() {
        XCTAssertEqual(ShellAgentWatch.harness(arguments: ["agy"])?.harness, .agy)
        XCTAssertEqual(ShellAgentWatch.harness(arguments: ["/Users/u/.local/bin/agy", "--sandbox"])?.index, 0)
        let node = ShellAgentWatch.harness(arguments: ["node", "--no-warnings", "/opt/homebrew/bin/codex", "--yolo"])
        XCTAssertEqual(node?.harness, .codex)
        XCTAssertEqual(node?.index, 2)
        XCTAssertEqual(ShellAgentWatch.harness(arguments: ["claude", "--plugin-dir", "/x"])?.harness, .claude)
        XCTAssertEqual(ShellAgentWatch.harness(arguments: ["/bin/bash", "/Users/u/myworld/ccv", "-y"])?.harness, .claude)
        XCTAssertEqual(ShellAgentWatch.harness(arguments: ["/bin/bash", "/Users/u/bin/agy", "--x"])?.index, 1)
        // A tool a harness runs through a shell is not that harness, and neither is the shell itself.
        XCTAssertNil(ShellAgentWatch.harness(arguments: ["/bin/zsh", "-c", "agy --print hi"]))
        XCTAssertNil(ShellAgentWatch.harness(arguments: ["-zsh"]))
        XCTAssertNil(ShellAgentWatch.harness(arguments: ["vim", "agy"]))
        XCTAssertNil(ShellAgentWatch.harness(arguments: []))
    }

    func testResumeCommandKeepsTheUsersChoicesAndDropsTheFirstPrompt() {
        XCTAssertEqual(
            ShellAgentWatch.command(harness: .agy, conversationID: "c1", directory: "/Users/u/my dir",
                                    flags: ["--dangerously-skip-permissions", "--model", "gemini-4-carbon-high",
                                            "--prompt-interactive=build it"], usesCcv: true),
            "cd -- '/Users/u/my dir' && agy --conversation c1 --dangerously-skip-permissions --model gemini-4-carbon-high")
        XCTAssertEqual(
            ShellAgentWatch.command(harness: .claude, conversationID: "s1", directory: "/w",
                                    flags: ["--plugin-dir", "/mods", "--dangerously-skip-permissions", "--model",
                                            "claude-opus-5-5", "--effort", "xhigh", "--", "-first prompt"], usesCcv: false),
            "cd -- /w && claude --dangerously-skip-permissions --model claude-opus-5-5 --effort xhigh --resume s1")
        // ccv's own -y is claude's long flag; without it the resumed Claude keeps asking, as before.
        XCTAssertEqual(
            ShellAgentWatch.command(harness: .claude, conversationID: "s1", directory: "/w", flags: ["-y"], usesCcv: true),
            "cd -- /w && ccv --dangerously-skip-permissions --resume s1")
        XCTAssertEqual(
            ShellAgentWatch.command(harness: .claude, conversationID: "s1", directory: "/w", flags: [], usesCcv: true),
            "cd -- /w && ccv --resume s1")
        XCTAssertEqual(
            ShellAgentWatch.command(harness: .codex, conversationID: "t1", directory: "/w",
                                    flags: ["--yolo", "-m", "gpt-5.5", "-c", "x=1", "fix the build"], usesCcv: true),
            "cd -- /w && codex resume t1 --yolo -m gpt-5.5")
        XCTAssertEqual(
            ShellAgentWatch.command(harness: .agy, conversationID: "c1", directory: "/w", flags: ["--model=neon"], usesCcv: false),
            "cd -- /w && agy --conversation c1 --model=neon")
        XCTAssertNil(ShellAgentWatch.command(harness: .opencode, conversationID: "o", directory: "/w", flags: [], usesCcv: false))
    }

    private func agent(_ shell: String, id: String = "c1") -> ShellAgent {
        ShellAgent(harness: .agy, conversationID: id, directory: "/w", command: "cd -- /w && agy --conversation \(id)", shell: shell)
    }

    private func sample(_ shell: String, age: TimeInterval = 60, _ foreground: ShellAgentWatch.Foreground) -> ShellAgentWatch.Sample {
        .init(shell: shell, shellAge: age, foreground: foreground)
    }

    func testResumesOnlyWhenTheShellItselfWasReplaced() {
        let old = agent("100@1")
        // Recording, and staying quiet while nothing changes.
        XCTAssertEqual(ShellAgentWatch.decide(record: nil, sample: sample("100@1", .agent(old))), .record(old))
        XCTAssertEqual(ShellAgentWatch.decide(record: old, sample: sample("100@1", .agent(old))), .none)
        XCTAssertEqual(ShellAgentWatch.decide(record: old, sample: sample("100@1", .agent(nil))), .none)
        let switched = agent("100@1", id: "c2")
        XCTAssertEqual(ShellAgentWatch.decide(record: old, sample: sample("100@1", .agent(switched))), .record(switched))
        // Same shell, harness gone: the user quit it. Never bring it back.
        XCTAssertEqual(ShellAgentWatch.decide(record: old, sample: sample("100@1", .prompt)), .clear)
        XCTAssertEqual(ShellAgentWatch.decide(record: old, sample: sample("100@1", .other)), .clear)
        // A new shell at its prompt: the old one was lost with the harness in it.
        XCTAssertEqual(ShellAgentWatch.decide(record: old, sample: sample("200@9", .prompt)), .resume(old))
        XCTAssertEqual(ShellAgentWatch.decide(record: old, sample: sample("200@9", age: 0.5, .prompt)), .none,
                       "wait for the new shell to finish its rc files")
        XCTAssertEqual(ShellAgentWatch.decide(record: old, sample: sample("200@9", age: 3, .other)), .none,
                       "a command run while the shell starts up is not the user moving on")
        XCTAssertEqual(ShellAgentWatch.decide(record: old, sample: sample("200@9", age: 30, .other)), .clear,
                       "the user started something else in the new shell; do not type over it")
        let mine = agent("200@9", id: "c9")
        XCTAssertEqual(ShellAgentWatch.decide(record: old, sample: sample("200@9", .agent(mine))), .record(mine))
        XCTAssertEqual(ShellAgentWatch.decide(record: nil, sample: sample("200@9", .prompt)), .none)
    }

    func testFindsTheShellUnderItsHolder() {
        let ps = """
          10     1 /Users/u/.smux/bin/peer-hold start --sock /s/a.sock --cwd /Users/u --env PEER_NAME=fine-aaaa --env FINE_TAB_ID=x -- /bin/zsh -l -i
          11    10 -zsh
          12    11 agy
          20     1 /Users/u/.smux/bin/peer-hold start --sock /s/b.sock --cwd /Users/u --env PEER_NAME=fine-aaaab -- /bin/zsh -l -i
          21    20 -zsh
        """
        let table = SmSessionBridge.ProcessTable(psOutput: ps)
        XCTAssertEqual(table.heldChild(of: "fine-aaaa"), 11)
        XCTAssertEqual(table.heldChild(of: "fine-aaaab"), 21)
        XCTAssertEqual(table.descendants(of: "fine-aaaa"), [11, 12])
        XCTAssertNil(table.heldChild(of: "fine-zzzz"))
    }

    func testShellSpawnIsAPlainInteractiveShellForTheTab() {
        let tab = UUID()
        let spawn = SmSessionBridge.shellSpawn(name: "fine-1", tabID: tab, workingDirectory: "/Users/u", path: "/usr/bin:/bin")
        XCTAssertEqual(spawn.kind, "shell")
        XCTAssertEqual(spawn.args, ["-i"])
        XCTAssertEqual(spawn.cwd, "/Users/u")
        XCTAssertEqual(spawn.env["FINE_TAB_ID"], tab.uuidString.lowercased())
        XCTAssertNil(spawn.env["FINE_RESUME_SESSION_ID"])
        XCTAssertTrue(spawn.env["PATH"]?.hasSuffix("/usr/bin:/bin") == true)
    }

    func testShellAgentIsSavedWithTheShellTabOnly() throws {
        let shell = TerminalSession(name: "명령 셸", isShell: true)
        let snapshot = QuickSessionSnapshot(id: shell.id, name: "명령 셸", conversationID: nil, configuration: .default,
                                            isShell: true, shellAgent: agent("100@1"))
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(QuickSessionSnapshot.self, from: data)
        let restored = TerminalSession(snapshot: decoded)
        XCTAssertEqual(restored.shellAgent, agent("100@1"))
        XCTAssertEqual(restored.snapshot().shellAgent, agent("100@1"))
        let chat = TerminalSession(snapshot: QuickSessionSnapshot(id: UUID(), name: "c", conversationID: nil,
                                                                  configuration: .default, shellAgent: agent("1@1")))
        XCTAssertNil(chat.shellAgent, "only a shell tab resumes a harness inside it")
        XCTAssertNil(chat.snapshot().shellAgent)
    }

    func testReadsThisProcess() throws {
        let me = try XCTUnwrap(ShellProcess.info(getpid()))
        XCTAssertEqual(me.pid, getpid())
        XCTAssertEqual(me.ppid, getppid())
        XCTAssertGreaterThan(me.started, 1_000_000_000)
        XCTAssertTrue(ShellProcess.group(me.pgid).contains(me.pgid) || ShellProcess.group(me.pgid).contains(getpid()))
        let arguments = try XCTUnwrap(ShellProcess.arguments(getpid()))
        XCTAssertEqual(arguments, CommandLine.arguments)
        XCTAssertEqual(ShellProcess.directory(getpid()).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                       URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path)
        XCTAssertNil(ShellProcess.info(-1))
    }
}

/// 진짜 셸로 끝까지: 셸 안에 가짜 agy를 띄우고, Fine이 내려갔다 다시 떠도 같은 셸이 남는지(sm 모드),
/// 셸이 통째로 사라지면 새 셸에서 같은 대화로 다시 열리는지 본다. 켤 때만 돈다:
/// \`FINE_SHELL_INTEGRATION=1 ZDOTDIR=$(mktemp -d) [FINE_SM_SESSION=~/.smux/bin/sm-session] swift test --filter ShellAgentIntegration\`
/// FINE_SM_SESSION이 있으면 sm 모드(진짜 sm 세션 하나를 만들고 끝낸다), 없으면 직접 띄운 셸.
/// 가짜 agy는 진짜처럼 \`…/antigravity-cli/conversations/<id>.db\`를 쓰기로 열어 두고 기다린다.
final class ShellAgentIntegrationTests: XCTestCase {
    private var zdotdir = ""

    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["FINE_SHELL_INTEGRATION"] == "1", "set FINE_SHELL_INTEGRATION=1")
        let dir = try XCTUnwrap(env["ZDOTDIR"], "set ZDOTDIR to a fresh temporary directory")
        try XCTSkipUnless(dir.hasPrefix("/var/folders/") || dir.hasPrefix("/private/var/folders/") || dir.hasPrefix("/tmp/")
                          || dir.hasPrefix("/private/tmp/"), "ZDOTDIR must be a temporary directory")
        zdotdir = dir
        let bin = dir + "/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try "export PATH=\"$ZDOTDIR/bin:$PATH\"\nPS1='%# '\n".write(toFile: dir + "/.zshrc", atomically: true, encoding: .utf8)
        let agy = """
        #!/bin/bash
        dir="$ZDOTDIR/antigravity-cli/conversations"; mkdir -p "$dir"
        id=""
        while [ $# -gt 0 ]; do case "$1" in --conversation) id="$2"; shift 2;; *) shift;; esac; done
        [ -n "$id" ] || id=$(uuidgen | tr A-Z a-z)
        echo "fake-agy $id"
        exec 3>>"$dir/$id.db"
        while :; do sleep 30 & wait $!; done
        """
        try agy.write(toFile: bin + "/agy", atomically: true, encoding: .utf8)
        chmod(bin + "/agy", 0o755)
        TerminalSession.shellWatchInterval = 1
    }

    override func tearDown() {
        TerminalSession.shellWatchInterval = 5
    }

    @MainActor
    private func wait(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    private func fakeAgys(_ conversation: String) -> [pid_t] {
        let table = SmSessionBridge.ProcessTable.current()
        return table?.commands.filter { $0.value.contains(zdotdir + "/bin/agy") && $0.value.contains("--conversation " + conversation) }
            .map(\.key) ?? []
    }

    /// 끝까지 기다려 끈다(SmSessionBridge.stop은 뒤에서 돌아, 시험 프로세스가 먼저 끝나면 세션이 남는다).
    private func stopNow(_ name: String?) {
        guard let name, let executable = SmSessionBridge.executable else { return }
        let stop = Process()
        stop.executableURL = URL(fileURLWithPath: executable)
        stop.arguments = ["stop", name]
        stop.standardOutput = FileHandle.nullDevice
        stop.standardError = FileHandle.nullDevice
        try? stop.run()
        stop.waitUntilExit()
    }

    private func type(_ session: TerminalSession, _ text: String) throws {
        let data = Data((text + "\r").utf8)
        if let held = session.heldSessionName {
            try SmSessionBridge.input(held, data, executable: try XCTUnwrap(SmSessionBridge.executable))
        } else {
            XCTAssertTrue(session.write(data))
        }
    }

    @MainActor
    func testHarnessInsideTheShellComesBackOnlyWhenTheShellIsLost() throws {
        _ = NSApplication.shared
        let shell = TerminalSession(name: "명령 셸", isShell: true)
        let held = SmSessionBridge.isAvailable
        defer { stopNow(shell.smSessionName) }
        shell.startImmediately()
        XCTAssertTrue(wait(30) { shell.isRunning && (held ? shell.heldSessionName != nil : shell.terminalView?.isProcessRunning == true) })
        RunLoop.main.run(until: Date().addingTimeInterval(3))   // the shell reads its rc files
        try type(shell, "agy --dangerously-skip-permissions --model carbon")
        XCTAssertTrue(wait(30) { shell.shellAgent != nil }, "the harness in the shell was never recorded")
        let first = try XCTUnwrap(shell.shellAgent)
        XCTAssertEqual(first.harness, .agy)
        XCTAssertTrue(first.command.hasSuffix("agy --conversation \(first.conversationID) --dangerously-skip-permissions --model carbon"),
                      first.command)

        // Fine goes down and comes back.
        shell.cleanupForTermination()
        let restored = TerminalSession(snapshot: shell.snapshot())
        defer { restored.cleanup(force: true); stopNow(restored.smSessionName) }
        restored.startImmediately()
        if held {
            // Same shell, same agy: nothing is typed.
            RunLoop.main.run(until: Date().addingTimeInterval(4))
            XCTAssertEqual(restored.shellAgent, first, "the shell held by sm should have survived Fine")
            let name = try XCTUnwrap(restored.heldSessionName)
            XCTAssertEqual(SmSessionBridge.ProcessTable.current()?.descendants(of: name).filter { pid in
                (SmSessionBridge.ProcessTable.current()?.commands[pid] ?? "").contains(zdotdir + "/bin/agy")
            }.count, 1, "a second agy was started in a shell that still had one")

            // Now the whole shell is lost (a reboot, a killed holder), and the session layer brings back a blank one.
            let table = try XCTUnwrap(SmSessionBridge.ProcessTable.current())
            for pid in table.holders(of: name) + table.descendants(of: name) { kill(pid, SIGKILL) }
            XCTAssertTrue(wait(10) { SmSessionBridge.state(name) == "asleep" }, "the killed session should read as lost")
            let revive = Process()
            revive.executableURL = URL(fileURLWithPath: try XCTUnwrap(SmSessionBridge.executable))
            revive.arguments = ["spawn", name, "--kind", "shell", "--json"]
            revive.standardOutput = FileHandle.nullDevice
            try revive.run()
            revive.waitUntilExit()
        }
        XCTAssertTrue(wait(40) { !self.fakeAgys(first.conversationID).isEmpty },
                      "the lost shell's agy was not reopened on the same conversation")
        XCTAssertTrue(wait(15) { restored.shellAgent?.conversationID == first.conversationID && restored.shellAgent?.shell != first.shell })
        XCTAssertEqual(fakeAgys(first.conversationID).count, 1, "typed more than once")

        // The user quits it in the same shell: it stays quit.
        for pid in fakeAgys(first.conversationID) { kill(pid, SIGTERM) }
        XCTAssertTrue(wait(15) { restored.shellAgent == nil }, "a harness the user ended should be forgotten")
        RunLoop.main.run(until: Date().addingTimeInterval(3))
        XCTAssertTrue(fakeAgys(first.conversationID).isEmpty)
    }
}
