import XCTest
@testable import Fine

final class WindowStateStorageTests: XCTestCase {
    func testRevisitingSelectionsDoesNotRestoreOldTabMetadata() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("window-states.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WindowStateStorage(stateFile: file)
        let first = QuickSessionSnapshot(id: UUID(), name: "First", configuration: .default)
        let second = QuickSessionSnapshot(id: UUID(), name: "Second", configuration: .default)
        var state = WindowState(id: UUID(), sessions: [first, second], selectedSessionID: first.id)
        storage.update(state)
        state.selectedSessionID = second.id
        storage.update(state)

        state.sessions?[0].name = "Renamed"
        storage.update(state)
        state.selectedSessionID = first.id
        storage.update(state)

        let restored = try XCTUnwrap(WindowStateStorage(stateFile: file).claim(id: state.id))
        XCTAssertEqual(restored.selectedSessionID, first.id)
        XCTAssertEqual(restored.sessions?.first?.name, "Renamed")
    }

    func testRoundtripIncludesFrameAndPresentationFlags() throws {
        let sessionID = UUID()
        let state = WindowState(
            id: UUID(),
            frame: WindowFrameState(x: 100, y: 80, width: 900, height: 600),
            isZoomed: true,
            isFullscreen: false,
            sessions: [QuickSessionSnapshot(
                id: sessionID,
                name: "Active Codex",
                conversationID: UUID().uuidString,
                configuration: .defaultConfiguration(for: .codex)
            )],
            selectedSessionID: sessionID
        )
        let decoded = try JSONDecoder().decode(
            WindowState.self,
            from: JSONEncoder().encode(state)
        )
        XCTAssertEqual(decoded, state)
        XCTAssertTrue(decoded.resolvedIsZoomed)
        XCTAssertFalse(decoded.resolvedIsFullscreen)
        XCTAssertEqual(decoded.sessions?.first?.configuration.harness, .codex)
        XCTAssertEqual(decoded.selectedSessionID, sessionID)
    }

    func testLegacyStateDefaultsPresentationFlags() throws {
        let id = UUID()
        let state = try JSONDecoder().decode(
            WindowState.self,
            from: Data(#"{"id":"\#(id.uuidString)"}"#.utf8)
        )
        XCTAssertNil(state.frame)
        XCTAssertFalse(state.resolvedIsZoomed)
        XCTAssertFalse(state.resolvedIsFullscreen)
    }

    func testExactClaimIgnoresSavedArrayOrder() throws {
        let first = WindowState(id: UUID(), frame: nil, isZoomed: nil, isFullscreen: nil)
        let target = WindowState(id: UUID(), frame: nil, isZoomed: nil, isFullscreen: nil)
        XCTAssertEqual(
            WindowStateStorage.exactUnclaimedState(
                id: target.id,
                states: [first, target],
                claimedIDs: []
            ),
            target
        )
        XCTAssertNil(WindowStateStorage.exactUnclaimedState(
            id: target.id,
            states: [first, target],
            claimedIDs: [target.id]
        ))
    }
}
