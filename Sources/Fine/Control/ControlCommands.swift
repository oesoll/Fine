import AppKit
import Foundation

/// `fine` CLI 명령 라우터. UI가 할 수 있는 일은 전부 여기서도 할 수 있어야 한다 —
/// 새 UI 기능을 추가하면 같은 커밋에서 명령도 추가한다.
@MainActor
enum ControlCommands {
    nonisolated static let socketPath = FinePaths.home.appendingPathComponent(".fine/control.sock").path

    static func handle(_ request: ControlRequest, completion: @escaping (ControlResponse) -> Void) {
        do {
            if try dispatchAsync(request, completion: completion) { return }
            completion(.ok(try dispatch(request)))
        } catch let error as CommandError {
            completion(.error(error.message))
        } catch let error as ControlArgumentError {
            completion(.error(error.message))
        } catch {
            completion(.error("\(error)"))
        }
    }

    struct CommandError: Error { let message: String }
    private static func fail(_ message: String) -> CommandError { CommandError(message: message) }

    // MARK: - 동기 명령

    /// sm이 노치를 가진 맥에서 attention.* 는 Fine의 일이 아니다. 기본 'unknown command'로 답해야 sm이 이어받는다.
    private static func refusesAttention(_ r: ControlRequest) -> Bool {
        r.command.hasPrefix("attention.") && SmNotch.ownsNotch
    }

