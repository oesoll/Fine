import Darwin
import Foundation

/// 명령 셸 탭 안에서 돌던 하니스와 그 대화. 셸(zsh)이 통째로 사라졌다가 새 셸로 다시 뜨면(재부팅, holder가
/// 죽음, 세션 층이 없는 맥에서 Fine을 다시 띄움) 새 셸에서 같은 대화를 다시 연다. 탭 스냅샷에 저장된다.
struct ShellAgent: Codable, Equatable {
    var harness: QuickHarness
    var conversationID: String
    /// 하니스가 돌던 폴더. Claude는 대화를 폴더별로 찾으므로 여기로 옮겨서 연다.
    var directory: String
    /// 새 셸에 칠 한 줄(\`cd … && agy --conversation …\`).
    var command: String
    /// 이 하니스를 띄운 셸 프로세스(pid@시작 시각). 지금 셸과 다르면 셸이 바뀐 것이다.
    var shell: String
}

/// 셸 탭이 몇 초마다 보는 것과, 그걸로 무엇을 할지.
///
/// 다시 여는 조건은 "셸이 바뀌었다" 하나다. 같은 셸에서 하니스만 없어졌으면 사용자가 끈 것이므로 기록을 지운다.
/// 하니스가 앞에 있는 동안 몇 초 간격으로 적으므로, 띄운 지 몇 초 안에 셸이 사라진 하니스는 다시 열지 못한다.
/// 다시 여는 하니스는 대화 ID를 프로세스로 확인할 수 있는 Claude·Codex·Antigravity뿐이다. OpenCode·omp는 같은 폴더의
/// 최신 대화를 짐작하는 수밖에 없어 다른 대화를 열 수 있으므로 넣지 않았다 — 확인할 길이 생기면 resolve에 더한다.
enum ShellAgentWatch {
    enum Foreground: Equatable {
        /// 셸이 입력을 기다린다.
        case prompt
        /// 하니스가 앞에 있다. 대화를 아직 못 찾았으면 nil.
        case agent(ShellAgent?)
        /// 하니스가 아닌 프로그램이 앞에 있다.
        case other
    }

    struct Sample: Equatable {
        var shell: String
        var shellAge: TimeInterval
        var foreground: Foreground
    }

    enum Action: Equatable {
        case none
        case record(ShellAgent)
        case clear
        case resume(ShellAgent)
    }

    /// 새 셸이 rc 파일을 읽는 동안은 치지 않는다(치면 대개 입력 버퍼에 남지만 일부 설정은 버린다).
    static let promptSettle: TimeInterval = 1.5
    /// 새 셸이 뜨는 동안 잠깐 앞에 오는 명령(compinit, brew shellenv …)을 "사용자가 다른 일을 시작했다"로 읽지 않게.
    static let startupSettle: TimeInterval = 10

    static func decide(record: ShellAgent?, sample: Sample) -> Action {
        switch sample.foreground {
        case .agent(let found?):
            return found == record ? .none : .record(found)
        case .agent(nil):
            return .none
        case .prompt:
            guard let record else { return .none }
            if record.shell == sample.shell { return .clear }   // 같은 셸: 사용자가 하니스를 끝냈다
            return sample.shellAge >= promptSettle ? .resume(record) : .none
        case .other:
            guard let record else { return .none }
            if record.shell != sample.shell, sample.shellAge < startupSettle { return .none }
            return .clear   // 다른 프로그램이 터미널을 쥐었다 — 그 위에 치지 않는다
        }
    }

    /// argv가 어떤 하니스인가, 그리고 하니스 낱말의 위치(그 뒤가 하니스의 인자다). \`node …/codex\`처럼
    /// 인터프리터가 띄운 스크립트면 스크립트 이름으로 본다. ccv·ccx는 Claude·Codex의 런처다.
    static func harness(arguments: [String]) -> (harness: QuickHarness, index: Int)? {
        guard let first = arguments.first else { return nil }
        var index = 0
        if interpreters.contains(word(first)) {
            guard let script = arguments.indices.dropFirst().first(where: { !arguments[$0].hasPrefix("-") }) else {
                return nil
            }
            index = script
        }
        switch word(arguments[index]) {
        case "claude", "ccv", "ccvv": return (.claude, index)
        case "codex", "ccx": return (.codex, index)
        case "agy": return (.agy, index)
        default: return nil
        }
    }

    private static let interpreters: Set<String> = ["sh", "bash", "zsh", "dash", "node", "bun", "deno", "python", "python3"]

    private static func word(_ value: String) -> String {
        (value as NSString).lastPathComponent.lowercased()
    }

