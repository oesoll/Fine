import Foundation

// fine — Fine CLI. 앱의 제어 소켓(~/.fine/control.sock)에 JSON 한 줄을 보내고
// 응답을 사람이 읽기 좋게, 또는 --json으로 그대로 출력한다. 앱이 안 떠 있으면 띄우고 기다린다.

let dataHome = ProcessInfo.processInfo.environment["FINE_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory()
let socketPath = (dataHome as NSString).appendingPathComponent(".fine/control.sock")
let bundleID = "com.seol.fine"

let usage = """
fine — Fine을 터미널에서 조작한다

  fine windows                              창 목록
  fine window new                           새 창
  fine window focus|close <win>             창 앞으로/닫기

  fine list [--harness H] [-n N]            최근 대화 (claude|codex|freehand|opencode|agy)
  fine new [--harness H] [--account ID] [--model M] [--effort E] [--proxy] [--top] [prompt…]
                                            새 대화 (지정 안 한 값은 컴포저의 현재 기본값)
  fine shell [--top]                        빈 셸 탭 (대화·모델 없음; read/send/keys로 다룬다, msg는 안 된다)
  fine resume <session-id> [--harness H]    대화 이어서 열기
  fine hide|unhide <session-id>             최근 목록에서 숨기기/되돌리기 (대화 파일은 그대로)
  fine hidden                               숨긴 대화 ID 목록
  fine find <설명…> [--dry-run]              찾기 모드: Haiku가 최근 대화에서 골라 연다 (열린 탭이면 그 탭으로)
  fine restart <tab> [--model M] [--effort E]
                                            같은 대화를 다른 모델로 재시작

  fine tabs                                 탭 목록 (모든 창)
  fine tab select|close <tab>               탭 선택/닫기
  fine tab next|prev                        다음/이전 탭
  fine tab move <tab> <index|+1|-1>         탭 순서 이동
  fine move <tab> sm                        이 탭의 에이전트를 sm 패널로 옮긴다 (sm 모드, 대화는 그대로)
  fine attach <NAME[@HOST]> [--harness H] [--top]
                                            sm 세션을 Fine 탭으로 가져온다 (sm 패널 → Fine). Fine 탭 안에서
                                            부르면 그 탭 아래 하위 탭으로 붙는다 (--top이면 맨 위 탭)
  fine rename <tab> <name>                  탭 이름 바꾸기 (auto면 자동 제목으로)
  fine home                                 홈(새 대화 화면)으로

  fine read <tab> [lines]                   탭 화면 읽기 (치기 전에 먼저 — 읽기 가드)
  fine send <tab> <text>                    탭에 글자 입력 (헤더·Enter 없음)
  fine keys <tab> <key…>                    특수키 (Enter, Escape, Tab, C-c, Up …)
  fine msg <tab> <text>                     [from 나] 꼬리표를 붙여 입력 (읽기 → msg → 읽기 → keys Enter)
  fine transcript <tab> [-n N]              대화 본문 (하네스 transcript에서 구조화)
  fine id                                   이 탭의 fine:<UUID> 주소 (FINE_TAB_ID)
  fine resolve <target>                    고정 주소(fine:<UUID>)로 해석
  fine trust|untrust <target>               다른 창의 탭에 치는 것을 승인/해제

  fine models [--harness H]                 하네스가 아는 모델·effort
  fine state                                window-states.json 덤프
  fine appearance [system|light|dark]       외형 조회/변경 (즉시 적용)
  fine appearance toggle                    토글과 같이 파문으로 뒤집기 (걸린 시간 ms 보고)
  fine doctor                               준비 상태와 빠진 것을 채우는 명령
  fine theme <tab>                          그 탭의 터미널이 실제로 쓰는 색
  fine ping

  fine notify <message> [--id task] [--state waiting|blocked|working|done|error]
                          [--title title] [--host mac]
  fine notifications [list|show|status|dismiss <id>|open <id>]

옵션: --json (원본 JSON), -w/--window <index|id 접두사|front>, --no-focus
--no-focus: 창을 앞으로 올리지 않고, new·shell·resume·attach는 보던 탭을 그대로 둔 채 새 탭을 뒤에 연다
<win>은 index / id 접두사 / front, <tab>은 index / 이름 / session-id / id 접두사
--model default 는 "기본 (터미널과 동일)"

치기 전에 읽는다: send·keys·msg는 같은 발신자의 앞선 read 하나를 소비하고, 읽은 지 600초가 지났거나 탭의
프로세스가 바뀌었으면 거부된다. 선택·승인 화면에 보지 않고 친 Enter가 사람의 결정을 대신하지 않게 하려는 것이다.
같은 Fine 창 안은 자유롭고, 다른 창의 탭은 사용자 승인 뒤 fine trust <tab>. 메시지를 받은 탭은 승인 없이 답장한다.
첫 메시지에만 답장 명령이 붙는다. 기록은 ~/.fine/bridge.
sm 세션을 보는 Fine 탭(tab list의 smSession)에는 msg가 peer say로 간다 — 읽기도 Enter도 필요 없다.
대상: Fine 탭 이름/index/ID, fine:<UUID 접두사>(유일해야 한다). %pane, tmux:라벨, host:대상(arch:라벨,
mac:fine:<UUID>)은 tmux-bridge가 PATH에 있을 때만 그쪽으로 넘긴다. 다른 기계의 에이전트에게는 peer say NAME@HOST.
"""

struct CLIError: Error { let message: String }

/// Whether a running Fine holds the socket's lock (it does for as long as it runs; see ControlServer.start).
func fineHoldsTheSocket() -> Bool {
    let fd = open(socketPath + ".lock", O_RDWR | O_CLOEXEC)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    if flock(fd, LOCK_EX | LOCK_NB) == 0 { flock(fd, LOCK_UN); return false }
    return errno == EWOULDBLOCK
}

func send(_ command: String, _ args: [String: Any]) throws -> [String: Any] {
    if !FileManager.default.fileExists(atPath: socketPath) && fineHoldsTheSocket() {
        // Fine runs but its socket name is gone (something removed it). Launching only brought the running Fine
        // forward, and the command failed with nothing to say why, again and again (12/08 sm feedback). Fine binds
        // the name again within seconds; wait for that, else say what happened.
        let deadline = Date().addingTimeInterval(8)
        while !FileManager.default.fileExists(atPath: socketPath) && Date() < deadline { usleep(200_000) }
        guard FileManager.default.fileExists(atPath: socketPath) else {
            throw CLIError(message: "Fine is running but its control socket \(socketPath) is gone: something removed it while Fine ran, and this Fine does not bind it again by itself. Quit and reopen Fine to bring it back (tabs that are sm sessions keep running).")
        }
    }
    if !FileManager.default.fileExists(atPath: socketPath) {
        FileHandle.standardError.write("fine: Fine not running — launching…\n".data(using: .utf8)!)
        let open = Process(); open.executableURL = URL(fileURLWithPath: "/usr/bin/open"); open.arguments = ["-g", "-b", bundleID]
        try open.run(); open.waitUntilExit()
        let deadline = Date().addingTimeInterval(15)
        while !FileManager.default.fileExists(atPath: socketPath) && Date() < deadline { usleep(200_000) }
        usleep(300_000)   // 첫 창의 ContentView가 WindowOpener를 등록할 시간
    }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw CLIError(message: "socket: \(String(cString: strerror(errno)))") }
    defer { close(fd) }
    var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(socketPath.utf8CString)
    guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { throw CLIError(message: "socket path is too long") }
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
    let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    guard rc == 0 else { throw CLIError(message: "cannot connect to \(socketPath): \(String(cString: strerror(errno))) — is Fine (with control server) running?") }
    var payload = try JSONSerialization.data(withJSONObject: ["command": command, "args": args])
    payload.append(UInt8(ascii: "\n"))
    payload.withUnsafeBytes { raw in _ = write(fd, raw.baseAddress!, raw.count) }
    var data = Data(); var buf = [UInt8](repeating: 0, count: 65536)
    while true { let n = read(fd, &buf, buf.count); if n <= 0 { break }; data.append(buf, count: n); if data.last == UInt8(ascii: "\n") { break } }
    // Nothing back: Fine closed the connection without answering, which a Fine quitting or restarting does to every
    // request still open. The bare "Unable to parse empty data" said nothing of that (12/09 sm feedback).
    guard !String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw CLIError(message: "Fine closed the connection without answering \(command): it quit or restarted while the request ran, or failed handling it. Run it again; fine ping shows whether Fine is up.")
    }
    guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        throw CLIError(message: "Fine's answer to \(command) is not JSON: \(String(decoding: data.prefix(200), as: UTF8.self))")
    }
    if obj["ok"] as? Bool != true { throw CLIError(message: obj["error"] as? String ?? "unknown error") }
    return obj
}

