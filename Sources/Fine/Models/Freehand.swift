import Foundation

/// Shared registry for Freehand and native Codex. No credential values enter tab state.
struct FreehandAccount: Decodable, Identifiable, Equatable {
    let id: String
    let label: String
    let provider: String
    let host: String?
    let note: String?
    let path: String?
    var title: String { host.map { "\(label) · \($0)" } ?? label }

    func localProfile(home: URL) -> URL? {
        let profile: URL
        if host == "arch" {
            guard id == "codex-arch" else { return nil }
            profile = home.appendingPathComponent(".local/share/freehand-codex-router/seats/codex-arch")
        } else {
            guard host == nil, let path, path.hasSuffix("/auth.json") else { return nil }
            let file = path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path)
            profile = file.deletingLastPathComponent().standardizedFileURL
        }
        let file = profile.appendingPathComponent("auth.json")
        guard profile.path.hasPrefix(home.path + "/"),
              file.resolvingSymlinksInPath().path == file.standardizedFileURL.path,
              FileManager.default.isReadableFile(atPath: file.path) else { return nil }
        return profile
    }

    static func available(for harness: QuickHarness = .freehand, home: URL = FinePaths.home) -> [Self] {
        guard harness == .codex || harness == .freehand else { return [] }
        if harness == .freehand && !FileManager.default.isExecutableFile(
            atPath: home.appendingPathComponent(".config/peer/freehand-route").path) { return [] }
        guard let data = try? Data(contentsOf: home.appendingPathComponent(".config/kimicodexstatus/accounts.json")),
              let rows = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        let eligible = rows.filter { $0.provider == "codex" && ($0.note ?? "").isEmpty && !$0.id.isEmpty }
        let grouped = Dictionary(grouping: eligible, by: \.id)
        return eligible.filter { grouped[$0.id]?.count == 1 && $0.localProfile(home: home) != nil }
    }
}

enum Freehand {
    static var sessions: URL {
        let home = ProcessInfo.processInfo.environment["FREEHAND_HOME"].map { URL(fileURLWithPath: $0) }
        return (home ?? FinePaths.home.appendingPathComponent(".freehand")).appendingPathComponent("sessions")
    }

    /// A missing file means “not known yet”; a present file without peer_account means the default login.
    struct Binding: Decodable, Equatable {
        let account: String?
        enum CodingKeys: String, CodingKey { case account = "peer_account" }

        static func read(in directory: URL) -> Self? {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }
    }

    static func arguments(_ launch: QuickLaunch, _ config: QuickSessionConfiguration,
                          switchAccount: Bool = false) -> [String] {
        var args: [String] = []
        // Only an explicit change from the session picker can replace the saved binding.
        switch launch {
        case .resume(let id):
            args += ["--resume", id]
            if switchAccount {
                args += config.account.map { ["--switch-account", $0] } ?? ["--use-default-login"]
            }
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

    // A title changes with session.json. Recency changes with journal.jsonl.
    // Cache only parsed display fields, never bindings or journal contents.
    private struct Revision: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified, modifiedNS, changed, changedNS: Int

        init?(_ url: URL) {
            var info = stat()
            guard url.withUnsafeFileSystemRepresentation({ path in
                guard let path else { return false }
                return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
            }) else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec.tv_sec
            modifiedNS = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec
            changedNS = info.st_ctimespec.tv_nsec
        }
    }

    private final class Preview {
        let revision: Revision?
        let interactive: Bool
        let cwd: String?
        let title: String?

        init?(file: URL, id: String, revision: Revision?) {
            guard let data = try? Data(contentsOf: file),
                  let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  info["id"] as? String == id else { return nil }
            self.revision = revision
            interactive = info["interactive"] as? Bool == true
            cwd = info["cwd"] as? String
            title = HarnessSessionStore.displayTitle(info["title"] as? String)
        }
    }

    private static let previews: NSCache<NSURL, Preview> = {
        let cache = NSCache<NSURL, Preview>()
        cache.countLimit = 512
        cache.totalCostLimit = 512 * 1024
        return cache
    }()

    static func recent(in root: URL, cwd: String, limit: Int) -> [QuickConversation] {
        guard limit > 0 else { return [] }
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return Array(dirs.compactMap { conversation($0, cwd: cwd, cached: true) }
            .sorted { $0.modifiedAt > $1.modifiedAt }.prefix(limit))
    }

    static func conversation(_ directory: URL, cwd: String? = nil) -> QuickConversation? {
        conversation(directory, cwd: cwd, cached: false)
    }

    private static func conversation(_ directory: URL, cwd: String?, cached: Bool) -> QuickConversation? {
        let id = directory.lastPathComponent
        guard QuickSessionIdentifier.isValid(id, for: .freehand) else { return nil }
        let file = directory.appendingPathComponent("session.json")
        let revision = cached ? Revision(file) : nil
        let preview: Preview
        if let revision, let prior = previews.object(forKey: file as NSURL), prior.revision == revision {
            preview = prior
        } else {
            guard let fresh = Preview(file: file, id: id, revision: revision) else { return nil }
            preview = fresh
            if let revision, revision == Revision(file) {
                let cost = file.path.utf8.count + (fresh.cwd?.utf8.count ?? 0) + (fresh.title?.utf8.count ?? 0)
                previews.setObject(fresh, forKey: file as NSURL, cost: cost)
            }
        }
        guard preview.interactive, cwd == nil || preview.cwd == cwd else { return nil }
        let journal = directory.appendingPathComponent("log/journal.jsonl")
        guard let date = try? journal.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
        return QuickConversation(id: id, title: preview.title ?? "Freehand · \(id)", aiTitle: preview.title,
                                 modifiedAt: date, transcriptURL: journal, harness: .freehand)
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
