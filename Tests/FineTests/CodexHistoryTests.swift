import XCTest
@testable import Fine

final class CodexHistoryTests: XCTestCase {
    private let owner = "00000001-1000-4000-8000-000000000001"
    private let extra = "00000002-1000-4000-8000-000000000002"
    private var folder: URL!
    private var root: URL { folder.appendingPathComponent("sessions") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("fine-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func file(_ day: Int, suffix: Bool = false, id: String? = nil) -> URL {
        let tail = suffix ? "_\(extra)" : ""
        return root.appendingPathComponent("rollout-2026-12-0\(day)T12-00-00-\(id ?? owner)\(tail).jsonl")
    }

    private func item(_ text: String, id: String) -> String {
        let item: [String: Any] = ["id": id, "type": "UserMessage", "content": [["type": "text", "text": text]]]
        let object: [String: Any] = ["type": "event_msg", "payload": ["type": "item_completed", "item": item]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self) + "\n"
    }

    private func meta(_ id: String) -> String {
        "{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(id)\"}}\n"
    }

    private func history() throws -> CodexHistory {
        try XCTUnwrap(CodexHistory.index(in: root, ids: [owner, extra])[owner])
    }

    // Minimal raw Zstandard frame. The tests need only the decoder used by Fine.
    private func archive(_ text: String, at file: URL) throws {
        let bytes = Data(text.utf8)
        var data = Data([0x28, 0xb5, 0x2f, 0xfd, 0xa0])
        let size = UInt32(bytes.count)
        for shift in stride(from: 0, to: 32, by: 8) {
            data.append(UInt8(truncatingIfNeeded: size >> shift))
        }
        let block = (size << 3) | 1
        precondition(size < 131_072)
        for shift in stride(from: 0, to: 24, by: 8) {
            data.append(UInt8(truncatingIfNeeded: block >> shift))
        }
        data.append(bytes)
        try data.write(to: file.appendingPathExtension("zst"))
    }

    func testOwnerAndCompleteSuffixAreRequired() throws {
        let url = file(2, suffix: true)
        try Data(item("late", id: "x").utf8).write(to: url)
        try Data(item("junk", id: "y").utf8).write(to: url.appendingPathExtension("bak"))
        let hidden = root.appendingPathComponent("._" + file(1).lastPathComponent)
        try Data(item("hidden", id: "h").utf8).write(to: hidden)
        try FileManager.default.createSymbolicLink(at: file(4), withDestinationURL: hidden)
        let index = CodexHistory.index(in: root, ids: [owner, extra])
        XCTAssertNil(index[extra])
        XCTAssertEqual(index[owner]?.messages(limit: 3)?.map(\.text), ["late"])
        XCTAssertEqual(HarnessTranscript.codexRollout(sessionID: owner.uppercased(), in: root)?.lastPathComponent,
                       url.lastPathComponent)
        XCTAssertNil(CodexHistory.owner(of: url.lastPathComponent.replacingOccurrences(of: extra, with: "bad")))
    }

    func testLatestCorrectionSurvivesReplayedItemsAndRepeatedWords() throws {
        let first = meta(owner) + item("opening", id: "a") + item("same words", id: "b")
        let next = meta(owner) + item("same words", id: "b") + item("same words", id: "c") + item("stop", id: "d")
        try Data(first.utf8).write(to: file(1))
        try Data(next.utf8).write(to: file(2, suffix: true))
        XCTAssertEqual(try history().messages(limit: 10)?.map(\.text), ["opening", "same words", "same words", "stop"])
        XCTAssertEqual(try history().messages(limit: 2)?.map(\.text), ["same words", "stop"])
    }

    func testWrongOwnerCannotExposeAnotherAccountOrRestoreOldRequest() throws {
        try Data(item("old", id: "a").utf8).write(to: file(1))
        try Data((meta(extra) + item("another", id: "b")).utf8).write(to: file(2, suffix: true))
        XCTAssertNil(try history().messages(limit: 10))
    }

    func testTabAndSearchAgreeOnContinuationOwner() {
        let path = "/tmp/test/.codex/sessions/" + file(1, suffix: true).lastPathComponent
        XCTAssertEqual(CodexSessionResolver.sessionId(fromLsofOutput: "p7\nf8\nau\nn\(path)\n"), owner)
        XCTAssertNil(CodexSessionResolver.sessionId(fromLsofOutput: "p7\nf8\nar\nn\(path)\n"))
        XCTAssertNil(CodexSessionResolver.sessionId(fromLsofOutput: "p7\nf8\nau\nn\(path).zst\n"))
    }

    func testLeadingBlankDoesNotHideWrongOwnerAndBrokenTailDoesNotRestoreOldOrder() throws {
        let latest = file(2, suffix: true)
        try Data(item("old request", id: "a").utf8).write(to: file(1))
        for bad in ["\n \t\r\n" + meta(extra) + item("foreign", id: "b"),
                    "{\n" + meta(owner) + item("old", id: "c"),
                    meta(owner) + String(item("stop", id: "d").dropLast(4))] {
            try Data(bad.utf8).write(to: latest)
            XCTAssertNil(try history().messages(limit: 1))
        }
        let valid = "\r\n" + meta(owner) + item("retained", id: "e") + "{\"partial\""
        try Data(valid.utf8).write(to: latest)
        XCTAssertEqual(try history().messages(limit: 1)?.first?.text, "retained")
    }

    func testReorderedEventAndChunkBoundariesCannotHideUserQuotingAToolMarker() throws {
        let text = String(repeating: "끝", count: 48_000) + " STOP"
        let event = #"{"payload":{"type":"item_completed","item":{"type":"UserMessage","content":[{"type":"text","text":"response_item"},{"type":"text","text":"\#(text)"}]}},"type":"event_msg"}"#
        let header = meta(owner) + item("keep", id: "k")
        let tool = #"{"timestamp":"2026-12-29T02:33:50Z","type":"response_item","payload":"\#(text)"}"#
        XCTAssertFalse(HarnessTranscript.possibleCodexEvent(Data(tool.utf8)))
        for n in [0, 1, 65_535, 65_536, 65_537] {
            let input = header + tool + "\n" + event + "\n" + String(repeating: " ", count: n)
            try Data(input.utf8).write(to: file(1))
            XCTAssertEqual(try history().messages(limit: 2)?.map(\.text), ["keep", "response_item\n" + text])
        }
    }

    func testSameSecondUsesEventTimesEvenForJustOneMessage() throws {
        func event(_ second: Int) -> Data {
            let line = #"{"timestamp":"2026-12-29T00:00:\#(second)Z","type":"event_msg","payload":{"type":"user_message","message":"\#(second)"}}"#
            return Data((meta(owner) + line + "\n").utf8)
        }
        let a = file(1, suffix: true)
        let b = root.appendingPathComponent(a.lastPathComponent.replacingOccurrences(of: extra,
                                    with: "ffffffff-0000-4000-8000-111111111111"))
        try event(10).write(to: b)
        try event(30).write(to: a)
        XCTAssertEqual(try history().messages(limit: 1)?.map(\.text), ["30"])
        XCTAssertEqual(try history().messages(limit: 2)?.map(\.text), ["10", "30"])
    }

    func testSnapshotRejectsAtomicReplacementBeforeRead() throws {
        try Data(item("old", id: "x").utf8).write(to: file(1))
        let prior = try history()
        try Data(item("new", id: "x").utf8).write(to: file(1), options: .atomic)
        XCTAssertNil(prior.messages(limit: 1))
        XCTAssertEqual(try history().messages(limit: 1)?.first?.text, "new")
    }

    func testInvalidLatestCannotReviveAReplayedInstruction() throws {
        let old = meta(owner) + item("go", id: "a")
        let damaged = old + item("stop", id: "b").dropLast(4)
        let latest = file(2, suffix: true)
        try Data(old.utf8).write(to: file(1))
        try Data(old.utf8).write(to: file(2))
        try Data(damaged.utf8).write(to: latest)
        XCTAssertNil(try history().messages(limit: 1))
        try Data((old + meta(extra) + item("foreign", id: "f")).utf8).write(to: latest)
        XCTAssertNil(try history().messages(limit: 1))
        try Data(old.utf8).write(to: latest)
        try Data().write(to: latest.appendingPathExtension("zst"))
        XCTAssertNil(try history().messages(limit: 1))
        try FileManager.default.removeItem(at: latest)
        try archive(damaged, at: latest)
        XCTAssertNil(try history().messages(limit: 1))
    }

    func testPathCacheSeesNestedContinuationWithoutAChangeAtRoot() throws {
        let day = root.appendingPathComponent("2026/12/01")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let first = day.appendingPathComponent(file(1).lastPathComponent)
        let next = day.appendingPathComponent(file(2, suffix: true).lastPathComponent)
        try Data(item("before", id: "a").utf8).write(to: first)
        XCTAssertEqual(try history().messages(limit: 1)?.first?.text, "before")
        try Data(item("after", id: "b").utf8).write(to: next)
        XCTAssertEqual(try history().messages(limit: 1)?.first?.text, "after")
        let append = try FileHandle(forWritingTo: next)
        _ = try append.seekToEnd()
        try append.write(contentsOf: Data(item("appended", id: "c").utf8))
        try append.close()
        XCTAssertEqual(try history().messages(limit: 1)?.first?.text, "appended")
        let other = folder.appendingPathComponent("other-profile")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data(item("unrelated", id: "f").utf8).write(to: other.appendingPathComponent(first.lastPathComponent))
        let separate = CodexHistory.index(in: other, ids: [owner])
        XCTAssertEqual(separate[owner]?.messages(limit: 1)?.first?.text, "unrelated")
        XCTAssertEqual(try history().messages(limit: 1)?.first?.text, "appended")
    }

    func testMissingOrBrokenDecoderNeverSurfacesStaleBase() throws {
        try Data(item("old", id: "a").utf8).write(to: file(1))
        try archive(meta(owner) + item("stop", id: "b"), at: file(2, suffix: true))
        let index = try history()
        XCTAssertNil(index.messages(limit: 3, decoder: nil))
        let path = file(2, suffix: true).appendingPathExtension("zst")
        let broken = try Data(contentsOf: path).dropLast(1)
        try broken.write(to: path)
        XCTAssertNil(try history().messages(limit: 3))
    }

    func testCompressedHistoryWithStalePlainAndConflictingCopies() throws {
        try XCTSkipUnless(CodexHistory.decoder != nil, "zstd unavailable")
        let url = file(1)
        let stub = meta(owner) + item("early", id: "a")
        try archive(stub + item("changed", id: "b"), at: url)
        XCTAssertEqual(try history().messages(limit: 1)?.first?.text, "changed")
        try Data(stub.utf8).write(to: url)
        XCTAssertEqual(try history().messages(limit: 2)?.map(\.text), ["early", "changed"])
        try Data(item("different", id: "x").utf8).write(to: url)
        XCTAssertNil(try history().messages(limit: 4))
    }

    func testCompressedOwnerAndMultibyteTailWithLimit() throws {
        try XCTSkipUnless(CodexHistory.decoder != nil, "zstd unavailable")
        let long = String(repeating: "🌍", count: 20_000)
        try archive(meta(owner) + item("early", id: "a") + item(long, id: "b"), at: file(1))
        try Data((meta(owner) + item("final", id: "c")).utf8).write(to: file(2, suffix: true))
        XCTAssertEqual(try history().messages(limit: 2)?.map(\.text), [long, "final"])
        try archive(meta(extra) + item("secret", id: "d"), at: file(3, suffix: true))
        XCTAssertNil(try history().messages(limit: 10))
    }
}
