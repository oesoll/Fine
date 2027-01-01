import AppKit
import SwiftUI
import XCTest
@testable import Fine

@MainActor
final class TabFolderTests: XCTestCase {
    private func state(at directory: URL) -> AppState {
        AppState(storage: WindowStateStorage(stateFile: directory.appendingPathComponent("windows.json")),
                 configurationStorage: QuickSessionConfigurationStorage(stateFile: directory.appendingPathComponent("config.json")))
    }

    func testFoldingKeepsSelectionAndRestoresNamesColorsAndChildren() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = state(at: dir)
        let loose = state.addSession(startImmediately: false)
        let main = state.addSession(startImmediately: false)
        let child = state.addSession(startImmediately: false, parentID: main.id)
        let id = try XCTUnwrap(state.createFolder(containing: main.id))
        state.renameFolder(id, to: " 디자인 ")
        state.renameFolder(id, to: " ")
        child.rename(to: "시안")
        state.setTabColor(.purple, for: child)
        state.toggleFolder(id)
        XCTAssertTrue(state.selectedSession === child)
        XCTAssertEqual(state.sessions.map(\.id), [main.id, child.id, loose.id])
        let rows = SidebarRow.rows(folders: state.folders, sessions: state.sessions)
        XCTAssertEqual(rows.map(\.id), [id, loose.id])
        XCTAssertTrue(rows[0].represents(child))
        let restored = self.state(at: dir)
        XCTAssertEqual(restored.folders, [TabFolder(id: id, name: "디자인", isCollapsed: true)])
        let selected = try XCTUnwrap(restored.selectedSession)
        XCTAssertEqual(selected.name, "시안")
        XCTAssertTrue(selected.isNameUserSet)
        XCTAssertEqual(selected.tabColor, .purple)
        XCTAssertEqual(selected.parentID, main.id)
        XCTAssertEqual(selected.folderID, id)
        restored.selectSession(selected)
        XCTAssertFalse(restored.folders[0].isCollapsed)
        restored.dissolveFolder(id)
        XCTAssertTrue(restored.folders.isEmpty)
        XCTAssertTrue(restored.sessions.allSatisfy { $0.folderID == nil })
        XCTAssertEqual(restored.sessions.count, 3)
        XCTAssertEqual(selected.parentID, main.id)
    }

    func testFoldersAreNotParentTabsAndDraggingStillNests() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = state(at: dir)
        let a = state.addSession(startImmediately: false)
        let b = state.addSession(startImmediately: false)
        let folder = try XCTUnwrap(state.createFolder(containing: b.id))
        XCTAssertTrue(state.moveToFolder(a.id, folder))
        XCTAssertNil(a.parentID)
        XCTAssertNil(b.parentID)
        let c = state.addSession(startImmediately: false, parentID: b.id)
        XCTAssertEqual(c.folderID, folder)
        XCTAssertEqual(c.parentID, b.id)
        let second = try XCTUnwrap(state.createFolder(containing: c.id))
        XCTAssertNotEqual(folder, second)
        XCTAssertNil(c.parentID)
        XCTAssertTrue(state.dropSession(id: c.id, onto: b.id, edge: .nest))
        XCTAssertEqual(c.folderID, folder)
        XCTAssertEqual(c.parentID, b.id)
        state.ungroupSession(id: c.id)
        XCTAssertNil(c.parentID)
        XCTAssertEqual(c.folderID, folder)
        XCTAssertTrue(state.moveToFolder(c.id, nil))
        XCTAssertNil(c.folderID)
        XCTAssertFalse(state.moveToFolder(c.id, UUID()))
        XCTAssertNil(state.createFolder(containing: UUID()))
    }

    func testModelChangeKeepsCustomTitleColorFolderAndChildren() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = state(at: dir)
        let tab = state.addSession(resumeSessionId: UUID().uuidString, startImmediately: false)
        tab.rename(to: "직접 지은 이름")
        state.setTabColor(.blue, for: tab)
        let folder = try XCTUnwrap(state.createFolder(containing: tab.id))
        let child = state.addSession(startImmediately: false, parentID: tab.id, select: false)
        XCTAssertTrue(state.restartSession(tab, with: .default, startImmediately: false))
        let replacement = try XCTUnwrap(state.selectedSession)
        XCTAssertTrue(replacement.isNameUserSet)
        XCTAssertEqual(replacement.name, "직접 지은 이름")
        XCTAssertEqual(replacement.tabColor, .blue)
        XCTAssertEqual(replacement.folderID, folder)
        XCTAssertEqual(child.parentID, replacement.id)
    }

    func testSidebarRightClickAndLongPressInHostedWindow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = state(at: dir)
        let tab = state.addSession(startImmediately: false)
        let other = state.addSession(startImmediately: false)
        let host = NSHostingView(rootView: QuickSidebarView().environmentObject(state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 248, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        func settle() {
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
        }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func row(_ id: UUID?) throws -> SessionRowMouseView {
            settle()
            return try XCTUnwrap(views(host).compactMap { $0 as? SessionRowMouseView }.first { $0.item?.sessionID == id })
        }
        func mouse(_ type: NSEvent.EventType, _ row: NSView) throws -> NSEvent {
            let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let first = try row(tab.id)
        let menu = try XCTUnwrap(first.menu(for: mouse(.rightMouseDown, first)))
        XCTAssertEqual(menu.item(at: 0)?.title, "이름 바꾸기")
        let palette = try XCTUnwrap(menu.item(withTitle: "탭 색상")?.submenu)
        palette.performActionForItem(at: 2)
        XCTAssertEqual(tab.tabColor, .yellow)
        menu.performActionForItem(at: 0)
        settle()
        XCTAssertFalse(views(host).contains { ($0 as? SessionRowMouseView)?.item?.sessionID == tab.id })
        XCTAssertTrue(state.selectedSession === other)
        func submit(_ name: String) throws {
            let field = try XCTUnwrap(views(host).compactMap { $0 as? NSTextField }.first(where: \.isEditable))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            XCTAssertTrue(window.firstResponder === editor)
            editor.selectAll(nil)
            editor.insertText(name, replacementRange: editor.selectedRange())
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            settle()
        }
        try submit("기획")
        XCTAssertEqual(tab.name, "기획")
        let target = try row(tab.id)
        target.mouseDown(with: try mouse(.leftMouseDown, target))
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))
        target.mouseUp(with: try mouse(.leftMouseUp, target))
        XCTAssertEqual(state.folders.count, 1)
        XCTAssertEqual(tab.folderID, state.folders.first?.id)
        XCTAssertTrue(state.selectedSession === other)
        settle()
        try submit("프로젝트")
        XCTAssertEqual(state.folders.first?.name, "프로젝트")
        let header = try row(nil)
        header.mouseDown(with: try mouse(.leftMouseDown, header))
        header.mouseUp(with: try mouse(.leftMouseUp, header))
        XCTAssertTrue(state.folders[0].isCollapsed)
        let folded = try row(nil)
        let folderMenu = try XCTUnwrap(folded.menu(for: mouse(.rightMouseDown, folded)))
        folderMenu.performActionForItem(at: 0)
        settle()
        try submit("다음 작업")
        XCTAssertEqual(state.folders.first?.name, "다음 작업")
        XCTAssertTrue(state.folders[0].isCollapsed)
    }
}
