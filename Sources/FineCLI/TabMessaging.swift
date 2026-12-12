import Foundation

// fine read/send/keys/msg — Fine 탭의 터미널 화면을 다루는 길.
//
// 예전에는 tmux-bridge가 Fine 탭까지 맡았지만, 그것은 SEOL의 개인 도구라 공개 설치(seol)에는 없다. Fine 탭은 앱이
// 터미널을 쥐고 있으므로 제어 소켓(tab.info/tab.read/tab.write/tab.keys)으로 직접 다룬다. sm 세션 탭도 같은 길이다:
// 앱이 가려진 탭의 화면은 세션 층에서 읽고, 입력은 세션 층으로 보낸다. tmux 패널·다른 호스트 주소만 tmux-bridge가
// PATH에 있을 때 넘긴다.
//
// tmux-bridge가 해 주던 안전장치는 여기서 그대로 한다:
// - 읽기 가드: 읽은 뒤에만 친다. 읽기는 한 번 치면 소비되고, 600초가 지나거나 탭의 프로세스가 바뀌면 무효다.
//   보지 않고 친 Enter가 선택·승인 화면에 들어가면 사람이 할 결정을 에이전트가 대신한다(10/13).
// - 대화 범위: 다른 Fine 창의 탭에 치려면 사용자 승인 뒤 `fine trust`. 메시지를 보내면 받은 쪽은 답장할 수 있다.
// - 첫 연락: 처음 보내는 메시지에만 답장 방법을 붙인다.
// 기록은 $FINE_HOME/.fine/bridge 아래 파일이다(CLI는 부를 때마다 새 프로세스라 기억할 곳이 디스크뿐이다).

/// 메시징 명령의 대상.
enum MessageTarget: Equatable {
    /// Fine 탭. `address`는 `fine:<UUID 접두사>`로 준 경우 — 헤더가 찍는 8자 주소라 접두사가 유일해야 한다.
    case fineTab(query: String, address: Bool)
    /// `%pane`, `tmux:라벨`(접두사를 뗀 라벨), `host:대상` — tmux-bridge의 일.
    case bridge(String)

    init(_ raw: String) {
        if raw.lowercased().hasPrefix("fine:") {
            self = .fineTab(query: String(raw.dropFirst(5)), address: true)
        } else if raw.hasPrefix("tmux:") {
            self = .bridge(String(raw.dropFirst(5)))
        } else if raw.hasPrefix("%") || raw.contains(":") {
            self = .bridge(raw)
        } else {
            self = .fineTab(query: raw, address: false)
        }
    }
}

/// 이 명령을 부른 쪽. 읽기 가드·대화 범위는 보낸 쪽마다 따로다 — 한 에이전트의 읽기가 다른 에이전트의 입력을 허락하지 않는다.
struct MessageSender: Equatable {
    /// 부른 쪽이 Fine 탭 안이면 그 탭(FINE_TAB_ID, 소문자 UUID).
    var tabID: String?
    /// sm 세션 안이면 그 이름(PEER_NAME). 답장은 peer say로 받는다.
    var peerName: String?

    init(tabID: String? = nil, peerName: String? = nil) {
        self.tabID = tabID
        self.peerName = peerName
    }

    init(environment: [String: String]) {
        let tab = environment["FINE_TAB_ID"].flatMap(UUID.init(uuidString:))?.uuidString.lowercased()
        let peer = environment["PEER_NAME"].flatMap { $0.isEmpty ? nil : $0 }
        self.init(tabID: tab, peerName: peer)
    }

    /// 기록 파일 이름에 쓰는 키.
    var key: String {
        if let tabID { return "fine_" + tabID }
        if let peerName { return "peer_" + String(peerName.map { $0.isLetter || $0.isNumber || "._-".contains($0) ? $0 : "_" }) }
        return "nosender"
    }

    var canReceiveReplies: Bool { tabID != nil || peerName != nil }

