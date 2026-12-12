import XCTest
@testable import FineCLI

/// fine read/send/keys/msg가 tmux-bridge 없이 하는 일: 가짜 앱(제어 소켓 응답)으로 읽기 가드·대화 범위·첫 연락을 본다.
final class TabMessagingTests: XCTestCase {
    private final class FakeFine {
        var tabs: [FineTab] = []
        var written: [(tab: String, text: String)] = []
        var keys: [(tab: String, keys: [String])] = []
        var said: [(name: String, text: String)] = []

        func rpc(_ command: String, _ args: [String: Any]) throws -> Any {
            func find() throws -> FineTab {
                let query = (args["tab"] as? String ?? "").lowercased()
                guard let tab = tabs.first(where: { $0.id == query || $0.name.lowercased() == query })
                        ?? tabs.first(where: { query.count >= 4 && $0.id.hasPrefix(query) })
                else { throw CLIError(message: "tab not found: \(query)") }
                if let fingerprint = args["fingerprint"] as? String, fingerprint != tab.fingerprint {
                    throw CLIError(message: "tab process was replaced since read; read it again")
                }
                return tab
            }
            func row(_ tab: FineTab) -> [String: Any] {
                ["id": tab.id.uppercased(), "name": tab.name, "fingerprint": tab.fingerprint, "window": tab.window,
                 "smSession": tab.smSession ?? "", "harness": tab.isShell ? "shell" : "claude"]
            }
            switch command {
            case "tab.list": return tabs.map(row)
            case "tab.info": return row(try find())
            case "tab.read": _ = try find(); return ["text": "screen"]
            case "tab.write": written.append((try find().id, args["text"] as? String ?? "")); return [:]
            case "tab.keys": keys.append((try find().id, args["keys"] as? [String] ?? [])); return [:]
            default: throw CLIError(message: "unknown command: \(command)")
            }
        }
    }

    private final class Clock { var now = Date(timeIntervalSince1970: 1_000_000) }

    private let worker = FineTab(id: "1a2b3c4d-0000-4000-8000-000000000001", name: "worker", fingerprint: "fp-w", window: "W1")
    private let reviewer = FineTab(id: "1a2b3c4d-0000-4000-8000-000000000002", name: "리뷰어 탭 이름이 아주 깁니다", fingerprint: "fp-r",
                                   window: "W1")
    private let elsewhere = FineTab(id: "9f000000-0000-4000-8000-000000000003", name: "other", fingerprint: "fp-o", window: "W2")
    private let held = FineTab(id: "5e000000-0000-4000-8000-000000000004", name: "held", fingerprint: "fp-h", window: "W1",
                               smSession: "fine-5e000000")

    private let shell = FineTab(id: "7a000000-0000-4000-8000-000000000005", name: "zsh", fingerprint: "fp-s", window: "W1",
                               isShell: true)

    private var directory: URL!
    private let fake = FakeFine()
    private let clock = Clock()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("fine-guards-\(UUID().uuidString.prefix(8))")
        fake.tabs = [worker, reviewer, elsewhere, held, shell]
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func messenger(_ sender: MessageSender, peer: Bool = true) -> TabMessenger {
        let clock = clock, fake = fake
        return TabMessenger(rpc: { try fake.rpc($0, $1) },
                            guards: TabGuards(directory: directory, sender: sender.key, now: { clock.now }),
                            sender: sender,
                            peerSay: peer ? { fake.said.append(($0, $1)) } : nil)
    }

    private func message(of error: Error) -> String { (error as? CLIError)?.message ?? "\(error)" }

    func testTargetsSplitBetweenFineAndTmuxBridge() {
        XCTAssertEqual(MessageTarget("worker"), .fineTab(query: "worker", address: false))
        XCTAssertEqual(MessageTarget("2"), .fineTab(query: "2", address: false))
        XCTAssertEqual(MessageTarget("fine:1a2b3c4d"), .fineTab(query: "1a2b3c4d", address: true))
        XCTAssertEqual(MessageTarget("%12"), .bridge("%12"))
        XCTAssertEqual(MessageTarget("tmux:codex"), .bridge("codex"))
        XCTAssertEqual(MessageTarget("arch:codex"), .bridge("arch:codex"))
        XCTAssertEqual(MessageTarget("mac:fine:1a2b3c4d"), .bridge("mac:fine:1a2b3c4d"))
    }

