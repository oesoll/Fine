import AppKit
import SwiftUI
import Testing
@testable import Fine

@MainActor
struct AccountPickerPresentationTests {
    private func profile(_ id: String, _ label: String, host: String? = nil) -> FreehandAccount {
        FreehandAccount(id: id, label: label, provider: "codex", host: host, note: nil, path: nil)
    }

    @Test func implicitChoicesHaveDifferentMeanings() throws {
        let codex = QuickAccountOptions(context: .newChat(.codex), accounts: [], selectedID: nil)
        let freehand = QuickAccountOptions(context: .newChat(.freehand), accounts: [], selectedID: nil)
        let session = QuickAccountOptions(context: .freehandSession, accounts: [], selectedID: nil)
        let automatic = try #require(codex.selected)
        let login = try #require(freehand.selected)
        #expect(automatic.id == nil && login.id == nil)
        #expect(automatic.title == "자동 선택")
        #expect(login.title == "기본 로그인")
        #expect(automatic.detail != login.detail)
        #expect(session.selected == login)
        #expect(session.context.subtitle != freehand.context.subtitle)
    }

    @Test func selectionUsesIDsAndMissingSelectionDoesNotFallBack() throws {
        let accounts = [profile("a", "팀 · 업무"), profile("b", "팀 · 업무"), profile("c", "개인", host: "arch")]
        let options = QuickAccountOptions(context: .newChat(.codex), accounts: accounts, selectedID: "b")
        let selected = try #require(options.selected)
        #expect(selected.id == "b")
        #expect(selected.title == "팀")
        #expect(selected.fullTitle != options.choices[1].fullTitle)
        #expect(options.choices.last?.fullTitle == "개인 · arch")
        let stale = QuickAccountOptions(context: .freehandSession, accounts: [accounts[0]], selectedID: "b")
        #expect(stale.selected == nil)
        #expect(stale.choices.map(\.id) == [nil, "a"])
        #expect(stale.title == "계정 다시 선택")
    }

    @Test func arrowNavigationIncludesDefaultWithoutCommitting() {
        let options = QuickAccountOptions(context: .newChat(.codex),
                                          accounts: [profile("work", "업무"), profile("home", "개인")],
                                          selectedID: "work")
        let first = options.moved(from: options.selected, by: -1)
        let last = options.moved(from: options.selected, by: 1)
        #expect(first.id == nil)
        #expect(last.id == "home")
        #expect(options.moved(from: first, by: -1) == first)
        #expect(options.moved(from: last, by: 1) == last)
        #expect(options.selected?.id == "work")
    }

    @Test func accountButtonUsesComposerHeight() {
        let options = QuickAccountOptions(context: .newChat(.codex), accounts: [], selectedID: nil)
        let button = NSHostingView(rootView: QuickAccountButton(options: options, action: {}))
        button.layoutSubtreeIfNeeded()
        #expect(abs(button.fittingSize.height - FineTheme.compactControlHeight) < 0.5)
    }

    @Test(arguments: [true, false])
    func arrowsMoveFocusAndEscapeCancelsOrReturnSelects(cancel: Bool) async throws {
        var open = true
        var selections: [String?] = []
        let options = QuickAccountOptions(context: .newChat(.codex),
                                          accounts: [profile("work", "업무")], selectedID: nil)
        let root = Color.clear.fineOverlay(isPresented: Binding(get: { open }, set: { open = $0 })) {
            QuickAccountPickerView(options: options, onRefresh: {}, onClose: { open = false },
                                   onSelect: { selections.append($0) })
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 488),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: root)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        func press(_ code: UInt16, _ text: String) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            try #require(event.window === window)
            // Escape uses FineOverlay's app-local monitor. Route row keys directly
            // to this offscreen window since it never becomes the key window.
            if code == 53 { NSApplication.shared.sendEvent(event) }
            else { window.sendEvent(event) }
        }
        try press(125, "\u{f701}")
        try await Task.sleep(for: .milliseconds(60))
        #expect(open && selections.isEmpty)
        if cancel { try press(53, "\u{1b}") }
        else { try press(36, "\r") }
        try await Task.sleep(for: .milliseconds(60))
        if cancel {
            #expect(!open)
            #expect(selections.isEmpty)
        } else {
            #expect(selections == ["work"])
        }
    }

    @Test func compactAndScrollingPickersFitTheMinimumWorkspace() throws {
        let accounts = [profile("one", "개인 · Pro"), profile("two", "업무 · Business", host: "arch"),
                        profile("three", "디자인 팀")]
        let many = (0..<20).map { profile("id-\($0)", "긴 이름의 계정 \($0) · \(String(repeating: "a", count: 90))") }
        let cases: [(String, QuickAccountOptions, NSAppearance.Name)] = [
            ("automatic", .init(context: .newChat(.codex), accounts: accounts, selectedID: nil), .aqua),
            ("selected", .init(context: .newChat(.freehand), accounts: accounts, selectedID: "two"), .darkAqua),
            ("missing", .init(context: .freehandSession, accounts: [], selectedID: "stale"), .aqua),
            ("long", .init(context: .newChat(.codex), accounts: many, selectedID: "id-19"), .darkAqua),
        ]
        for (name, options, appearance) in cases {
            let picker = QuickAccountPickerView(options: options, onRefresh: {}, onClose: {}, onSelect: { _ in })
            let controller = NSHostingController(rootView: picker)
            let view = controller.view
            view.appearance = NSAppearance(named: appearance)
            let available = CGSize(width: 452, height: 440)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: available),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = view
            for _ in 0..<4 {
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            let size = controller.sizeThatFits(in: available)
            #expect(size.width <= available.width)
            #expect(size.height <= 410)
            if name == "missing" { #expect(size.height < 240) }
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let folder = ProcessInfo.processInfo.environment["FINE_PICKER_REVIEW"] {
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            }
        }
    }
}
