import Foundation

/// Fine의 "sm 모드": 이 맥에 sm 세션 층(`~/.smux/bin/sm-session`)이 있으면 탭의 에이전트를 sm 세션으로 띄운다.
///
/// 직접 띄운 에이전트는 Fine 프로세스에 묶여, Fine을 다시 띄우거나 재부팅하면 대화가 끊겼다. sm 세션은
/// 자기 holder(peer-hold)가 붙잡고 있어 Fine이 내려가도 살고, 재부팅 뒤엔 로그인 때 `sm restore`가 되살린다.
/// Fine 탭은 그 세션을 `sm-session attach`로 보는 화면이 된다. 그래서 같은 세션을 sm 패널로 옮기거나
/// 거꾸로 가져오는 것은 "어느 앱이 붙어 있느냐"만 바뀌는 일이다.
///
/// 규칙: Fine에서 탭을 닫으면 에이전트가 실제로 끝난다(`sm-session stop`). Fine을 끄거나 다시
/// 띄우는 것은 떼기만 한다. sm 세션 층이 없는 기계(Fine만 받은 경우)는 지금처럼 직접 띄운다.
enum SmSessionBridge {
    /// sm 세션 층의 실행 파일. `FINE_SM_SESSION`으로 바꾸거나(시험) `FINE_SM_MODE=0`으로 끈다.
    static var executable: String? {
        let env = ProcessInfo.processInfo.environment
        if env["FINE_SM_MODE"] == "0" { return nil }
        // 시험 프로세스는 sm 세션(진짜 에이전트)을 띄우지 않는다. sm 모드를 시험할 때만 FINE_SM_SESSION으로 켠다.
        if NSClassFromString("XCTestCase") != nil, env["FINE_SM_SESSION"] == nil { return nil }
        let path = env["FINE_SM_SESSION"] ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".smux/bin/sm-session").path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    static var isAvailable: Bool { executable != nil }

    /// agy-tui(seol/agy-tui)가 세션 층 옆에 깔려 있는지. 있으면 Fine의 agy 탭은 sm의 agy 종류로 띄워
    /// peer_agy가 agy-tui를 exec한다 — sm·peer로 띄운 agy와 같은 화면, 같은 peer 끝점(`peer say`가 닿는다).
    /// 없으면 그 종류는 줄 단위 텍스트 클라이언트라, 순정 agy를 셸 세션에 싣는 옛 길로 간다.
    static var hasAgyTUI: Bool {
        guard let executable else { return false }
        let tui = ((executable as NSString).deletingLastPathComponent as NSString).appendingPathComponent("agy-tui")
        return FileManager.default.isExecutableFile(atPath: tui)
    }

    private static var cachedSmCLI: String??