    private static func dispatch(_ r: ControlRequest) throws -> Any {
        if refusesAttention(r) { throw fail("unknown command: \(r.command)") }
        switch r.command {
        case "attention.post":
            return try AttentionStore.shared.post(r.args).json
        case "attention.list":
            return AttentionStore.shared.ordered.map(\.json)
        case "attention.dismiss":
            guard let id = r.string("id") else { throw fail("id required") }
            try AttentionStore.shared.dismiss(id: id)
            return ["dismissed": id]
        case "attention.show":
            AttentionNotch.shared.reveal()
            return AttentionNotch.shared.status
        case "attention.hide":
            AttentionNotch.shared.hide()
            return AttentionNotch.shared.status
        case "attention.status":
            return AttentionNotch.shared.status
        case "ping":
            return [
                "pid": ProcessInfo.processInfo.processIdentifier,
                "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "dev",
                "windows": liveWindows().count,
            ]

        case "windows.list":
            return liveWindows().enumerated().map { describe($0.element, index: $0.offset) }

        case "window.focus":
            let (entry, index) = try window(r)
            focus(entry)
            return describe(entry, index: index)

        case "window.close":
            let (entry, _) = try window(r)
            guard let nsWindow = entry.window else { throw fail("window has no NSWindow yet") }
            nsWindow.performClose(nil)
            return ["closed": entry.state.windowStateID.uuidString]

        case "tab.list":
            let targets: [(WindowEntry, Int)] = r.string("window") == nil
                ? liveWindows().enumerated().map { ($0.element, $0.offset) }
                : [try window(r)]
            return targets.flatMap { entry, windowIndex in
                entry.state.sessions.enumerated().map { describe($0.element, index: $0.offset, in: entry, windowIndex: windowIndex) }
            }

        case "tab.info":
            let (entry, windowIndex, session, tabIndex) = try tab(r)
            return describe(session, index: tabIndex, in: entry, windowIndex: windowIndex)

        case "tab.select":
            let (entry, windowIndex, session, _) = try tab(r)
            if let fingerprint = r.string("fingerprint"), !fingerprint.isEmpty {
                try requireFingerprint(r, session)
            }
            entry.state.selectSession(session)
            if r.bool("focus") ?? true { focus(entry) }
            return describe(session, index: index(of: session, in: entry), in: entry, windowIndex: windowIndex)

        case "tab.rename":
            let (entry, windowIndex, session, _) = try tab(r)
            guard let name = r.string("name"), !name.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw fail("usage: fine rename <tab> <name>")
            }
            // "auto"는 이름을 지우고 하네스가 만드는 제목으로 되돌린다.
            if name == "auto" {
                session.clearCustomName()
            } else {
                session.rename(to: name)
            }
            return describe(session, index: index(of: session, in: entry), in: entry, windowIndex: windowIndex)

        case "tab.close":
            let (entry, _, session, _) = try tab(r)
            entry.state.removeSession(session)
            return ["closed": session.id.uuidString]

        case "tab.handoff":
            // 이 탭의 에이전트를 sm으로 옮긴다(세션은 그대로, Fine 탭만 떨어진다).
            let (entry, _, session, _) = try tab(r)
            guard let name = session.smSessionName else {
                throw fail("this tab runs its agent directly (not an sm session) — nothing to move")
            }
            guard SmSessionBridge.smCLI != nil else { throw fail("sm CLI not found (SpaceManager)") }
            entry.state.moveToSm(session)
            return ["moved": session.id.uuidString, "smSession": name]

        case "tab.next", "tab.prev":
            let (entry, windowIndex) = try window(r)
            if r.command == "tab.next" { entry.state.selectNextSession() } else { entry.state.selectPreviousSession() }
            if r.bool("focus") ?? true { focus(entry) }
            guard let session = entry.state.selectedSession else { throw fail("no tabs") }
            return describe(session, index: index(of: session, in: entry), in: entry, windowIndex: windowIndex)

        case "tab.move":
            let (entry, windowIndex, session, current) = try tab(r)
            guard let spec = r.string("to") else { throw fail("to required (index, +1, -1)") }
            guard let destination = ControlTargetResolver.moveDestination(
                spec: spec, current: current, count: entry.state.sessions.count
            ) else { throw fail("destination out of range: \(spec) (\(entry.state.sessions.count) tabs)") }
            if destination != current {
                entry.state.moveSession(id: session.id, to: entry.state.sessions[destination].id)
            }
            return entry.state.sessions.enumerated().map { describe($0.element, index: $0.offset, in: entry, windowIndex: windowIndex) }

        case "tab.restart":
            let (entry, windowIndex, session, _) = try tab(r)
            guard !session.isShell else { throw fail("shell tabs have no conversation to restart — close it and run fine shell") }
            guard session.configuration.harness != .opencode else {
                throw fail("OpenCode sessions cannot be restarted with another model (same limit as the UI picker)")
            }
            guard session.resumableSessionID != nil else {
                throw fail("tab has no conversation id yet — send a first message, then retry")
            }
            let current = session.configuration
            let configuration = try ControlArguments.configuration(
                base: current, harness: nil, model: r.string("model"), effort: r.string("effort"), proxy: current.proxyEnabled
            )
            // UI의 모델 피커는 항상 선택된 탭을 재시작한다. 선택되지 않은 탭을 그대로
            // 넘기면 교체본이 시작되지 않은 채 남으므로 먼저 선택해 같은 경로를 탄다.
            entry.state.selectSession(session)
            guard entry.state.restartSession(session, with: configuration) else { throw fail("restart failed") }
            guard let replacement = entry.state.selectedSession else { throw fail("restart produced no session") }
            if r.bool("focus") ?? true { focus(entry) }
            return describe(replacement, index: index(of: replacement, in: entry), in: entry, windowIndex: windowIndex)

        case "home":
            let (entry, index) = try window(r)
            entry.state.showHome()
            if r.bool("focus") ?? true { focus(entry) }
            return describe(entry, index: index)

        case "appearance":
            // 값이 없으면 현재 상태만 알려준다. 있으면 저장하고 즉시 적용한다 —
            // UserDefaults만 쓰면 실행 중인 앱은 그 변화를 모른다.
            if let value = r.string("mode") {
                guard let appearance = FineAppearance(rawValue: value) else {
                    throw fail("unknown appearance: \(value) (system|light|dark)")
                }
                UserDefaults.standard.set(appearance.rawValue, forKey: FineAppearance.storageKey)
                FineAppearance.apply(appearance)
            }
            let current = FineAppearance.stored
            return [
                "mode": current.rawValue,
                "title": current.title,
                "app": NSApp.appearance?.name.rawValue ?? "nil(시스템 따름)",
                "key": NSApp.keyWindow?.effectiveAppearance.name.rawValue ?? "none",
                "windows": NSApp.windows.map { window in
                    [
                        "title": window.title,
                        "class": String(describing: type(of: window)),
                        "set": window.appearance?.name.rawValue ?? "nil",
                        "effective": window.effectiveAppearance.name.rawValue,
                        "visible": window.isVisible,
                    ] as [String: Any]
                },
            ]

        case "doctor":
            return FineDoctor.run()

        case "conversations.hide", "conversations.unhide":
            // CLI 전용: 최근 목록에서만 빼고 transcript는 남긴다. 목록은 곧바로 다시 스캔한다.
            guard let id = r.string("id")?.trimmingCharacters(in: .whitespaces), !id.isEmpty, !id.contains("/") else {
                throw fail("session id required")
            }
            let hide = r.command == "conversations.hide"
            let changed = try HiddenConversations.set(id, hidden: hide)
            QuickConversationScanner.shared.rescan()
            return ["id": id, "hidden": hide, "changed": changed]

        case "conversations.hidden":
            return HiddenConversations.load().sorted()

        case "state.dump":
            let data = try JSONEncoder.pretty.encode(WindowStateStorage.shared.states)
            return try JSONSerialization.jsonObject(with: data)

        case "appearance.toggle", "session.find", "conversations.list", "models.list", "session.new", "session.shell", "session.resume", "window.new", "tab.read", "tab.write", "tab.keys", "tab.theme", "tab.transcript", "tab.attach":
            throw fail("internal: async command reached sync dispatcher")
        default:
            throw fail("unknown command: \(r.command)")
        }
    }

    // MARK: - 비동기 명령 (창을 열거나, 디스크·네트워크를 읽어야 하는 것들)

    /// 처리했으면 true. 창 생성은 SwiftUI가 다음 run loop에서 AppState를 만들기 때문에
    /// 레지스트리에 새 창이 등록될 때까지 폴링한 뒤 응답한다.
    private static func dispatchAsync(_ r: ControlRequest, completion: @escaping (ControlResponse) -> Void) throws -> Bool {
        if refusesAttention(r) { return false }
        if r.command == "attention.snapshot" {
            guard let path = r.string("path"), path.hasPrefix("/") else { throw fail("absolute path required") }
            let compact = r.bool("compact") ?? false
            if !compact { AttentionNotch.shared.reveal(automatic: true, detail: true) }
            Task {
                do {
                    try await Task.sleep(for: .milliseconds(350))
                    try AttentionNotch.shared.snapshot(to: path, compact: compact)
                    completion(.ok(["path": path]))
                } catch { completion(.error(String(describing: error))) }
            }
            return true
        }
        if r.command == "attention.open" {
            guard let id = r.string("id"), let item = AttentionStore.shared.items.first(where: { $0.id == id }) else {
                throw fail("notification not found")
            }
            Task {
                do { try await AttentionRouter.open(item); completion(.ok(["opened": id])) }
                catch { completion(.error(String(describing: error))) }
            }
            return true
        }
        if r.command == "tab.attach" {
            try attach(r, completion: completion)
            return true
        }
        switch r.command {
        case "window.new":
            openWindow { entry in
                completion(entry.map { .ok(describe($0, index: liveWindows().count - 1)) } ?? .error("window did not appear"))
            }
            return true

        case "appearance.toggle":
            // 사이드바의 토글과 같은 길: 토글 자리에서 파문을 일으키고, 끝나면 잰 값을 돌려준다.
            let window = NSApp.keyWindow ?? liveWindows().first?.window
            let isDark = (window?.effectiveAppearance ?? NSApp.effectiveAppearance)
                .bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let next: FineAppearance = isDark ? .light : .dark
            let apply = {
                UserDefaults.standard.set(next.rawValue, forKey: FineAppearance.storageKey)
                FineAppearance.apply(next)
            }
            let origin = ThemeTransition.toggleCenter ?? CGPoint(x: FineTheme.sidebarWidth - 24, y: 56)
            let rippled = ThemeTransition.ripple(from: origin, in: window, applying: apply) { timing in
                completion(.ok(timing.dictionary.merging(["mode": next.rawValue, "ripple": true]) { $1 }))
            }
            if !rippled { completion(.ok(["mode": next.rawValue, "ripple": false])) }
            return true

        case "session.find":
            guard let query = r.string("query"), !query.isEmpty else { throw fail("query required") }
            let (entry, _) = try window(r)
            let shouldOpen = r.bool("open") ?? true
            let started = Date()
            var count = 0
            SessionFinder.find(query, from: entry.state, open: shouldOpen, asking: { count = $0 }) { outcome in
                var result: [String: Any] = [
                    "query": query, "candidates": count, "ms": Int(Date().timeIntervalSince(started) * 1000),
                ]
                switch outcome {
                case .found(let candidate, let reason):
                    result["found"] = true
                    result["id"] = candidate.conversation.id
                    result["title"] = candidate.conversation.title
                    result["harness"] = candidate.conversation.harness.rawValue
                    result["wasOpen"] = candidate.isOpen
                    result["opened"] = shouldOpen
                    result["reason"] = reason
                    if shouldOpen, r.bool("focus") ?? true { NSApp.activate(ignoringOtherApps: true) }
                case .notFound(let reason):
                    result["found"] = false
                    result["reason"] = reason
                case .failed(let message):
                    completion(.error(message))
                    return
                }
                completion(.ok(result))
            }
            return true

        case "tab.theme":
            let (_, _, session, _) = try tab(r)
            guard session.hasTerminal else { throw fail("tab has no terminal yet (not started)") }
            session.readTheme { text in
                completion(text.map { .ok(["theme": $0]) } ?? .error("terminal not ready"))
            }
            return true

        case "tab.write", "tab.keys":
            let (entry, windowIndex, session, tabIndex) = try tab(r)
            let payload: Data
            if r.command == "tab.write" {
                guard let text = r.string("text") else { throw fail("text required") }
                payload = Data(text.utf8)
            } else {
                guard let names = r.args["keys"] as? [String], !names.isEmpty else { throw fail("keys required") }
                var bytes = Data()
                for name in names {
                    guard let key = ControlKeys.bytes(for: name) else { throw fail("unknown key: \(name)") }
                    bytes.append(key)
                }
                payload = bytes
            }
            try requireFingerprint(r, session)
            let result = describe(session, index: tabIndex, in: entry, windowIndex: windowIndex)
            // sm 세션 탭은 가려지면 세션에서 떨어져 표면에 쓸 곳이 없다 — 입력은 세션 층으로 간다.
            if let held = session.heldSessionName, let executable = SmSessionBridge.executable {
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try SmSessionBridge.input(held, payload, executable: executable)
                        completion(.ok(result))
                    } catch { completion(.error(String(describing: error))) }
                }
                return true
            }
            guard session.write(payload) else { throw fail("tab process is not running") }
            completion(.ok(result))
            return true

        case "tab.read":
            let (_, _, session, _) = try tab(r)
            guard session.hasTerminal else { throw fail("tab has no terminal yet (not started)") }
            session.readScreen(lines: r.int("lines") ?? 50) { text in
                completion(text.map { .ok(["text": $0]) } ?? .error("terminal not ready"))
            }
            return true

        case "tab.transcript":
            let (_, _, session, _) = try tab(r)
            guard !session.isShell else { throw fail("shell tabs have no conversation transcript — use fine read") }
            guard let sessionID = session.resumableSessionID else {
                throw fail("tab has no conversation id yet — the harness has not written a session")
            }
            let harness = session.configuration.harness
            let limit = min(500, max(1, r.int("limit") ?? 20))
            DispatchQueue.global(qos: .utility).async {
                guard let messages = HarnessTranscript.messages(harness: harness, sessionID: sessionID, limit: limit) else {
                    completion(.error("transcript not found for \(harness.rawValue) session \(sessionID)")); return
                }
                completion(.ok(["harness": harness.rawValue, "sessionId": sessionID, "messages": messages.map(\.json)] as [String: Any]))
            }
            return true

        case "conversations.list":
            let limit = r.int("limit") ?? 30
            let harness = try ControlArguments.harness(r.string("harness"))
            // 전체 스캔은 transcript 메타데이터를 다시 읽는다. 창의 스캐너는 페이지만 갖고
            // 있어 `-n 200` 같은 요청을 못 채우므로, CLI는 유틸리티 큐에서 별도 스캔한다.
            DispatchQueue.global(qos: .utility).async {
                let dir = QuickConversationScanner.defaultTranscriptsDirectory()
                // Only as many Claude transcripts as the answer can show: reading all of them took 17 s (12/09).
                let rows = QuickConversationScanner.scan(directory: dir, sessionStore: .local,
                                                         limit: harness == nil || harness == .claude ? limit : 0)
                    .filter { harness == nil || $0.harness == harness }
                    .prefix(limit)
                    .map(describe)
                completion(.ok(Array(rows)))
            }
            return true

        case "models.list":
            let harness = try ControlArguments.harness(r.string("harness")) ?? QuickComposerPreferences.load().harness
            let catalog = QuickModelCatalog()
            catalog.refresh(harness: harness)
            // isLoading이 내려갈 때까지 폴링. OpenCode 검색은 최대 20초라 여유를 둔다.
            Task { @MainActor in
                for _ in 0..<250 where catalog.isLoading {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                completion(.ok([
                    "harness": harness.rawValue,
                    "routerAvailable": catalog.routerAvailable,
                    "accounts": harness == .freehand ? FreehandAccount.available().map { ["id": $0.id, "label": $0.title] } : [],
                    "models": catalog.models.map { m in
                        ["id": m.id, "displayName": m.displayName, "efforts": m.supportedEfforts.map(\.rawValue)] as [String: Any]
                    },
                ] as [String: Any]))
            }
            return true

        case "session.new", "session.shell", "session.resume":
            let run: (WindowEntry, Int) -> Void = { entry, windowIndex in
                do {
                    // --no-focus leaves both the window and the tab it shows as they are: the new tab opens behind.
                    // It used to raise no window but still switch the view to the new tab (12/09 sm feedback).
                    let focusing = r.bool("focus") ?? true
                    let session: TerminalSession
                    if r.command == "session.shell" {
                        // 부르는 탭이 같은 창에 있으면 그 아래로 묶는다(session.new와 같다).
                        let parent = r.string("parent").flatMap { UUID(uuidString: $0) }
                            .flatMap { id in entry.state.sessions.contains { $0.id == id } ? id : nil }
                        session = entry.state.addShell(parentID: parent, select: focusing)
                    } else if r.command == "session.resume" {
                        guard let id = r.string("id"), !id.isEmpty else { throw fail("id required") }
                        session = try resume(id: id, harnessRaw: r.string("harness"), in: entry, select: focusing)
                    } else {
                        let rawConfiguration = try ControlArguments.configuration(
                            base: QuickComposerPreferences.load(),
                            harness: r.string("harness"), model: r.string("model"),
                            effort: r.string("effort"), proxy: r.bool("proxy"), account: r.string("account")
                        )
                        if let id = rawConfiguration.account, !FreehandAccount.available().contains(where: { $0.id == id }) {
                            throw fail("Freehand account unavailable: \(id)")
                        }
                        let configuration = rawConfiguration.isAutoModel
                            ? QuickSessionConfiguration(
                                harness: rawConfiguration.harness,
                                modelID: QuickModelOption.defaultID,
                                effort: rawConfiguration.effort,
                                proxyEnabled: false
                            )
                            : rawConfiguration
                        // 부르는 탭이 같은 창에 있으면 그 아래로 묶는다.
                        let parent = r.string("parent").flatMap { UUID(uuidString: $0) }
                            .flatMap { id in entry.state.sessions.contains { $0.id == id } ? id : nil }
                        session = entry.state.addSession(initialPrompt: r.string("prompt"), configuration: configuration,
                                                         parentID: parent, select: focusing)
                    }
                    if focusing { focus(entry) }
                    completion(.ok(describe(session, index: index(of: session, in: entry), in: entry, windowIndex: windowIndex)))
                } catch let error as CommandError {
                    completion(.error(error.message))
                } catch let error as ControlArgumentError {
                    completion(.error(error.message))
                } catch {
                    completion(.error("\(error)"))
                }
            }
            if let (entry, index) = try? window(r) {
                run(entry, index)
            } else if r.string("window") != nil {
                throw fail("window not found: \(r.string("window") ?? "")")
            } else {
                openWindow { entry in
                    guard let entry else { completion(.error("could not open a window")); return }
                    run(entry, liveWindows().count - 1)
                }
            }
            return true
        default:
            return false
        }
    }

    /// `fine resume <id>`: 열려 있는 탭이면 선택하고, 아니면 저장된 구성(없으면 하네스
    /// 기본값)으로 이어 연다. 하네스는 `--harness`, 없으면 저장된 구성, 없으면 ID 모양으로
    /// 추정한다 — `ses_…`는 OpenCode, Codex 스토어에 있으면 Codex, 나머지는 Claude.
    /// sm 세션 하나를 Fine 탭으로 가져온다(sm 패널 메뉴 "Fine으로 옮기기"가 부른다). NAME 또는 NAME@HOST.
    /// 엔진은 sm이 아는 종류로 정한다(이 맥 세션) — 다른 기기 세션이면 harness 인자, 없으면 Claude로 본다.
    private static func attach(_ r: ControlRequest, completion: @escaping (ControlResponse) -> Void) throws {
        guard SmSessionBridge.isAvailable else { throw fail("sm-session not found — Fine is not in sm mode here") }
        guard let name = r.string("name"), !name.isEmpty,
              name.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}(@[A-Za-z0-9_][A-Za-z0-9_.-]{0,63})?$"#,
                         options: .regularExpression) != nil else { throw fail("name required (NAME or NAME@HOST)") }
        let requested = r.string("harness").flatMap(QuickHarness.init(rawValue:))
        DispatchQueue.global(qos: .userInitiated).async {
            var harness = requested ?? .claude
            if requested == nil, !name.contains("@") {
                guard let row = SmSessionBridge.row(named: name) else {
                    completion(.error("no sm session named \(name) on this Mac (sm ls)"))
                    return
                }
                switch row.kind {
                case "codex": harness = .codex
                case "claude": harness = .claude
                case "agy": harness = .agy
                case "freehand": harness = .freehand
                default:
                    completion(.error("\(name) is a \(row.kind ?? "shell") session — Fine tabs hold Claude, Codex, Freehand and agy"))
                    return
                }
            }
            DispatchQueue.main.async {
                // 부른 탭(`parent`)이 있으면 그 탭의 창에, 그 탭 아래로 붙인다.
                let parent = r.string("parent").flatMap { UUID(uuidString: $0) }
                let run: (WindowEntry, Int) -> Void = { entry, windowIndex in
                    let owner = parent.flatMap { id in entry.state.sessions.contains { $0.id == id } ? id : nil }
                    let session = entry.state.attachSession(named: name, harness: harness, parentID: owner,
                                                            select: r.bool("focus") ?? true)
                    if r.bool("focus") ?? true { focus(entry) }
                    completion(.ok(describe(session, index: index(of: session, in: entry), in: entry,
                                            windowIndex: windowIndex)))
                }
                let holder = parent.flatMap { id in
                    liveWindows().enumerated().first { $0.element.state.sessions.contains { $0.id == id } }
                }
                if r.string("window") == nil, let holder {
                    run(holder.element, holder.offset)
                } else if let (entry, index) = try? window(r) {
                    run(entry, index)
                } else {
                    openWindow { entry in
                        guard let entry else { completion(.error("could not open a window")); return }
                        run(entry, liveWindows().count - 1)
                    }
                }
            }
        }
    }

    private static func resume(id: String, harnessRaw: String?, in entry: WindowEntry, select: Bool) throws -> TerminalSession {
        if let existing = entry.state.sessions.first(where: { $0.matchesConversation(sessionId: id) }) {
            if select { entry.state.selectSession(existing) }
            return existing
        }
        let saved = QuickSessionConfigurationStorage.shared.configuration(for: id)
        let harness: QuickHarness
        if let explicit = try ControlArguments.harness(harnessRaw) {
            harness = explicit
        } else if let saved {
            harness = saved.harness
        } else if QuickSessionIdentifier.isValid(id, for: .freehand) {
            harness = .freehand
        } else if id.hasPrefix("ses_") {
            harness = .opencode
        } else if HarnessSessionStore.local.metadata(harness: .codex, sessionID: id) != nil {
            harness = .codex
        } else {
            harness = .claude
        }
        guard QuickSessionIdentifier.isValid(id, for: harness) else {
            throw fail("\(id) is not a valid \(harness.title) session id")
        }
        let configuration = (saved?.harness == harness ? saved : nil) ?? .defaultConfiguration(for: harness)
        let session = entry.state.addSession(resumeSessionId: id, configuration: configuration, select: select)
        // Claude 제목은 창의 스캐너가 이미 읽어 둔 ai-title에서, 나머지는 하네스 스토어에서.
        if let title = QuickConversationScanner.shared.aiTitlesBySessionId[id]
            ?? HarnessSessionStore.local.metadata(harness: harness, sessionID: id)?.title {
            session.name = title
        }
        return session
    }

    private static func openWindow(completion: @escaping (WindowEntry?) -> Void) {
        guard let open = WindowOpener.open else { completion(nil); return }
        let before = Set(liveWindows().map { $0.state.windowStateID })
        let id = UUID()
        open(id)
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            for _ in 0..<40 {
                if let entry = liveWindows().first(where: { $0.state.windowStateID == id || !before.contains($0.state.windowStateID) }) {
                    completion(entry); return
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            completion(nil)
        }
    }

    // MARK: - 대상 해석

    typealias WindowEntry = (state: AppState, window: NSWindow?)

    static func liveWindows() -> [WindowEntry] {
        FineWindowRegistry.shared.liveEntries()
    }

    private static func window(_ r: ControlRequest) throws -> (WindowEntry, Int) {
        let entries = liveWindows()
        guard !entries.isEmpty else { throw fail("no windows open (fine window new)") }
        let descriptors = entries.map {
            ControlTargetResolver.WindowDescriptor(id: $0.state.windowStateID, isKey: $0.window?.isKeyWindow ?? false)
        }
        guard let index = ControlTargetResolver.windowIndex(query: r.string("window"), in: descriptors) else {
            throw fail("window not found: \(r.string("window") ?? "")")
        }
        return (entries[index], index)
    }

    /// `-w`가 있으면 그 창 안에서만, 없으면 front 창부터 모든 창을 차례로 찾는다.
    private static func tab(_ r: ControlRequest) throws -> (WindowEntry, Int, TerminalSession, Int) {
        guard let query = r.string("tab"), !query.isEmpty else { throw fail("tab required") }
        let candidates: [(WindowEntry, Int)]
        if r.string("window") != nil {
            candidates = [try window(r)]
        } else {
            let all = liveWindows().enumerated().map { ($0.element, $0.offset) }
            let front = try? window(r)
            candidates = all.sorted { lhs, _ in lhs.1 == front?.1 }
        }
        for (entry, windowIndex) in candidates {
            let descriptors = entry.state.sessions.map {
                ControlTargetResolver.TabDescriptor(id: $0.id, name: $0.name, conversationID: $0.resumableSessionID)
            }
            if let index = ControlTargetResolver.tabIndex(query: query, in: descriptors) {
                return (entry, windowIndex, entry.state.sessions[index], index)
            }
        }
        throw fail("tab not found: \(query)")
    }

    private static func requireFingerprint(_ request: ControlRequest, _ session: TerminalSession) throws {
        if let expected = request.string("fingerprint"), expected != session.controlFingerprint {
            throw fail("tab process was replaced since read; read it again")
        }
    }

    private static func index(of session: TerminalSession, in entry: WindowEntry) -> Int {
        entry.state.sessions.firstIndex(of: session) ?? -1
    }

    private static func focus(_ entry: WindowEntry) {
        NSApp.activate(ignoringOtherApps: true)
        if let window = entry.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - 직렬화

    private static func describe(_ entry: WindowEntry, index: Int) -> [String: Any] {
        [
            "index": index,
            "id": entry.state.windowStateID.uuidString,
            "isKey": entry.window?.isKeyWindow ?? false,
            "title": entry.state.windowTitle,
            "tabCount": entry.state.sessions.count,
            "selectedTab": entry.state.selectedSession?.id.uuidString ?? "",
        ]
    }

    private static func describe(_ s: TerminalSession, index: Int, in entry: WindowEntry, windowIndex: Int) -> [String: Any] {
        var row: [String: Any] = [
            "index": index,
            "id": s.id.uuidString,
            "name": s.name,
            "harness": s.isShell ? "shell" : s.configuration.harness.rawValue,
            "proxy": s.isShell ? false : s.configuration.proxyEnabled,
            "sessionId": s.resumableSessionID ?? "",
            // 이 탭이 보는 sm 세션(sm 모드). sm reveal이 이것으로 Fine 탭을 찾는다. 직접 띄운 탭은 "".
            "smSession": s.smSessionName ?? "",
            "running": s.isRunning,
            "fingerprint": s.controlFingerprint,
            "selected": entry.state.selectedSession?.id == s.id,
            "window": entry.state.windowStateID.uuidString,
            "windowIndex": windowIndex,
        ]
        if let account = s.configuration.account { row["account"] = account }
        // 셸 안에서 도는 하니스(셸이 사라졌다 다시 뜨면 이 대화를 다시 연다).
        if s.isShell, let agent = s.shellAgent {
            row["shellAgent"] = ["harness": agent.harness.rawValue, "conversationID": agent.conversationID,
                                 "directory": agent.directory, "command": agent.command]
        }
        // 셸에는 대화 설정이 없다 — 모델·effort 키 자체를 싣지 않는다.
        if !s.isShell {
            row["model"] = s.configuration.modelID
            row["effort"] = s.configuration.effort.rawValue
        }
        return row
    }

    nonisolated private static func describe(_ c: QuickConversation) -> [String: Any] {
        [
            "id": c.id,
            "harness": c.harness.rawValue,
            "title": c.aiTitle ?? c.title,
            "modifiedAt": iso(c.modifiedAt),
            "transcript": c.transcriptURL?.path ?? "",
        ]
    }

    nonisolated private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e
    }
}