// MARK: - 탭 화면 메시징 (TabMessaging.swift)

/// PATH에 있는 실행 파일. tmux-bridge는 SEOL의 개인 도구라 공개 설치에는 없다.
func executableOnPath(_ name: String) -> String? {
    (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        .map { String($0) + "/" + name }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// tmux 패널·다른 호스트 주소는 tmux-bridge의 일이다. 있으면 그대로 넘기고, 없으면 무엇이 필요한지 말한다.
func bridge(_ command: String, _ target: String, _ arguments: [String]) throws -> Never {
    guard let tmuxBridge = executableOnPath("tmux-bridge") else {
        throw CLIError(message: """
            \(target) is a tmux or remote address, and reaching those needs tmux-bridge on PATH (not part of the \
            seol install). Fine tabs work without it: use the tab's name or fine:<id> (see fine tabs). For an agent on \
            another machine, use peer say NAME@HOST.
            """)
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tmuxBridge)
    process.arguments = [command, target] + arguments
    process.standardInput = FileHandle.standardInput
    process.standardOutput = FileHandle.standardOutput
    process.standardError = FileHandle.standardError
    try process.run()
    process.waitUntilExit()
    exit(process.terminationStatus)
}

func peerExecutable() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return [home + "/.smux/bin/peer", home + "/.local/bin/peer", "/opt/homebrew/bin/peer", "/usr/local/bin/peer"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

func messenger() -> TabMessenger {
    let sender = MessageSender(environment: ProcessInfo.processInfo.environment)
    let directory = URL(fileURLWithPath: dataHome).appendingPathComponent(".fine/bridge", isDirectory: true)
    let peerSay: ((String, String) throws -> Void)? = peerExecutable().map { peer in
        { name, text in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: peer)
            process.arguments = ["say", name, text]
            try process.run(); process.waitUntilExit()
            if process.terminationStatus != 0 { throw CLIError(message: "peer say \(name) failed") }
        }
    }
    return TabMessenger(rpc: { command, args in try send(command, args)["result"] ?? NSNull() },
                        guards: TabGuards(directory: directory, sender: sender.key),
                        sender: sender, peerSay: peerSay)
}

/// read/send/keys/msg/resolve/trust/untrust. Fine 탭은 앱이, 나머지 주소는 tmux-bridge가 맡는다.
func runMessaging(_ group: String, _ shown: String, _ rest: [String]) throws -> Never {
    let bridgeCommand = group == "send" ? "type" : group
    switch MessageTarget(shown) {
    case .bridge(let target):
        try bridge(bridgeCommand, target, ["send", "msg", "message"].contains(group) ? [rest.joined(separator: " ")] : rest)
    case .fineTab(let query, let address):
        let fine = messenger()
        let tab = try fine.tab(query, address: address)
        switch group {
        case "read":
            guard let lines = Int(rest.first ?? "50") else { throw CLIError(message: "usage: fine read <tab> [lines]") }
            print(try fine.read(tab, lines: lines))
        case "send": try fine.type(tab, shown: shown, text: rest.joined(separator: " "))
        case "keys": try fine.keys(tab, shown: shown, keys: rest)
        case "msg", "message":
            if case .peer(let name) = try fine.message(tab, shown: shown, text: rest.joined(separator: " ")) {
                FileHandle.standardError.write(Data("fine: sent to sm session \(name) with peer (no Enter needed)\n".utf8))
            }
        case "resolve": print(tab.address)
        case "trust": try fine.guards.trust(tab); print("trusted \(tab.address)")
        case "untrust": fine.guards.untrust(tab); print("untrusted \(tab.address)")
        default: throw CLIError(message: "unknown command: \(group)")
        }
    }
    exit(0)
}

// MARK: - 인자 파싱

do {
    if try handleAttentionCLI(Array(CommandLine.arguments.dropFirst())) { exit(0) }
} catch {
    FileHandle.standardError.write(Data("fine: \(error)\n".utf8))
    exit(1)
}

var argv = Array(CommandLine.arguments.dropFirst())
var wantJSON = false
var windowArg: String?
var noFocus = false
var positional: [String] = []
var flags: [String: String] = [:]
var i = 0
while i < argv.count {
    let a = argv[i]
    // Once a messaging target is parsed, remaining argv is literal payload.
    if ["send", "msg", "message", "keys"].contains(positional.first ?? ""), positional.count >= 2 {
        positional.append(a); i += 1; continue
    }
    switch a {
    case "--json": wantJSON = true
    case "--no-focus": noFocus = true
    case "-w", "--window": i += 1; windowArg = i < argv.count ? argv[i] : nil
    case "--proxy": flags["proxy"] = "true"
    case "--top": flags["top"] = "true"
    case "--dry-run": flags["dry-run"] = "true"
    case "--harness", "--account", "--model", "--effort", "-n", "--limit":
        i += 1; flags[a.hasPrefix("--") ? String(a.dropFirst(2)) : "limit"] = i < argv.count ? argv[i] : ""
    case "-h", "--help", "help": print(usage); exit(0)
    default: positional.append(a)
    }
    i += 1
}
guard let group = positional.first else { print(usage); exit(1) }
let sub = positional.count > 1 ? positional[1] : nil
let rest = Array(positional.dropFirst(2))
var args: [String: Any] = [:]
if let windowArg { args["window"] = windowArg }
if noFocus { args["focus"] = false }
if let h = flags["harness"] { args["harness"] = h }

func need(_ n: Int, _ what: String) throws -> [String] {
    guard rest.count >= n else { throw CLIError(message: "usage: \(what)") }
    return rest
}

func modelFlags() {
    if let m = flags["model"] { args["model"] = m }
    if let e = flags["effort"] { args["effort"] = e }
}

let command: String
do {
    switch (group, sub) {
    case ("id", _):
        guard let raw = ProcessInfo.processInfo.environment["FINE_TAB_ID"], let tab = UUID(uuidString: raw) else {
            throw CLIError(message: "not running inside a Fine tab (FINE_TAB_ID is unset)")
        }
        print("fine:" + tab.uuidString.lowercased()); exit(0)
    case ("read", _), ("resolve", _), ("trust", _), ("untrust", _):
        guard let target = sub else { throw CLIError(message: "usage: fine \(group) <target>") }
        try runMessaging(group, target, rest)
    case ("send", _), ("keys", _), ("msg", _), ("message", _):
        guard let target = sub, !rest.isEmpty else { throw CLIError(message: "usage: fine \(group) <target> <text/key…>") }
        try runMessaging(group, target, rest)
    default: break
    }
    switch (group, sub) {
    case ("ping", _): command = "ping"
    case ("windows", _): command = "windows.list"
    case ("window", "new"): command = "window.new"
    case ("window", "focus"), ("window", "close"):
        command = "window.\(sub!)"; args["window"] = try need(1, "fine window \(sub!) <win>")[0]
    case ("list", _), ("conversations", _):
        command = "conversations.list"; args["limit"] = Int(flags["limit"] ?? "30") ?? 30
    case ("new", _):
        command = "session.new"
        let prompt = Array(positional.dropFirst()).joined(separator: " ")
        if !prompt.isEmpty { args["prompt"] = prompt }
        if let id = flags["account"] { args["account"] = id }
        modelFlags(); if flags["proxy"] != nil { args["proxy"] = true }
        // Fine 탭 안의 에이전트가 띄운 탭은 그 탭 아래 하위 탭으로 묶인다. --top이면 묶지 않는다.
        if flags["top"] == nil, let tab = ProcessInfo.processInfo.environment["FINE_TAB_ID"] { args["parent"] = tab }
    case ("shell", _):
        command = "session.shell"
        // fine new와 같다: Fine 탭 안에서 부르면 그 탭 아래 하위 탭, --top이면 묶지 않는다.
        if flags["top"] == nil, let tab = ProcessInfo.processInfo.environment["FINE_TAB_ID"] { args["parent"] = tab }
    case ("resume", _):
        guard let id = sub else { throw CLIError(message: "usage: fine resume <session-id>") }
        command = "session.resume"; args["id"] = id
    case ("hide", _), ("unhide", _):
        guard let id = sub else { throw CLIError(message: "usage: fine \(group) <session-id>") }
        command = "conversations.\(group)"; args["id"] = id
    case ("hidden", _): command = "conversations.hidden"
    case ("find", _):
        // 따옴표 없이 써도 되게 나머지 단어를 전부 설명으로 받는다.
        let query = ([sub].compactMap { $0 } + rest).joined(separator: " ")
        guard !query.isEmpty else { throw CLIError(message: "usage: fine find <설명…> [--dry-run]") }
        command = "session.find"; args["query"] = query
        if flags["dry-run"] != nil { args["open"] = false }
    case ("restart", _):
        guard let tab = sub else { throw CLIError(message: "usage: fine restart <tab> [--model M] [--effort E]") }
        command = "tab.restart"; args["tab"] = tab; modelFlags()
    case ("tabs", _), ("tab", nil), ("tab", "list"): command = "tab.list"
    case ("tab", "select"), ("tab", "close"): command = "tab.\(sub!)"; args["tab"] = try need(1, "fine tab \(sub!) <tab>")[0]
    case ("tab", "next"), ("tab", "prev"): command = "tab.\(sub!)"
    case ("tab", "move"):
        let a = try need(2, "fine tab move <tab> <index|+1|-1>"); command = "tab.move"; args["tab"] = a[0]; args["to"] = a[1]
    case ("move", _):
        guard let tab = sub, rest == ["sm"] else {
            throw CLIError(message: "usage: fine move <tab> sm   (지금은 sm으로 옮기기만 있다)")
        }
        command = "tab.handoff"; args["tab"] = tab
    case ("attach", _):
        guard let name = sub else { throw CLIError(message: "usage: fine attach <NAME[@HOST]> [--harness claude|codex|freehand|agy]") }
        command = "tab.attach"; args["name"] = name
        if let harness = flags["harness"] { args["harness"] = harness }
        // Fine 탭 안의 에이전트가 부르면 자기 탭 아래로 붙인다(fine new와 같다). --top이면 묶지 않는다.
        if flags["top"] == nil, let tab = ProcessInfo.processInfo.environment["FINE_TAB_ID"] { args["parent"] = tab }
    case ("transcript", _):
        guard let tab = sub else { throw CLIError(message: "usage: fine transcript <tab> [-n N]") }
        command = "tab.transcript"; args["tab"] = tab; args["limit"] = Int(flags["limit"] ?? "20") ?? 20
    case ("appearance", "toggle"):
        // 사이드바 토글과 같다: 파문과 함께 뒤집고, 스냅샷·적용·출발 지연(ms)을 돌려준다.
        command = "appearance.toggle"
    case ("appearance", _):
        command = "appearance"
        // 값을 안 주면 현재 상태만 묻는다.
        if let mode = sub { args["mode"] = mode }
    case ("home", _): command = "home"
    case ("models", _): command = "models.list"
    case ("rename", _):
        guard let tab = sub, !rest.isEmpty else {
            throw CLIError(message: "usage: fine rename <tab> <name>   (name이 auto면 자동 제목으로 되돌립니다)")
        }
        command = "tab.rename"; args["tab"] = tab; args["name"] = rest.joined(separator: " ")
    case ("theme", _):
        guard let tab = sub else { throw CLIError(message: "usage: fine theme <tab>") }
        command = "tab.theme"; args["tab"] = tab
    case ("doctor", _): command = "doctor"
    case ("state", _): command = "state.dump"
    default: throw CLIError(message: "unknown command: \(positional.joined(separator: " "))\n\n\(usage)")
    }
    if let tab = args["tab"] as? String { args["tab"] = try messenger().commandTab(tab) }
    let response = try send(command, args)
    let result = response["result"] ?? NSNull()
    if wantJSON {
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    } else {
        print(render(command: command, result: result))
    }
} catch let error as CLIError {
    FileHandle.standardError.write("fine: \(error.message)\n".data(using: .utf8)!)
    exit(1)
} catch {
    FileHandle.standardError.write("fine: \(error)\n".data(using: .utf8)!)
    exit(1)
}

// MARK: - 사람이 읽는 출력

func render(command: String, result: Any) -> String {
    func table(_ rows: [[String]]) -> String {
        guard let first = rows.first else { return "(none)" }
        var widths = Array(repeating: 0, count: first.count)
        for row in rows { for (i, c) in row.enumerated() where i < widths.count { widths[i] = max(widths[i], c.count) } }
        return rows.map { row in row.enumerated().map { i, c in i == row.count - 1 ? c : c.padding(toLength: widths[i], withPad: " ", startingAt: 0) }.joined(separator: "  ") }.joined(separator: "\n")
    }
    func short(_ id: Any?) -> String { String((id as? String ?? "").prefix(8)).lowercased() }
    // JSON의 true/false와 0/1은 둘 다 NSNumber로 들어오므로 CFBoolean인지로 구분한다.
    func str(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "yes" : "" }
            return n.stringValue
        }
        return ""
    }
    func model(_ t: [String: Any]) -> String {
        if str(t["harness"]) == "shell" { return "" }
        let m = str(t["model"]); if m.isEmpty { return "default" }
        return (t["efforts"] == nil && !str(t["effort"]).isEmpty) ? "\(m) / \(str(t["effort"]))" : m
    }
    func tabRow(_ i: Int, _ t: [String: Any]) -> [String] {
        [String(i), str(t["selected"]) == "yes" ? "*" : "", str(t["harness"]), str(t["name"]), model(t),
         str(t["running"]) == "yes" ? "running" : "idle", short(t["id"]), String(str(t["sessionId"]).prefix(12))]
    }
    let header = ["#", "", "harness", "name", "model", "state", "id", "session"]
    switch command {
    case "windows.list":
        let rows = (result as? [[String: Any]] ?? []).map { w in
            [str(w["index"]), short(w["id"]), str(w["isKey"]) == "yes" ? "*" : "", str(w["title"]), "\(str(w["tabCount"])) tabs"]
        }
        return table([["#", "id", "key", "title", ""]] + rows)
    case "tab.list", "tab.move":
        let rows = (result as? [[String: Any]] ?? []).map { t in ["w\(str(t["windowIndex"]))"] + tabRow(Int(str(t["index"])) ?? 0, t) }
        return table([["win"] + header] + rows)
    case "tab.select", "tab.next", "tab.prev", "tab.restart", "session.new", "session.shell", "session.resume":
        guard let t = result as? [String: Any] else { return "\(result)" }
        return table([header, tabRow(Int(str(t["index"])) ?? 0, t)])
    case "session.find":
        guard let dict = result as? [String: Any] else { return "\(result)" }
        let reason = str(dict["reason"])
        guard str(dict["found"]) == "yes" else {
            return "못 찾음 (\(str(dict["candidates"]))개 중)" + (reason.isEmpty ? "" : " — \(reason)")
        }
        let action = str(dict["opened"]) == "yes" ? (str(dict["wasOpen"]) == "yes" ? "탭으로 이동" : "이어서 엶") : "찾기만 함"
        return "\(str(dict["title"]))  [\(str(dict["harness"])) \(str(dict["id"]))]\n\(action) · \(reason)"
    case "conversations.list":
        let rows = (result as? [[String: Any]] ?? []).map { c in [str(c["harness"]), str(c["id"]), String(str(c["modifiedAt"]).prefix(16)), str(c["title"])] }
        return table([["harness", "session-id", "modified", "title"]] + rows)
    case "conversations.hidden":
        let ids = result as? [String] ?? []
        return ids.isEmpty ? "(none)" : ids.joined(separator: "\n")
    case "tab.transcript":
        guard let dict = result as? [String: Any] else { return "\(result)" }
        return (dict["messages"] as? [[String: Any]] ?? []).map { m in
            "[\(String(str(m["timestamp"]).prefix(16))) \(str(m["role"]))] \(str(m["text"]))"
        }.joined(separator: "\n\n")
    case "doctor":
        guard let dict = result as? [String: Any] else { return "\(result)" }
        // 표가 아니라 목록으로 낸다 — 고칠 명령이 항목에 딸려 나와야 그대로 실행할 수 있다.
        var lines: [String] = []
        for check in dict["checks"] as? [[String: Any]] ?? [] {
            let ok = str(check["ok"]) == "yes"
            let optional = str(check["optional"]) == "yes"
            let mark = ok ? "✓" : (optional ? "·" : "✗")
            lines.append("\(mark) \(str(check["name"]))  \(str(check["detail"]))")
            if !ok, let fix = check["fix"] as? String, !fix.isEmpty {
                lines.append("    → \(fix)")
            }
        }
        lines.append("")
        lines.append(str(dict["summary"]))
        return lines.joined(separator: "\n")

    case "models.list":
        guard let dict = result as? [String: Any] else { return "\(result)" }
        let rows = (dict["models"] as? [[String: Any]] ?? []).map { m in
            [str(m["id"]).isEmpty ? "default" : str(m["id"]), str(m["displayName"]), (m["efforts"] as? [String] ?? []).joined(separator: ",")]
        }
        let note = "harness: \(str(dict["harness"]))" + (str(dict["routerAvailable"]) == "yes" ? "  (router 127.0.0.1:4141)" : "")
        return note + "\n" + table([["id", "name", "efforts"]] + rows)
    default:
        if let dict = result as? [String: Any] {
            return dict.keys.sorted().map { k in "\(k): \(str(dict[k]).isEmpty ? "\(dict[k] ?? "")" : str(dict[k]))" }.joined(separator: "\n")
        }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) { return String(decoding: data, as: UTF8.self) }
        return "\(result)"
    }
}