    /// SpaceManager 앱의 CLI(`sm reveal`). sm 쪽으로 옮길 때 그 세션을 sm 화면 앞으로 부른다.
    static var smCLI: String? {
        let env = ProcessInfo.processInfo.environment
        if let path = env["FINE_SM_CLI"] { return FileManager.default.isExecutableFile(atPath: path) ? path : nil }
        if let cached = cachedSmCLI { return cached }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let found = [home + "/bin/sm", home + "/.local/bin/sm", "/opt/homebrew/bin/sm", "/usr/local/bin/sm"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        cachedSmCLI = .some(found)
        return found
    }

    /// Fine이 만든 세션의 이름. 탭 UUID에서 와서 Fine을 다시 띄워도 같은 세션을 찾는다. peer 이름도 이것이고,
    /// peer 목록·`peer say`에는 Fine 탭 제목이 title로 함께 걸린다(하네스가 맞춰 둠).
    static func name(for tabID: UUID) -> String {
        "fine-" + tabID.uuidString.lowercased().prefix(8)
    }

    struct Spawn: Equatable {
        var name: String
        var kind: String
        var cwd: String
        /// 세션 기록에 남아 재부팅 뒤 되살릴 때도 쓰이는 환경. 값만 넘기고 비밀은 넣지 않는다.
        var env: [String: String]
        /// peer-session에 가는 인자. -y/-ry는 ccv/ccx의 줄임말이고, 런처가 없으면 peer-session이 순정 플래그로 바꾼다.
        var args: [String]

        var arguments: [String] {
            ["spawn", name, "--kind", kind, "--cwd", cwd, "--timeout", "3", "--json"]
                + env.keys.sorted().flatMap { ["--env", "\($0)=\(env[$0] ?? "")"] }
                + ["--"] + args
        }
    }

    /// 이 탭을 어떤 sm 세션으로 띄울지. sm 세션으로 띄울 수 없는 경우(Codex의 "마지막 대화 이어서")는 nil —
    /// 그 탭은 직접 띄운다.
    static func spawn(
        name: String,
        tabID: UUID,
        launch: QuickLaunch,
        configuration: QuickSessionConfiguration,
        workingDirectory: String,
        path: String,
        usesWrapper: Bool = QuickSessionPolicy.usesCcvWrapper,
        agyTUI: Bool = hasAgyTUI,
        switchFreehandAccount: Bool = false,
        pinnedCodex: [String: String]? = nil
    ) -> Spawn? {
        var env = QuickSessionPolicy.environment(for: launch, configuration: configuration, pinnedCodex: pinnedCodex)
            .merging(tabEnvironment(tabID: tabID, path: path)) { $1 }
        env["CLAUDE_CODE_FORCE_SESSION_PERSISTENCE"] = "1"
        let model = !configuration.isDefaultModel
        switch configuration.harness {
        case .claude:
            // ccv가 있는 맥은 그것으로 띄운다(peer-session이 이 경로로 ccv를 부른다). 없으면 순정 claude다 —
            // 세션 층의 peer-session이 아래의 -y/-ry ID를 claude 자신의 플래그로 바꿔 넘긴다(oesoll/seol#2).
            if usesWrapper { env["PEER_WRAPPER"] = QuickSessionPolicy.ccvExecutablePath }
            var args: [String]
            switch launch {
            case .resume(let id): args = ["-ry", id]
            case .resumeLatest: args = ["-y", "--continue"]
            case .blank, .initialPrompt: args = ["-y"]
            }
            if model { args += ["--model", configuration.modelID, "--effort", configuration.effort.rawValue] }
            // `--`: "-"로 시작하는 프롬프트를 claude가 옵션으로 읽고 끝나지 않게.
            if case .initialPrompt(let prompt) = launch { args += ["--", prompt] }
            return Spawn(name: name, kind: "claude", cwd: workingDirectory, env: env, args: args)
        case .codex:
            if configuration.account != nil && env["CODEX_HOME"] == nil { return nil }
            var args: [String]
            switch launch {
            case .resume(let id): args = ["-ry", id]
            case .resumeLatest: return nil
            case .blank, .initialPrompt:
                args = ["-y"]
                if model { args += ["-m", configuration.modelID, "-c", "model_reasoning_effort=\(configuration.effort.rawValue)"] }
                if case .initialPrompt(let prompt) = launch { args += ["--", prompt] }
            }
            return Spawn(name: name, kind: "codex", cwd: workingDirectory, env: env, args: args)
        case .freehand:
            return Spawn(name: name, kind: "freehand", cwd: workingDirectory, env: env,
                         args: Freehand.arguments(launch, configuration, switchAccount: switchFreehandAccount))
        case .agy where agyTUI:
            // 인자는 `peer run agy`의 것뿐이다. 권한 건너뛰기는 Fine이 순정 agy에 주던 그대로 적는다(sm도 기본으로
            // 붙이지만 탭이 무엇으로 뜨는지 여기서 읽히게). "마지막 대화"는 resolvingLatest가 이미 대화 ID로 바꿔 두고,
            // 못 찾았으면 이을 대화가 없다는 뜻이라 빈 대화로 연다 — peer run agy에는 --continue가 없다.
            var args = ["--dangerously-skip-permissions"]
            if model { args += ["-m", configuration.modelID] }
            switch launch {
            case .resume(let id): args += ["--conversation", id]
            case .initialPrompt(let prompt): args += ["--", prompt]   // "-"로 시작하는 프롬프트가 옵션으로 읽히지 않게
            case .blank, .resumeLatest: break
            }
            return Spawn(name: name, kind: "agy", cwd: workingDirectory, env: env, args: args)
        case .opencode, .omp, .agy:
            // sm 세션 종류에 없는 엔진(agy-tui가 없는 agy 포함)은 셸 세션에 Fine의 명령을 싣는다. -i: 제공자 키가 ~/.zshrc에 있다.
            let command = QuickSessionPolicy.launchCommand(for: launch, configuration: configuration)
            return Spawn(name: name, kind: "shell", cwd: workingDirectory, env: env, args: ["-i", "-c", command])
        }
    }

    /// 명령 셸 탭: 사용자의 로그인 셸 하나(세션 층이 `$SHELL -l`에 이 인자를 붙인다). 에이전트 탭처럼 holder가
    /// 붙잡으므로 Fine을 다시 띄워도 같은 셸이, 그 안에서 돌던 프로그램째 남는다. 셸이 통째로 사라졌다 다시 뜨면
    /// 세션 층은 빈 셸로 되살린다 — 그 안에서 돌던 하니스는 Fine이 다시 연다(ShellAgentWatch).
    static func shellSpawn(name: String, tabID: UUID, workingDirectory: String, path: String) -> Spawn {
        Spawn(name: name, kind: "shell", cwd: workingDirectory, env: tabEnvironment(tabID: tabID, path: path), args: ["-i"])
    }

    /// Fine 탭이 띄우는 세션이면 무엇이든 받는 환경.
    private static func tabEnvironment(tabID: UUID, path: String) -> [String: String] {
        var env: [String: String] = [:]
        env["FINE_TAB_ID"] = tabID.uuidString.lowercased()   // sm-session where가 Fine 탭을 찾는 고리
        env["COLORTERM"] = "truecolor"
        // 직접 띄울 때는 로그인 셸이 채우던 값. 깨끗하게 띄운 Fine에는 LANG이 없어, 그대로 두면 세션이 C 로캘로 돈다.
        let inherited = ProcessInfo.processInfo.environment
        env["LANG"] = inherited["LANG"] ?? "\(Locale.current.identifier).UTF-8"
        // 사용자가 Fine에 준 렌더러 선택은 탭에도(시험은 0으로 fullscreen 판정을 건드리지 않는다 — 시험 파일 참고).
        if let renderer = inherited["CLAUDE_CODE_NO_FLICKER"] { env["CLAUDE_CODE_NO_FLICKER"] = renderer }
        // 깨끗하게 띄운 Fine의 PATH에는 ccv·ccx(~/myworld)가 없다. 런처 폴더(ccv가 없으면 claude의 폴더)를 앞에 둔다.
        let launcherDirectory = (QuickSessionPolicy.ccvExecutablePath as NSString).deletingLastPathComponent
        env["PATH"] = ([launcherDirectory] + path.split(separator: ":").map(String.init))
            .reduce(into: [String]()) { if !$1.isEmpty && !$0.contains($1) { $0.append($1) } }
            .joined(separator: ":")
        return env
    }

    /// `ps -axo pid=,ppid=,command=` 한 번으로 본 프로세스 관계. sm 세션을 붙잡은 peer-hold와 그 아래를 찾는다
    /// (holder는 세션 이름을 `--env PEER_NAME=<이름>`으로 받는다).
    struct ProcessTable {
        private(set) var children: [pid_t: [pid_t]] = [:]
        private(set) var commands: [pid_t: String] = [:]

        init(psOutput: String) {
            for line in psOutput.split(whereSeparator: \.isNewline) {
                let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                guard fields.count == 3, let pid = pid_t(fields[0]), let ppid = pid_t(fields[1]) else { continue }
                children[ppid, default: []].append(pid)
                commands[pid] = String(fields[2])
            }
        }

        static func current() -> ProcessTable? {
            guard let result = try? SmSessionBridge.invoke("/bin/ps", ["-axo", "pid=,ppid=,command="],
                                                           environment: ProcessInfo.processInfo.environment, timeout: 5),
                  result.status == 0 else { return nil }
            return ProcessTable(psOutput: result.output)
        }

        /// 그 sm 세션을 붙잡은 peer-hold들.
        func holders(of name: String) -> [pid_t] {
            let marker = "--env PEER_NAME=\(name) "
            return commands.filter { $0.value.contains("peer-hold") && $0.value.contains(marker) }.map(\.key).sorted()
        }

        /// holder가 띄운 프로세스(셸 세션이면 그 셸).
        func heldChild(of name: String) -> pid_t? {
            holders(of: name).lazy.compactMap { children[$0]?.min() }.first
        }

        /// holder 아래의 모든 프로세스.
        func descendants(of name: String) -> [pid_t] {
            var found: [pid_t] = []
            var queue = holders(of: name)
            var seen = Set(queue)
            while let pid = queue.popLast() {
                for child in children[pid] ?? [] where seen.insert(child).inserted {
                    queue.append(child)
                    found.append(child)
                }
            }
            return found.sorted()
        }
    }

    /// 표면이 띄울 명령: 그 세션을 이 화면에 붙인다(끝나 있으면 sm-session이 먼저 되살리고, 잠들어 있으면 깨운다).
    /// `--no-screen`: 끝난 세션의 저장 화면을 attach가 칠하지 않는다 — 마지막 장면은 Fine이 덮개로 보인다.
    /// 깨어 있는 세션이면 지금 화면은 그대로 칠해진다(11/01 확인).
    static func attachCommand(_ name: String, executable: String) -> String {
        [executable, "attach", name, "--no-screen"].map(TerminalSession.shellQuoted).joined(separator: " ")
    }

    /// 화면이 보여야 할 세션 상태: asleep | stopped | waking | ready | tmux | gone. 블로킹(약 0.15초).
    static func state(_ name: String) -> String? {
        guard let executable,
              let result = try? invoke(executable, ["state", name, "--json"],
                                       environment: ProcessInfo.processInfo.environment, timeout: 10),
              result.status == 0 else { return nil }
        return parseState(result.output)
    }

    static func parseState(_ line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["state"] as? String
    }

    /// 세션이 끝날 때 남긴 마지막 화면 바이트(앱을 다시 켜 프레임이 없을 때 장면을 만든다). 블로킹.
    static func screen(_ name: String) -> Data? {
        guard let executable,
              let result = try? invokeData(executable, ["screen", name], timeout: 10),
              result.status == 0, !result.output.isEmpty else { return nil }
        return result.output
    }

    /// 화면에 보이는 동안의 세션 상태. 기기마다 `sm-session state - --watch --json` 하나를 공유해
    /// 탭이 여럿이어도 Python 감시 프로세스가 하나만 돈다. 구버전 세션 층이면 탭별 감시로 떨어진다.
    final class StateWatch {
        private let name: String
        private let host: String
        private let executable: String
        private let onState: (String) -> Void
        private let stateLock = NSLock()
        private var subscriptionID: UUID?
        private var fallbackProcess: Process?
        private var stopped = false

        init?(name: String, onState: @escaping (String) -> Void) {
            guard let executable = SmSessionBridge.executable else { return nil }
            let parts = name.split(separator: "@", maxSplits: 1).map(String.init)
            self.name = parts.first ?? name
            self.host = parts.count > 1 ? parts[1] : ""
            self.executable = executable
            self.onState = onState
            subscriptionID = StateHub.shared(host: host, executable: executable).subscribe(
                self.name,
                onState: { [weak self] state in
                    guard let self else { return }
                    self.stateLock.lock()
                    let isStopped = self.stopped
                    self.stateLock.unlock()
                    guard !isStopped else { return }
                    self.onState(state)
                },
                onUnsupported: { [weak self] in
                    guard let self else { return }
                    self.stateLock.lock()
                    let isStopped = self.stopped
                    self.subscriptionID = nil
                    self.stateLock.unlock()
                    guard !isStopped else { return }
                    self.startFallback(fullName: name)
                }
            )
        }

        private func startFallback(fullName: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["state", fullName, "--watch", "--json"]
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            let buffer = LineBuffer()
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
                let states = buffer.lines(adding: chunk).compactMap { SmSessionBridge.parseState(String(decoding: $0, as: UTF8.self)) }
                guard !states.isEmpty else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.stateLock.lock()
                    let isStopped = self.stopped
                    self.stateLock.unlock()
                    guard !isStopped else { return }
                    states.forEach { self.onState($0) }
                }
            }
            do {
                try process.run()
                stateLock.lock()
                let isStopped = stopped
                if !isStopped { fallbackProcess = process }
                stateLock.unlock()
                if isStopped {
                    (pipe.fileHandleForReading).readabilityHandler = nil
                    process.terminate()
                }
            } catch {}
        }

