import Foundation

/// Only the registry's public display fields. The account helper owns credentials and refresh.
struct FreehandAccount: Decodable, Identifiable, Equatable {
    let id: String
    let label: String
    let provider: String
    let host: String?
    let note: String?
    var title: String { host.map { "\(label) · \($0)" } ?? label }

    static func available(home: URL = FinePaths.home) -> [Self] {
        guard FileManager.default.isExecutableFile(atPath: home.appendingPathComponent(".config/peer/freehand-route").path),
              let data = try? Data(contentsOf: home.appendingPathComponent(".config/kimicodexstatus/accounts.json")),
              let rows = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return rows.filter { $0.provider == "codex" && ($0.note ?? "").isEmpty && !$0.id.isEmpty &&
            ($0.host == nil || $0.host == "arch") }
    }
}

enum Freehand {
    static var sessions: URL {
        let home = ProcessInfo.processInfo.environment["FREEHAND_HOME"].map { URL(fileURLWithPath: $0) }
        return (home ?? FinePaths.home.appendingPathComponent(".freehand")).appendingPathComponent("sessions")
    }

    static func arguments(_ launch: QuickLaunch, _ config: QuickSessionConfiguration) -> [String] {
        var args: [String] = []
        // Resume uses the binding in the session, never today's composer choice.
        switch launch {
        case .resume(let id): args += ["--resume", id]
        case .resumeLatest: args += ["--continue"]
        case .blank, .initialPrompt:
            if let account = config.account { args += ["--account", account] }
        }
        if !config.isDefaultModel {
            let model = config.account == nil || config.modelID.hasPrefix("claude-codex-")
                ? config.modelID : "claude-codex-\(config.modelID)[1m]"
            args += ["--model", model, "--effort", config.effort.rawValue]
        }
        if case .initialPrompt(let prompt) = launch { args += ["--", prompt] }
        return args
    }

    static func recent(in root: URL, cwd: String, limit: Int) -> [QuickConversation] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return Array(dirs.compactMap { conversation($0, cwd: cwd) }
            .sorted { $0.modifiedAt > $1.modifiedAt }.prefix(limit))
    }

    static func conversation(_ directory: URL, cwd: String? = nil) -> QuickConversation? {
        let id = directory.lastPathComponent
        guard QuickSessionIdentifier.isValid(id, for: .freehand),
              let data = try? Data(contentsOf: directory.appendingPathComponent("session.json")),
              let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              info["id"] as? String == id, info["interactive"] as? Bool == true,
              cwd == nil || info["cwd"] as? String == cwd else { return nil }
        let file = directory.appendingPathComponent("log/journal.jsonl")
        guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
        let title = HarnessSessionStore.displayTitle(info["title"] as? String)
        return QuickConversation(id: id, title: title ?? "Freehand · \(id)", aiTitle: title,
                                 modifiedAt: date, transcriptURL: file, harness: .freehand)
    }

    static func messages(_ data: Data, limit: Int) -> [HarnessTranscript.Message] {
        var messages: [HarnessTranscript.Message] = []
        var starts: [Int] = []
        for line in data.split(separator: 10) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let kind = obj["kind"] as? String else { continue }
            if kind == "rewind", let n = obj["users"] as? Int, starts.indices.contains(n) {
                messages.removeSubrange(starts[n]...)
                starts.removeSubrange(n...)
                continue
            }
            guard kind == "assistant" || kind == "user", obj["context_only"] as? Bool != true else { continue }
            var text = obj["text"] as? String ?? ""
            if kind == "user" {
                if obj["queued"] as? Bool != true { starts.append(messages.count) }
                if text.hasPrefix("<context>") {
                    text = text.range(of: "</context>").map { String(text[$0.upperBound...]) } ?? ""
                }
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                messages.append(.init(role: kind, text: text,
                                      timestamp: (obj["ts"] as? Double).map(Date.init(timeIntervalSince1970:))))
            }
        }
        return Array(messages.suffix(limit))
    }
}
