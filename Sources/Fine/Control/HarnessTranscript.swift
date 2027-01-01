import Foundation

/// `fine transcript`: 탭이 붙어 있는 대화의 본문을 하네스별 저장소에서 구조화해 읽는다.
/// 화면 캡처(`fine read`)와 달리 잘리거나 겹쳐 그려진 TUI가 아니라 실제 메시지를 돌려준다 —
/// Fine이 탭의 session id를 알기 때문에 가능한, tmux에는 없는 경로다.
enum HarnessTranscript {
    struct Message: Equatable {
        let role: String        // user | assistant
        let text: String
        let timestamp: Date?

        var json: [String: Any] {
            ["role": role, "text": text, "timestamp": timestamp.map { ISO8601DateFormatter().string(from: $0) } ?? ""]
        }
    }

    static func messages(harness: QuickHarness, sessionID: String, limit: Int,
                         claudeDirectory: URL = QuickConversationScanner.defaultTranscriptsDirectory(),
                         codexSessionsDirectory: URL? = nil,
                         store: HarnessSessionStore = .local) -> [Message]? {
        let limit = min(500, max(0, limit))
        guard limit > 0 else { return [] }
        switch harness {
        case .claude:
            let file = claudeDirectory.appendingPathComponent("\(sessionID).jsonl")
            return recentMessages(in: file, limit: limit, using: claudeMessage)
        case .codex:
            let root = codexSessionsDirectory ?? store.codexSessionsDirectory
            let index = CodexHistory.index(in: root, ids: [sessionID])
            return index[sessionID.lowercased()]?.messages(limit: limit)
        case .opencode:
            return store.openCodeMessages(sessionID: sessionID, limit: limit)
        case .omp:
            guard let session = OmpSessionResolver.session(id: sessionID) else { return nil }
            return recentMessages(in: session.url, limit: limit, using: ompMessage)
        case .freehand:
            guard QuickSessionIdentifier.isValid(sessionID, for: harness),
                  let data = try? Data(contentsOf: store.freehandSessions.appendingPathComponent(sessionID)
                    .appendingPathComponent("log/journal.jsonl"), options: .mappedIfSafe) else { return nil }
            return Freehand.messages(data, limit: limit)
        case .agy:
            // 대화 본문은 conversations/<id>.db 안의 protobuf다. 형식을 확인하기 전에는
            // 추측해서 엉뚱한 본문을 보이느니 "없음"으로 둔다. 화면은 `fine read`로 읽는다.
            return nil
        }
    }

    static func parseOmp(_ data: Data) -> [Message] { parse(data, using: ompMessage) }
    static func parseClaude(_ data: Data) -> [Message] { parse(data, using: claudeMessage) }
    static func parseCodex(_ data: Data) -> [Message] { parse(data, using: codexMessage) }

    /// omp의 한 줄은 `{type, message: {role, content: [...]}}`이다.
    /// `thinking` 블록은 화면에 내보내지 않는다 — 대화가 아니라 과정이다.
    private static func ompMessage(_ obj: [String: Any]) -> Message? {
        guard obj["type"] as? String == "message",
              let message = obj["message"] as? [String: Any],
              let role = message["role"] as? String,
              role == "user" || role == "assistant",
              let blocks = message["content"] as? [[String: Any]] else { return nil }
        let text = blocks
            .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return Message(
            role: role, text: text,
            timestamp: OmpSessionResolver.date(obj["timestamp"])
                ?? OmpSessionResolver.date(message["timestamp"])
        )
    }

    /// Claude transcript: type user/assistant, message.content는 문자열 또는 블록 배열.
    /// 도구 결과·명령 메타(<command-…>)·인터럽트 마커는 대화가 아니므로 뺀다.
    private static func claudeMessage(_ obj: [String: Any]) -> Message? {
        guard let type = obj["type"] as? String, type == "user" || type == "assistant",
              let message = obj["message"] as? [String: Any] else { return nil }
        let text: String
        if let content = message["content"] as? String {
            text = content
        } else if let blocks = message["content"] as? [[String: Any]] {
            text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        } else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("<"), !trimmed.hasPrefix("[Request interrupted") else { return nil }
        return Message(role: type, text: trimmed, timestamp: (obj["timestamp"] as? String).flatMap(parseDate))
    }

