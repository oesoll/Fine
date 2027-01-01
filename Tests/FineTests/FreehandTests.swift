import XCTest
@testable import Fine

final class FreehandTests: XCTestCase {
    let session = "20261212-210648-669382"

    func testAccountBinding() throws {
        let config = QuickSessionConfiguration(harness: .freehand, modelID: "example", effort: .high,
                                               proxyEnabled: false, account: "seat-2")
        let launch = try XCTUnwrap(SmSessionBridge.spawn(name: "test", tabID: UUID(), launch: .initialPrompt("--resume"),
            configuration: config, workingDirectory: "/tmp", path: "/usr/bin"))
        XCTAssertEqual(launch.kind, "freehand")
        XCTAssertEqual(launch.args, ["--account", "seat-2", "--model", "claude-codex-example[1m]", "--effort", "high", "--", "--resume"])
        XCTAssertNil(launch.env["CODEX_HOME"])
        XCTAssertFalse(Freehand.arguments(.resume(sessionId: session), config).contains("--account"))
        XCTAssertEqual(try JSONDecoder().decode(QuickSessionConfiguration.self, from: JSONEncoder().encode(config)), config)
        XCTAssertEqual(QuickComposerPreferences.resolved(config, availableModels: []).account, "seat-2")
        XCTAssertTrue(QuickSessionIdentifier.isValid(session, for: .freehand))
        XCTAssertFalse(QuickSessionIdentifier.isValid("../" + session, for: .freehand))
        XCTAssertFalse(QuickSessionIdentifier.isValid(session, for: .codex))
    }

    func testOnlyExplicitRestartChangesTheSubscription() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = QuickSessionConfigurationStorage(stateFile: root.appendingPathComponent("sessions.json"))
        let state = AppState(storage: WindowStateStorage(stateFile: root.appendingPathComponent("window.json")),
                             configurationStorage: storage)
        let first = QuickSessionConfiguration(harness: .freehand, modelID: "gpt-test", effort: .high,
                                              proxyEnabled: false, account: "seat-1")
        let second = QuickSessionConfiguration(harness: .freehand, modelID: "gpt-test", effort: .high,
                                               proxyEnabled: false, account: "seat-2")
        let original = TerminalSession(launch: .resume(sessionId: session), configuration: first, configurationStorage: storage)
        state.sessions = [original]
        state.selectedSession = original
        XCTAssertTrue(state.restartSession(original, with: second, startImmediately: false))
        let replacement = try XCTUnwrap(state.selectedSession)
        XCTAssertEqual(replacement.resumableSessionID, session)
        XCTAssertEqual(storage.configuration(for: session), second)
        XCTAssertTrue(replacement.switchFreehandAccount)
        let spawn = try XCTUnwrap(SmSessionBridge.spawn(name: "test", tabID: UUID(), launch: replacement.currentLaunch,
            configuration: replacement.configuration, workingDirectory: root.path, path: "/usr/bin",
            switchFreehandAccount: replacement.switchFreehandAccount))
        XCTAssertEqual(spawn.args, ["--resume", session, "--switch-account", "seat-2",
                                    "--model", "claude-codex-gpt-test[1m]", "--effort", "high"])
        let restored = TerminalSession(snapshot: replacement.snapshot(), configurationStorage: storage)
        XCTAssertFalse(restored.switchFreehandAccount)
        XCTAssertFalse(Freehand.arguments(restored.currentLaunch, restored.configuration).contains("--switch-account"))
        XCTAssertTrue(state.restartSession(replacement, with: second, startImmediately: false))
        let same = try XCTUnwrap(state.selectedSession)
        XCTAssertFalse(same.switchFreehandAccount)
        let login = QuickSessionConfiguration.defaultConfiguration(for: .freehand)
        XCTAssertTrue(state.restartSession(same, with: login, startImmediately: false))
        let reset = try XCTUnwrap(state.selectedSession)
        XCTAssertEqual(TerminalSession.launchArguments(launch: reset.currentLaunch, configuration: reset.configuration,
            switchFreehandAccount: reset.switchFreehandAccount).last,
            "exec peer run freehand --resume " + session + " --use-default-login")
    }

    func testSessionBindingOverridesStaleTabWithoutRebinding() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent(session)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("config.json")
        let store = HarnessSessionStore(codexDatabase: root, openCodeDatabase: root, freehandSessions: root)
        let storage = QuickSessionConfigurationStorage(stateFile: root.appendingPathComponent("sessions.json"))
        let tab = TerminalSession(launch: .resume(sessionId: session), configuration: .defaultConfiguration(for: .freehand),
                                  configurationStorage: storage)
        try Data(#"{"peer_account":"seat-2","other":1}"#.utf8).write(to: file)
        tab.applyMetadata(try XCTUnwrap(store.metadata(harness: .freehand, sessionID: session)))
        XCTAssertEqual(tab.configuration.account, "seat-2")
        XCTAssertEqual(storage.configuration(for: session)?.account, "seat-2")
        XCTAssertFalse(tab.switchFreehandAccount)
        try Data("{".utf8).write(to: file)
        XCTAssertNil(store.metadata(harness: .freehand, sessionID: session))
        try Data("{}".utf8).write(to: file)
        tab.applyMetadata(try XCTUnwrap(store.metadata(harness: .freehand, sessionID: session)))
        XCTAssertNil(tab.configuration.account)
        XCTAssertNil(storage.configuration(for: session)?.account)
        XCTAssertFalse(tab.switchFreehandAccount)
        XCTAssertNil(store.metadata(harness: .freehand, sessionID: "../" + session))
    }

    func testJournal() {
        let data = Data(#"""
        {"kind":"user","text":"<context>private</context>\nquestion"}
        {"kind":"reasoning","text":"not an answer"}
        {"kind":"assistant","text":"one"}
        {"kind":"user","text":"discard"}
        {"kind":"assistant","text":"discard"}
        {"kind":"rewind","users":1}
        {"kind":"user","text":"two","queued":true}
        {"kind":"assistant","text":"three"}
        """#.utf8)
        XCTAssertEqual(Freehand.messages(data, limit: 10).map(\.text), ["question", "one", "two", "three"])
    }
}