    /// 새 셸에 칠 한 줄. 사용자가 준 권한·모델 선택은 그대로 옮기고, 처음 프롬프트처럼 다시 보내면 안 되는 것은 뺀다.
    /// 하니스는 셸의 자식으로 띄운다(\`exec\` 없이) — 끝나면 셸로 돌아온다.
    static func command(harness: QuickHarness, conversationID: String, directory: String, flags: [String],
                        usesCcv: Bool) -> String? {
        let words: [String]
        switch harness {
        case .claude:
            var options = kept(flags, alone: ["--dangerously-skip-permissions", "--allow-dangerously-skip-permissions"],
                               valued: ["--model", "--effort", "--permission-mode"])
            // ccv의 -y(·-ry)는 claude의 --dangerously-skip-permissions다. 긴 이름은 ccv도 claude에 그대로 넘긴다.
            if flags.contains(where: { ["-y", "-ry", "-yr"].contains($0) }),
               !options.contains("--dangerously-skip-permissions") {
                options.insert("--dangerously-skip-permissions", at: 0)
            }
            words = [usesCcv ? "ccv" : "claude"] + options + ["--resume", conversationID]
        case .codex:
            words = ["codex", "resume", conversationID]
                + kept(flags, alone: ["--dangerously-bypass-approvals-and-sandbox", "--yolo", "--full-auto"],
                       valued: ["--model", "-m", "--sandbox", "-s", "--ask-for-approval", "-a"])
        case .agy:
            words = ["agy", "--conversation", conversationID]
                + kept(flags, alone: ["--dangerously-skip-permissions", "--sandbox"],
                       valued: ["--model", "--mode", "--effort", "--agent"])
        case .opencode, .omp, .freehand:
            return nil
        }
        return "cd -- \(TerminalSession.shellQuoted(directory)) && "
            + words.map(TerminalSession.shellQuoted).joined(separator: " ")
    }

    /// 플래그 중 옮길 것만. \`--model x\`와 \`--model=x\` 둘 다. \`--\` 뒤(프롬프트)는 보지 않는다.
    static func kept(_ flags: [String], alone: Set<String>, valued: Set<String>) -> [String] {
        var out: [String] = []
        var index = 0
        while index < flags.count {
            let flag = flags[index]
            if flag == "--" { break }
            if alone.contains(flag) {
                if !out.contains(flag) { out.append(flag) }
            } else if flag.hasPrefix("-"), let equals = flag.firstIndex(of: "="),
                      valued.contains(String(flag[..<equals])) {
                out.append(flag)
            } else if valued.contains(flag), index + 1 < flags.count {
                out += [flag, flags[index + 1]]
                index += 1
            }
            index += 1
        }
        return out
    }
}

/// 셸 탭의 프로세스를 들여다본다. 탭마다 하나이고 그 탭의 감시 큐에서만 부른다(캐시를 가진다).
/// 셸 찾기를 빼면 모두 프로세스 안의 sysctl이라 몇 초마다 불러도 하위 프로세스를 띄우지 않는다.
/// 대화 ID 확인(Codex·agy는 lsof)은 앞 프로세스 그룹이 바뀌었거나 아직 못 찾았을 때만 한다.
final class ShellAgentProbe: @unchecked Sendable {
    private var shell: (pid: pid_t, started: TimeInterval)?
    private var locateFailedAt: Date?
    private var resolved: (group: String, agent: ShellAgent?, at: Date, attempts: Int)?

    /// heldName: holder가 붙잡은 셸이면 그 sm 세션 이름(holder의 자식이 셸이다).
    /// foreground: 직접 띄운 셸이면 그 표면의 앞 프로세스(login 바로 아래가 셸이다).
    func sample(heldName: String?, foreground: pid_t?, usesCcv: Bool, now: Date = Date()) -> ShellAgentWatch.Sample? {
        guard let pid = locateShell(heldName: heldName, foreground: foreground, now: now),
              let shell = ShellProcess.info(pid) else { return nil }
        let identity = "\(shell.pid)@\(String(format: "%.6f", shell.started))"
        let age = now.timeIntervalSince1970 - shell.started
        let group = shell.tpgid
        guard group > 0, group != shell.pgid else {
            resolved = nil
            return .init(shell: identity, shellAge: age, foreground: .prompt)
        }
        // 그룹 리더(셸이 띄운 프로세스)를 먼저 본다 — 하니스가 도구로 띄운 다른 하니스를 그것으로 읽지 않게.
        let members = ShellProcess.group(group).sorted { ($0 == group) == ($1 == group) ? $0 < $1 : $0 == group }
        let processes = members.compactMap { pid in ShellProcess.arguments(pid).map { (pid: pid, arguments: $0) } }
        guard let harness = processes.lazy.compactMap({ ShellAgentWatch.harness(arguments: $0.arguments)?.harness }).first
        else {
            resolved = nil
            return .init(shell: identity, shellAge: age, foreground: .other)
        }
        let key = "\(group)@\(ShellProcess.info(group)?.started ?? 0)"
        if let resolved, resolved.group == key {
            // 찾은 대화는 30초마다 다시 확인한다(/clear·/resume으로 바뀐다). 못 찾았으면 처음 1분은 5초, 그 뒤 30초.
            let wait: TimeInterval = resolved.agent != nil || resolved.attempts >= 12 ? 30 : 0
            if now.timeIntervalSince(resolved.at) < wait {
                return .init(shell: identity, shellAge: age, foreground: .agent(resolved.agent))
            }
        }
        let agent = Self.resolve(harness: harness, group: group, processes: processes, shell: identity, usesCcv: usesCcv)
        let attempts = resolved?.group == key ? (resolved?.attempts ?? 0) + 1 : 1
        resolved = (key, agent, now, attempts)
        return .init(shell: identity, shellAge: age, foreground: .agent(agent))
    }

