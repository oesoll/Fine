import Combine
import Foundation
import Observation

/// Window-local, memory only. Navigation can destroy the home view, never the user's drafts.
@Observable final class HomeDrafts {
    var message = ""
    var query = ""
    private(set) var pendingSearch: UUID?

    func beginSearch() -> UUID {
        let id = UUID()
        pendingSearch = id
        return id
    }

    func cancelSearch() { pendingSearch = nil }
}


final class AppState: ObservableObject {
    let homeDrafts = HomeDrafts()
    @MainActor lazy var homeCatalog = QuickModelCatalog()
    private let storage: WindowStateStorage
    private let configurationStorage: QuickSessionConfigurationStorage
    let windowStateID: UUID
    private(set) var restoredFrame: WindowFrameState?
    private(set) var restoredIsZoomed = false
    private(set) var restoredIsFullscreen = false

    @Published var isBackgroundPickerPresented = false
    @Published private(set) var folders: [TabFolder] = []
    @Published var sessions: [TerminalSession] = []
    @Published var selectedSession: TerminalSession? {
        didSet {
            // 보이는 탭만 sm 세션에 붙는다(가려진 탭은 내려서 세션이 잠들 수 있게).
            if oldValue !== selectedSession {
                homeDrafts.cancelSearch()
                oldValue?.isVisible = false
                selectedSession?.isVisible = true
            }
            observeSelectedSession()
        }
    }
    private var selectedSessionObservation: AnyCancellable?

    init(
        requestedWindowStateID: UUID? = nil,
        storage: WindowStateStorage = .shared,
        configurationStorage: QuickSessionConfigurationStorage = .shared
    ) {
        self.storage = storage
        self.configurationStorage = configurationStorage
        let claimed = requestedWindowStateID.flatMap { storage.claim(id: $0) }
            ?? (requestedWindowStateID == nil ? storage.claimNext() : nil)
        if let claimed {
            windowStateID = claimed.id
            restoredFrame = claimed.frame
            restoredIsZoomed = claimed.resolvedIsZoomed
            restoredIsFullscreen = claimed.resolvedIsFullscreen
            folders = claimed.folders ?? []
            sessions = (claimed.sessions ?? []).map {
                TerminalSession(snapshot: $0, configurationStorage: configurationStorage)
            }
            sessions.forEach(bindPersistence)
            normalizeGroups()
            selectedSession = sessions.first { $0.id == claimed.selectedSessionID }
            selectedSession?.isVisible = true   // init 안에서는 didSet이 불리지 않는다
            resumeRestoredSessions()
        } else {
            if let requestedWindowStateID, !storage.contains(id: requestedWindowStateID) {
                windowStateID = requestedWindowStateID
            } else {
                windowStateID = UUID()
            }
            storage.registerClaimed(windowStateID)
            persistWindowState()
        }
        FineWindowRegistry.shared.register(self)
    }

    /// Fine을 다시 열면 열려 있던 대화가 스스로 이어진다.
    ///
    /// 앱이 종료될 때 자식 PTY는 같이 죽는다(그래야 launchd에 입양되지 않는다). 그래서
    /// "몇 분 유예"로 프로세스를 살려두는 길은 없고, 대신 대화를 재개하는 쪽을 택한다.
    /// 대화 ID가 있는 탭만 되살린다 — ID가 없으면 무엇을 이어야 할지 알 수 없고,
    /// 그 상태에서 "최근 대화"를 집으면 다른 탭과 같은 것을 열게 된다.
    private func resumeRestoredSessions() {
        var claimedConversations: Set<String> = []
        for session in sessions {
            // sm 세션을 보던 탭은 그 세션을 다시 맡는다. 붙는 것은 보이는 탭뿐이다 — 붙으면서 쉬던 세션을 깨운다.
            if session.isShell || (session.smSessionName != nil && SmSessionBridge.isAvailable) {
                session.startImmediately()
                continue
            }
            guard case .resume(let conversationID) = session.launch else { continue }
            // 같은 대화를 두 탭이 붙잡지 않도록 한 번만 살린다.
            guard claimedConversations.insert(conversationID).inserted else { continue }
            session.startImmediately()
        }
    }

    deinit {
        FineWindowRegistry.shared.unregister(self)
        if !AppTermination.isTerminating {
            storage.remove(id: windowStateID)
        }
    }

    var windowTitle: String { selectedSession?.name ?? "Fine" }

