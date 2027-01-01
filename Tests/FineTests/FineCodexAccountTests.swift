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
        XCTAssertEqual(account.resolvedEnvironment(nil, launch: .blank), [:])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fineHome.path))
    }

    func testNewConversationUsesTheFineLoginOverTheSharedHome() throws {
        try logIn("acct-fine")
        let environment = try XCTUnwrap(account.resolvedEnvironment(nil, launch: .initialPrompt("hi")))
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
        let auth = #"{"auth_mode":"chatgpt","tokens":{"account_id":"acct-fine","access_token":"opaque"}}"#
        try Data(auth.utf8).write(to: fineHome.appendingPathComponent("auth.json"))
        let creators = ["mine": "acct-fine", "theirs": "acct-pro"]
        func resume(_ launch: QuickLaunch) -> [String: String]? {
            account.resolvedEnvironment(nil, launch: launch, root: root) { id in
                creators[id].map { .init(workspace: $0, user: nil) }
            }
        }
        XCTAssertEqual(resume(.resume(sessionId: "mine"))?["CODEX_HOME"], fineHome.path)
        XCTAssertNil(resume(.resume(sessionId: "theirs")))
        XCTAssertEqual(resume(.resume(sessionId: "old")), [:])
        XCTAssertEqual(resume(.resumeLatest), [:])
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

extension FineCodexAccountTests {
    func testExplicitAccountPinsBothLaunchPathsAndChecksCreator() throws {
        let base = root.resolvingSymlinksInPath()
        let registry = base.appendingPathComponent(".config/kimicodexstatus")
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        let rows = #"[{"id":"seat","label":"Business","provider":"codex","path":"fine-codex/auth.json"},{"id":"codex-arch","label":"Arch","provider":"codex","host":"arch","path":".codex/auth.json"}]"#
        try Data(rows.utf8).write(to: registry.appendingPathComponent("accounts.json"))
        try logIn("org")
        let payload = Data(#"{"https://api.openai.com/auth":{"chatgpt_user_id":"one"}}"#.utf8).base64EncodedString()
        let auth = #"{"auth_mode":"chatgpt","tokens":{"account_id":"org","access_token":"a.\#(payload).b"}}"#
        try Data(auth.utf8).write(to: fineHome.appendingPathComponent("auth.json"))
        XCTAssertEqual(FreehandAccount.available(for: .codex, home: base).map(\.id), ["seat"])
        let config = try ControlArguments.configuration(base: .default, harness: "codex", model: "gpt-test", effort: "xhigh", proxy: nil, account: "seat")
        XCTAssertEqual(config.account, "seat")
        let launch = QuickLaunch.initialPrompt("hello")
        let pinned = try XCTUnwrap(account.resolvedEnvironment("seat", launch: launch, root: base))
        XCTAssertEqual(pinned["CODEX_HOME"], base.appendingPathComponent("fine-codex").path)
        XCTAssertEqual(pinned["CODEX_SQLITE_HOME"], base.appendingPathComponent(".codex").path)
        XCTAssertEqual(pinned["CODEX_QUOTA_ROUTE_OFF"], "1")
        let direct = QuickSessionPolicy.applyingEnvironment(["OPENAI_API_KEY":"mock", "CODEX_ACCESS_TOKEN":"other"], launch: launch, configuration: config, pinnedCodex: pinned)
        let managed = try XCTUnwrap(SmSessionBridge.spawn(name: "test", tabID: UUID(), launch: launch, configuration: config, workingDirectory: base.path, path: "", pinnedCodex: pinned))
        XCTAssertNil(direct["OPENAI_API_KEY"]); XCTAssertNil(direct["CODEX_ACCESS_TOKEN"])
        for (name, value) in pinned { XCTAssertEqual(direct[name], value); XCTAssertEqual(managed.env[name], value) }
        XCTAssertFalse(managed.arguments.joined().contains(payload))
        let resume = QuickLaunch.resume(sessionId: "old")
        XCTAssertEqual(account.resolvedEnvironment("seat", launch: resume, root: base) { _ in .init(workspace: "org", user: "one") }, pinned)
        XCTAssertNil(account.resolvedEnvironment("seat", launch: resume, root: base) { _ in .init(workspace: "org", user: "two") })
        XCTAssertNil(account.resolvedEnvironment("seat", launch: resume, root: base) { _ in .init(workspace: "other", user: "one") })
        try FileManager.default.removeItem(at: fineHome.appendingPathComponent("auth.json"))
        XCTAssertNil(account.resolvedEnvironment("seat", launch: launch, root: base))
    }

    func testAutomaticResumeDistinguishesSeatsInOneWorkspace() throws {
        let base = root.resolvingSymlinksInPath()
        let registry = base.appendingPathComponent(".config/kimicodexstatus")
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        let rows = #"[{"id":"a","label":"A","provider":"codex","path":"fine-codex/auth.json"},{"id":"b","label":"B","provider":"codex","path":"codex/auth.json"}]"#
        try Data(rows.utf8).write(to: registry.appendingPathComponent("accounts.json"))
        try logIn("org")
        for (profile, user) in [(fineHome, "one"), (userHome, "two")] {
            let payload = Data(#"{"https://api.openai.com/auth":{"chatgpt_user_id":"\#(user)"}}"#.utf8).base64EncodedString()
            let auth = #"{"auth_mode":"chatgpt","tokens":{"account_id":"org","access_token":"a.\#(payload).b"}}"#
            try Data(auth.utf8).write(to: profile.appendingPathComponent("auth.json"))
        }
        func route(_ user: String?) -> [String: String]? {
            account.resolvedEnvironment(nil, launch: .resume(sessionId: "old"), root: base) { _ in
                .init(workspace: "org", user: user)
            }
        }
        XCTAssertEqual(route("one")?["CODEX_HOME"], fineHome.resolvingSymlinksInPath().path)
        XCTAssertEqual(route("two")?["CODEX_HOME"], userHome.resolvingSymlinksInPath().path)
        XCTAssertNil(route("third"))
        XCTAssertNil(route(nil)) // workspace alone is ambiguous
        XCTAssertEqual(account.resolvedEnvironment(nil, launch: .resume(sessionId: "legacy"), root: base) { _ in nil }, [:])
        try FileManager.default.removeItem(at: userHome.appendingPathComponent("auth.json"))
        XCTAssertNil(route("two"))
        XCTAssertNotNil(route("one"))
    }

    func testCodexAndFreehandRememberSeparateSelections() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (engine, id) in [(QuickHarness.freehand, "one"), (.codex, "two")] {
            let config = QuickSessionConfiguration(harness: engine, modelID: "mock", effort: .xhigh, proxyEnabled: false, account: id)
            QuickComposerPreferences.save(config, to: defaults)
            XCTAssertEqual(QuickComposerPreferences.load(from: defaults).account, id)
            XCTAssertEqual(QuickComposerPreferences.resolved(config, availableModels: []).account, id)
        }
        XCTAssertEqual(QuickComposerPreferences.account(for: .freehand, from: defaults), "one")
        XCTAssertEqual(QuickComposerPreferences.account(for: .codex, from: defaults), "two")
        XCTAssertNil(QuickComposerPreferences.account(for: .claude, from: defaults))
    }
}
