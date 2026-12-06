import AppKit
import SwiftUI
import XCTest
@testable import Fine

final class NativeShellIntegrationTests: XCTestCase {
    @MainActor
    func testHomeShellChipOpensExactlyOneInteractiveShellForEachGesture() throws {
        let fixture = try NativeShellWindow()
        defer { fixture.close() }
        let env = ProcessInfo.processInfo.environment
        XCTAssertEqual(env["TMUX"], "native-test")
        XCTAssertEqual(env["TMUX_PANE"], "native-test")
        XCTAssertEqual(env["NO_COLOR"], "1")
        XCTAssertNotEqual(env["HOME"], env["FINE_HOME"], "The launcher must override HOME in the shell")
        fixture.pump(1)
        try fixture.capture("narrow-home")

        for clicks in [1, 2] {
            try fixture.click(.shellChip, count: clicks)
            let shell = try fixture.assertNewShell(total: clicks)
            if clicks == 1 {
                let terminal = try XCTUnwrap(shell.terminalView)
                XCTAssertTrue(fixture.wait { terminal.readScreen(lines: 30)?.isEmpty == false })
                try fixture.click(.terminal, count: 1)
                XCTAssertTrue((fixture.window.firstResponder as? NSView)?.isDescendant(of: terminal) == true,
                              "Clicking the terminal should focus its keyboard responder")
                // Keep the expected value out of the typed command (which the PTY echoes).
                try fixture.type("echo $((327*941))")
                XCTAssertTrue(fixture.wait { terminal.readScreen(lines: 30)?.contains("307707") == true },
                              terminal.readScreen(lines: 30) ?? "No terminal output")
                try fixture.type(#"test "$HOME" -ef "$FINE_HOME"; echo home:$?"#)
                try fixture.type(#"test "$PWD" -ef "$FINE_HOME"; echo cwd:$?"#)
                try fixture.type(#"test -z "${TMUX}${TMUX_PANE}${NO_COLOR}"; echo clean:$?"#)
                try fixture.type(#"echo tab:$FINE_TAB_ID"#)
                let expected = ["home:0", "cwd:0", "clean:0", "tab:\(shell.id.uuidString.lowercased())"]
                XCTAssertTrue(fixture.wait { terminal.readScreen(lines: 40)?.contains(expected[3]) == true })
                let screen = terminal.readScreen(lines: 40) ?? ""
                for line in expected {
                    XCTAssertTrue(screen.contains(line), "Missing \(line) in:\n\(screen)")
                }
                try fixture.capture("narrow-shell")
            }
            fixture.state.showHome()
            fixture.pump(0.25)
        }
    }

    @MainActor
    func testSidebarSingleClickShowsHomeAndLongPressAddsOneShellInSameWindow() throws {
        let fixture = try NativeShellWindow()
        defer { fixture.close() }
        // Give the single click something to leave, without starting a harness.
        fixture.state.addShell()
        let first = try fixture.assertNewShell(total: 1)

        let started = ProcessInfo.processInfo.systemUptime
        try fixture.click(.newConversation, count: 1, settle: false)
        XCTAssertTrue(fixture.wait { fixture.state.selectedSession == nil })
        let latency = ProcessInfo.processInfo.systemUptime - started
        XCTAssertLessThan(latency, 0.15, "Single click should show home immediately without double-click delay")
        XCTAssertEqual(fixture.state.sessions.map(\.id), [first.id])
        fixture.assertSameWindow()

        fixture.state.selectSession(first)
        fixture.pump(0.25)
        var selections: [UUID?] = []
        let observation = fixture.state.$selectedSession.sink { selections.append($0?.id) }
        defer { observation.cancel() }
        try fixture.hold(.newConversation)
        let second = try fixture.assertNewShell(total: 2)
        XCTAssertNotEqual(second.id, first.id)
        XCTAssertEqual(selections, [first.id, second.id], "Long press should not activate home, even transiently")
    }

    @MainActor
    func testShellSnapshotRoundTripsAlongsideLegacyChatWithoutLaunchingIt() throws {
        let shell = TerminalSession(name: "Scratch shell", isShell: true)
        let chat = TerminalSession(name: "Legacy chat", launch: .resume(sessionId: UUID().uuidString))
        shell.rename(to: "Renamed shell")
        shell.parentID = chat.id
        let window = WindowState(id: UUID(), sessions: [shell.snapshot(), chat.snapshot()], selectedSessionID: shell.id)
        let data = try JSONEncoder().encode(window)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = try XCTUnwrap(json["sessions"] as? [[String: Any]])
        XCTAssertEqual(entries[0]["isShell"] as? Bool, true)
        XCTAssertNil(entries[1]["isShell"], "Legacy chat snapshots have no shell discriminator")

        let decoded = try JSONDecoder().decode(WindowState.self, from: data)
        let sessions = try XCTUnwrap(decoded.sessions)
        let restoredShell = TerminalSession(snapshot: sessions[0])
        let restoredChat = TerminalSession(snapshot: sessions[1])
        XCTAssertEqual(decoded.selectedSessionID, restoredShell.id)
        XCTAssertTrue(restoredShell.isShell)
        XCTAssertEqual(restoredShell.snapshot(), shell.snapshot())
        XCTAssertFalse(restoredChat.isShell)
        XCTAssertEqual(restoredChat.currentLaunch, chat.currentLaunch)
        XCTAssertEqual(restoredChat.snapshot(), chat.snapshot())
        XCTAssertNil(restoredChat.terminalView)
    }
}

/// Hosts the actual Fine ContentView, with AppKit events addressed only to an XCTest-owned window.
/// Run with a new `mktemp -d` directory as FINE_HOME, ZDOTDIR and CODEX_HOME, and SHELL=/bin/zsh.
/// Supply TMUX, TMUX_PANE and NO_COLOR to exercise their removal.
@MainActor
private final class NativeShellWindow {
    let window: NSWindow
    let state: AppState
    private let home: URL
    private let defaults: UserDefaults
    private var eventNumber = 0

    init() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["FINE_HOME"], path.hasPrefix("/"),
              env["SHELL"] == "/bin/zsh", env["ZDOTDIR"] == path,
              env["CODEX_HOME"] == path else {
            throw XCTSkip("Native shell test requires explicit isolated FINE_HOME, ZDOTDIR, CODEX_HOME and SHELL.")
        }
        let home = URL(fileURLWithPath: (path as NSString).resolvingSymlinksInPath, isDirectory: true)
        self.home = home
        let allowedRoots = [NSTemporaryDirectory(), "/tmp", "/private/tmp"].map {
            URL(fileURLWithPath: $0).standardizedFileURL.path
        }
        guard allowedRoots.contains(where: { home.path.hasPrefix($0 + "/") }),
              ["zshenv", "zprofile", "zshrc", "zlogin", "zlogout"].allSatisfy({
                  !FileManager.default.fileExists(atPath: home.appendingPathComponent(".\($0)").path)
              }) else {
            throw XCTSkip("Use a fresh temporary FINE_HOME with no login scripts.")
        }
        let id = UUID()
        defaults = try XCTUnwrap(UserDefaults(suiteName: "FineNativeShellTests.\(id)"))
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 760, height: 520),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        self.window = window
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let host = NSHostingView(rootView: ContentView(windowStateID: .constant(id))
            .defaultAppStorage(defaults))
        window.contentView = host
        window.setContentSize(NSSize(width: 760, height: 520))
        window.orderFront(nil)
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
        window.makeKey()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        do {
            state = try XCTUnwrap(FineWindowRegistry.shared.liveEntries().first { $0.window === window && $0.state.windowStateID == id }?.state)
        } catch {
            window.close()
            throw error
        }
    }

    func close() {
        for session in state.sessions { state.removeSession(session) }
        window.close()
        window.contentView = nil
        defaults.removePersistentDomain(forName: "FineNativeShellTests.\(state.windowStateID)")
    }

    enum Target {
        case shellChip, newConversation, terminal

        // Points from the top-left of the 760×520 content render. The offscreen
        // Liquid Glass host does not reliably publish AppKit accessibility children.
        var pointFromTop: NSPoint {
            switch self {
            case .shellChip: NSPoint(x: 450, y: 368)
            case .newConversation: NSPoint(x: 60, y: 56)
            case .terminal: NSPoint(x: 400, y: 95)
            }
        }
    }

    func click(_ target: Target, count: Int, settle: Bool = true) throws {
        let host = try XCTUnwrap(window.contentView)
        let offset = target.pointFromTop
        let point = host.convert(NSPoint(x: offset.x, y: host.isFlipped ? offset.y : host.bounds.height - offset.y), to: nil)
        XCTAssertNotNil(host.hitTest(point), "\(target) must be within the render")
        for index in 1...count {
            eventNumber += 1
            let timestamp = ProcessInfo.processInfo.systemUptime
            // Queue the up event locally before dispatching down; AppKit controls may track synchronously.
            let up = try mouse(.leftMouseUp, point: point, timestamp: timestamp + 0.01, count: index)
            let down = try mouse(.leftMouseDown, point: point, timestamp: timestamp, count: index)
            NSApp.postEvent(up, atStart: true)
            NSApp.sendEvent(down)
            if let queued = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: false),
               queued.eventNumber == up.eventNumber, queued.windowNumber == window.windowNumber {
                _ = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true)
                NSApp.sendEvent(queued)
            }
            if index < count { pump(0.08) }
        }
        if settle { pump(NSEvent.doubleClickInterval + 0.2) }
    }