        func stop() {
            stateLock.lock()
            stopped = true
            let sub = subscriptionID
            subscriptionID = nil
            let proc = fallbackProcess
            fallbackProcess = nil
            stateLock.unlock()
            if let sub {
                StateHub.shared(host: host, executable: executable).unsubscribe(name, sub)
            }
            (proc?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            if proc?.isRunning == true { proc?.terminate() }
        }

        deinit { stop() }
    }

    private final class StateHub: @unchecked Sendable {
        private struct Subscriber {
            let onState: (String) -> Void
            let onUnsupported: () -> Void
        }

        private static let hubsLock = NSLock()
        private static var hubs: [String: StateHub] = [:]

        static func shared(host: String, executable: String) -> StateHub {
            let key = executable + "\u{0}" + host
            hubsLock.lock(); defer { hubsLock.unlock() }
            if let hub = hubs[key] { return hub }
            let hub = StateHub(host: host, executable: executable)
            hubs[key] = hub
            return hub
        }

        private let lock = NSLock()
        private let host: String
        private let executable: String
        private var subscribers: [String: [UUID: Subscriber]] = [:]
        private var last: [String: String] = [:]
        private var process: Process?
        private var input: FileHandle?
        private var restart: DispatchWorkItem?
        private var idleStop: DispatchWorkItem?
        private var unsupported = false

