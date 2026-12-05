import XCTest
@testable import Fine

final class AgyHarnessTests: XCTestCase {
    func testModelsTableParsesIdAndNameAndSkipsHeader() {
        let output = """
        Fetching available models...
        gemini-4-neon-high\tGemini 4 Neon (High)
        claude-opus-5-5-medium\tClaude Opus 5.5 (Medium)
        gemini-4-neon-high\tGemini 4 Neon (High)
        """
        let models = AgyModelDiscovery.parse(output)
        XCTAssertEqual(models.map(\.id), ["gemini-4-neon-high", "claude-opus-5-5-medium"])
        XCTAssertEqual(models.first?.displayName, "Gemini 4 Neon (High)")
        XCTAssertTrue(models.allSatisfy { $0.harness == .agy && $0.supportedEfforts.isEmpty })
        XCTAssertEqual(models.first?.provider, .agy)
    }

    func testLaunchCommands() {
        let model = QuickSessionConfiguration(harness: .agy, modelID: "gemini-4-neon-high", effort: .high, proxyEnabled: false)
        let plain = QuickSessionConfiguration.defaultConfiguration(for: .agy)
        XCTAssertEqual(
            QuickSessionPolicy.launchCommand(for: .blank, configuration: plain),
            #"exec "$FINE_AGY" --dangerously-skip-permissions"#
        )
        XCTAssertEqual(
            QuickSessionPolicy.launchCommand(for: .initialPrompt("-x"), configuration: model),
            #"exec "$FINE_AGY" --dangerously-skip-permissions --model "$FINE_MODEL" --prompt-interactive="$FINE_INITIAL_PROMPT""#
        )
        XCTAssertEqual(
            QuickSessionPolicy.launchCommand(for: .resume(sessionId: "x"), configuration: plain),
            #"exec "$FINE_AGY" --dangerously-skip-permissions --conversation "$FINE_RESUME_SESSION_ID""#
        )
        let env = QuickSessionPolicy.environment(for: .blank, configuration: plain)
        XCTAssertNotNil(env["FINE_AGY"])
        XCTAssertNil(env["CCV_PROXY"])
    }

    func testHeldTabFindsOnlyItsOwnAgyUnderPeerHold() {
        let ps = """
          100     1 /Users/u/.smux/bin/peer-hold start --sock /s/a.sock --env PEER_NAME=fine-aaaa --env X=1 -- /bin/zsh -c exec agy
          101   100 /Users/u/.local/bin/agy --dangerously-skip-permissions
          200     1 /Users/u/.smux/bin/peer-hold start --sock /s/b.sock --env PEER_NAME=fine-aaaab --env X=1 -- /bin/zsh -c exec agy
          201   200 /Users/u/.local/bin/agy --dangerously-skip-permissions
          102   101 /bin/zsh -c ls
        """
        XCTAssertEqual(AgySessionResolver.agyProcesses(heldName: "fine-aaaa", psOutput: ps), [101])
        XCTAssertEqual(AgySessionResolver.agyProcesses(heldName: "fine-aaaab", psOutput: ps), [201])
        XCTAssertTrue(AgySessionResolver.agyProcesses(heldName: "fine-zzzz", psOutput: ps).isEmpty)
    }

    func testConversationIsTheDatabaseTheProcessHoldsForWriting() {
        let id = "B6584378-5FE0-446B-9B15-78FA6896B997"
        let lsof = """
        p101
        f16
        au
        n/Users/u/.gemini/antigravity-cli/conversations/\(id).db
        f17
        ar
        n/Users/u/.gemini/antigravity-cli/conversations/11111111-1111-1111-1111-111111111111.db
        f18
        au
        n/Users/u/.gemini/antigravity-cli/conversation_summaries.db
        """
        XCTAssertEqual(AgySessionResolver.conversationID(fromLsofOutput: lsof), id.lowercased())
        let two = lsof + "\nf19\nau\nn/Users/u/.gemini/antigravity-cli/conversations/22222222-2222-2222-2222-222222222222.db"
        XCTAssertNil(AgySessionResolver.conversationID(fromLsofOutput: two))
        XCTAssertEqual(
            AgySessionResolver.conversationID(fromLsofOutput: two, children: { _ in ["22222222-2222-2222-2222-222222222222"] }),
            id.lowercased()
        )
        XCTAssertTrue(QuickSessionIdentifier.isValid(id, for: .agy))
    }
}
