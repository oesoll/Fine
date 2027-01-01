import AppKit
import GhosttyTerminal
import SwiftUI
import XCTest
@testable import Fine

/// The model picker is an in-window overlay above the AppKit terminal view (libghostty's Metal surface).
/// SwiftUI must order it above that platform view, otherwise the scrim and the
/// card would render behind the terminal and never receive clicks.
final class OverlayHitTestTests: XCTestCase {
    @MainActor
    func testFreehandMenuAtMinimumHeight() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = QuickSessionConfigurationStorage(stateFile: root.appendingPathComponent("sessions.json"))
        let state = AppState(storage: WindowStateStorage(stateFile: root.appendingPathComponent("window.json")),
                             configurationStorage: storage)
        let config = QuickSessionConfiguration(harness: .freehand, modelID: "gpt-test", effort: .high,
                                               proxyEnabled: false, account: "test-seat")
        let session = TerminalSession(launch: .resume(sessionId: "20261212-210648-669382"),
                                      configuration: config, configurationStorage: storage)
        state.sessions = [session]
        state.selectedSession = session
        defer { session.cleanup(force: true) }
        let hosting = NSHostingView(rootView: AgentTerminalView(session: session).environmentObject(state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 488),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        settle(hosting)
        session.terminalView?.onStatusClick?()
        settle(hosting)
        XCTAssertTrue(session.isModelPickerPresented)
        XCTAssertFalse(containsTerminal(hosting.hitTest(NSPoint(x: 350, y: 62))))
        XCTAssertFalse(containsTerminal(hosting.hitTest(NSPoint(x: 395, y: 438))))
        XCTAssertEqual(session.configuration.account, "test-seat")
        XCTAssertFalse(session.switchFreehandAccount)
    }

    @MainActor
    func testOverlayReceivesHitsAboveTheTerminalView() {
        let stateFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("fine-overlay-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: stateFile) }
        let state = AppState(storage: WindowStateStorage(stateFile: stateFile))
        let session = TerminalSession()
        state.sessions = [session]
        state.selectedSession = session
        defer { session.cleanup(force: true) }

        let hosting = NSHostingView(
            rootView: AgentTerminalView(session: session).environmentObject(state)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        settle(hosting)
        let center = NSPoint(x: 450, y: 320)
        let beforeHit = hosting.hitTest(center)
        XCTAssertTrue(
            containsTerminal(beforeHit),
            "without the overlay the terminal view should own the hit"
        )

        session.isModelPickerPresented = true
        settle(hosting)
        let hit = hosting.hitTest(center)
        XCTAssertNotNil(hit)
        XCTAssertFalse(
            containsTerminal(hit),
            "overlay must sit above the terminal view, got \(String(describing: hit))"
        )
    }

    @MainActor
    private func settle(_ view: NSView) {
        for _ in 0..<6 {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private func containsTerminal(_ view: NSView?) -> Bool {
        var current = view
        while let candidate = current {
            if candidate is GhosttyTerminalView || candidate is FineTerminalView || candidate is TerminalHostView {
                return true
            }
            current = candidate.superview
        }
        return false
    }
}