    /// `select: false` (fine new --no-focus): the tab opens behind the one shown, which stays in front.
    @discardableResult
    func addSession(
        initialPrompt: String? = nil,
        resumeSessionId: String? = nil,
        configuration: QuickSessionConfiguration = .default,
        startImmediately: Bool = true,
        parentID: UUID? = nil,
        select: Bool = true
    ) -> TerminalSession {
        let launch: QuickLaunch
        if let resumeSessionId, QuickSessionIdentifier.isValid(resumeSessionId, for: configuration.harness) {
            launch = .resume(sessionId: resumeSessionId)
        } else if let initialPrompt {
            let trimmed = initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            launch = trimmed.isEmpty ? .blank : .initialPrompt(trimmed)
        } else {
            launch = .blank
        }
        let session = TerminalSession(
            name: QuickSessionPolicy.initialSessionName(for: configuration.harness),
            launch: launch,
            configuration: configuration,
            configurationStorage: configurationStorage
        )
        appendSession(session, parentID: parentID, startImmediately: startImmediately, select: select)
        return session
    }

    @discardableResult
    func addShell(parentID: UUID? = nil, startImmediately: Bool = true, select: Bool = true) -> TerminalSession {
        let shell = TerminalSession(name: "명령 셸", isShell: true, configurationStorage: configurationStorage)
        appendSession(shell, parentID: parentID, startImmediately: startImmediately, select: select)
        return shell
    }

    private func appendSession(_ session: TerminalSession, parentID: UUID?, startImmediately: Bool, select: Bool) {
        bindPersistence(session)
        sessions.append(session)
        // 에이전트가 자기 탭에서 띄운 탭이면 그 아래로 묶는다.
        if let parentID, let root = rootID(of: parentID) {
            session.parentID = root
            normalizeGroups()
        }
        if select { selectSession(session) } else { persistWindowState() }
        if startImmediately { session.startImmediately() }
    }

    func resumeConversation(_ conversation: QuickConversation, startImmediately: Bool = true) {
        guard QuickSessionIdentifier.isValid(conversation.id, for: conversation.harness) else { return }
        if let existing = sessions.first(where: {
            $0.configuration.harness == conversation.harness && $0.matchesConversation(sessionId: conversation.id)
        }) {
            selectSession(existing)
            return
        }
        var configuration = QuickSessionConfiguration.defaultConfiguration(for: conversation.harness)
        if let saved = configurationStorage.configuration(for: conversation.id), saved.harness == conversation.harness {
            configuration = saved
        }
        addSession(
            resumeSessionId: conversation.id,
            configuration: configuration,
            startImmediately: startImmediately
        )
        selectedSession?.name = conversation.title
    }

    func resumeConversation(sessionId: String) {
        if let existing = sessions.first(where: { $0.matchesConversation(sessionId: sessionId) }) {
            selectSession(existing)
            return
        }
        addSession(
            resumeSessionId: sessionId,
            configuration: resumeConfiguration(for: sessionId)
        )
    }

    @discardableResult
    func restartSession(
        _ session: TerminalSession,
        with configuration: QuickSessionConfiguration,
        startImmediately: Bool = true
    ) -> Bool {
        guard let index = sessions.firstIndex(of: session),
              let sessionID = session.resumableSessionID else {
            return false
        }
        configurationStorage.save(configuration, for: sessionID)
        let replacement = TerminalSession(
            name: session.name,
            launch: .resume(sessionId: sessionID),
            configuration: configuration,
            configurationStorage: configurationStorage
        )
        replacement.switchFreehandAccount = configuration.harness == .freehand && configuration.account != session.configuration.account
        replacement.inheritSidebarState(from: session)
        for child in children(of: session.id) { child.parentID = replacement.id }
        bindPersistence(replacement)
        // agy·Freehand: 옛 세션이 살아 있으면 peer가 같은 대화 재개를 거부한다. Claude·Codex는 기다리지 않는다
        // (Claude의 sm stop은 9초 걸렸다, 12/09).
        replacement.replacesHeldSession = [.agy, .freehand].contains(session.configuration.harness) ? session.smSessionName : nil
        let wasSelected = selectedSession === session
        session.cleanup(force: true)
        sessions[index] = replacement
        if wasSelected {
            selectedSession = replacement
            if startImmediately {
                replacement.startImmediately()
                replacement.focusTerminal()
            }
        }
        persistWindowState()
        return true
    }

    private func resumeConfiguration(for sessionID: String) -> QuickSessionConfiguration {
        configurationStorage.configuration(for: sessionID) ?? .default
    }

    func showHome() {
        selectedSession = nil
        persistWindowState()
    }

