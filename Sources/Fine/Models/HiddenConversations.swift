import Foundation

/// Bare IDs stay compatible with older lists. A qualified ID applies only
/// to its harness. Native UUIDs ignore case; OpenCode IDs preserve it.
struct ConversationKeys {
    let values: Set<String>

    static func normalized(_ value: String) -> String {
        let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2, let harness = QuickHarness(rawValue: parts[0].lowercased()) {
            let id = String(parts[1])
            return harness.rawValue + ":" + (QuickSessionIdentifier.storageKey(id) ?? id)
        }
        return QuickSessionIdentifier.storageKey(value) ?? value
    }

    init(_ keys: Set<String>) {
        values = Set(keys.map(Self.normalized))
    }

    func contains(_ id: String, in harness: QuickHarness) -> Bool {
        guard !values.isEmpty else { return false }
        let key = QuickSessionIdentifier.storageKey(id) ?? id
        return values.contains(key) || values.contains(harness.rawValue + ":" + key)
    }
}

/// 최근 대화 목록에서 뺄 세션 ID. CLI 전용 기능이라 UI는 없다 (`fine hide|unhide|hidden`).
/// 종류를 붙이면 그 하네스에서만 숨긴다. 원본은 `fine resume <id>`로 여전히 열 수 있다.
enum HiddenConversations {
    static var file: URL { FinePaths.home.appendingPathComponent(".fine/hidden-conversations.json") }

    /// 스캐너가 5초마다 부르므로 매번 읽는다 — 수십 바이트짜리 파일이라 캐시보다 단순한 쪽을 택했다.
    static func load(from file: URL = file) -> Set<String> {
        guard let data = try? Data(contentsOf: file),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    /// 바뀌었으면 true.
    @discardableResult
    static func set(_ id: String, hidden: Bool, in file: URL = file) throws -> Bool {
        let id = ConversationKeys.normalized(id)
        var ids = ConversationKeys(load(from: file)).values
        let changed = hidden ? ids.insert(id).inserted : ids.remove(id) != nil
        guard changed else { return false }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder.sortedPretty.encode(ids.sorted())
        try data.write(to: file, options: .atomic)
        return true
    }
}

private extension JSONEncoder {
    static var sortedPretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}