    private func locateShell(heldName: String?, foreground: pid_t?, now: Date) -> pid_t? {
        if let cached = shell, let info = ShellProcess.info(cached.pid), info.started == cached.started {
            return cached.pid
        }
        shell = nil
        var found: pid_t?
        if let heldName {
            // 세션이 끝나 있으면 holder가 없다. 그동안 ps를 5초마다 띄우지 않게 30초 쉰다.
            if let failed = locateFailedAt, now.timeIntervalSince(failed) < 30 { return nil }
            found = SmSessionBridge.ProcessTable.current()?.heldChild(of: heldName)
        } else if let foreground {
            found = ShellProcess.loginChild(from: foreground)
        }
        guard let found, let info = ShellProcess.info(found) else {
            if heldName != nil { locateFailedAt = now }
            return nil
        }
        locateFailedAt = nil
        shell = (found, info.started)
        return found
    }

    private static func resolve(harness: QuickHarness, group: pid_t,
                                processes: [(pid: pid_t, arguments: [String])],
                                shell: String, usesCcv: Bool) -> ShellAgent? {
        let candidates = processes.filter { ShellAgentWatch.harness(arguments: $0.arguments)?.harness == harness }
        var conversation: (id: String, directory: String, process: (pid: pid_t, arguments: [String]))?
        switch harness {
        case .claude:
            // Claude는 자기 pid로 등록부(~/.claude/sessions/<pid>.json)를 쓴다 — 대화와 폴더가 함께 있다.
            for process in candidates {
                if let record = QuickSessionTitleResolver.record(processIdentifier: process.pid) {
                    conversation = (record.sessionId, record.cwd, process)
                    break
                }
            }
        case .codex, .agy:
            let id = harness == .codex
                ? CodexSessionResolver.sessionId(processIdentifier: group)
                : AgySessionResolver.conversationID(heldName: nil, processIdentifier: group)
            if let id, let process = candidates.last, let directory = ShellProcess.directory(process.pid) {
                conversation = (id, directory, process)
            }
        case .opencode, .omp, .freehand:
            return nil
        }
        guard let conversation,
              let index = ShellAgentWatch.harness(arguments: conversation.process.arguments)?.index,
              let command = ShellAgentWatch.command(
                harness: harness, conversationID: conversation.id, directory: conversation.directory,
                flags: Array(conversation.process.arguments.dropFirst(index + 1)), usesCcv: usesCcv)
        else { return nil }
        return ShellAgent(harness: harness, conversationID: conversation.id, directory: conversation.directory,
                          command: command, shell: shell)
    }
}

/// 이 맥의 프로세스 한 개를 sysctl·libproc으로 본다(하위 프로세스를 띄우지 않는다).
enum ShellProcess {
    struct Info: Equatable {
        var pid: pid_t
        var ppid: pid_t
        var pgid: pid_t
        /// 그 프로세스의 터미널에서 지금 앞에 있는 프로세스 그룹.
        var tpgid: pid_t
        var started: TimeInterval
        var name: String
    }

    static func info(_ pid: pid_t) -> Info? {
        guard pid > 0 else { return nil }
        var process = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &process, &size, nil, 0) == 0, size > 0,
              process.kp_proc.p_pid == pid, process.kp_proc.p_stat != SZOMB else { return nil }
        let start = process.kp_proc.p_un.__p_starttime
        let name = withUnsafeBytes(of: process.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return Info(pid: pid, ppid: process.kp_eproc.e_ppid, pgid: process.kp_eproc.e_pgid,
                    tpgid: process.kp_eproc.e_tpgid,
                    started: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000, name: name)
    }

    /// 그 프로세스 그룹의 구성원.
    static func group(_ pgid: pid_t) -> [pid_t] {
        guard pgid > 0 else { return [] }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PGRP, pgid]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 4)
        size = processes.count * stride
        guard sysctl(&mib, u_int(mib.count), &processes, &size, nil, 0) == 0 else { return [] }
        return processes.prefix(size / stride).filter { $0.kp_proc.p_stat != SZOMB }.map(\.kp_proc.p_pid).filter { $0 > 0 }
    }

    /// 그 프로세스의 argv(KERN_PROCARGS2).
    static func arguments(_ pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let count = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }   // 실행 파일 경로
        while index < size, buffer[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < Int(count), index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments.isEmpty ? nil : arguments
    }

    /// 그 프로세스의 작업 폴더.
    static func directory(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// 직접 띄운 탭: libghostty가 띄운 \`login\` 바로 아래가 셸이다. 앞 프로세스에서 거슬러 올라간다.
    static func loginChild(from pid: pid_t) -> pid_t? {
        var current = pid
        for _ in 0..<32 {
            guard let process = Self.info(current), process.ppid > 1, let parent = Self.info(process.ppid) else { return nil }
            if parent.name == "login" { return current }
            current = process.ppid
        }
        return nil
    }
}
