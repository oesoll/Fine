import XCTest
@testable import Fine

/// Fine의 Codex 탭만 따로 로그인한 계정을 쓰고, 나머지는 사용자 Codex 폴더를 함께 쓰는지.
final class FineCodexAccountTests: XCTestCase {
    private var root: URL!
    private var userHome: URL { root.appendingPathComponent("codex") }
    private var fineHome: URL { root.appendingPathComponent("fine-codex") }
    private var account: FineCodexAccount { FineCodexAccount(home: fineHome, userHome: userHome) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("fine-codex-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: userHome.appendingPathComponent("sessions/2026/12/05"), withIntermediateDirectories: true)
        try fm.createDirectory(at: userHome.appendingPathComponent("app-server-daemon"), withIntermediateDirectories: true)
        for name in ["config.toml", "hooks.json", "auth.json", "models_cache.json", "state_5.sqlite", "state_5.sqlite-wal"] {
            try Data(name.utf8).write(to: userHome.appendingPathComponent(name))
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func logIn(_ id: String) throws {
        try FileManager.default.createDirectory(at: fineHome, withIntermediateDirectories: true)
        try Data(#"{"tokens":{"account_id":"\#(id)"}}"#.utf8).write(to: fineHome.appendingPathComponent("auth.json"))
    }

    func testWithoutItsOwnLoginNothingChanges() {
        XCTAssertEqual(account.environment(for: .blank, creator: { _ in nil }), [:])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fineHome.path))
    }

    func testNewConversationUsesTheFineLoginOverTheSharedHome() throws {
        try logIn("acct-fine")
        let environment = account.environment(for: .initialPrompt("hi"), creator: { _ in nil })
        XCTAssertEqual(environment["CODEX_HOME"], fineHome.path)
        XCTAssertEqual(environment["CODEX_SQLITE_HOME"],
                       ProcessInfo.processInfo.environment["CODEX_SQLITE_HOME"] ?? userHome.path)

        let fm = FileManager.default
        for shared in ["config.toml", "hooks.json", "sessions", "state_5.sqlite"] {
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: fineHome.appendingPathComponent(shared).path),
                           userHome.appendingPathComponent(shared).path, shared)
        }
        // 로그인은 이 폴더 것 그대로, 계정·프로세스에 묶인 것은 비추지 않는다.
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: fineHome.appendingPathComponent("auth.json").path))
        for local in ["models_cache.json", "app-server-daemon", "state_5.sqlite-wal"] {
            XCTAssertNil(try? fm.attributesOfItem(atPath: fineHome.appendingPathComponent(local).path), local)
        }
        // Codex가 이 폴더에 쓴 대화는 사용자 폴더에 남는다.
        let rollout = fineHome.appendingPathComponent("sessions/2026/12/05/rollout-x.jsonl")
        try Data("{}".utf8).write(to: rollout)
        XCTAssertTrue(fm.fileExists(atPath: userHome.appendingPathComponent("sessions/2026/12/05/rollout-x.jsonl").path))
    }

    func testResumeFollowsTheAccountThatMadeTheConversation() throws {
        try logIn("acct-fine")
        let creators = ["mine": "acct-fine", "theirs": "acct-pro"]
        let creator: (String) -> String? = { creators[$0] }
        XCTAssertEqual(account.environment(for: .resume(sessionId: "mine"), creator: creator)["CODEX_HOME"], fineHome.path)
        XCTAssertEqual(account.environment(for: .resume(sessionId: "theirs"), creator: creator), [:])
        XCTAssertEqual(account.environment(for: .resume(sessionId: "old"), creator: creator), [:])
        XCTAssertEqual(account.environment(for: .resumeLatest, creator: creator), [:])
    }

    func testMirrorKeepsItsOwnFilesAndDropsDeadLinks() throws {
        try logIn("acct-fine")
        let fm = FileManager.default
        try Data("own".utf8).write(to: fineHome.appendingPathComponent("config.toml"))
        try fm.createSymbolicLink(at: fineHome.appendingPathComponent("gone"),
                                  withDestinationURL: userHome.appendingPathComponent("gone"))
        account.mirror()
        XCTAssertEqual(try String(contentsOf: fineHome.appendingPathComponent("config.toml"), encoding: .utf8), "own")
        XCTAssertNil(try? fm.attributesOfItem(atPath: fineHome.appendingPathComponent("gone").path))
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: fineHome.appendingPathComponent("hooks.json").path))
    }

    func testOnlyCodexTabsGetTheAccount() throws {
        try logIn("acct-fine")
        let codex = QuickSessionPolicy.environment(for: .blank, configuration: .defaultConfiguration(for: .codex),
                                                   codexAccount: account)
        XCTAssertEqual(codex["CODEX_HOME"], fineHome.path)
        for harness in [QuickHarness.claude, .opencode, .omp, .agy] {
            let other = QuickSessionPolicy.environment(for: .blank, configuration: .defaultConfiguration(for: harness),
                                                       codexAccount: account)
            XCTAssertNil(other["CODEX_HOME"], "\(harness)")
        }
    }
}
