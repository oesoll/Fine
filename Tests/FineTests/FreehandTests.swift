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
