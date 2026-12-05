import Foundation

/// 탭의 agy가 지금 쓰고 있는 대화. agy는 대화마다 ~/.gemini/antigravity-cli/conversations/<id>.db를
/// 열어 두므로, 그 프로세스가 쓰기로 연 파일이 곧 대화 ID다(Codex의 rollout 파일과 같은 방식).
///
/// 시각으로 짐작하지 않는다: 12/05 "탭이 뜬 뒤 생긴 대화 파일"로 찾게 했더니, Fine 재시작으로
/// 다시 붙은 탭이 옆 탭이 방금 만든 대화를 자기 것으로 집었다.
enum AgySessionResolver {
    /// sm 세션이면 agy는 탭의 프로세스 그룹 밖, 그 이름의 peer-hold 아래에 있다.
    /// Orchestrator 모델은 하위 에이전트 대화를 같은 프로세스에서 함께 연다. 부모가 있는 대화는 뺀다.
    static func conversationID(
        heldName: String?, processIdentifier: pid_t, store: HarnessSessionStore = .local
    ) -> String? {
        guard let output = lsofOutput(heldName: heldName, processIdentifier: processIdentifier) else { return nil }
        return conversationID(fromLsofOutput: output, children: { store.agyChildConversations(among: $0) })
    }

    private static func lsofOutput(heldName: String?, processIdentifier: pid_t) -> String? {
        if let heldName {
            guard !heldName.contains("@"),
                  let table = run("/bin/ps", ["-axo", "pid=,ppid=,command="]) else { return nil }
            let pids = agyProcesses(heldName: heldName, psOutput: table)
            guard !pids.isEmpty,
                  let output = run("/usr/sbin/lsof", ["-a", "-p", pids.map(String.init).joined(separator: ","), "-Ffan"])
            else { return nil }
            return output
        }
        guard processIdentifier > 0, getpgid(processIdentifier) == processIdentifier,
              let output = run("/usr/sbin/lsof", ["-a", "-g", String(processIdentifier), "-Ffan"])
        else { return nil }
        return output
    }

    /// `ps -axo pid=,ppid=,command=` 표에서 그 sm 세션의 peer-hold 아래 있는 agy 프로세스들.
    static func agyProcesses(heldName: String, psOutput: String) -> [pid_t] {
        var children: [pid_t: [pid_t]] = [:]
        var commands: [pid_t: String] = [:]
        for line in psOutput.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = pid_t(fields[0]), let ppid = pid_t(fields[1]) else { continue }
            children[ppid, default: []].append(pid)
            commands[pid] = String(fields[2])
        }
        let marker = "--env PEER_NAME=\(heldName) "
        let holders = commands.filter { $0.value.contains("peer-hold") && $0.value.contains(marker) }.map(\.key)
        var found: [pid_t] = []
        var queue = holders
        var seen = Set(queue)
        while let pid = queue.popLast() {
            for child in children[pid] ?? [] where seen.insert(child).inserted {
                queue.append(child)
                let executable = commands[child]?.split(separator: " ").first.map(String.init) ?? ""
                if URL(fileURLWithPath: executable).lastPathComponent == "agy" { found.append(child) }
            }
        }
        return found.sorted()
    }

    static func conversationID(
        fromLsofOutput output: String,
        children: (Set<String>) -> Set<String> = { _ in [] }
    ) -> String? {
        var writable = false
        var candidates = Set<String>()
        for line in output.split(whereSeparator: \.isNewline) {
            if line.first == "p" || line.first == "f" { writable = false }
            if line.first == "a" { writable = line == "aw" || line == "au" }
            guard writable, line.first == "n" else { continue }
            let path = String(line.dropFirst())
            guard path.contains("/antigravity-cli/conversations/"), path.hasSuffix(".db") else { continue }
            let id = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            if UUID(uuidString: id) != nil { candidates.insert(id.lowercased()) }
        }
        if candidates.count > 1 { candidates.subtract(children(candidates)) }
        // 대화를 바꾸는 순간이나, 하위 대화의 요약이 아직 안 쓰였을 때는 둘이 겹친다.
        // 하나로 갈릴 때까지 지금 ID를 지킨다.
        return candidates.count == 1 ? candidates.first : nil
    }

    private static func run(_ executable: String, _ arguments: [String]) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}