    func hold(_ target: Target, duration: TimeInterval = 0.52) throws {
        let host = try XCTUnwrap(window.contentView)
        let offset = target.pointFromTop
        let point = host.convert(NSPoint(x: offset.x, y: host.isFlipped ? offset.y : host.bounds.height - offset.y), to: nil)
        XCTAssertNotNil(host.hitTest(point), "\(target) must be within the render")
        eventNumber += 1
        let timestamp = ProcessInfo.processInfo.systemUptime
        let down = try mouse(.leftMouseDown, point: point, timestamp: timestamp, count: 1)
        window.sendEvent(down)
        pump(duration)
        let up = try mouse(.leftMouseUp, point: point, timestamp: ProcessInfo.processInfo.systemUptime, count: 1)
        window.sendEvent(up)
        pump(0.1)
    }

    private func mouse(_ type: NSEvent.EventType, point: NSPoint, timestamp: TimeInterval, count: Int) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
            eventNumber: eventNumber, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0))
    }

    func type(_ text: String) throws {
        for character in text + "\r" {
            let key = String(character)
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                keyCode: character == "\r" ? 36 : 0))
            // NSApplication keyboard dispatch targets its key window, which may
            // be nil in XCTest. Stay within this window's AppKit responder chain.
            window.sendEvent(event)
        }
    }

    func assertNewShell(total: Int, file: StaticString = #filePath, line: UInt = #line) throws -> TerminalSession {
        XCTAssertEqual(state.sessions.count, total, "A gesture should add exactly one tab", file: file, line: line)
        let shell = try XCTUnwrap(state.selectedSession, file: file, line: line)
        XCTAssertEqual(state.sessions.last?.id, shell.id, file: file, line: line)
        XCTAssertTrue(shell.isShell, file: file, line: line)
        XCTAssertNil(shell.smSessionName, file: file, line: line)
        XCTAssertNil(shell.resumableSessionID, file: file, line: line)
        XCTAssertTrue(wait { shell.terminalView?.window === window && shell.terminalView?.isProcessRunning == true },
                      shell.startError ?? "Shell surface must be running in the original window", file: file, line: line)
        assertSameWindow(file: file, line: line)
        return shell
    }

    func assertSameWindow(file: StaticString = #filePath, line: UInt = #line) {
        let entries = FineWindowRegistry.shared.liveEntries()
        XCTAssertEqual(entries.count, 1, file: file, line: line)
        XCTAssertTrue(entries.first?.window === window, file: file, line: line)
    }

    func capture(_ name: String) throws {
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let url = home.appendingPathComponent("\(name).png")
        try png.write(to: url)
        print("Fine native capture: \(url.path)")
    }

    func wait(_ condition: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        repeat {
            if condition() { return true }
            pump(0.02)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return condition()
    }

    func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}
