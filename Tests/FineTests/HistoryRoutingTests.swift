import XCTest
import SQLite3
@testable import Fine

final class HistoryRoutingTests: XCTestCase {
    let id = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"

    private func row(_ harness: QuickHarness, id: String) -> SessionFinder.Candidate {
        let conversation = QuickConversation(id: id, title: "same title", aiTitle: nil, modifiedAt: Date(),
                                             transcriptURL: nil, harness: harness)
        return SessionFinder.Candidate(conversation: conversation)
    }

    func testExplicitIDSkipsClaudeAndNeverPicksAnotherHarness() {
        let codex = row(.codex, id: id)
        let other = row(.claude, id: id)
        let done = expectation(description: "answered")
        SessionFinder.ask(query: "codex:\(id.uppercased())", candidates: [other, codex],
                          executable: "/missing/claude") { outcome in
            guard case .found(let answer, _) = outcome else { return XCTFail("not an exact match") }
            XCTAssertEqual(answer, codex)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        guard case .notFound = SessionFinder.localOutcome(query: id, candidates: [codex,other]) else {
            return XCTFail("Ambiguous UUID")
        }
        guard case .notFound = SessionFinder.localOutcome(query: UUID().uuidString, candidates: [codex]) else {
            return XCTFail("Unknown UUID")
        }
        XCTAssertNil(SessionFinder.localOutcome(query: "same title", candidates: [other, codex]))
        XCTAssertNil(SessionFinder.localOutcome(query: "help \(id)", candidates: [codex]))
    }

    func testNFDSearchExposesTheCorrection() {
        let text = "방콕 영수증 재확인".decomposedStringWithCanonicalMapping
        let digest = SessionFinder.digest([.init(role: "user", text: text, timestamp: nil)])
        XCTAssertEqual(SessionFinder.passages(in: digest.corpus, terms: ["영수증"], limit: 1).count, 1)
        XCTAssertEqual(SessionFinder.keywords(in: text).map { Data($0.utf8) },
                       ["방콕", "영수증", "재확인"].map { Data($0.utf8) })
    }

    func testOnlyAnIntegerInTheListMayOpenATab() throws {
        let candidates = [row(.claude, id: id)]
        for raw: Any in [true, false, 1.9, NSNull(), -10, Int.min, UInt64.max, 0, 2, "1"] {
            let data = try JSONSerialization.data(withJSONObject: ["structured_output": ["pick": raw]])
            guard case .notFound = SessionFinder.parse(data, candidates: candidates) else {
                return XCTFail("unsafe pick \(raw)")
            }
        }
    }

    private func gather(_ query: String, in directory: URL, store: HarnessSessionStore,
                        limit: Int = 10) -> [SessionFinder.Candidate] {
        var rows: [SessionFinder.Candidate] = []
        let ready = expectation(description: "gather \(query)")
        SessionFinder.gather(query: query, openSessionIDs: ["codex:\(id.uppercased())"], limit: limit,
                             directory: directory, store: store, workingDirectory: "/fixture") {
            rows = $0
            ready.fulfill()
        }
        wait(for: [ready], timeout: 4)
        return rows
    }

    func testNativeIDPrecedesRecencyAndTitleCutsButKeepsWorkspaceAndArchiveScope() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = dir.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HarnessSessionStore(codexDatabase: dir.appendingPathComponent("state.sqlite"),
                                        openCodeDatabase: dir.appendingPathComponent("missing"),
                                        agyDatabase: dir.appendingPathComponent("missing"),
                                        freehandSessions: dir.appendingPathComponent("missing"))
        let archived = UUID().uuidString
        let foreign = UUID().uuidString
        let newer = UUID().uuidString
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(store.codexDatabase.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
          CREATE TABLE threads(id TEXT, cwd TEXT, title TEXT, updated_at INTEGER, archived INTEGER, source TEXT);
          INSERT INTO threads VALUES ('\(id)', '/fixture', 'same title', 10, 0, 'cli'),
            ('\(newer)', '/fixture', 'same title', 99, 0, 'cli'),
            ('\(archived)', '/fixture', 'private', 30, 1, 'cli'),
            ('\(foreign)', '/other', 'private', 40, 0, 'cli');
          """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let visible = store.recentConversations(workingDirectory: "/fixture", limit: 1,
                                                hidden: ["codex:" + newer.lowercased()])
        XCTAssertEqual(visible.map(\.id), [id])
        for sid in [id, UUID().uuidString] {
            let file = dir.appendingPathComponent("\(sid).jsonl")
            try Data(#"{"type":"user","message":{"content":"same title"}}"#.utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: sid == id ? 1 : 2)],
                                                  ofItemAtPath: file.path)
        }
        let rows = gather(id.uppercased(), in: dir, store: store, limit: 1)
        XCTAssertEqual(Set(rows.map(\.conversation.harness)), [.claude, .codex])
        XCTAssertTrue(rows.allSatisfy { $0.prompts.isEmpty && $0.passages.isEmpty })
        XCTAssertEqual(rows.filter(\.isOpen).map(\.conversation.harness), [.codex])
        let merged = rows.map(\.conversation)
        XCTAssertTrue(QuickConversationScanner.merged(merged, [], hidden: [id.uppercased()]).isEmpty)
        let only = QuickConversationScanner.merged(merged, [], hidden: ["codex:" + id.uppercased()])
        XCTAssertEqual(only.map(\.harness), [.claude])
        XCTAssertFalse(ConversationKeys(["opencode:ses_UPPER"]).contains("ses_upper", in: .opencode))
        let hiddenFile = dir.appendingPathComponent("hidden.json")
        XCTAssertTrue(try HiddenConversations.set("codex:" + id.uppercased(), hidden: true, in: hiddenFile))
        XCTAssertTrue(try HiddenConversations.set("codex:" + id, hidden: false, in: hiddenFile))
        guard case .notFound = SessionFinder.localOutcome(query: id, candidates: rows) else {
            return XCTFail("a collision is still ambiguous when only one ID fits the page")
        }
        for (input, expected) in [("claude: \(id)", QuickHarness.claude), ("codex:\(id)", .codex)] {
            let candidates = gather(input, in: dir, store: store, limit: 1)
            guard case .found(let selected, _) = SessionFinder.localOutcome(query: input, candidates: candidates)
            else { return XCTFail(input) }
            XCTAssertEqual(selected.conversation.harness, expected)
        }
        for input in ["codex:\(foreign)", "codex:\(archived)", "codex:ses_X"] {
            let candidates = gather(input, in: dir, store: store)
            guard case .notFound = SessionFinder.localOutcome(query: input, candidates: candidates)
            else { return XCTFail(input) }
        }

        // The file changes twice while the database's recency clock is frozen.
        let file = sessions.appendingPathComponent("rollout-old-\(id).jsonl")
        for text in ["first", "other", "third"] {
            let body = #"{"type":"event_msg","payload":{"type":"user_message","message":"\#(text)"}}"#
            try Data(body.utf8).write(to: file, options: text == "other" ? .atomic : [])
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 42)],
                                                  ofItemAtPath: file.path)
            let latest = gather("title", in: dir, store: store).first { $0.conversation.listID == "codex:\(id)" }
            XCTAssertEqual(latest?.prompts, [text])
        }

        // A stale opening title can match even when the final correction is unreadable.
        let interrupted = #"{"type":"event_msg","payload":{"type":"user_message","message":"STOP""#
        try Data(interrupted.utf8).write(to: file, options: .atomic)
        XCTAssertFalse(gather("same title", in: dir, store: store).contains { $0.conversation.listID == "codex:\(id)" })
        XCTAssertEqual(gather("codex:\(id)", in: dir, store: store).first?.conversation.id, id)
    }

    func testJournalIsReadByFreehandAndRewoundPromptsStayOutOfSearch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session = "20261228-130001-abc999"
        let folder = dir.appendingPathComponent(session)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("log"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = dir.appendingPathComponent("missing")
        let store = HarnessSessionStore(codexDatabase: missing, openCodeDatabase: missing, agyDatabase: missing,
                                        freehandSessions: dir)
        let meta = #"{"interactive":true,"cwd":"/fixture","id":"\#(session)","title":"notes"}"#
        try Data(meta.utf8).write(to: folder.appendingPathComponent("session.json"))
        let journal = """
          {"kind":"user","text":"first"}
          {"kind":"user","text":"removed"}
          {"kind":"rewind","users":1}
          {"kind":"user","text":"<context>secret</context>correction"}
          {"kind":"assistant","text":"only two"}
          """
        try Data(journal.utf8).write(to: folder.appendingPathComponent("log/journal.jsonl"))
        let result = try XCTUnwrap(gather("only", in: dir, store: store).first)
        XCTAssertEqual(result.prompts, ["first", "correction"])
        XCTAssertTrue(result.passages.joined().contains("only two"))
        XCTAssertFalse(result.passages.joined().contains("secret"))
        XCTAssertFalse(result.passages.joined().contains("removed"))
        let byID = gather("freehand:\(session)", in: dir, store: store)
        XCTAssertEqual(byID.first?.conversation.harness, .freehand)
        XCTAssertEqual(byID.first?.prompts, [])
    }
}