    /// 읽은 뒤에만 친다. 친 입력은 읽기를 소비하고, 600초가 지나거나 프로세스가 바뀐 읽기는 무효다.
    func testTypingNeedsAFreshReadOfTheSameProcess() throws {
        let fine = messenger(MessageSender(tabID: worker.id))
        let target = try fine.tab("리뷰어 탭 이름이 아주 깁니다", address: false)

        XCTAssertThrowsError(try fine.keys(target, shown: "reviewer", keys: ["Enter"])) {
            XCTAssertTrue(self.message(of: $0).contains("fine read reviewer"))
        }
        XCTAssertEqual(try fine.read(target, lines: 20), "screen")
        try fine.keys(target, shown: "reviewer", keys: ["Enter"])
        XCTAssertEqual(fake.keys.map(\.keys), [["Enter"]])
        XCTAssertThrowsError(try fine.keys(target, shown: "reviewer", keys: ["Enter"]), "a read is consumed by one action")

        _ = try fine.read(target, lines: 20)
        clock.now += TabGuards.readTTL + 1
        XCTAssertThrowsError(try fine.type(target, shown: "reviewer", text: "hi")) {
            XCTAssertTrue(self.message(of: $0).contains("older than 600s"))
        }

        _ = try fine.read(target, lines: 20)
        var restarted = target
        restarted.fingerprint = "fp-r2"
        fake.tabs[1] = restarted
        XCTAssertThrowsError(try fine.type(restarted, shown: "reviewer", text: "hi")) {
            XCTAssertTrue(self.message(of: $0).contains("was replaced"))
        }
        XCTAssertTrue(fake.written.isEmpty)
        XCTAssertThrowsError(try fine.read(target, lines: 0))
    }

    /// 한 에이전트의 읽기가 다른 에이전트의 입력을 허락하지 않는다.
    func testReadsBelongToTheirReader() throws {
        let mine = messenger(MessageSender(tabID: worker.id))
        let someoneElse = messenger(MessageSender(peerName: "lane"))
        _ = try mine.read(reviewer, lines: 5)
        XCTAssertThrowsError(try someoneElse.type(reviewer, shown: "reviewer", text: "x"))
        try mine.type(reviewer, shown: "reviewer", text: "x")
        XCTAssertEqual(fake.written.map(\.text), ["x"])
    }

    /// 헤더의 8자 주소는 탭 하나에만 맞아야 한다 — 두 탭에 맞는데 첫 탭으로 보내면 엉뚱한 에이전트에게 간다.
    func testShortAddressMustNameOneTab() throws {
        let fine = messenger(MessageSender())
        XCTAssertThrowsError(try fine.tab("1a2b3c4d", address: true)) {
            XCTAssertTrue(self.message(of: $0).contains("ambiguous"))
        }
        XCTAssertEqual(try fine.tab("9f00", address: true).id, elsewhere.id)
        XCTAssertEqual(try fine.tab(worker.id.uppercased(), address: true).id, worker.id)
        XCTAssertThrowsError(try fine.tab("ffff", address: true))
    }

    /// 다른 Fine 창의 탭에 치려면 승인 한 번(`fine trust`). 탭 밖에서 부른 사람은 범위가 없다.
    func testAnotherWindowNeedsTrust() throws {
        let fine = messenger(MessageSender(tabID: worker.id))
        _ = try fine.read(elsewhere, lines: 5)
        XCTAssertThrowsError(try fine.type(elsewhere, shown: "other", text: "x")) {
            XCTAssertTrue(self.message(of: $0).contains("fine trust other"))
        }
        try fine.guards.trust(elsewhere)
        try fine.type(elsewhere, shown: "other", text: "x")

        // 그 탭의 프로세스가 바뀌면 승인도 끝난다.
        var replaced = elsewhere
        replaced.fingerprint = "fp-o2"
        fake.tabs[2] = replaced
        _ = try fine.read(replaced, lines: 5)
        XCTAssertThrowsError(try fine.type(replaced, shown: "other", text: "x"))

        let human = messenger(MessageSender())
        _ = try human.read(replaced, lines: 5)
        try human.type(replaced, shown: "other", text: "from a terminal")
    }

    /// 첫 메시지에만 답장 방법을 붙이고, 받은 쪽은 승인 없이 답장할 수 있다.
    func testMessageIntroducesTheSenderOnceAndOpensTheReply() throws {
        fake.tabs[1] = FineTab(id: reviewer.id, name: reviewer.name, fingerprint: reviewer.fingerprint, window: "W2")
        let receiver = fake.tabs[1]
        let fine = messenger(MessageSender(tabID: worker.id))
        try fine.guards.trust(receiver)

        _ = try fine.read(receiver, lines: 5)
        XCTAssertEqual(try fine.message(receiver, shown: "fine:1a2b3c4d-0000-4000-8000-000000000002", text: "검토해 주세요"), .typed)
        _ = try fine.read(receiver, lines: 5)
        try fine.message(receiver, shown: "reviewer", text: "하나 더")
        XCTAssertEqual(fake.written.map(\.text), [
            "[from worker@fine:1a2b3c4d | reply: fine msg fine:1a2b3c4d] 검토해 주세요",
            "[from worker@fine:1a2b3c4d] 하나 더",
        ])

        // 다른 창에 있는 받은 쪽이 trust 없이 답장한다.
        let reply = messenger(MessageSender(tabID: receiver.id))
        let back = try reply.tab(worker.id, address: true)
        _ = try reply.read(back, lines: 5)
        try reply.message(back, shown: "fine:1a2b3c4d", text: "확인")
        XCTAssertEqual(fake.written.last?.text, "[from 리뷰어 탭 이름이 아주…@fine:1a2b3c4d | reply: fine msg fine:1a2b3c4d] 확인")
    }

