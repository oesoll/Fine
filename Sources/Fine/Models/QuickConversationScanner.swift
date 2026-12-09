import Foundation

struct QuickConversation: Identifiable, Equatable {
    let id: String          // Native harness session ID, passed unchanged to resume.
    let title: String
    let aiTitle: String?
    let modifiedAt: Date
    let transcriptURL: URL?
    var harness: QuickHarness = .claude

    var listID: String { "\(harness.rawValue):\(id)" }
}

/// Metadata-only, demand-paged recent conversations shared by all windows.
final class QuickConversationScanner: ObservableObject {
    static let shared = QuickConversationScanner(indexCacheURL:
        FinePaths.home.appendingPathComponent(".fine/cache/transcript-titles-v1.plist"))
    static let refreshInterval: TimeInterval = 5
    static let pageSize = 30

    @Published private(set) var conversations: [QuickConversation] = []
    @Published private(set) var aiTitlesBySessionId: [String: String] = [:]
    @Published private(set) var hasMore = false
    @Published private(set) var isLoading = false
    private(set) var metadataBytesRead = 0
    private var requestedCount = pageSize
    private var trackedSessions: [UUID: String] = [:]
    private var windowsShowingRecents = Set<UUID>()
    private var scanning = false
    private var pendingRecents: Bool?
    private var titleIndex: TranscriptTitleIndex
    private let transcriptsDirectory: URL
    private let queue = DispatchQueue(label: "Fine.QuickConversations", qos: .utility)
    private var timer: Timer?
    private let sessionStore: HarnessSessionStore?
    private let workingDirectory: String
    init(transcriptsDirectory: URL = QuickConversationScanner.defaultTranscriptsDirectory(),
         sessionStore: HarnessSessionStore? = .local, workingDirectory: String = QuickSessionPolicy.workingDirectory,
         indexCacheURL: URL? = nil) {
        self.transcriptsDirectory = transcriptsDirectory
        self.sessionStore = sessionStore
        self.workingDirectory = workingDirectory
        self.titleIndex = TranscriptTitleIndex(cacheURL: indexCacheURL)
    }

