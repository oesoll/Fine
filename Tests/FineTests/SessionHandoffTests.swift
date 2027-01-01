import XCTest
@testable import Fine

@MainActor final class SessionHandoffTests: XCTestCase {
    private func withCLI(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let env = ProcessInfo.processInfo.environment
        defer {
            for key in ["FINE_SM_SESSION", "FINE_SM_CLI", "FINE_SM_MODE"] {
                if let value = env[key] { setenv(key, value, 1) } else { unsetenv(key) }
            }
            try? FileManager.default.removeItem(at: root)
        }
        let cli = root.appendingPathComponent("sm")
        try """
        #!/bin/sh
        cd "$(dirname "$0")" || exit 18
        echo "$*" >> calls
        case "$1" in
          ls) echo '{"sessions":[{"name":"agent","kind":"codex"}]}' ;;
          reveal)
            [ "$*" = 'reveal agent@arch --sm-only --json' ] || exit 18
            [ -e reply ] || { echo 'no workspace' >&2; exit 19; }
            cat reply ;;
          state)
            if [ ! -e tried ]; then touch tried; exit 255; fi
            while read name; do echo '{"name":"agent","state":"ready"}'; done ;;
          *) exit 18 ;;
        esac
        """.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o755], ofItemAtPath: cli.path)
        setenv("FINE_SM_SESSION", cli.path, 1)
        setenv("FINE_SM_CLI", cli.path, 1)
        setenv("FINE_SM_MODE", "1", 1)
        try body(root)
    }

    private func wait(_ ready: () -> Bool) {
        let end = Date().addingTimeInterval(6)
        while !ready() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(ready())
    }

    func testHandoffRequiresMatchingReceiptAndPreservesSourceOnFailure() throws {
        try withCLI { root in
            let file = root.appendingPathComponent("state.json")
            let state = AppState(storage: WindowStateStorage(stateFile: file), configurationStorage:
                QuickSessionConfigurationStorage(stateFile: root.appendingPathComponent("config.json")))
            defer {
                state.sessions.forEach { $0.cleanupForTermination() }
                FineWindowRegistry.shared.unregister(state)
            }
            var response: ControlResponse?
            ControlCommands.handle(.init(command: "tab.attach", args: ["name":"agent@arch", "focus":false])) { response = $0 }
            wait { response != nil }
            let row = try XCTUnwrap(response?.json["result"] as? [String: Any])
            XCTAssertEqual(row["harness"] as? String, "codex")
            let id = try XCTUnwrap(row["id"] as? String)
            let request = ControlRequest(command: "tab.handoff", args: ["tab":id])
            let reply = root.appendingPathComponent("reply")
            let valid = #"{"name":"agent","host":"arch","workspace":"cld","tab":"a","pane":"b"}"#
            for bad in [nil, "{}", #"{"fineTab":"same"}"#, valid.replacingOccurrences(of: "arch", with: "mac")] as [String?] {
                try bad?.write(to: reply, atomically: true, encoding: .utf8)
                response = nil
                ControlCommands.handle(request) { response = $0 }
                wait { response != nil }
                guard case .error = response else { return XCTFail("accepted missing or incorrect destination") }
                XCTAssertTrue(state.sessions.contains { $0.smSessionName == "agent@arch" })
                XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("agent@arch"))
            }
            try valid.write(to: reply, atomically: true, encoding: .utf8)
            response = nil
            ControlCommands.handle(request) { response = $0 }
            var duplicate: ControlResponse?
            ControlCommands.handle(request) { duplicate = $0 }
            guard case .error = duplicate else { return XCTFail("duplicate request not rejected") }
            wait { response != nil }
            XCTAssertEqual((response?.json["result"] as? [String:Any])?["moved"] as? String, id)
            XCTAssertFalse(state.sessions.contains { $0.smSessionName == "agent@arch" })
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("agent@arch"))
            let calls = try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
            XCTAssertTrue(calls.contains("ls --json --host arch --name agent"))
            XCTAssertFalse(calls.contains("stop "))
        }
    }

    func testSSH255RetriesSharedWatch() throws {
        try withCLI { root in
            var state: String?
            let watch = try XCTUnwrap(SmSessionBridge.StateWatch(name: "agent@arch") { state = $0 })
            defer { watch.stop() }
            wait { state == "ready" }
            let calls = try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8).split(separator: "\n")
            XCTAssertEqual(calls.count, 2)
            XCTAssertTrue(calls.allSatisfy { $0.contains("state - ") && $0.contains("--host arch") })
        }
    }
}