        private init(host: String, executable: String) {
            self.host = host
            self.executable = executable
        }

        func subscribe(_ name: String, onState: @escaping (String) -> Void, onUnsupported: @escaping () -> Void) -> UUID {
            let id = UUID()
            lock.lock()
            if unsupported {
                lock.unlock()
                DispatchQueue.main.async { onUnsupported() }
                return id
            }
            let first = subscribers[name]?.isEmpty ?? true
            subscribers[name, default: [:]][id] = Subscriber(onState: onState, onUnsupported: onUnsupported)
            idleStop?.cancel()
            idleStop = nil
            let cachedState = last[name]
            let needsStart = process == nil
            if needsStart {
                startLocked()
            } else if first {
                sendLocked("+" + name)
            }
            lock.unlock()
            if !needsStart && !first, let cachedState {
                DispatchQueue.main.async { onState(cachedState) }
            }
            return id
        }

        func unsubscribe(_ name: String, _ id: UUID) {
            lock.lock()
            guard subscribers[name]?.removeValue(forKey: id) != nil else { lock.unlock(); return }
            guard subscribers[name]?.isEmpty ?? true else { lock.unlock(); return }
            subscribers[name] = nil
            last[name] = nil
            sendLocked("-" + name)
            if subscribers.isEmpty { scheduleIdleStopLocked() }
            lock.unlock()
        }

