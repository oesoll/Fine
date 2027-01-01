import Foundation
import SQLite3

struct HarnessSessionMetadata: Equatable {
    let id: String
    let title: String?
    var freehandBinding: Freehand.Binding?
}

/// Read harness metadata and, for explicit transcript requests, conversation text.
/// SQLite connections are short-lived and read-only, with a bounded busy wait.
struct HarnessSessionStore {
    let codexDatabase: URL
    var codexSessionsDirectory: URL {
        codexDatabase.deletingLastPathComponent().appendingPathComponent("sessions", isDirectory: true)
    }
    let openCodeDatabase: URL
    /// Antigravity CLI의 대화 요약 DB(제목·작업 폴더·시각). 본문은 대화마다 따로 있는 protobuf라 읽지 않는다.
    var agyDatabase: URL = FinePaths.home
        .appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db")

    var freehandSessions: URL = Freehand.sessions

    static var local: Self {
        let home = FinePaths.home
        let environment = ProcessInfo.processInfo.environment
        let codexHome = FinePaths.codexHome(environment: environment)
        let databases = (try? FileManager.default.contentsOfDirectory(
            at: codexHome, includingPropertiesForKeys: nil
        )) ?? []
        let codexDatabase = databases.filter {
            $0.lastPathComponent.hasPrefix("state_") && $0.pathExtension == "sqlite"
        }.max {
            $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending
        } ?? codexHome.appendingPathComponent("state_5.sqlite")
        let dataHome = environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".local/share")
        return Self(
            codexDatabase: codexDatabase,
            openCodeDatabase: dataHome.appendingPathComponent("opencode/opencode.db")
        )
    }

    func metadata(harness: QuickHarness, sessionID: String) -> HarnessSessionMetadata? {
        if harness == .freehand {
            guard QuickSessionIdentifier.isValid(sessionID, for: harness) else { return nil }
            let directory = freehandSessions.appendingPathComponent(sessionID)
            let row = Freehand.conversation(directory)
            let binding = Freehand.Binding.read(in: directory)
            guard row != nil || binding != nil else { return nil }
            return HarnessSessionMetadata(id: sessionID, title: row?.aiTitle, freehandBinding: binding)
        }
        guard harness != .claude else { return nil }
        if harness == .agy {
            guard let row = read(agyDatabase, query: """
                SELECT conversation_id AS id, title FROM conversation_summaries WHERE conversation_id = ?
                """, arguments: [sessionID])?.first, let id = row["id"] else { return nil }
            return HarnessSessionMetadata(id: id, title: Self.displayTitle(row["title"]))
        }
        let database = harness == .codex ? codexDatabase : openCodeDatabase
        let query = harness == .codex
            ? "SELECT id, COALESCE(NULLIF(trim(name), ''), title) AS title FROM threads WHERE id = ?"
            : "SELECT id, title FROM session WHERE id = ?"
        // Older Codex databases predate `name`. Their title remains a useful fallback.
        let rows = read(database, query: query, arguments: [sessionID])
            ?? (harness == .codex
                ? read(database, query: "SELECT id, title FROM threads WHERE id = ?", arguments: [sessionID])
                : nil)
        guard let row = rows?.first, let id = row["id"] else { return nil }
        return HarnessSessionMetadata(id: id, title: Self.displayTitle(row["title"]))
    }

    func newSessionID(
        harness: QuickHarness, createdAfter: Date, workingDirectory: String,
        initialPrompt: String?
    ) -> String? {
        guard harness != .claude else { return nil }
        // agy는 시각으로 짐작하지 않는다 — 탭의 프로세스가 연 대화 파일로 찾는다(AgySessionResolver).
        if harness == .agy || harness == .freehand { return nil }
        let query: String
        var arguments: [String]
        if harness == .codex {
            query = """
                SELECT id FROM threads
                WHERE cwd = ? AND created_at >= ? AND archived = 0 AND source = 'cli'
                """ + (initialPrompt == nil ? "" : " AND first_user_message = ?") + " LIMIT 2"
            arguments = [workingDirectory, String(Int(createdAfter.timeIntervalSince1970))]
            if let initialPrompt { arguments.append(initialPrompt) }
        } else {
            query = """
                SELECT id FROM session
                WHERE directory = ? AND time_created >= ? AND parent_id IS NULL
                AND time_archived IS NULL LIMIT 2
                """
            arguments = [workingDirectory, String(Int(createdAfter.timeIntervalSince1970 * 1_000))]
        }
        let database = harness == .codex ? codexDatabase : openCodeDatabase
        guard let rows = read(database, query: query, arguments: arguments), rows.count == 1 else {
            // Never attach an arbitrary "latest" thread when simultaneous launches
            // are ambiguous. Keep the fallback label instead of resuming another chat.
            return nil
        }
        return rows[0]["id"]
    }

    // Fine's sm/peer Codex sessions are recorded as vscode by the app server.
    private static let codexConversationFilter =
        "FROM threads WHERE cwd = ? AND archived = 0 AND source IN ('cli', 'vscode') "

    func recentConversations(workingDirectory: String, limit: Int = 200, matchingID: String? = nil,
                             hidden: Set<String> = HiddenConversations.load(), harness: QuickHarness? = nil) -> [QuickConversation] {
        guard limit > 0 else { return [] }
        let excluded = ConversationKeys(hidden)
        func page(_ source: QuickHarness, database: URL, queries: [String],
                  arguments: [String]) -> [QuickConversation] {
            guard harness == nil || harness == source else { return [] }
            // Try older schemas only after a failed query. A successful empty page is final.
            // A lazy compactMap(...).first can open and run the winning query twice.
            for query in queries {
                if let rows = read(database, query: query, arguments: arguments, maximumRows: limit,
                                   transform: { row -> QuickConversation? in
                    guard let item = Self.conversation(row, harness: source),
                          !excluded.contains(item.id, in: source) else { return nil }
                    return item
                }) { return rows }
            }
            return []
        }
        // Apply explicit IDs before pagination, retaining every workspace and visibility filter.
        let ids = matchingID.map { [$0] } ?? []
        let filter = Self.codexConversationFilter + (matchingID == nil ? "" : "AND id = ? COLLATE NOCASE ")
        // Stop the read-only cursor after enough *displayable* rows. Blank or
        // placeholder titles must not hide valid older conversations behind a page.
        // updated_at은 resume만 해도 그 시각으로 바뀐다 — Fine을 재시작하면 열린 대화가 전부
        // "방금"이 됐다(2026-10-27). recency_at은 실제로 말을 주고받은 시각이다. 없는 옛 DB는 아래로.
        let named = "SELECT id, COALESCE(NULLIF(trim(name), ''), title) AS title, "
        let recency = "CASE WHEN recency_at > 0 THEN recency_at ELSE updated_at END AS updated "
        let queries: [String] = [
            named + recency + filter + "ORDER BY updated DESC, id DESC",
            named + "updated_at AS updated " + filter + "ORDER BY updated_at DESC, id DESC",
            "SELECT id, title, updated_at AS updated " + filter + "ORDER BY updated_at DESC, id DESC",
        ]
        let codex = page(.codex, database: codexDatabase, queries: queries, arguments: [workingDirectory] + ids)
        let openCode = page(.opencode, database: openCodeDatabase, queries: ["""
            SELECT id, title, time_updated AS updated FROM session
            WHERE directory = ? AND parent_id IS NULL AND time_archived IS NULL
            \(matchingID == nil ? "" : "AND id = ? COLLATE BINARY")
            ORDER BY time_updated DESC, id DESC
            """], arguments: [workingDirectory] + ids)
        let agy = page(.agy, database: agyDatabase, queries: ["""
            SELECT conversation_id AS id, title,
                   CAST(strftime('%s', last_modified_time) AS REAL) AS updated
            FROM conversation_summaries
            WHERE instr(workspace_uris, ?) > 0 AND parent_conversation_id = '' AND killed = 0
            \(matchingID == nil ? "" : "AND conversation_id = ? COLLATE NOCASE")
            ORDER BY last_modified_time DESC
            """], arguments: [Self.agyWorkspace(workingDirectory)] + ids)
        let journals: [QuickConversation]
        if let harness, harness != .freehand {
            journals = []
        } else if let matchingID {
            journals = QuickSessionIdentifier.isValid(matchingID, for: .freehand) && !excluded.contains(matchingID, in: .freehand)
                ? [Freehand.conversation(freehandSessions.appendingPathComponent(matchingID),
                                         cwd: workingDirectory)].compactMap { $0 } : []
        } else {
            journals = Array(Freehand.recent(in: freehandSessions, cwd: workingDirectory, limit: .max)
                .lazy.filter { !excluded.contains($0.id, in: .freehand) }.prefix(limit))
        }
        return codex + openCode + agy + journals
    }

    /// 이 가운데 부모 대화가 있는 것(Orchestrator의 하위 에이전트).
    func agyChildConversations(among ids: Set<String>) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let rows = read(agyDatabase, query: """
            SELECT lower(conversation_id) AS id FROM conversation_summaries
            WHERE lower(conversation_id) IN (\(marks)) AND parent_conversation_id != ''
            """, arguments: Array(ids)) ?? []
        return Set(rows.compactMap { $0["id"] })
    }

    /// workspace_uris는 '["file:///Users/…/cld"]' 같은 JSON 배열이다. 따옴표까지 붙여
    /// 하위 폴더(…/cld/x)가 같은 폴더로 잡히지 않게 한다.
    static func agyWorkspace(_ workingDirectory: String) -> String {
        "\"file://\(workingDirectory)\""
    }

    private static func conversation(_ row: [String: String], harness: QuickHarness) -> QuickConversation? {
        guard let id = row["id"], QuickSessionIdentifier.isValid(id, for: harness),
              let title = displayTitle(row["title"]),
              let updated = row["updated"].flatMap(Double.init), updated.isFinite else { return nil }
        return QuickConversation(
            id: id, title: title, aiTitle: title,
            modifiedAt: Date(timeIntervalSince1970: harness == .opencode ? updated / 1_000 : updated),
            transcriptURL: nil, harness: harness
        )
    }

    func resolvingLatest(_ launch: QuickLaunch, harness: QuickHarness, workingDirectory: String) -> QuickLaunch {
        guard case .resumeLatest = launch, harness != .claude, harness != .freehand else { return launch }
        let rows: [[String: String]]?
        if harness == .agy {
            rows = read(agyDatabase, query: """
                SELECT conversation_id AS id FROM conversation_summaries
                WHERE instr(workspace_uris, ?) > 0 AND parent_conversation_id = '' AND killed = 0
                ORDER BY last_modified_time DESC LIMIT 1
                """, arguments: [Self.agyWorkspace(workingDirectory)])
        } else if harness == .codex {
            let base = "SELECT id " + Self.codexConversationFilter
            rows = read(codexDatabase, query: base + "ORDER BY recency_at_ms DESC, id DESC LIMIT 1", arguments: [workingDirectory])
                ?? read(codexDatabase, query: base + "ORDER BY updated_at DESC, id DESC LIMIT 1", arguments: [workingDirectory])
        } else {
            rows = read(openCodeDatabase, query: """
                SELECT id FROM session WHERE directory = ? AND parent_id IS NULL
                AND time_archived IS NULL ORDER BY time_updated DESC, id DESC LIMIT 1
                """, arguments: [workingDirectory])
        }
        guard let id = rows?.first?["id"] else { return launch }
        return .resume(sessionId: id)
    }

    /// 사용자 열이 없던 구버전에서는 워크스페이스만 확인할 수 있다.
    func codexCreator(sessionID: String) -> FineCodexAccount.Owner? {
        let arguments = [sessionID.lowercased()]
        let rows = read(codexDatabase, query: """
            SELECT creator_account_id AS account, NULLIF(creator_user_id, '') AS user FROM threads WHERE id = ?
            """, arguments: arguments) ?? read(codexDatabase,
                query: "SELECT creator_account_id AS account FROM threads WHERE id = ?", arguments: arguments)
        guard let row = rows?.first, let workspace = row["account"], !workspace.isEmpty else { return nil }
        return .init(workspace: workspace, user: row["user"])
    }

    static func displayTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let value = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !value.isEmpty, !value.hasPrefix("New session - ") else { return nil }
        return String(value.prefix(120))
    }

    /// OpenCode 대화 본문. message.data의 role과 part.data의 text 파트를 시간순으로 합친다.
    /// `fine transcript`용 — 로컬 스토어를 읽기 전용으로 여는 기존 규칙을 그대로 따른다.
    func openCodeMessages(sessionID: String, limit: Int) -> [HarnessTranscript.Message] {
        let limit = min(500, max(0, limit))
        guard limit > 0 else { return [] }
        let rows = read(openCodeDatabase, query: """
            SELECT m.id AS message_id, m.data AS message, p.data AS part, m.time_created AS created
            FROM part p JOIN message m ON m.id = p.message_id
            WHERE m.id IN (
                SELECT m2.id FROM message m2
                WHERE m2.session_id = ? AND json_extract(m2.data, '$.role') IN ('user', 'assistant')
                AND EXISTS (SELECT 1 FROM part p2 WHERE p2.message_id = m2.id AND json_extract(p2.data, '$.type') = 'text')
                ORDER BY m2.time_created DESC LIMIT ?
            ) AND json_extract(p.data, '$.type') = 'text'
            ORDER BY m.time_created DESC, p.time_created ASC
            """, arguments: [sessionID, String(limit)]) ?? []
        var order: [String] = []
        var messages: [String: HarnessTranscript.Message] = [:]
        for row in rows {
            guard let id = row["message_id"],
                  let message = row["message"].flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) as? [String: Any],
                  let part = row["part"].flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) as? [String: Any],
                  let text = part["text"] as? String,
                  let role = message["role"] as? String,
                  let created = row["created"].flatMap(Double.init) else { continue }
            let previous = messages[id]
            if previous == nil { order.append(id) }
            messages[id] = .init(role: role, text: previous.map { $0.text + "\n" + text } ?? text,
                                 timestamp: Date(timeIntervalSince1970: created / 1_000))
        }
        return order.reversed().compactMap { messages[$0] }
    }

    private func read(_ url: URL, query: String, arguments: [String]) -> [[String: String]]? {
        read(url, query: query, arguments: arguments, maximumRows: .max, transform: { $0 })
    }

    private func read<Row>(_ url: URL, query: String, arguments: [String], maximumRows: Int,
                           transform: ([String: String]) -> Row?) -> [Row]? {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            if let database { sqlite3_close(database) }
            return nil
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 100)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        for (index, argument) in arguments.enumerated() {
            let result = argument.withCString {
                sqlite3_bind_text(statement, Int32(index + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            guard result == SQLITE_OK else { return nil }
        }
        var rows: [Row] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                var row: [String: String] = [:]
                for column in 0..<sqlite3_column_count(statement) {
                    if let name = sqlite3_column_name(statement, column),
                       let value = sqlite3_column_text(statement, column) {
                        row[String(cString: name)] = String(cString: value)
                    }
                }
                if let item = transform(row) { rows.append(item) }
                if rows.count >= max(1, maximumRows) { return rows }
            case SQLITE_DONE: return rows
            default: return nil
            }
        }
    }
}