    /// 메시지 앞에 붙는 꼬리표. peer와 같은 `[from 누구]` 모양이고, 첫 연락에만 답장 명령을 붙인다 —
    /// 매 메시지에 붙는 글이라 짧을수록 본문이 잘 보인다.
    func header(label: String?, firstContact: Bool) -> String? {
        let address = tabID.map { "fine:" + $0.prefix(8) }
        let who: String
        if let address {
            who = label.map { Self.short($0) + "@" + address } ?? address
        } else if let peerName {
            who = peerName
        } else {
            return nil
        }
        guard firstContact else { return "[from \(who)]" }
        // sm 세션은 peer로 답장받는다 — 화면에 치지 않으니 읽기·Enter 단계가 없다.
        let reply = peerName.map { "peer say " + $0 } ?? "fine msg " + (address ?? "")
        return "[from \(who) | reply: \(reply)]"
    }

    static func short(_ label: String) -> String {
        let collapsed = label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.count <= 12 ? collapsed : String(collapsed.prefix(12)) + "…"
    }
}

/// 앱이 알려 준 탭(tab.info).
struct FineTab: Equatable {
    var id: String          // 소문자 UUID
    var name: String
    var fingerprint: String // 탭의 프로세스가 바뀌면 바뀐다
    var window: String
    var smSession: String?
    /// 대화가 아닌 셸 탭(harness "shell"). 입력은 화면에 치는 길(send/keys)뿐이다.
    var isShell: Bool

    init(id: String, name: String, fingerprint: String, window: String, smSession: String? = nil, isShell: Bool = false) {
        self.isShell = isShell
        self.id = id.lowercased()
        self.name = name
        self.fingerprint = fingerprint
        self.window = window
        self.smSession = smSession.flatMap { $0.isEmpty ? nil : $0 }
    }

    init(_ json: Any?) throws {
        guard let row = json as? [String: Any], let id = row["id"] as? String else {
            throw CLIError(message: "Fine returned no tab")
        }
        self.init(id: id, name: row["name"] as? String ?? "", fingerprint: row["fingerprint"] as? String ?? "",
                  window: row["window"] as? String ?? "", smSession: row["smSession"] as? String,
                  isShell: row["harness"] as? String == "shell")
    }

    var address: String { "fine:" + id }
}

/// 읽기 가드·대화 범위·첫 연락의 기록. 파일 하나가 `보낸쪽__탭`이고 안에는 탭의 fingerprint(와 읽은 시각)가 있다.
/// fingerprint가 지금 탭과 다르면 그 기록은 다른 프로세스의 것이므로 무효다.
struct TabGuards {
    static let readTTL: TimeInterval = 600

    var directory: URL
    var sender: String
    var now: () -> Date = Date.init

    private func file(_ kind: String, owner: String, tab: String) -> URL {
        directory.appendingPathComponent(kind, isDirectory: true).appendingPathComponent(owner + "__" + tab.lowercased())
    }

