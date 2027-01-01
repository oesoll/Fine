import XCTest
import SQLite3
@testable import Fine

final class QuickConversationScannerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("quick-conversations-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testLastAITitleWinsAndResultsSortByMtime() throws {
        let older = try writeTranscript([
            #"{"type":"user","message":{"content":"첫 질문"}}"#,
            #"{"type":"ai-title","aiTitle":"이전 제목"}"#,
            #"{"type":"ai-title","aiTitle":"최종 제목"}"#,
        ], modifiedAt: Date(timeIntervalSince1970: 100))
        let newer = try writeTranscript([
            #"{"type":"user","message":{"content":"새 대화"}}"#,
        ], modifiedAt: Date(timeIntervalSince1970: 200))

        let result = QuickConversationScanner.scan(directory: directory)
        XCTAssertEqual(result.map(\.id), [
            newer.deletingPathExtension().lastPathComponent,
            older.deletingPathExtension().lastPathComponent,
        ])
        XCTAssertEqual(result.map(\.title), ["새 대화", "최종 제목"])
    }

    func testHiddenConversationIsSkippedWithoutShrinkingThePage() throws {
        let hidden = try writeTranscript([#"{"type":"ai-title","aiTitle":"숨길 대화"}"#], modifiedAt: Date(timeIntervalSince1970: 300))
        let kept = try writeTranscript([#"{"type":"ai-title","aiTitle":"남길 대화"}"#], modifiedAt: Date(timeIntervalSince1970: 100))
        let hiddenID = hidden.deletingPathExtension().lastPathComponent
        var index = TranscriptTitleIndex()

        let rows = QuickConversationScanner.scanClaude(
            directory: directory, limit: 1, tracked: [hiddenID], index: &index, hidden: [hiddenID]
        )
        XCTAssertEqual(rows.rows.map(\.id), [kept.deletingPathExtension().lastPathComponent])
        XCTAssertEqual(rows.titles[hiddenID], "숨길 대화", "an open tab keeps its title even while hidden")
        XCTAssertTrue(QuickConversationScanner.merged(rows.rows, [], hidden: [rows.rows[0].id]).isEmpty)
    }

    func testHiddenStoreTogglesAndPersists() throws {
        let file = directory.appendingPathComponent("hidden.json")
        XCTAssertTrue(try HiddenConversations.set("abc", hidden: true, in: file))
        XCTAssertFalse(try HiddenConversations.set("abc", hidden: true, in: file))
        XCTAssertEqual(HiddenConversations.load(from: file), ["abc"])
        XCTAssertTrue(try HiddenConversations.set("abc", hidden: false, in: file))
        XCTAssertEqual(HiddenConversations.load(from: file), [])
    }

    func testFirstNonMetaUserMessageIsFallbackTitle() throws {
        _ = try writeTranscript([
            #"{"type":"user","message":{"content":"<command-name>/model</command-name>"}}"#,
            #"{"type":"user","message":{"content":"실제 첫 질문"}}"#,
            #"{"type":"user","message":{"content":"두 번째 질문"}}"#,
        ], modifiedAt: Date())

        XCTAssertEqual(
            QuickConversationScanner.scan(directory: directory).first?.title,
            "실제 첫 질문"
        )
    }

    func testSameNormalizedTitleKeepsNewestResumeFile() throws {
        _ = try writeTranscript([
            #"{"type":"ai-title","aiTitle":"같은   대화"}"#,
        ], modifiedAt: Date(timeIntervalSince1970: 100))
        let resumed = try writeTranscript([
            #"{"type":"ai-title","aiTitle":"같은 대화"}"#,
        ], modifiedAt: Date(timeIntervalSince1970: 300))

        let result = QuickConversationScanner.scan(directory: directory)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].id, resumed.deletingPathExtension().lastPathComponent)
    }

    func testAssistantModelsDoNotAffectLegacyConversationMetadata() throws {
        _ = try writeTranscript([
            #"{"type":"user","message":{"content":"공부 대화"}}"#,
            #"{"type":"assistant","message":{"model":"claude-codex-gpt-5.6-sol","role":"assistant"}}"#,
            #"{"type":"assistant","message":{"model":"claude-gemini-gemini-3.7-flash-high","role":"assistant"}}"#,
        ], modifiedAt: Date())

        let conversation = try XCTUnwrap(
            QuickConversationScanner.scan(directory: directory).first
        )
        XCTAssertEqual(conversation.title, "공부 대화")
    }

    func testControlPagesRefreshOnAppendAndNeverWriteTheWindowIndex() throws {
        let file = try writeTranscript([#"{"type":"ai-title","aiTitle":"처음"}"#], modifiedAt: Date())
        let cache = directory.appendingPathComponent("window.plist")
        let reader = ControlConversationList(directory: directory, cacheURL: cache, store: {
            XCTFail("A Claude-only page must not open the native stores")
            return .local
        })
        for expected in ["처음", "변경"] {
            let ready = expectation(description: "read the latest complete title")
            reader.load(harness: .claude, limit: 30) { rows in
                XCTAssertEqual(rows.map(\.title), [expected])
                ready.fulfill()
            }
            wait(for: [ready], timeout: 5)
            if expected == "처음" {
                let handle = try FileHandle(forWritingTo: file)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(("\n" + #"{"type":"ai-title","aiTitle":"변경"}"# + "\n").utf8))
                try handle.close()
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    func testConcurrentControlListsKeepPerHarnessOrderAndLimits() throws {
        let store = try makeNativeStore()
        let id = UUID().uuidString.lowercased()
        try sql(store.codexDatabase, "INSERT INTO threads VALUES ('\(id)', '/tmp/fine', 'Codex', NULL, 200, 0, 'cli')")
        try sql(store.openCodeDatabase, "INSERT INTO session VALUES ('ses_MixedCase', '/tmp/fine', 'OpenCode', 300000, NULL, NULL)")
        _ = try writeTranscript([#"{"type":"ai-title","aiTitle":"Claude"}"#], modifiedAt: Date(timeIntervalSince1970: 100))
        let reader = ControlConversationList(directory: directory, workingDirectory: "/tmp/fine", cacheURL: nil) { store }
        let all = QuickConversationScanner.scan(directory: directory, sessionStore: store, workingDirectory: "/tmp/fine")
        XCTAssertEqual(all.count, 3)
        let choices: [QuickHarness?] = [nil, .claude, .codex, .opencode, .agy, .freehand]
        let ready = expectation(description: "one reply per request")
        ready.expectedFulfillmentCount = choices.count * 3
        for harness in choices {
            for limit in [0, 1, 200] {
                let expected = all.filter { harness == nil || $0.harness == harness }.prefix(limit).map(\.listID)
                reader.load(harness: harness, limit: limit) { rows in
                    XCTAssertEqual(rows.map(\.listID), expected)
                    ready.fulfill()
                }
            }
        }
        wait(for: [ready], timeout: 10)
    }

    func testRecentListMergesHarnessesByTimeAndKeepsEqualTitlesDistinct() throws {
        let store = try makeNativeStore()
        let codexID = UUID().uuidString.lowercased()
        try sql(store.codexDatabase, "INSERT INTO threads VALUES ('\(codexID)', '/tmp/fine', 'Same title', 'Codex summary', 200, 0, 'cli')")
        try sql(store.openCodeDatabase, "INSERT INTO session VALUES ('ses_MixedCase', '/tmp/fine', 'Same title', 300000, NULL, NULL)")
        let claude = try writeTranscript([#"{"type":"ai-title","aiTitle":"Same title"}"#], modifiedAt: Date(timeIntervalSince1970: 100))
        let result = QuickConversationScanner.scan(directory: directory, sessionStore: store, workingDirectory: "/tmp/fine")
        XCTAssertEqual(result.map(\.harness), [.opencode, .codex, .claude])
        XCTAssertEqual(result.map(\.title), ["Same title", "Codex summary", "Same title"])
        XCTAssertEqual(result.map(\.id), ["ses_MixedCase", codexID, claude.deletingPathExtension().lastPathComponent])
        XCTAssertEqual(result[0].modifiedAt.timeIntervalSince1970, 300)
        XCTAssertEqual(Set(result.map(\.listID)).count, 3)
    }

    /// Fine을 재시작하면 resume이 대화 파일에 cost-state 같은 기록을 덧붙여 수정 시각이 바뀐다.
    /// 최근 시각은 마지막으로 말을 주고받은 때여야 한다.
    func testResumeBookkeepingDoesNotMoveRecentTime() throws {
        let claude = try writeTranscript([
            #"{"type":"user","message":{"content":"첫 질문"},"uuid":"a","timestamp":"2026-10-20T01:00:00.000Z"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"{\"type\":\"user\",\"timestamp\":\"2030-01-01T00:00:00.000Z\"}"}]},"timestamp":"2026-10-20T02:30:00.000Z"}"#,
            #"{"type":"cost-state","sessionId":"x","totalCostUSD":0}"#,
            #"{"type":"bridge-session","sessionId":"x"}"#,
        ], modifiedAt: Date(timeIntervalSince1970: 1_900_000_000))
        let store = try makeNativeStore()
        try sql(store.codexDatabase, """
            ALTER TABLE threads ADD COLUMN recency_at INTEGER NOT NULL DEFAULT 0;
            INSERT INTO threads VALUES ('\(UUID().uuidString)', '/tmp/fine', 'Resumed', '', 1900000000, 0, 'vscode', 1800000000);
            INSERT INTO threads VALUES ('\(UUID().uuidString)', '/tmp/fine', 'Never active', '', 1600000000, 0, 'cli', 0);
            """)
        let result = QuickConversationScanner.scan(directory: directory, sessionStore: store, workingDirectory: "/tmp/fine")
        XCTAssertEqual(result.map(\.title), ["Resumed", "첫 질문", "Never active"])
        XCTAssertEqual(result[0].modifiedAt.timeIntervalSince1970, 1_800_000_000)
        XCTAssertEqual(result[1].id, claude.deletingPathExtension().lastPathComponent)
        XCTAssertEqual(result[1].modifiedAt, ISO8601DateFormatter().date(from: "2026-10-20T02:30:00Z"))
        XCTAssertEqual(result[2].modifiedAt.timeIntervalSince1970, 1_600_000_000)
    }

    func testRecentListExcludesOtherProjectsArchivedSubagentsAndMalformedIDs() throws {
        let store = try makeNativeStore()
        for (cwd, archived, source) in [("/tmp/other", 0, "cli"), ("/tmp/fine", 1, "vscode"), ("/tmp/fine", 0, "exec"), ("/tmp/fine", 0, "subagent")] {
            try sql(store.codexDatabase, "INSERT INTO threads VALUES ('\(UUID().uuidString)', '\(cwd)', 'Title', '', 200, \(archived), '\(source)')")
        }
        try sql(store.codexDatabase, "INSERT INTO threads VALUES ('not-a-session', '/tmp/fine', 'Invalid', '', 200, 0, 'cli')")
        try sql(store.openCodeDatabase, """
            INSERT INTO session VALUES ('ses_other', '/tmp/other', 'Other', 200000, NULL, NULL);
            INSERT INTO session VALUES ('ses_child', '/tmp/fine', 'Child', 200000, 'ses_parent', NULL);
            INSERT INTO session VALUES ('ses_archived', '/tmp/fine', 'Archived', 200000, NULL, 300000);
            INSERT INTO session VALUES ('ses_empty', '/tmp/fine', 'New session - today', 200000, NULL, NULL);
            """)
        XCTAssertTrue(store.recentConversations(workingDirectory: "/tmp/fine").isEmpty)
    }

    func testMissingClaudeDirectoryDoesNotHideNativeConversationsAndOlderCodexSchemaWorks() throws {
        let store = try makeNativeStore()
        let codexID = UUID().uuidString
        try sql(store.codexDatabase, "ALTER TABLE threads DROP COLUMN name; INSERT INTO threads VALUES ('\(codexID)', '/tmp/fine', 'Older Codex', 10, 0, 'cli')")
        let result = QuickConversationScanner.scan(directory: directory.appendingPathComponent("missing"), sessionStore: store, workingDirectory: "/tmp/fine")
        XCTAssertEqual(result.map(\.title), ["Older Codex"])
        XCTAssertEqual(result.first?.harness, .codex)
    }

    func testLocalRecentSourcesWhenExplicitlyRequested() throws {
        guard ProcessInfo.processInfo.environment["FINE_RECENTS_LIVE"] == "1" else {
            throw XCTSkip("Set FINE_RECENTS_LIVE=1 for a read-only local integration check")
        }
        let rows = QuickConversationScanner.scan(
            directory: QuickConversationScanner.defaultTranscriptsDirectory(), sessionStore: .local
        )
        for harness in QuickHarness.allCases {
            let count = rows.filter { $0.harness == harness }.count
            print("Local recent source \(harness.rawValue): \(count) conversations")
            XCTAssertGreaterThan(count, 0, "Expected installed \(harness.title) conversations")
        }
    }

    func testNativePageFillsPastPlaceholderTitlesAndRespectsPerHarnessLimit() throws {
        let store = try makeNativeStore()
        for i in 0..<8 {
            let title = i > 3 ? "New session - today" : "Saved \(i)"
            try sql(store.openCodeDatabase, "INSERT INTO session VALUES ('ses_\(i)', '/tmp/fine', '\(title)', \(i * 1000), NULL, NULL)")
            try sql(store.codexDatabase, "INSERT INTO threads VALUES ('\(UUID().uuidString)', '/tmp/fine', '\(i > 3 ? "" : title)', '', \(i), 0, 'cli')")
        }
        let rows = store.recentConversations(workingDirectory: "/tmp/fine", limit: 2)
        XCTAssertEqual(rows.filter { $0.harness == .codex }.map(\.title), ["Saved 3", "Saved 2"])
        XCTAssertEqual(rows.filter { $0.harness == .opencode }.map(\.title), ["Saved 3", "Saved 2"])
    }

    func testFreehandListReusesOnlyCurrentTitlesAndAlwaysChecksTheJournal() throws {
        let id = "20261229-010203-abcdef"
        let folder = directory.appendingPathComponent(id)
        let meta = folder.appendingPathComponent("session.json")
        let log = folder.appendingPathComponent("log/journal.jsonl")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let second = first.addingTimeInterval(60)
        func publish(_ title: String, cwd: String = "/a", interactive: Bool = true, atomic: Bool = true) throws {
            let value: [String: Any] = ["id": id, "cwd": cwd, "interactive": interactive, "title": title]
            try JSONSerialization.data(withJSONObject: value).write(to: meta, options: atomic ? .atomic : [])
            try FileManager.default.setAttributes([.modificationDate: first], ofItemAtPath: meta.path)
        }
        func page(_ cwd: String = "/a") -> [QuickConversation] {
            Freehand.recent(in: directory, cwd: cwd, limit: 1)
        }
        try publish("first")
        XCTAssertTrue(page().isEmpty)
        try Data().write(to: log)
        try FileManager.default.setAttributes([.modificationDate: first], ofItemAtPath: log.path)
        XCTAssertEqual(page().first?.title, "first")
        XCTAssertEqual(page().first?.modifiedAt, first)
        try FileManager.default.setAttributes([.modificationDate: second], ofItemAtPath: log.path)
        XCTAssertEqual(page().first?.modifiedAt, second)
        try publish("fresh")  // same size and mtime, different file
        XCTAssertEqual(page().first?.title, "fresh")
        try publish("again", atomic: false)
        XCTAssertEqual(page().first?.title, "again")
        try publish("again", cwd: "/b")
        XCTAssertTrue(page().isEmpty)
        XCTAssertEqual(page("/b").first?.title, "again")
        try publish("again", interactive: false)
        XCTAssertTrue(page().isEmpty)
        try publish("first")
        // Compare both paths using the same directory URL. Enumeration may expand /var to /private/var.
        let dirs = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let listedFolder = try XCTUnwrap(dirs.first { $0.lastPathComponent == id })
        XCTAssertEqual(page(), [try XCTUnwrap(Freehand.conversation(listedFolder, cwd: "/a"))])
        try Data("{".utf8).write(to: meta)
        XCTAssertTrue(page().isEmpty)
        try publish("fixed")
        XCTAssertEqual(page().first?.title, "fixed")
        try FileManager.default.removeItem(at: log)
        XCTAssertTrue(page().isEmpty)
        try FileManager.default.removeItem(at: meta)
        try Data().write(to: log)
        XCTAssertTrue(page().isEmpty)
    }

    func testCodexPagePreservesFilteringThroughSchemaFallback() throws {
        let store = try makeNativeStore()
        let ids = (0..<5).map { _ in UUID().uuidString.lowercased() }
        for i in 0..<5 {
            let title = i == 3 ? "" : "title \(i)"
            try sql(store.codexDatabase, "INSERT INTO threads VALUES ('\(ids[i])', '/a', '\(title)', '', \(i), 0, 'vscode')")
        }
        let hidden: Set<String> = ["codex:" + ids[4].uppercased()]
        func page(_ limit: Int, match: String? = nil) -> [String] {
            store.recentConversations(workingDirectory: "/a", limit: limit, matchingID: match,
                                      hidden: hidden, harness: .codex).map(\.id)
        }
        XCTAssertEqual(page(2), [ids[2], ids[1]])
        XCTAssertEqual(page(1, match: ids[0].uppercased()), [ids[0]])
        XCTAssertTrue(page(1, match: ids[4]).isEmpty)
        XCTAssertTrue(page(0).isEmpty)
        try sql(store.codexDatabase, "ALTER TABLE threads ADD COLUMN recency_at INTEGER")
        try sql(store.codexDatabase, "UPDATE threads SET recency_at = 10 WHERE id = '\(ids[0])'")
        XCTAssertEqual(page(2), [ids[0], ids[2]])
    }

    private func makeNativeStore() throws -> HarnessSessionStore {
        let store = HarnessSessionStore(codexDatabase: directory.appendingPathComponent("codex.sqlite"), openCodeDatabase: directory.appendingPathComponent("opencode.db"))
        try sql(store.codexDatabase, "CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, name TEXT, updated_at INTEGER, archived INTEGER, source TEXT)")
        try sql(store.openCodeDatabase, "CREATE TABLE session (id TEXT, directory TEXT, title TEXT, time_updated INTEGER, parent_id TEXT, time_archived INTEGER)")
        return store
    }

    private func sql(_ url: URL, _ query: String) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, query, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }

    private func writeTranscript(_ lines: [String], modifiedAt: Date) throws -> URL {
        let url = directory.appendingPathComponent("\(UUID().uuidString).jsonl")
        try (lines.joined(separator: "\n") + "\n").write(
            to: url,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.setAttributes(
            [.modificationDate: modifiedAt],
            ofItemAtPath: url.path
        )
        return url
    }
}