    /// 모델 입력·출력(response_item)은 대화 외 문맥과 같은 발화의 사본을 포함한다.
    /// 화면용 event_msg만 읽고, 시작과 완료가 모두 기록되는 항목은 완료 시 한 번만 센다.
    static func codexMessage(_ obj: [String: Any]) -> Message? {
        guard obj["type"] as? String == "event_msg",
              let payload = obj["payload"] as? [String: Any],
              let type = payload["type"] as? String else { return nil }
        let role: String, text: String
        switch type {
        case "user_message", "agent_message":
            guard let message = payload["message"] as? String else { return nil }
            role = type == "user_message" ? "user" : "assistant"
            text = message
        case "item_completed":
            guard let item = payload["item"] as? [String: Any],
                  let kind = item["type"] as? String, kind == "UserMessage" || kind == "AgentMessage",
                  let blocks = item["content"] as? [[String: Any]] else { return nil }
            if kind == "AgentMessage", let phase = item["phase"] as? String,
               phase != "commentary" && phase != "final_answer" { return nil }
            role = kind == "UserMessage" ? "user" : "assistant"
            text = blocks.compactMap { block -> String? in
                guard let type = block["type"] as? String, type == "text" || type == "Text" else { return nil }
                return block["text"] as? String
            }.joined(separator: "\n")
        default: return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return Message(role: role, text: trimmed, timestamp: (obj["timestamp"] as? String).flatMap(parseDate))
    }

    static func codexRollout(sessionID: String, in directory: URL) -> URL? {
        CodexHistory.index(in: directory, ids: [sessionID])[sessionID.lowercased()]?.segments.last?.first?.url
    }

    private static let timestampPrefix = Data("{\"timestamp\":\"".utf8)
    private static let typePrefix = Data("\"type\":\"".utf8)
    private static let nonEvents = ["response_item", "turn_context", "compacted"]
        .map { Data(($0 + "\"").utf8) }
    private static let payloadPrefix = Data("event_msg\",\"payload\":{\"type\":\"".utf8)
    private static let noise = ["token_count", "item_started", "task_started", "task_complete",
                                "exec_command_end", "exec_command_begin", "agent_reasoning"]
        .map { Data(($0 + "\"").utf8) }

    static func possibleCodexEvent(_ line: Data) -> Bool {
        // Only skip an unambiguous top-level discriminator in the common wire layout.
        // A user can quote any marker. Reordered or spaced JSON goes to the parser.
        var fields = line.prefix(192)
        if fields.starts(with: timestampPrefix) {
            let stamp = fields.dropFirst(timestampPrefix.count)
            guard let quote = stamp.firstIndex(of: 34), !stamp[..<quote].contains(92),
                  stamp.dropFirst(quote - stamp.startIndex + 1).first == 44 else { return true }
            fields = stamp[(quote + 2)...]
        } else if fields.first == 123 {
            fields = fields.dropFirst()
        } else { return true }
        guard fields.starts(with: typePrefix) else { return true }
        let type = fields.dropFirst(typePrefix.count)
        if type.starts(with: payloadPrefix) {
            let payload = type.dropFirst(payloadPrefix.count)
            return !noise.contains { payload.starts(with: $0) }
        }
        return !nonEvents.contains { type.starts(with: $0) }
    }

    /// Byte offsets of LF, retaining the original slice indexes. Avoid running
    /// Swift's generic split over every byte of a multi-megabyte tool record.
    static func newlines(in data: Data) -> [Int] {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return [] }
            var indexes: [Int] = []
            var start = 0
            while start < raw.count, let ptr = memchr(base.advanced(by: start), 10, raw.count - start) {
                let index = base.distance(to: UnsafeRawPointer(ptr))
                indexes.append(data.startIndex + index)
                start = index + 1
            }
            return indexes
        }
    }

    typealias MessageParser = ([String: Any]) -> Message?

    private static func message(from line: Data, using parser: MessageParser) -> Message? {
        guard !line.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
        return parser(object)
    }

    private static func parse(_ data: Data, using parser: MessageParser) -> [Message] {
        data.split(separator: 10).compactMap { message(from: Data($0), using: parser) }
    }

    private static func recentMessages(in file: URL, limit: Int, using parser: MessageParser) -> [Message]? {
        if let result = try? readTail(of: file, limit: limit, using: parser) { return result }
        // Let the original read handle empty, unseekable, or concurrently truncated files.
        guard let data = try? Data(contentsOf: file) else { return nil }
        return Array(parse(data, using: parser).suffix(limit))
    }

    private static func readTail(of file: URL, limit: Int, using parser: MessageParser) throws -> [Message]? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset = try handle.seekToEnd()
        guard offset > 0 else { return nil }
        var newestFirst: [Message] = []
        // The first piece may start mid-record. Keep its fragments newest-first and
        // join them once the preceding LF (or start of file) is found.
        var pending: [Data] = []
        while offset > 0 {
            let count = Int(min(offset, 65_536))
            offset -= UInt64(count)
            try handle.seek(toOffset: offset)
            // Release temporary Foundation JSON objects even if we have to scan to the start.
            let reachedLimit = try autoreleasepool { () -> Bool? in
                guard let chunk = try handle.read(upToCount: count), chunk.count == count else { return nil }
                let pieces = chunk.split(separator: 10, omittingEmptySubsequences: false)
                if pieces.count == 1 && offset > 0 {
                    pending.append(chunk)
                    return false
                }
                for piece in pieces.dropFirst(offset == 0 ? 0 : 1).reversed() {
                    var line = Data(piece)
                    for fragment in pending.reversed() { line.append(fragment) }
                    pending.removeAll(keepingCapacity: true)
                    if let message = message(from: line, using: parser) {
                        newestFirst.append(message)
                        if newestFirst.count == limit { return true }
                    }
                }
                if offset > 0, let first = pieces.first, !first.isEmpty { pending.append(first) }
                return false
            }
            guard let reachedLimit else { return nil }
            if reachedLimit { break }
        }
        return Array(newestFirst.reversed())
    }

    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let integral = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
    private static func parseDate(_ raw: String) -> Date? {
        (try? fractional.parse(raw)) ?? (try? integral.parse(raw))
    }
}

/// `fine keys`의 키 이름 → 바이트. tmux send-keys의 이름을 따른다 — 에이전트가 이미 아는 어휘라서.
enum ControlKeys {
    static let table: [String: String] = [
        "Enter": "\r", "Escape": "\u{1b}", "Tab": "\t", "BSpace": "\u{7f}", "Space": " ",
        "Up": "\u{1b}[A", "Down": "\u{1b}[B", "Right": "\u{1b}[C", "Left": "\u{1b}[D",
        "Home": "\u{1b}[H", "End": "\u{1b}[F", "PageUp": "\u{1b}[5~", "PageDown": "\u{1b}[6~", "Delete": "\u{1b}[3~",
    ]

    /// 알려진 이름, `C-x` 컨트롤 조합과 단일 문자만 허용한다. 오타를 입력으로 보내지 않는다.
    static func bytes(for name: String) -> Data? {
        if let known = table[name] { return Data(known.utf8) }
        if name.hasPrefix("C-"), name.count == 3, let scalar = name.last?.lowercased().unicodeScalars.first,
           (97...122).contains(scalar.value) {
            return Data([UInt8(scalar.value - 96)])
        }
        return name.count == 1 ? Data(name.utf8) : nil
    }
}
