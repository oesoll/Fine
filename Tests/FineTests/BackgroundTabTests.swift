import XCTest
@testable import Fine

/// `fine new --no-focus`: the new tab opens behind the one shown (12/09 sm feedback: the view jumped to it).
final class BackgroundTabTests: XCTestCase {
    func testATabOpenedWithoutSelectingLeavesTheShownTabInFront() {
        let stateFile = FileManager.default.temporaryDirectory.appendingPathComponent("fine-bg-\(UUID().uuidString).json")
        let configurationFile = FileManager.default.temporaryDirectory.appendingPathComponent("fine-bg-config-\(UUID().uuidString).json")
        defer {
            try? FileManager.default.removeItem(at: stateFile)
            try? FileManager.default.removeItem(at: configurationFile)
        }
        let state = AppState(storage: WindowStateStorage(stateFile: stateFile),
                             configurationStorage: QuickSessionConfigurationStorage(stateFile: configurationFile))
        let shown = state.addSession(startImmediately: false)
        XCTAssertEqual(state.selectedSession?.id, shown.id)

        let behind = state.addSession(startImmediately: false, select: false)
        let shell = state.addShell(startImmediately: false, select: false)
        XCTAssertEqual(state.selectedSession?.id, shown.id)
        XCTAssertEqual(state.sessions.map(\.id), [shown.id, behind.id, shell.id])

        let front = state.addSession(startImmediately: false)
        XCTAssertEqual(state.selectedSession?.id, front.id)
        state.sessions.forEach { $0.cleanup() }
    }
}