    /// sm 세션 탭에 하는 말은 peer로 간다 — 화면에 치지 않으니 읽기도 Enter도 필요 없다. peer가 없으면 화면에 친다.
    func testSmSessionTabsHearThroughPeer() throws {
        let fine = messenger(MessageSender(peerName: "lane"))
        XCTAssertEqual(try fine.message(held, shown: "held", text: "안녕"), .peer("fine-5e000000"))
        XCTAssertEqual(fake.said.map(\.name), ["fine-5e000000"])
        XCTAssertTrue(fake.written.isEmpty)

        let withoutPeer = messenger(MessageSender(peerName: "lane"), peer: false)
        XCTAssertThrowsError(try withoutPeer.message(held, shown: "held", text: "안녕"), "typing still needs a read")
        _ = try withoutPeer.read(held, lines: 5)
        try withoutPeer.message(held, shown: "held", text: "안녕")
        XCTAssertEqual(fake.written.last?.text, "[from lane | reply: peer say lane] 안녕")
    }

    /// 셸 탭에는 대화 메시지를 보내지 않는다(어느 길로도). 명시적 send/keys는 읽기 가드 아래 그대로 된다.
    func testMessageIsRefusedOnShellTabsButRawInputWorks() throws {
        let fine = messenger(MessageSender(tabID: worker.id))
        let target = try fine.tab("zsh", address: false)
        XCTAssertTrue(target.isShell)
        XCTAssertFalse(try fine.tab("worker", address: false).isShell)

        _ = try fine.read(target, lines: 5)
        XCTAssertThrowsError(try fine.message(target, shown: "zsh", text: "hi")) {
            XCTAssertTrue(self.message(of: $0).contains("shell tab"))
        }
        // 거부가 읽기를 소비하거나 무엇을 치지 않는다.
        XCTAssertTrue(fake.written.isEmpty)
        try fine.type(target, shown: "zsh", text: "ls")
        XCTAssertThrowsError(try fine.keys(target, shown: "zsh", keys: ["Enter"]), "raw input still needs a fresh read")
        _ = try fine.read(target, lines: 5)
        try fine.keys(target, shown: "zsh", keys: ["Enter"])
        XCTAssertEqual(fake.written.map(\.text), ["ls"])
        XCTAssertEqual(fake.keys.map(\.keys), [["Enter"]])

        // sm 세션을 가진 셸 표기여도 peer로 새지 않는다.
        var heldShell = shell
        heldShell.smSession = "fine-7a000000"
        XCTAssertThrowsError(try messenger(MessageSender(peerName: "lane")).message(heldShell, shown: "zsh", text: "hi"))
        XCTAssertTrue(fake.said.isEmpty)
    }

    /// restart·tab close 같은 명령도 read와 같은 `fine:` 주소를 받는다. 두 탭에 맞는 접두사는 아무 탭이나 고르지 않는다.
    func testCommandsTakeTheSameAddressAsRead() throws {
        let fine = messenger(MessageSender())
        XCTAssertEqual(try fine.commandTab("fine:9F000000"), elsewhere.id)
        XCTAssertEqual(try fine.commandTab("fine:" + elsewhere.id.uppercased()), elsewhere.id)
        XCTAssertEqual(try fine.commandTab("worker"), "worker")
        XCTAssertEqual(try fine.commandTab("작업: 정리"), "작업: 정리")
        XCTAssertThrowsError(try fine.commandTab("fine:1a2b3c4d")) {
            XCTAssertTrue(self.message(of: $0).contains("ambiguous"))
        }
        XCTAssertThrowsError(try fine.commandTab("fine:ffff")) {
            XCTAssertTrue(self.message(of: $0).contains("no Fine tab starts with"))
        }
    }

    func testMessageNeedsAReplyAddress() throws {
        let human = messenger(MessageSender())
        _ = try human.read(worker, lines: 5)
        XCTAssertThrowsError(try human.message(worker, shown: "worker", text: "x")) {
            XCTAssertTrue(self.message(of: $0).contains("fine send"))
        }
        XCTAssertEqual(MessageSender(environment: ["FINE_TAB_ID": "1A2B3C4D-0000-4000-8000-000000000001", "PEER_NAME": ""]),
                       MessageSender(tabID: worker.id))
        XCTAssertEqual(MessageSender(environment: ["FINE_TAB_ID": "not-a-uuid"]), MessageSender())
        XCTAssertEqual(MessageSender(peerName: "a/b").key, "peer_a_b")
    }
}