        private func startLocked() {
            restart?.cancel()
            restart = nil
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["state", "-", "--watch", "--json"] + (host.isEmpty ? [] : ["--host", host])
            process.environment = ProcessInfo.processInfo.environment
            let output = Pipe(), input = Pipe()
            process.standardOutput = output
            process.standardInput = input
            process.standardError = FileHandle.nullDevice
            let lineBuffer = LineBuffer()
            let stateLock = NSLock()
            var heardAny = false
            let started = Date()
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
                let rows = lineBuffer.lines(adding: chunk).compactMap { line -> (String, String)? in
                    guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          let name = obj["name"] as? String, let state = obj["state"] as? String else { return nil }
                    return (name, state)
                }
                guard !rows.isEmpty else { return }
                stateLock.lock(); heardAny = true; stateLock.unlock()
                DispatchQueue.main.async {
                    rows.forEach { self?.deliver(name: $0.0, state: $0.1) }
                }
            }
            process.terminationHandler = { [weak self] ended in
                let status = ended.terminationStatus
                stateLock.lock(); let heard = heardAny; stateLock.unlock()
                guard let self else { return }
                self.lock.lock()
                guard self.process === process else { self.lock.unlock(); return }
                (process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
                self.process = nil
                self.input = nil
                guard !self.subscribers.isEmpty else { self.lock.unlock(); return }
                if !heard && status == 2 && Date().timeIntervalSince(started) < 10 {
                    self.unsupported = true
                    let all = self.subscribers.values.flatMap(\.values)
                    self.subscribers.removeAll()
                    self.lock.unlock()
                    DispatchQueue.main.async { all.forEach { $0.onUnsupported() } }
                    return
                }
                let delay: TimeInterval = heard ? 0.5 : 3
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    if !self.subscribers.isEmpty, self.process == nil { self.startLocked() }
                    self.lock.unlock()
                }
                self.restart = work
                self.lock.unlock()
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
            do {
                try process.run()
                self.process = process
                self.input = input.fileHandleForWriting
                subscribers.keys.sorted().forEach { sendLocked("+" + $0) }
            } catch {
                unsupported = true
                let all = subscribers.values.flatMap(\.values)
                subscribers.removeAll()
                DispatchQueue.main.async { all.forEach { $0.onUnsupported() } }
            }
        }