    /// sm 세션 하나를 이 창의 탭으로 가져온다(sm 패널 → Fine). 이미 보고 있는 탭이 있으면 그 탭을 고른다.
    /// 이 탭을 닫으면 Fine 탭의 규칙대로 그 세션이 끝난다. `parentID`: 그 세션을 띄운 에이전트의 탭 —
    /// 인계받은 후임이 전임 탭 아래에 붙는다(`sm show`를 Fine 탭에서 부를 때, 11/12).
    @discardableResult
    func attachSession(named name: String, harness: QuickHarness, parentID: UUID? = nil, select: Bool = true) -> TerminalSession {
        if let existing = sessions.first(where: { $0.smSessionName == name }) {
            if select { selectSession(existing) }
            return existing
        }
        let session = TerminalSession(attaching: name, harness: harness, configurationStorage: configurationStorage)
        bindPersistence(session)
        sessions.append(session)
        if let parentID, let root = rootID(of: parentID) {
            session.parentID = root
            normalizeGroups()
        }
        if select { selectSession(session) }
        session.startImmediately()
        persistWindowState()
        return session
    }

    private var handoffs: Set<UUID> = []

    func moveToSm(_ session: TerminalSession, completion: @escaping (String?) -> Void) {
        guard let name = session.smSessionName, sessions.contains(where: { $0 === session }) else {
            completion("이 탭에 연결된 sm 세션이 없습니다"); return
        }
        guard handoffs.insert(session.id).inserted else { completion("이미 옮기는 중입니다"); return }
        let id = session.id, fingerprint = session.controlFingerprint
        SmSessionBridge.reveal(name) { [weak self, weak session] failure in
            self?.handoffs.remove(id)
            guard let self, let session else { completion("원래 탭이 닫혔습니다"); return }
            if let failure { completion(failure); return }
            guard self.sessions.contains(where: { $0 === session }), session.smSessionName == name,
                  session.controlFingerprint == fingerprint, session.detachForHandoff() == name else {
                completion("옮기는 동안 원래 탭이 바뀌었습니다"); return
            }
            self.sessions.removeAll { $0 === session }
            for child in self.sessions where child.parentID == session.id { child.parentID = nil }
            if self.selectedSession === session { self.selectedSession = self.sessions.first }
            self.persistWindowState()
            completion(nil)
        }
    }

    func removeSession(_ session: TerminalSession) {
        session.cleanup(force: true)
        sessions.removeAll { $0.id == session.id }
        // 메인 탭을 닫으면 하위 탭은 풀려서 그 자리에 남는다.
        for child in sessions where child.parentID == session.id { child.parentID = nil }
        if selectedSession?.id == session.id {
            selectedSession = sessions.first
        }
        persistWindowState()
    }

    /// Move existing objects, preserving the PTY, selection and conversation identity.
    @discardableResult
    func moveSession(id: UUID, to targetID: UUID) -> Bool {
        guard id != targetID,
              let source = sessions.firstIndex(where: { $0.id == id }),
              let target = sessions.firstIndex(where: { $0.id == targetID }) else { return false }
        return moveSession(id: id, relativeTo: targetID, edge: source < target ? .after : .before)
    }

    /// Insert at a boundary in the original list, adjusting for removal of the source.
    @discardableResult
    func moveSession(id: UUID, relativeTo targetID: UUID, edge: SessionInsertionEdge) -> Bool {
        guard let target = sessions.firstIndex(where: { $0.id == targetID }),
              let source = sessions.firstIndex(where: { $0.id == id }) else { return false }
        let boundary = target + (edge == .after ? 1 : 0)
        let destination = boundary - (source < boundary ? 1 : 0)
        guard source != destination else { return false }
        if sessions[source].parentID == nil, sessions[source].folderID != sessions[target].folderID {
            sessions[source].folderID = sessions[target].folderID
        }
        let session = sessions.remove(at: source)
        sessions.insert(session, at: destination)
        normalizeGroups()
        persistWindowState()
        return true
    }

    // MARK: - Sidebar folders (per window, independent of terminal lifetime)

    @discardableResult
    func createFolder(containing sessionID: UUID) -> UUID? {
        guard sessions.contains(where: { $0.id == sessionID }) else { return nil }
        let names = Set(folders.map(\.name))
        var name = "새 폴더"
        var suffix = 2
        while names.contains(name) {
            name = "새 폴더 \(suffix)"
            suffix += 1
        }
        let folder = TabFolder(id: UUID(), name: name)
        folders.append(folder)
        moveToFolder(sessionID, folder.id)
        return folder.id
    }