    private func write(_ kind: String, owner: String, tab: String, _ text: String) throws {
        let url = file(kind, owner: owner, tab: tab)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    private func fields(_ kind: String, owner: String, tab: String) -> [String]? {
        guard let data = try? Data(contentsOf: file(kind, owner: owner, tab: tab)) else { return nil }
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private func remove(_ kind: String, owner: String, tab: String) {
        try? FileManager.default.removeItem(at: file(kind, owner: owner, tab: tab))
    }

    /// 같은 프로세스에 대한 기록이면 true. 다른 프로세스의 것이면 지운다.
    private func valid(_ kind: String, owner: String, tab: FineTab) -> Bool {
        guard let stored = fields(kind, owner: owner, tab: tab.id)?.first else { return false }
        if stored == tab.fingerprint { return true }
        remove(kind, owner: owner, tab: tab.id)
        return false
    }

    // MARK: 읽기 가드

    func markRead(_ tab: FineTab) throws {
        try write("guards", owner: sender, tab: tab.id, "\(tab.fingerprint) \(Int(now().timeIntervalSince1970))")
    }

    /// 읽은 적이 없거나, 그 뒤 프로세스가 바뀌었거나, 600초가 지났으면 거부한다. `shown`은 사용자가 쓴 주소(다시 읽을 명령에 쓴다).
    func requireRead(_ tab: FineTab, shown: String) throws {
        let again = "Run: fine read \(shown)"
        guard let record = fields("guards", owner: sender, tab: tab.id), record.count == 2, let at = Double(record[1]) else {
            throw CLIError(message: "read the tab before typing into it — a key typed blind can answer a choice that is not yours. \(again)")
        }
        guard record[0] == tab.fingerprint else {
            clearRead(tab)
            throw CLIError(message: "\(shown) was replaced since you read it (a different process). \(again)")
        }
        guard now().timeIntervalSince1970 - at <= Self.readTTL else {
            clearRead(tab)
            throw CLIError(message: "your read of \(shown) is older than \(Int(Self.readTTL))s — the screen may have changed. \(again)")
        }
    }

    /// 친 뒤에는 읽기를 소비한다: 다음 입력 전에 화면이 어떻게 바뀌었는지 다시 본다.
    func clearRead(_ tab: FineTab) { remove("guards", owner: sender, tab: tab.id) }

    // MARK: 대화 범위

    func trusts(_ tab: FineTab) -> Bool { valid("trust", owner: sender, tab: tab) }
    func trust(_ tab: FineTab) throws { try write("trust", owner: sender, tab: tab.id, tab.fingerprint) }
    func untrust(_ tab: FineTab) { remove("trust", owner: sender, tab: tab.id) }

    /// 메시지를 보낸 것은 그 대화를 허락한 것이다 — 받은 탭(`receiver`)이 보낸 탭(`back`)에 답장할 수 있게 한다.
    func grantReply(receiver: FineTab, back: FineTab) throws {
        try write("trust", owner: MessageSender(tabID: receiver.id).key, tab: back.id, back.fingerprint)
    }

    // MARK: 첫 연락

    func knows(_ tab: FineTab) -> Bool { valid("contacts", owner: sender, tab: tab) }
    func remember(_ tab: FineTab) throws { try write("contacts", owner: sender, tab: tab.id, tab.fingerprint) }
}

/// Fine 탭에 대한 read/send/keys/msg. 앱과의 대화(`rpc`)와 peer(`peerSay`)를 밖에서 받아, 시험이 가짜 앱으로 돌릴 수 있다.
struct TabMessenger {
    var rpc: (_ command: String, _ args: [String: Any]) throws -> Any
    var guards: TabGuards
    var sender: MessageSender
    /// sm 세션 탭에 하는 말은 peer로 간다. peer가 없으면 nil(그때는 화면에 친다).
    var peerSay: ((_ name: String, _ text: String) throws -> Void)?

    func tab(_ query: String, address: Bool) throws -> FineTab {
        var query = query
        // Fine 자신의 해석은 접두사가 맞는 첫 탭을 고른다. 헤더의 8자 주소가 두 탭에 맞으면 엉뚱한 에이전트에게
        // 가므로, 주소로 준 접두사는 여기서 유일한지 본다.
        if address, UUID(uuidString: query) == nil {
            let ids = ((try rpc("tab.list", [:])) as? [[String: Any]] ?? []).compactMap { ($0["id"] as? String)?.lowercased() }
            let matches = ids.filter { $0.hasPrefix(query.lowercased()) }
            guard matches.count == 1 else {
                throw CLIError(message: matches.isEmpty
                    ? "no Fine tab starts with fine:\(query)"
                    : "ambiguous Fine tab prefix fine:\(query) (\(matches.count) tabs); use more characters")
            }
            query = matches[0]
        }
        return try FineTab(rpc("tab.info", ["tab": query]))
    }

    /// 앱이 바로 받는 명령(restart·tab close·rename…)에 넘길 탭. `fine:` 주소는 앱이 모르므로 여기서 ID로 바꾼다 —
    /// read는 받는 주소를 restart는 "tab not found"로 거절했다(12/11 sm feedback).
    func commandTab(_ raw: String) throws -> String {
        guard raw.lowercased().hasPrefix("fine:") else { return raw }
        return try tab(String(raw.dropFirst(5)), address: true).id
    }

    func read(_ target: FineTab, lines: Int) throws -> String {
        guard (1...10000).contains(lines) else { throw CLIError(message: "lines must be between 1 and 10000") }
        let result = try rpc("tab.read", ["tab": target.id, "lines": lines])
        let text = (result as? [String: Any])?["text"] as? String ?? ""
        try guards.markRead(target)
        return text
    }

    func type(_ target: FineTab, shown: String, text: String) throws {
        try requireScope(target, shown: shown)
        try guards.requireRead(target, shown: shown)
        _ = try rpc("tab.write", ["tab": target.id, "text": text, "fingerprint": target.fingerprint])
        guards.clearRead(target)
    }

    func keys(_ target: FineTab, shown: String, keys: [String]) throws {
        try requireScope(target, shown: shown)
        try guards.requireRead(target, shown: shown)
        _ = try rpc("tab.keys", ["tab": target.id, "keys": keys, "fingerprint": target.fingerprint])
        guards.clearRead(target)
    }

    enum Delivery: Equatable { case peer(String), typed }

    /// 메시지. sm 세션 탭이면 peer로(입력창에 치지 않으니 읽기·Enter가 필요 없다), 아니면 꼬리표를 붙여 화면에 친다 —
    /// 그때는 보낸 뒤 읽고 `fine keys <tab> Enter`로 제출한다.
    @discardableResult
    func message(_ target: FineTab, shown: String, text: String) throws -> Delivery {
        guard !target.isShell else {
            throw CLIError(message: "\(shown) is a shell tab, not a conversation — fine msg would type chat text into a prompt. "
                + "Use fine read, then fine send/keys for raw input")
        }
        if let held = target.smSession, let peerSay {
            try peerSay(held, text)
            return .peer(held)
        }
        guard sender.canReceiveReplies else {
            throw CLIError(message: "fine msg needs somewhere to send the reply: run it inside a Fine tab or an sm session "
                + "(FINE_TAB_ID or PEER_NAME). fine send types the text without a header")
        }
        try requireScope(target, shown: shown)
        try guards.requireRead(target, shown: shown)
        let label = sender.tabID.flatMap { try? tab($0, address: false).name }
        let header = sender.header(label: label, firstContact: !guards.knows(target)) ?? ""
        _ = try rpc("tab.write", ["tab": target.id, "text": header + " " + text, "fingerprint": target.fingerprint])
        guards.clearRead(target)
        try guards.remember(target)
        if let mine = senderTab() { try guards.grantReply(receiver: target, back: mine) }
        return .typed
    }

    /// 보낸 쪽이 이 앱의 Fine 탭이면 그 탭. 탭 밖(사람의 터미널, sm 세션)이면 nil.
    private func senderTab() -> FineTab? {
        sender.tabID.flatMap { try? tab($0, address: false) }
    }

    /// 같은 Fine 창 안은 자유롭다. 다른 창의 탭에 치려면 사용자 승인을 한 번 받아 `fine trust`로 남긴다.
    /// 탭 밖에서 부른 쪽(사람의 터미널, sm 세션)은 창이 없으니 범위도 없다 — tmux-bridge와 같다.
    func requireScope(_ target: FineTab, shown: String) throws {
        guard let mine = senderTab(), mine.window != target.window, !guards.trusts(target) else { return }
        throw CLIError(message: """
            \(shown) is in another Fine window than yours. Typing there needs the user's approval once.
            Ask the user, then run: fine trust \(shown)
            """)
    }
}
