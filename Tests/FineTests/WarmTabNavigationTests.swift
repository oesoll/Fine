import AppKit
import GhosttyTerminal
import SwiftUI
import XCTest
@testable import Fine

final class WarmTabNavigationTests: XCTestCase {
    private struct Workspace: View {
        @ObservedObject var state: AppState

        var body: some View {
            if let session = state.selectedSession {
                AgentTerminalView(session: session)
                    .id(session.id)
                    .environmentObject(state)
            }
        }
    }

    @MainActor
    func testWarmNavigationKeepsTerminalInputAndRestoresLastSelection() throws {
        _ = NSApplication.shared
        try XCTSkipUnless(GhosttyRuntime.shared.isAvailable, "libghostty unavailable")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("window-states.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = WindowStateStorage(stateFile: file)
        let windowIDs = (0..<4).map { _ in UUID() }
        for id in windowIDs {
            let tabs = (0..<32).map {
                QuickSessionSnapshot(id: UUID(), name: "Review conversation \($0) – terminal input and restore",
                                     configuration: .default)
            }
            storage.update(WindowState(id: id, sessions: tabs, selectedSessionID: tabs[0].id))
        }
        let state = AppState(requestedWindowStateID: windowIDs[0], storage: storage)
        let first = state.sessions[0]
        let second = state.sessions[1]
        for session in [first, second] {
            session.getOrCreateTerminal().start(.init(
                command: "/bin/sh -c 'printf \"READY\\n\"; exec cat'", workingDirectory: directory.path))
        }
        defer { state.cleanupAllSessions(synchronous: true) }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: Workspace(state: state))
        let content = try XCTUnwrap(window.contentView)
        hosting.frame = content.bounds
        content.addSubview(hosting)
        defer { window.contentView = nil }
        let row = SessionRowMouseView(frame: NSRect(x: 0, y: 0, width: 224, height: 37))
        content.addSubview(row)
        row.onSelect = { state.selectSession(second) }
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: row.convert(NSPoint(x: 12, y: 12), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let down = try mouse(.leftMouseDown)
        let up = try mouse(.leftMouseUp)
        func waitFor(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(2)
            while !condition(), Date() < deadline {
                hosting.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.001))
            }
            return condition()
        }
        let firstView = first.getOrCreateTerminal()
        let secondView = second.getOrCreateTerminal()
        XCTAssertTrue(waitFor { firstView.window === window && firstView.readScreen(lines: 20)?.contains("READY") == true })
        XCTAssertTrue(first.write(Data("unfinished-draft".utf8)))
        XCTAssertTrue(waitFor { firstView.readScreen(lines: 20)?.contains("unfinished-draft") == true })

        var handler: [Double] = []
        var focused: [Double] = []
        func measure(_ session: TerminalSession, action: () -> Void) throws {
            let start = ProcessInfo.processInfo.systemUptime
            action()
            handler.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
            _ = try XCTUnwrap(state.selectedSession === session ? session : nil, "event did not select \(session.id)")
            _ = try XCTUnwrap(waitFor { window.firstResponder === session.getOrCreateTerminal().surface }
                              ? window.firstResponder : nil, "selected terminal did not receive focus")
            focused.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
        }
        for _ in 0..<35 {
            try measure(second) { row.mouseDown(with: down); row.mouseUp(with: up) }
            try measure(first) { state.selectPreviousSession() }
        }
        func report(_ name: String, _ samples: [Double]) {
            let sorted = samples.dropFirst(10).sorted()
            print("WARM NAV \(name) n=\(sorted.count) p50=\(sorted[sorted.count / 2])ms p95=\(sorted[sorted.count * 95 / 100])ms")
        }
        report("handler", handler)
        report("to-first-responder", focused)

        for _ in 0..<19 { state.selectNextSession(); state.selectPreviousSession() }
        state.selectNextSession()
        XCTAssertTrue(waitFor { window.firstResponder === secondView.surface })
        XCTAssertTrue(state.selectedSession === second)
        XCTAssertTrue(second.isVisible)
        XCTAssertFalse(first.isVisible)
        let key = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "z",
            charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6))
        window.firstResponder?.keyDown(with: key)
        XCTAssertTrue(waitFor { secondView.readScreen(lines: 20)?.contains("z") == true })
        XCTAssertTrue(firstView.readScreen(lines: 20)?.contains("unfinished-draft") == true)
        XCTAssertFalse(secondView.readScreen(lines: 20)?.contains("unfinished-draft") == true)
        let reopened = WindowStateStorage(stateFile: file)
        let restored = AppState(requestedWindowStateID: windowIDs[0], storage: reopened)
        XCTAssertEqual(restored.selectedSession?.id, second.id)
    }
}