    func renameFolder(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].name = name
        persistWindowState()
    }

    func toggleFolder(_ id: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].isCollapsed.toggle()
        persistWindowState()
    }

    func dissolveFolder(_ id: UUID) {
        folders.removeAll { $0.id == id }
        normalizeGroups()
        persistWindowState()
    }

    /// Moving the parent carries its children. Moving a child alone makes it independent.
    @discardableResult
    func moveToFolder(_ sessionID: UUID, _ folderID: UUID?) -> Bool {
        guard let session = sessions.first(where: { $0.id == sessionID }), session.folderID != folderID,
              folderID == nil || folders.contains(where: { $0.id == folderID }) else { return false }
        session.parentID = nil
        session.folderID = folderID
        if let index = folders.firstIndex(where: { $0.id == folderID && $0.isCollapsed }) {
            folders[index].isCollapsed = false
        }
        normalizeGroups()
        persistWindowState()
        return true
    }

    func setTabColor(_ color: TabColor?, for session: TerminalSession) {
        guard sessions.contains(where: { $0 === session }) else { return }
        session.tabColor = color
        persistWindowState()
    }

    // MARK: - 묶음 (메인 탭 아래 하위 탭)

    /// 묶음의 맨 위 탭. 없는 탭이면 nil.
    func rootID(of id: UUID) -> UUID? {
        guard let session = sessions.first(where: { $0.id == id }) else { return nil }
        if let parent = session.parentID, sessions.contains(where: { $0.id == parent }) { return parent }
        return session.id
    }

    func children(of id: UUID) -> [TerminalSession] {
        sessions.filter { $0.parentID == id }
    }

    /// 탭 순서가 곧 화면 순서다: 메인 탭 바로 아래 그 하위 탭들. 이 불변식을 지키면 선택 표시,
    /// ⌘↑↓, `fine tabs` 번호가 따로 계산할 것 없이 사이드바와 맞는다. 묶음은 한 단 —
    /// 하위의 하위는 맨 위 탭에 붙이고, 사라진 부모를 가리키는 탭은 푼다.
    func normalizeGroups() {
        let ids = Set(sessions.map(\.id))
        for session in sessions {
            guard let parent = session.parentID else { continue }
            if parent == session.id || !ids.contains(parent) { session.parentID = nil; continue }
            if let grand = sessions.first(where: { $0.id == parent })?.parentID, ids.contains(grand) {
                session.parentID = grand
            }
        }
        // 한 번 더: 위에서 부모가 풀린 경우 그 자식이 여전히 맨 위를 가리키도록.
        for session in sessions where session.parentID != nil {
            if sessions.first(where: { $0.id == session.parentID })?.parentID != nil { session.parentID = nil }
        }
        // Folder order, then loose tabs. Keep the same order for the sidebar, ⌘↑↓ and fine tabs.
        let validFolders = Set(folders.map(\.id))
        let childrenByParent = Dictionary(grouping: sessions.filter { $0.parentID != nil }, by: \.parentID)
        var sections: [UUID?: [TerminalSession]] = [:]
        for root in sessions where root.parentID == nil {
            if let id = root.folderID, !validFolders.contains(id) { root.folderID = nil }
            sections[root.folderID, default: []].append(root)
            for child in childrenByParent[root.id] ?? [] {
                if child.folderID != root.folderID { child.folderID = root.folderID }
                sections[root.folderID, default: []].append(child)
            }
        }
        let ordered = folders.flatMap { sections[$0.id] ?? [] } + (sections[nil] ?? [])
        // A folder boundary or indent can change even if no tab changes index.
        sessions = ordered
    }

    /// 사이드바 드롭. 가운데에 놓으면 그 행의 묶음으로, 가장자리에 놓으면 그 자리의 단으로 간다.
    /// 끌어온 탭에 하위 탭이 있었는데 그것이 하위로 들어가면, 그 하위 탭들도 같은 묶음으로 옮긴다.
    @discardableResult
    func dropSession(id: UUID, onto targetID: UUID, edge: SessionInsertionEdge) -> Bool {
        guard id != targetID,
              let dragged = sessions.first(where: { $0.id == id }),
              let target = sessions.first(where: { $0.id == targetID }) else { return false }
        let targetRoot = target.parentID ?? target.id
        let newParent: UUID?
        switch edge {
        case .nest:
            guard targetRoot != id else { return false }
            newParent = targetRoot
        case .before:
            newParent = target.parentID
        case .after:
            // 하위 탭이 달린 메인 탭의 바로 아래는 그 묶음의 첫 자리다.
            newParent = target.parentID ?? (children(of: target.id).isEmpty ? nil : target.id)
        }
        guard newParent != id else { return false }
        let formerChildren = Set(children(of: id).map(\.id))
        if newParent != nil {
            for child in children(of: id) { child.parentID = newParent }
        }
        dragged.folderID = target.folderID
        dragged.parentID = newParent
        if edge == .nest {
            // 묶음의 끝으로. 함께 옮겨 온 원래 하위 탭들은 그 뒤에 따라온다.
            let last = sessions.last { $0.parentID == targetRoot && $0.id != id && !formerChildren.contains($0.id) }
                ?? sessions.first { $0.id == targetRoot }
            if let last { moveSession(id: id, relativeTo: last.id, edge: .after) }
        } else {
            moveSession(id: id, relativeTo: targetID, edge: edge)
        }
        normalizeGroups()
        persistWindowState()
        return true
    }

    /// 하위 탭을 묶음에서 풀어 메인 탭 묶음 바로 아래에 둔다.
    func ungroupSession(id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }), let parent = session.parentID else { return }
        session.parentID = nil
        let last = sessions.last { $0.parentID == parent } ?? sessions.first { $0.id == parent }
        if let last, last.id != id { moveSession(id: id, relativeTo: last.id, edge: .after) }
        normalizeGroups()
        persistWindowState()
    }

    func moveSession(id: UUID, by offset: Int) {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessions.indices.contains(index + offset) else { return }
        moveSession(id: id, to: sessions[index + offset].id)
    }

    /// 창이 닫히거나 앱이 종료될 때 이 창의 모든 세션을 정리한다.
    /// 이 경로가 없으면 대화를 하나씩 닫았을 때만 자식이 정리되고, 창을 통째로
    /// 닫으면 deinit의 SIGHUP만 받은 자식들이 그대로 살아남는다.
    /// synchronous는 앱 종료 경로 — 비동기 승격을 기다릴 수 없을 때 쓴다.
    func cleanupAllSessions(synchronous: Bool = false, detachSm: Bool = false) {
        let closing = sessions
        sessions.removeAll()
        selectedSession = nil
        for session in closing {
            if synchronous {
                session.cleanupForTermination()
            } else {
                session.cleanup(force: true, detachSm: detachSm)
            }
        }
    }

    func selectSession(_ session: TerminalSession) {
        isBackgroundPickerPresented = false
        if let index = folders.firstIndex(where: { $0.id == session.folderID && $0.isCollapsed }) {
            folders[index].isCollapsed = false
            if selectedSession === session { persistWindowState() }
        }
        guard selectedSession?.id != session.id else {
            session.focusTerminal()
            return
        }
        selectedSession = session
        session.restartIfDead()
        session.focusTerminal()
        persistWindowState()
    }

    func selectNextSession() {
        guard !sessions.isEmpty else { return }
        guard let selectedSession,
              let index = sessions.firstIndex(of: selectedSession) else {
            selectSession(sessions[0])
            return
        }
        selectSession(sessions[(index + 1) % sessions.count])
    }

    func selectPreviousSession() {
        guard !sessions.isEmpty else { return }
        guard let selectedSession,
              let index = sessions.firstIndex(of: selectedSession) else {
            selectSession(sessions[0])
            return
        }
        selectSession(sessions[(index - 1 + sessions.count) % sessions.count])
    }

    func updateWindowPresentation(
        frame: WindowFrameState?,
        isZoomed: Bool,
        isFullscreen: Bool
    ) {
        if let frame { restoredFrame = frame }
        restoredIsZoomed = isZoomed
        restoredIsFullscreen = isFullscreen
        persistWindowState()
    }

    private func persistWindowState() {
        storage.update(WindowState(
            id: windowStateID,
            frame: restoredFrame,
            isZoomed: restoredIsZoomed,
            isFullscreen: restoredIsFullscreen,
            sessions: sessions.map { $0.snapshot() },
            selectedSessionID: selectedSession?.id,
            folders: folders.isEmpty ? nil : folders
        ))
    }

    private func observeSelectedSession() {
        selectedSessionObservation = selectedSession?.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.objectWillChange.send() }
        }
    }

    private func bindPersistence(_ session: TerminalSession) {
        session.setPersistenceHandler { [weak self, weak session] in
            guard let self, session != nil, !AppTermination.isTerminating else { return }
            self.persistWindowState()
        }
    }
}