    static func defaultTranscriptsDirectory() -> URL {
        let home = FinePaths.home
        let encoded = QuickSessionPolicy.workingDirectory.replacingOccurrences(of: "/", with: "-")
        return home.appendingPathComponent(".claude/projects").appendingPathComponent(encoded)
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            guard let self, AppResourcePolicy.hasVisibleWindows else { return }
            self.refresh(recents: !self.windowsShowingRecents.isEmpty, showLoading: false)
        }
        timer?.tolerance = 1
    }

    func stop() { timer?.invalidate(); timer = nil }

    func showRecents(_ visible: Bool, in window: UUID) {
        if visible {
            guard windowsShowingRecents.insert(window).inserted else { return }
            start()
            if windowsShowingRecents.count == 1 { rescan() }
        } else {
            windowsShowingRecents.remove(window)
        }
    }

    func track(sessionID: String, owner: UUID) {
        guard trackedSessions[owner] != sessionID else { return }
        trackedSessions[owner] = sessionID
        start()
        refresh(recents: !windowsShowingRecents.isEmpty)
    }

    func untrack(owner: UUID) { trackedSessions.removeValue(forKey: owner) }

    func loadNextPage() {
        guard hasMore, !isLoading else { return }
        requestedCount += Self.pageSize
        refresh(recents: true, showLoading: true)
    }

    func rescan() { refresh(recents: true, showLoading: true) }

    private func refresh(recents: Bool, showLoading: Bool = true) {
        guard recents || !trackedSessions.isEmpty else { return }
        guard !scanning else {
            pendingRecents = (pendingRecents ?? false) || recents
            return
        }
        scanning = true
        let publishLoading = recents && (showLoading || conversations.isEmpty)
        if publishLoading { isLoading = true }
        let limit = requestedCount
        let tracked = Set(trackedSessions.values)
        queue.async { [weak self] in
            guard let self else { return }
            let page: [QuickConversation]
            let titles: [String: String]
            let more: Bool
            if recents {
                let result = Self.scanClaude(directory: self.transcriptsDirectory, limit: limit + 1,
                                             tracked: tracked, index: &self.titleIndex)
                let other = self.sessionStore?.recentConversations(workingDirectory: self.workingDirectory, limit: limit + 1) ?? []
                let combined = Self.merged(result.rows, other)
                page = Array(combined.prefix(limit))
                titles = result.titles
                more = result.hasMore || combined.count > limit
            } else {
                var trackedTitles: [String: String] = [:]
                for id in tracked where UUID(uuidString: id) != nil {
                    let url = self.transcriptsDirectory.appendingPathComponent(id + ".jsonl")
                    trackedTitles[id] = self.titleIndex.metadata(for: url)?.aiTitle
                }
                titles = trackedTitles
                page = []
                more = false
            }
            self.titleIndex.saveIfNeeded()
            let bytes = self.titleIndex.bytesRead
            DispatchQueue.main.async {
                if recents {
                    if self.conversations != page { self.conversations = page }
                    if self.hasMore != more { self.hasMore = more }
                }
                self.metadataBytesRead = bytes
                if self.aiTitlesBySessionId != titles { self.aiTitlesBySessionId = titles }
                self.scanning = false
                if self.isLoading { self.isLoading = false }
                if let next = self.pendingRecents {
                    self.pendingRecents = nil
                    self.refresh(recents: next)
                }
            }
        }
    }

    /// `limit`: the newest Claude transcripts to read (each one is parsed); the session store's rows come on top.
    static func scan(directory: URL, sessionStore: HarnessSessionStore? = nil, workingDirectory: String = QuickSessionPolicy.workingDirectory,
                     limit: Int = .max) -> [QuickConversation] {
        var index = TranscriptTitleIndex()
        let result = scanClaude(directory: directory, limit: limit, tracked: [], index: &index)
        return merged(result.rows, sessionStore?.recentConversations(workingDirectory: workingDirectory) ?? [])
    }

    static func scanAITitles(directory: URL) -> [String: String] {
        var index = TranscriptTitleIndex()
        return scanClaude(directory: directory, limit: Int.max, tracked: [], index: &index).titles
    }

    static func merged(_ first: [QuickConversation], _ second: [QuickConversation],
                       hidden: Set<String> = HiddenConversations.load()) -> [QuickConversation] {
        let unique = Dictionary((first + second).filter { !hidden.contains($0.id) }.map { ($0.listID, $0) }, uniquingKeysWith: {
            $0.modifiedAt >= $1.modifiedAt ? $0 : $1
        })
        return unique.values.sorted {
            $0.modifiedAt == $1.modifiedAt ? $0.listID < $1.listID : $0.modifiedAt > $1.modifiedAt
        }
    }

    static func scanClaude(
        directory: URL, limit: Int, tracked: Set<String>, index: inout TranscriptTitleIndex,
        hidden: Set<String> = HiddenConversations.load()
    ) -> (rows: [QuickConversation], titles: [String: String], hasMore: Bool) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        )) ?? []
        let descriptors = files.compactMap { file -> (String, Date)? in
            let id = file.deletingPathExtension().lastPathComponent
            // 숨긴 대화는 페이지 수에 넣지 않는다. 열린 탭의 제목(aiTitle)은 tracked로 따로 읽으므로 그대로다.
            guard file.pathExtension == "jsonl", UUID(uuidString: id) != nil, !hidden.contains(id) || tracked.contains(id),
                  let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
            return (id, modified)
        }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
        var rows: [QuickConversation] = []
        var titles: [String: String] = [:]
        var seenTitles = Set<String>()
        var retained = Set<String>()
        var hasMore = false
        for (id, modified) in descriptors {
            let neededForPage = rows.count < limit
            if !neededForPage { hasMore = true }
            guard neededForPage || tracked.contains(id) else { continue }
            let url = directory.appendingPathComponent(id + ".jsonl")
            retained.insert(url.path)
            guard let metadata = index.metadata(for: url) else { continue }
            if let title = metadata.aiTitle { titles[id] = title }
            guard neededForPage, !hidden.contains(id), let title = metadata.title else { continue }
            let normalized = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard seenTitles.insert(normalized).inserted else { continue }
            rows.append(QuickConversation(id: id, title: title, aiTitle: metadata.aiTitle,
                                          modifiedAt: metadata.lastActivity ?? modified, transcriptURL: url))
        }
        index.retain(paths: retained)
        return (rows, titles, hasMore)
    }
}