        private func deliver(name: String, state: String) {
            lock.lock()
            last[name] = state
            let handlers = subscribers[name]?.values.map(\.onState) ?? []
            lock.unlock()
            handlers.forEach { $0(state) }
        }

        private func sendLocked(_ line: String) {
            guard let input, let data = (line + "\n").data(using: .utf8) else { return }
            try? input.write(contentsOf: data)
        }

        private func scheduleIdleStopLocked() {
            idleStop?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                if self.subscribers.isEmpty { self.stopLocked() }
                self.lock.unlock()
            }
            idleStop = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        }

        private func stopLocked() {
            restart?.cancel(); restart = nil
            idleStop?.cancel(); idleStop = nil
            (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            try? input?.close()
            input = nil
            if process?.isRunning == true { process?.terminate() }
            process = nil
        }
    }

    private final class LineBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()

        func lines(adding chunk: Data) -> [Data] {
            lock.lock(); defer { lock.unlock() }
            buffer.append(chunk)
            var out: [Data] = []
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                out.append(Data(buffer[buffer.startIndex..<newline]))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            return out
        }
    }

    /// 보이지 않는 탭의 화면 글(`fine read`) — 그 탭은 붙어 있지 않다. `sm tail`은 이제 대화의 끝을 주므로
    /// 화면은 `--screen`으로 청하고, 그 옵션을 모르는 옛 세션 층이면 예전 호출로 떨어진다.
    static func tail(_ name: String, lines: Int) -> String? {
        guard let executable else { return nil }
        let environment = ProcessInfo.processInfo.environment
        for extra in [["--screen"], []] {
            if let result = try? invoke(executable, ["tail", name, "--lines", String(lines)] + extra,
                                        environment: environment, timeout: 10),
               result.status == 0 {
                return result.output
            }
        }
        return nil
    }

    /// 세션의 입력에 바이트를 넣는다(`fine send`·`fine keys`). 한 번의 `sm-session input` 호출로
    /// 전체 바이트를 보내며, `input`을 모르는 구버전 세션 층일 때만 기존 `keys` 경로로 떨어진다.
    static func input(_ name: String, _ data: Data, executable: String) throws {
        guard !data.isEmpty else { return }
        let env = ProcessInfo.processInfo.environment
        let result = try invoke(executable, ["input", name], environment: env, stdin: data, timeout: 15)
        if result.status == 0 { return }
        if result.error.contains("no command input") {
            guard let text = String(data: data, encoding: .utf8), !text.unicodeScalars.contains("\0") else {
                throw Failure(description: "입력이 UTF-8 글이 아니다(NUL은 세션 층으로 보낼 수 없다)")
            }
            let pieces = text.unicodeScalars.map { String($0) }
            let fallback = try invoke(executable, ["keys", name] + pieces, environment: env, timeout: 15)
            guard fallback.status == 0 else {
                throw Failure(description: fallback.error.isEmpty ? "sm-session keys 실패" : fallback.error)
            }
            return
        }
        throw Failure(description: result.error.isEmpty ? "sm-session input 실패" : result.error)
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// 세션을 띄운다(이미 돌고 있으면 그대로, 끝나 있으면 되살린다). 블로킹 — 메인 스레드에서 부르지 않는다.
    static func run(_ spawn: Spawn, environment: [String: String], executable: String) throws {
        let result = try invoke(executable, spawn.arguments, environment: environment, timeout: 40)
        guard result.status == 0 else {
            throw Failure(description: result.error.isEmpty ? "sm-session spawn 실패" : result.error)
        }
    }

    /// 에이전트를 실제로 끝낸다(탭을 닫을 때). 기다리지 않는다.
    static func stop(_ name: String) {
        DispatchQueue.global(qos: .utility).async { stopNow(name) }
    }

    /// 세션이 끝날 때까지 기다리는 stop(약 1초). 블로킹 — 메인 스레드에서 부르지 않는다. 이미 끝났으면 바로 돌아온다.
    static func stopNow(_ name: String) {
        guard let executable else { return }
        _ = try? invoke(executable, ["stop", name], environment: ProcessInfo.processInfo.environment, timeout: 20)
    }

    struct Row: Equatable {
        var name: String
        var status: String
        var kind: String?
        var session: String?
        var activeSession: String? = nil
    }

    /// Ask sm about this tab's session. Older session layers only support listing the full inventory.
    static func row(named name: String) -> Row? {
        guard let executable else { return nil }
        let environment = ProcessInfo.processInfo.environment
        let parts = name.split(separator: "@", maxSplits: 1).map(String.init)
        guard let session = parts.first else { return nil }
        let list = ["ls", "--json"] + (parts.count == 2 ? ["--host", parts[1]] : [])
        guard var result = try? invoke(executable, list + ["--name", session],
                                       environment: environment, timeout: 10) else { return nil }
        if result.status == 2, result.error.contains("unrecognized arguments: --name") {
            guard let legacy = try? invoke(executable, list, environment: environment,
                                           timeout: 10) else { return nil }
            result = legacy
        }
        guard result.status == 0 else { return nil }
        return parseRows(result.output).first { $0.name == session }
    }

    static func parseRows(_ output: String) -> [Row] {
        guard let data = output.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let list = (json as? [[String: Any]]) ?? ((json as? [String: Any])?["sessions"] as? [[String: Any]]) ?? []
        return list.compactMap { row in
            guard let name = row["name"] as? String else { return nil }
            let session = (row["session"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let active = row["active_session"] as? String
            let verified = row["status"] as? String == "running" && row["kind"] as? String == "claude"
                && active == session && active.flatMap(UUID.init(uuidString:)) != nil
            return Row(name: name, status: row["status"] as? String ?? "", kind: row["kind"] as? String, session: session,
                       activeSession: verified ? active : nil)
        }
    }

    static func confirmsPane(_ output: String, for target: String, localHost: String) -> Bool {
        struct Receipt: Decodable {
            let name, host, workspace, tab, pane: String
        }
        let parts = target.split(separator: "@", maxSplits: 1).map(String.init)
        guard let name = parts.first,
              let receipt = try? JSONDecoder().decode(Receipt.self, from: Data(output.utf8)) else { return false }
        return receipt.name.caseInsensitiveCompare(name) == .orderedSame
            && receipt.host == (parts.count == 2 ? parts[1] : localHost)
            && ![receipt.workspace, receipt.tab, receipt.pane].contains(where: \.isEmpty)
    }

    /// A successful CLI exit can also mean a workspace or a Fine tab was selected.
    /// Only an actual pane receipt authorizes detaching the source.
    static func reveal(_ name: String, completion: @escaping (String?) -> Void) {
        guard let cli = smCLI else { completion("sm CLI를 찾지 못했습니다"); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let local = (try? String(contentsOf: FinePaths.home.appendingPathComponent(".smux/hostname"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let host = local.flatMap { $0.isEmpty ? nil : $0 } ?? ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? "mac"
            let target = name.contains("@") ? name : name + "@" + host
            let failure: String?
            do {
                let result = try invoke(cli, ["reveal", target, "--sm-only", "--json"],
                                        environment: ProcessInfo.processInfo.environment, timeout: 20)
                if result.status != 0 {
                    failure = result.error.isEmpty ? "sm reveal 실패 (\(result.status))" : result.error
                } else if !confirmsPane(result.output, for: name, localHost: host) {
                    failure = "sm에서 \(target) 패널을 확인하지 못했습니다"
                } else { failure = nil }
            } catch { failure = String(describing: error) }
            DispatchQueue.main.async { completion(failure) }
        }
    }

    private static func invokeData(_ executable: String, _ arguments: [String],
                                   timeout: TimeInterval) throws -> (status: Int32, output: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        var output = Data()
        let read = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { output = out.fileHandleForReading.readDataToEndOfFile(); read.signal() }
        if read.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            throw Failure(description: "sm-session \(arguments.first ?? "") 시간 초과")
        }
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    private static func invoke(_ executable: String, _ arguments: [String], environment: [String: String],
                               stdin inputData: Data? = nil, timeout: TimeInterval) throws -> (status: Int32, output: String, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let inputPipe = inputData.map { _ in Pipe() }
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        // 끝남은 terminationHandler로 받는다. 다른 스레드에서 waitUntilExit로 기다리면 이미 끝난 프로세스를 놓치고
        // 영영 돌아오지 않을 때가 있다 — 12/01 그런 스레드 57개가 GCD 풀(64)을 채워 제어 소켓(fine CLI)이 답을 못 했다.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        if let inputData, let inputPipe {
            let writer = inputPipe.fileHandleForWriting
            DispatchQueue.global(qos: .userInitiated).async {
                try? writer.write(contentsOf: inputData)
                try? writer.close()
            }
        }
        // 출력은 뒤에서 읽는다 — 파이프가 차서 멈추지 않게, 그리고 시간 제한이 읽기에 막히지 않게.
        var output = Data(), error = Data()
        let reads = DispatchGroup()
        reads.enter()
        DispatchQueue.global().async { output = out.fileHandleForReading.readDataToEndOfFile(); reads.leave() }
        reads.enter()
        DispatchQueue.global().async { error = err.fileHandleForReading.readDataToEndOfFile(); reads.leave() }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = exited.wait(timeout: .now() + 2)
            throw Failure(description: "\((executable as NSString).lastPathComponent) \(arguments.first ?? "") 시간 초과")
        }
        _ = reads.wait(timeout: .now() + 2)
        return (process.terminationStatus,
                String(decoding: output, as: UTF8.self),
                String(decoding: error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
